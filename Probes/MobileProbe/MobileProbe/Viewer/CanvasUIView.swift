import Metal
import QuartzCore
import UIKit

/// iOS host for the shared PhotoX `CanvasRenderer`: a CAMetalLayer-backed
/// view with the Mac canvas's viewport rules (device pixels, +y up), pinch
/// zoom around the fingers, pan when zoomed, double-tap fit ↔ 1:1 at the
/// tap, and horizontal swipes or taps on the left / right edge for
/// next/previous when at fit.
@MainActor
final class CanvasUIView: UIView, UIGestureRecognizerDelegate {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    let renderer: CanvasRenderer
    private(set) var viewport: CanvasViewport = .identity
    private(set) var imagePixelSize: CGSize = .zero

    /// Texture bound and on screen (token from `setImage`).
    var onTextureReady: ((_ token: String) -> Void)?
    /// Pixel zoom changed by the user's pinch or double-tap: (previous, current).
    /// 1.0 = one image pixel per device pixel. Changes from rotation, resizing
    /// or a new image's size aren't reported, so they can't trigger the auto-swap.
    var onPixelZoomChanged: ((_ previous: CGFloat, _ current: CGFloat) -> Void)?
    /// +1 = next photo, -1 = previous (swipe, edge tap, or ← / → on a keyboard).
    var onSwipe: ((_ step: Int) -> Void)?
    /// X on a hardware keyboard: toggle HIF/JPG ↔ RAW, like the Mac.
    var onToggleVariant: (() -> Void)?
    /// Whether `onSwipe` can move by this step now; an edge with nowhere
    /// to go leaves its taps to double-tap zoom.
    var canStep: ((_ step: Int) -> Bool)?
    /// False while the grid covers the canvas: no key commands, no first responder.
    var isInteractive: (() -> Bool)?
    /// M3: the view's size changed (rotation, fold, Split View, Stage Manager).
    var onResize: ((CGSize) -> Void)?
    /// M3: a hardware key handled here ("right", "left", "x").
    var onKey: ((String) -> Void)?
    private var lastSize: CGSize = .zero

    private var lastPixelZoom: CGFloat = 0
    /// A pinch in progress or just finished: the finger left on the glass
    /// afterwards must not count as a swipe.
    private var pinching = false
    private var pinchEndedAt: Date = .distantPast
    private weak var edgeTap: UITapGestureRecognizer?

    /// Share of the width on each side where a tap at fit navigates.
    static let edgeZoneFraction: CGFloat = 0.2

    /// nil when Metal / the shared renderer can't be created.
    static func make() -> CanvasUIView? {
        CanvasRenderer().map(CanvasUIView.init(renderer:))
    }

