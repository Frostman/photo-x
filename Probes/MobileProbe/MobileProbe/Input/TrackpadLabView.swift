import SwiftUI
import UIKit

/// The trackpad area: what a Magic Keyboard trackpad or a mouse sends to a
/// UIKit view, the way the M1 canvas will receive it. Logs two-finger
/// scroll (trackpad, continuous) and mouse wheel (discrete) separately with
/// their modifier keys (⌘-scroll), trackpad pinch with where UIKit says it
/// happens versus where the pointer is, click-drag, double click and right
/// click. Needs `UIApplicationSupportsIndirectInputEvents` (set in
/// project.yml) so a trackpad pinch arrives as a real pinch.
struct TrackpadLabView: UIViewRepresentable {
    func makeUIView(context: Context) -> TrackpadLabUIView { TrackpadLabUIView() }
    func updateUIView(_ uiView: TrackpadLabUIView, context: Context) {}
}

final class TrackpadLabUIView: UIView {
    private var hover: CGPoint?
    private var pinchEvents = 0
    private var scrollEvents = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.systemOrange.withAlphaComponent(0.12)
        layer.cornerRadius = 12
        let label = UILabel()
        label.text = "Trackpad area: scroll, pinch, ⌘-scroll, click, drag"
        label.font = .preferredFont(forTextStyle: .callout)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
        ])
        accessibilityIdentifier = "input.trackpadArea"

        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:))))

        let trackpadScroll = UIPanGestureRecognizer(target: self, action: #selector(scrolled(_:)))
        trackpadScroll.allowedScrollTypesMask = .continuous
        trackpadScroll.allowedTouchTypes = []
        trackpadScroll.name = "trackpad scroll"
        addGestureRecognizer(trackpadScroll)

        let wheel = UIPanGestureRecognizer(target: self, action: #selector(scrolled(_:)))
        wheel.allowedScrollTypesMask = .discrete
        wheel.allowedTouchTypes = []
        wheel.name = "mouse wheel"
        addGestureRecognizer(wheel)

        let drag = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
        drag.name = "click-drag / finger drag"
        addGestureRecognizer(drag)

        addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:))))

        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        double.numberOfTapsRequired = 2
        addGestureRecognizer(double)

        let right = UITapGestureRecognizer(target: self, action: #selector(rightClicked(_:)))
        right.buttonMaskRequired = .secondary
        addGestureRecognizer(right)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func at(_ p: CGPoint) -> String { String(format: "(%.0f, %.0f)", p.x, p.y) }

    private func source(_ g: UIGestureRecognizer) -> String {
        g.numberOfTouches == 0 ? "no touches (indirect)" : "\(g.numberOfTouches) touch(es)"
    }

    @objc private func hovered(_ g: UIHoverGestureRecognizer) {
        let p = g.location(in: self)
        hover = g.state == .ended || g.state == .cancelled ? nil : p
        InputLog.shared.pointer = hover.map(at) ?? "outside"
    }

    @objc private func scrolled(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        switch g.state {
        case .began:
            scrollEvents = 0
            InputLog.shared.add(g.name ?? "scroll", "began at \(at(g.location(in: self))) · pointer \(hover.map(at) ?? "?")\(InputLog.flags(g.modifierFlags))")
        case .changed:
            scrollEvents += 1
        case .ended, .cancelled:
            let v = g.velocity(in: self)
            InputLog.shared.add(g.name ?? "scroll", String(format: "ended after %d updates · moved (%.0f, %.0f) · end velocity (%.0f, %.0f)%@",
                                                          scrollEvents, t.x, t.y, v.x, v.y, InputLog.flags(g.modifierFlags)))
        default: break
        }
    }

    @objc private func dragged(_ g: UIPanGestureRecognizer) {
        guard g.state == .began || g.state == .ended else { return }
        let t = g.translation(in: self)
        InputLog.shared.add(g.name ?? "drag", "\(g.state == .began ? "began" : "ended") · \(source(g)) · button mask \(g.buttonMask.rawValue) · moved \(at(CGPoint(x: t.x, y: t.y)))\(InputLog.flags(g.modifierFlags))")
    }

    @objc private func pinched(_ g: UIPinchGestureRecognizer) {
        switch g.state {
        case .began:
            pinchEvents = 0
            InputLog.shared.add("pinch", "began · UIKit location \(at(g.location(in: self))) · pointer \(hover.map(at) ?? "?") · \(source(g))\(InputLog.flags(g.modifierFlags))")
        case .changed:
            pinchEvents += 1
            if pinchEvents % 15 == 0 {
                InputLog.shared.add("pinch", String(format: "scale %.2f · UIKit location %@ · pointer %@", g.scale, at(g.location(in: self)), hover.map(at) ?? "?"))
            }
        case .ended, .cancelled:
            InputLog.shared.add("pinch", String(format: "ended · scale %.2f after %d updates", g.scale, pinchEvents))
        default: break
        }
    }

    @objc private func doubleTapped(_ g: UITapGestureRecognizer) {
        InputLog.shared.add("double tap/click", "at \(at(g.location(in: self))) · \(source(g))")
    }

    @objc private func rightClicked(_ g: UITapGestureRecognizer) {
        InputLog.shared.add("right click", "at \(at(g.location(in: self)))")
    }
}