    private init(renderer: CanvasRenderer) {
        self.renderer = renderer
        super.init(frame: .zero)
        // Same layer setup as the Mac canvas (ImageCanvasNSView).
        metalLayer.device = renderer.device
        metalLayer.pixelFormat = CanvasRenderer.layerPixelFormat
        metalLayer.colorspace = CanvasRenderer.layerColorSpace
        metalLayer.framebufferOnly = true
        backgroundColor = .black
        isMultipleTouchEnabled = true

        renderer.onTextureReady = { [weak self] token, size in
            guard let self else { return }
            self.imagePixelSize = size
            self.applyViewport(self.viewport)
            self.onTextureReady?(token)
        }

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = self
        // Edge taps fire on the first tap, with no wait for a possible double
        // tap: the zones split the view, so the two never compete.
        let edgeTap = UITapGestureRecognizer(target: self, action: #selector(handleEdgeTap(_:)))
        edgeTap.delegate = self
        self.edgeTap = edgeTap
        for g in [pinch, pan, doubleTap, edgeTap] as [UIGestureRecognizer] { addGestureRecognizer(g) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = window?.screen.scale ?? traitCollection.displayScale
        let drawable = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        if drawable.width > 0, drawable.height > 0, metalLayer.drawableSize != drawable {
            metalLayer.drawableSize = drawable
        }
        applyViewport(viewport)
        reclaimKeyboard()
        if bounds.size != lastSize, bounds.width > 0, bounds.height > 0 {
            lastSize = bounds.size
            onResize?(bounds.size)
        }
    }

    // MARK: - Hardware keyboard (← / → / X)

    // Key commands on a first responder that isn't a text input: they repeat
    // while held (like the Mac), match only unmodified keys (⌘X doesn't
    // toggle), and never raise the on-screen keyboard.
    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        guard isInteractive?() ?? true else { return [] }
        let commands = [
            UIKeyCommand(input: UIKeyCommand.inputRightArrow, modifierFlags: [], action: #selector(keyNext)),
            UIKeyCommand(input: UIKeyCommand.inputLeftArrow, modifierFlags: [], action: #selector(keyPrevious)),
            UIKeyCommand(input: "x", modifierFlags: [], action: #selector(keyToggle)),
        ]
        commands.forEach { $0.wantsPriorityOverSystemBehavior = true }
        return commands
    }

    @objc private func keyNext() { onKey?("right"); onSwipe?(1) }
    @objc private func keyPrevious() { onKey?("left"); onSwipe?(-1) }
    @objc private func keyToggle() { onKey?("x"); onToggleVariant?() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        reclaimKeyboard()
    }

    /// Dialogs and sheets take first responder; take it back afterwards.
    func reclaimKeyboard() {
        if window != nil, !isFirstResponder, isInteractive?() ?? true { becomeFirstResponder() }
    }

    // MARK: - Image + viewport

    func setImage(_ cgImage: CGImage, token: String, orientation: Int, key: DecodeKey) {
        renderer.setImage(cgImage, token: token, orientation: orientation, key: key)
    }

    var pixelZoom: CGFloat {
        guard imagePixelSize.width > 0, metalLayer.drawableSize.width > 0 else { return 0 }
        return viewport.pixelZoom(imagePixelSize: imagePixelSize, viewPixelSize: metalLayer.drawableSize)
    }

    func resetToFit() { applyViewport(.identity) }

    /// Clamp, render, and report the user's zoom changes (drives the one-way auto-swap).
    private func applyViewport(_ vp: CanvasViewport, byUser: Bool = false) {
        var v = vp
        if imagePixelSize.width > 0, metalLayer.drawableSize.width > 0 {
            v = vp.clampedOffset(imagePixelSize: imagePixelSize, viewPixelSize: metalLayer.drawableSize)
        }
        viewport = v
        renderer.setViewport(v)
        renderer.draw(in: metalLayer)
        let pz = pixelZoom
        if pz != lastPixelZoom {
            let previous = lastPixelZoom
            lastPixelZoom = pz
            if byUser { onPixelZoomChanged?(previous, pz) }
        }
    }

    // MARK: - Gestures (UIKit y-down points → device pixels, +y up)

    private func devicePoint(_ p: CGPoint) -> CGPoint {
        let s = metalLayer.drawableSize.width / max(bounds.width, 1)
        return CGPoint(x: p.x * s, y: (bounds.height - p.y) * s)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        reclaimKeyboard()
        super.touchesBegan(touches, with: event)
    }

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began: pinching = true
        case .ended, .cancelled, .failed: pinching = false; pinchEndedAt = Date()
        default: break
        }
        guard g.state == .changed || g.state == .ended else { return }
        let focal = devicePoint(g.location(in: self))
        applyViewport(viewport.zoomed(by: g.scale, around: focal, viewSize: metalLayer.drawableSize), byUser: true)
        g.scale = 1
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        if viewport.scale > 1.001 {
            // Zoomed in: pan the image.
            let s = metalLayer.drawableSize.width / max(bounds.width, 1)
            applyViewport(viewport.panned(by: CGPoint(x: t.x * s, y: -t.y * s)))
            g.setTranslation(.zero, in: self)
        } else if g.state == .ended, !pinching, Date().timeIntervalSince(pinchEndedAt) > 0.5,
                  abs(t.x) > 60, abs(t.x) > abs(t.y) * 1.5 {
            // At fit: a horizontal swipe moves to the next / previous photo.
            onSwipe?(t.x < 0 ? 1 : -1)
        }
    }

    /// -1 / +1 when `point` is in the left / right edge zone at fit, else nil.
    /// Zoomed in, the whole view is for panning and double-tap.
    private func edgeStep(at point: CGPoint) -> Int? {
        guard viewport.scale <= 1.001, bounds.width > 0 else { return nil }
        let zone = bounds.width * Self.edgeZoneFraction
        let step = point.x < zone ? -1 : (point.x > bounds.width - zone ? 1 : 0)
        guard step != 0, canStep?(step) ?? true else { return nil }
        return step
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        let inEdge = edgeStep(at: touch.location(in: self)) != nil
        return g === edgeTap ? inEdge : !inEdge
    }

    @objc private func handleEdgeTap(_ g: UITapGestureRecognizer) {
        // A finger left on the glass after a pinch isn't a tap.
        guard g.state == .ended, !pinching, Date().timeIntervalSince(pinchEndedAt) > 0.5,
              let step = edgeStep(at: g.location(in: self)) else { return }
        onSwipe?(step)
    }

    /// Same rule as the Mac's double-click: from fit, zoom to 1:1 keeping the
    /// tapped pixel under the finger; from 1:1 or closer, back to fit.
    @objc private func handleDoubleTap(_ g: UITapGestureRecognizer) {
        let size = metalLayer.drawableSize
        guard imagePixelSize.width > 0, size.width > 0 else { return }
        if pixelZoom < 0.99 {
            let fit = CanvasViewport.fitScale(imagePixelSize: imagePixelSize, viewPixelSize: size)
            let factor = fit > 0 ? 1.0 / fit : 1.0
            applyViewport(CanvasViewport.identity.zoomed(by: factor, around: devicePoint(g.location(in: self)),
                                                         viewSize: size), byUser: true)
        } else {
            applyViewport(.identity, byUser: true)
        }
    }
}
