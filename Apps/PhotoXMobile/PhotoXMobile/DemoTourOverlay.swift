import GameController
import SwiftUI

/// Where each tour target is on screen, from the views that mark themselves.
struct TourTargetsKey: PreferenceKey {
    static let defaultValue: [DemoTour.Target: Anchor<CGRect>] = [:]
    static func reduce(value: inout [DemoTour.Target: Anchor<CGRect>], nextValue: () -> [DemoTour.Target: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    /// Marks this view as `target` for the tour's hints (nil: not one).
    func tourTarget(_ target: DemoTour.Target?) -> some View {
        anchorPreference(key: TourTargetsKey.self, value: .bounds) { anchor in target.map { [$0: anchor] } ?? [:] }
    }

    /// The tour's layer over the grid or viewer, when the window runs one.
    func demoTourLayer(_ model: WindowModel) -> some View {
        modifier(DemoTourLayer(model: model))
    }
}

/// Feeds the window's state to the tour and draws it on top. Touches go
/// through to the app everywhere but the tour bar and the cards.
private struct DemoTourLayer: ViewModifier {
    let model: WindowModel

    func body(content: Content) -> some View {
        // Read here, not only in the closure, so the layer goes with the tour.
        let tour = model.tour
        let inViewer = model.viewer != nil
        content
            .overlayPreferenceValue(TourTargetsKey.self) { targets in
                if let tour {
                    DemoTourOverlay(tour: tour, targets: targets, barAtTop: inViewer, stop: { model.stopTour() },
                                    // The end card's Done: back to the start screen (closing ends the demo).
                                    finish: { model.close() },
                                    tryKeys: {
                                        // Every photo again: the keys go through what's shown.
                                        model.filter = .none
                                        model.filterBarOpen = false
                                        tour.nextChapter()
                                    },
                                    openFolder: {
                                        // Closing ends the demo; the start screen opens the picker.
                                        model.close()
                                        if case .start = model.screen { model.pickFolderOnStart = true }
                                    })
                }
            }
            // Without a tour nothing is watched (a pinch writes zoom often).
            .onChange(of: tour == nil ? nil : model.tourObserved, initial: true) { _, now in
                if let now { tour?.observe(now) }
            }
    }
}

struct DemoTourOverlay: View {
    let tour: DemoTour
    let targets: [DemoTour.Target: Anchor<CGRect>]
    let barAtTop: Bool
    let stop: () -> Void
    let finish: () -> Void
    let tryKeys: () -> Void
    let openFolder: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The iPhone Duo's column, where the system draws some targets as its
    /// items: their frames (in the window), found by their IDs.
    @Environment(\.barColumn) private var column
    @State private var columnRects: [DemoTour.Target: CGRect] = [:]
    /// A keyboard is connected: the finish card offers the keys chapter
    /// (read on appear, then kept by the connect notifications).
    @State private var keyboard = false

    /// Hints hold still (Reduce Motion, and UI tests: a looping animation
    /// would keep XCUITest from ever seeing the app idle).
    private var still: Bool {
        #if DEBUG
        if TestLaunch.current.stillHints { return true }
        #endif
        return reduceMotion
    }

    /// The hand is decoration for VoiceOver; UI tests find it to check it
    /// points at the target.
    private var handIsElement: Bool {
        #if DEBUG
        return TestLaunch.current.uiTest
        #else
        return false
        #endif
    }

    private var keysShown: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private var finishLines: [String] {
        DemoTour.finishLines(device: keysShown ? "iPad" : "iPhone", keys: keysShown)
    }

    private static let nothingSaved = "Nothing you did here was saved anywhere."

    /// What VoiceOver hears when the tour moves on (nothing while the
    /// Export screen covers it: its end is heard once that closes).
    private var announcement: String? {
        if tour.covered { return nil }
        if let hint = tour.hint {
            return [hint.text, hint.why].compactMap { $0 }.joined(separator: ". ")
        }
        if tour.showsCard {
            if tour.finished {
                return (["That’s PhotoX.", Self.nothingSaved] + finishLines).joined(separator: " ")
            }
            if let n = tour.nextChapterIndex {
                let next = DemoTour.chapters[n]
                return n == 0
                    ? "Guided tour, 1 of \(DemoTour.mainChapters): \(next.title). \(next.intro)"
                    : "Next: \(next.title). \(next.intro)"
            }
        }
        return nil
    }

    var body: some View {
        GeometryReader { proxy in
            if !tour.covered {
                layers(in: proxy)
            }
        }
        .background {
            if column != nil, let hint = tour.hint, let id = hint.target.columnID {
                ColumnItemReader(target: hint.target, id: id, token: "\(hint.text) \(column == .leading)") { columnRects = $0 }
                    .accessibilityHidden(true)
            }
        }
        .onAppear { keyboard = GCKeyboard.coalesced != nil }
        .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidConnect)) { _ in keyboard = true }
        .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidDisconnect)) { _ in
            keyboard = GCKeyboard.coalesced != nil
        }
        .onChange(of: announcement, initial: true) { _, text in
            guard let text else { return }
            // After the screen change a step often brings (grid to viewer),
            // which would otherwise cut it off.
            var spoken = AttributedString(text)
            spoken.accessibilitySpeechAnnouncementPriority = .high
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                // Only if it's still what's shown (a passing state isn't).
                guard announcement == text else { return }
                AccessibilityNotification.Announcement(spoken).post()
            }
        }
    }

    private func layers(in proxy: GeometryProxy) -> some View {
            ZStack(alignment: .topLeading) {
                if let hint = tour.hint {
                    // A target scrolled out of view: the hint goes mid-screen.
                    let rect = targets[hint.target].map { proxy[$0] }
                        .flatMap { CGRect(origin: .zero, size: proxy.size).intersects($0) ? $0 : nil }
                    // Else an item in the Duo's column (outside this view's
                    // safe area, beside it).
                    let global = proxy.frame(in: .global).origin
                    let item = rect == nil && column != nil
                        ? columnRects[hint.target].map { $0.offsetBy(dx: -global.x, dy: -global.y) } : nil
                    hintLayer(hint, rect: rect ?? item, beside: item != nil, in: proxy.size)
                        .allowsHitTesting(false)
                }
                if tour.showsCard {
                    // Low on the screen: the photo just zoomed to 100% stays in view
                    // (chapter 1's card sits over the grid the same way).
                    chapterCard
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, 120)
                }
                bar(in: proxy.size)
            }
    }

    // MARK: Hint

    @ViewBuilder
    private func hintLayer(_ hint: DemoTour.Hint, rect: CGRect?, beside: Bool, in size: CGSize) -> some View {
        let wide = hint.target == .photo
        // A gesture anywhere on the photo shows in its upper middle, clear
        // of the buttons along its edges.
        let area = rect ?? CGRect(origin: .zero, size: size)
        let point = wide ? CGPoint(x: area.midX, y: area.minY + area.height * 0.42) : CGPoint(x: area.midX, y: area.midY)
        if let rect, !wide {
            RoundedRectangle(cornerRadius: 10)
                .stroke(.white.opacity(0.9), lineWidth: 2)
                .shadow(color: .accentColor.opacity(0.8), radius: 8)
                .frame(width: rect.width + 8, height: rect.height + 8)
                .position(x: rect.midX, y: rect.midY)
                .accessibilityHidden(true)
        }
        HintHand(gesture: hint.gesture, still: still)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Here")
            .accessibilityIdentifier("demo.hand")
            .accessibilityHidden(!handIsElement)
            .position(point)
        if let rect, hint.target.onEdge || beside, let side = besideRoom(rect, in: size) {
            // Beside a button on the screen's edge, toward the middle.
            let leading = side == .leading
            label(hint)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: min(leading ? rect.minX - 28 : size.width - rect.maxX - 28, 360),
                       alignment: leading ? .trailing : .leading)
                .frame(width: leading ? rect.minX - 12 : size.width - rect.maxX - 12,
                       alignment: leading ? .trailing : .leading)
                .position(x: leading ? (rect.minX - 12) / 2 : rect.maxX + 12 + (size.width - rect.maxX - 12) / 2,
                          y: rect.midY)
        } else {
            label(hint)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: min(size.width - 32, 420))
                .position(x: min(max(point.x, min(180, size.width / 2)), max(size.width - 180, size.width / 2)),
                          y: labelY(point: point, rect: wide ? nil : rect, in: size))
        }
    }

    /// The side of `rect` with room for a label (nil: neither).
    private func besideRoom(_ rect: CGRect, in size: CGSize) -> HorizontalEdge? {
        if rect.minX >= 200, rect.midX > size.width / 2 { return .leading }
        if size.width - rect.maxX >= 200, rect.midX < size.width / 2 { return .trailing }
        return nil
    }

    private func labelY(point: CGPoint, rect: CGRect?, in size: CGSize) -> CGFloat {
        if let rect {
            // Below a target in the upper half when there's room, else above
            // it (one low on the screen, like the details panel's buttons,
            // has what the step just opened under it).
            let below = rect.midY < size.height / 2 && rect.maxY + 70 < size.height - 120
            return below ? rect.maxY + 56 : rect.minY - 56
        }
        return point.y + 110
    }

    private func label(_ hint: DemoTour.Hint) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Image(systemName: hint.gesture.symbol)
                Self.withIcons(hint.text).fontWeight(.semibold)
                if let key = hint.key, keysShown, hint.gesture != .key {
                    Text(key).font(.caption.monospaced().weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.white.opacity(0.18), in: .rect(cornerRadius: 5))
                }
                if let progress = tour.progress, !hint.detour {
                    Text(progress).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            if let why = hint.why {
                Self.withIcons(why).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .font(.subheadline)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hintLabel(hint))
        .accessibilityIdentifier("demo.hint")
    }

    /// The grid buttons a hint names, by their icons: "Tap Filter" shows
    /// the Filter button's icon before its name, since the buttons show
    /// only their icons.
    private static let buttonIcons = [("Filter", "line.3.horizontal.decrease"), ("Export", "square.and.arrow.up")]

    static func withIcons(_ line: String) -> Text {
        var text = Text(verbatim: "")
        var rest = Substring(line)
        while let match = nextIcon(in: rest) {
            let (range, symbol) = match
            // Verbatim pieces (no markdown); the icon stays with its name.
            text = Text("\(text)\(Text(verbatim: String(rest[..<range.lowerBound])))\(Image(systemName: symbol))\(Text(verbatim: "\u{00A0}" + rest[range]))")
            rest = rest[range.upperBound...]
        }
        return Text("\(text)\(Text(verbatim: String(rest)))")
    }

    /// The first button name in `line`, and its icon.
    private static func nextIcon(in line: Substring) -> (Range<Substring.Index>, String)? {
        buttonIcons
            .compactMap { name, symbol in line.range(of: name).map { ($0, symbol) } }
            .min { $0.0.lowerBound < $1.0.lowerBound }
    }

    private func hintLabel(_ hint: DemoTour.Hint) -> String {
        var parts = [hint.text]
        if let why = hint.why { parts.append(why) }
        if !hint.detour, case .step(let c, let s) = tour.phase {
            parts.append("Step \(s + 1) of \(DemoTour.chapters[c].steps.count)")
        }
        return parts.joined(separator: ". ")
    }

    // MARK: Bar and cards

    private func bar(in size: CGSize) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "play.circle.fill").foregroundStyle(.orange)
            Text("Tour").fontWeight(.semibold)
            Text(tour.chapterTitle).foregroundStyle(.secondary)
            Button("Stop", action: stop)
                .buttonStyle(.glass)
                .controlSize(.small)
                .accessibilityIdentifier("demo.stop")
        }
        .font(.footnote)
        .padding(.leading, 12).padding(.trailing, 4).padding(.vertical, 4)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("demo.bar")
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: barAtTop ? .top : .bottom)
        // In the viewer: under the photo's name and exposure pills.
        .padding(.top, barAtTop ? 52 : 6)
        .padding(.bottom, 10)
    }

    private var chapterCard: some View {
        VStack(spacing: 10) {
            if let n = tour.nextChapterIndex {
                // Before chapter 1 and between chapters: what comes next, in a few words.
                let next = DemoTour.chapters[n]
                Text(n == 0 ? "1 of \(DemoTour.mainChapters)" : "Next · \(n + 1) of \(DemoTour.mainChapters)")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(next.title).font(.headline)
                Text(next.intro).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    // Stop, like the bar: ends the tour, the demo stays open.
                    // (Done is only on the end card, and goes home.)
                    Button("Stop", action: stop)
                        .buttonStyle(.glass)
                        .accessibilityIdentifier("demo.chapterStop")
                    Button("Start") { tour.nextChapter() }
                        .buttonStyle(.glassProminent)
                        .accessibilityIdentifier("demo.nextChapter")
                }
            } else {
                Image(systemName: "checkmark.circle.fill").font(.title).foregroundStyle(.green)
                Text("That’s PhotoX").font(.headline)
                Text(Self.nothingSaved).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                // The end: how to go on from here.
                ForEach(finishLines, id: \.self) { line in
                    Text(line).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                Button("Open folder", systemImage: "plus", action: openFolder)
                    .buttonStyle(.glassProminent)
                    .accessibilityIdentifier("demo.openFolder")
                if tour.canTryKeys && keyboard {
                    Button("Try the keys", action: tryKeys)
                        .buttonStyle(.glass)
                        .accessibilityIdentifier("demo.tryKeys")
                }
                HStack(spacing: 10) {
                    // Stay: the tour ends, the demo stays open to try more.
                    Button("Stay in the demo", action: stop)
                        .buttonStyle(.glass)
                        .accessibilityIdentifier("demo.stay")
                    Button("Done", action: finish)
                        .buttonStyle(.glass)
                        .accessibilityIdentifier("demo.done")
                }
            }
        }
        .padding(20)
        .frame(maxWidth: 320)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("demo.chapterDone")
    }
}

/// The hand showing a gesture: a tap pulses, a swipe travels. Still: the
/// hand and an arrow for the way it goes.
private struct HintHand: View {
    let gesture: DemoTour.Gesture
    let still: Bool

    var body: some View {
        if still {
            frame(progress: 0.5)
        } else {
            TimelineView(.animation) { context in
                let period = gesture == .doubleTap ? 1.4 : gesture == .hold ? 2 : 1.6
                let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
                frame(progress: t)
            }
        }
    }

    private var travel: CGSize {
        switch gesture {
        case .swipeLeft: CGSize(width: -110, height: 0)
        case .drag: CGSize(width: -90, height: 0)
        case .swipeUp: CGSize(width: 0, height: -90)
        case .swipeDown: CGSize(width: 0, height: 90)
        case .tap, .doubleTap, .hold, .key: .zero
        }
    }

    @ViewBuilder
    private func frame(progress t: Double) -> some View {
        let moving = travel != .zero
        // Swipes: travel over the first 70%, then fade and start again.
        let p = moving ? min(t / 0.7, 1) : 0
        let eased = p * p * (3 - 2 * p)
        let offset = CGSize(width: travel.width * (eased - 0.5), height: travel.height * (eased - 0.5))
        ZStack {
            if moving {
                Image(systemName: arrowSymbol)
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(.white.opacity(0.85))
                    .shadow(radius: 4)
                    .offset(x: travel.width * 0.55, y: travel.height * 0.55)
            } else if gesture == .hold {
                // A hold: a ring that fills in slowly and stays a moment.
                let fill = still ? 1 : min(t / 0.7, 1)
                Circle()
                    .trim(from: 0, to: fill)
                    .stroke(.white, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 58, height: 58)
                    .opacity(still || t < 0.9 ? 1 : (1 - t) / 0.1)
            } else if gesture != .key {
                // Taps: a ring that pulses out (twice for a double tap).
                let pulse = gesture == .doubleTap ? (t < 0.5 ? t * 2 : (t - 0.5) * 2) : t
                Circle()
                    .stroke(.white, lineWidth: 3)
                    .frame(width: 30 + 50 * pulse, height: 30 + 50 * pulse)
                    .opacity(still ? 0.8 : 1 - pulse)
            }
            Image(systemName: gesture == .key ? "keyboard" : "hand.point.up.left.fill")
                .font(.system(size: 44))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.5), radius: 6, y: 2)
                .offset(x: 14 + (still ? 0 : offset.width), y: 22 + (still ? 0 : offset.height))
                .opacity(moving && !still && t > 0.85 ? (1 - t) / 0.15 : 1)
        }
    }

    private var arrowSymbol: String {
        switch gesture {
        case .swipeLeft, .drag: "arrow.left"
        case .swipeUp: "arrow.up"
        default: "arrow.down"
        }
    }
}

/// Finds a tour target the system draws as an item in the iPhone Duo's
/// column: its frame in the window, by its accessibility ID, read again a
/// few times as the column lays out.
private struct ColumnItemReader: UIViewRepresentable {
    let target: DemoTour.Target
    let id: String
    /// A change reads again.
    let token: String
    let onChange: ([DemoTour.Target: CGRect]) -> Void

    func makeUIView(context: Context) -> Probe { Probe() }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.target = target
        probe.id = id
        probe.onChange = onChange
        if probe.token != token {
            probe.token = token
            probe.readSoon()
        }
    }

    final class Probe: UIView {
        var target = DemoTour.Target.photo
        var id = ""
        var token = ""
        var onChange: ([DemoTour.Target: CGRect]) -> Void = { _ in }
        private var last: [DemoTour.Target: CGRect]?

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            readSoon()
        }

        private var size = CGSize.zero
        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != size else { return }
            size = bounds.size
            readSoon()
        }

        func readSoon() {
            Task { [weak self] in
                for delay in [0.05, 0.4, 1.0] {
                    try? await Task.sleep(for: .seconds(delay))
                    self?.read()
                }
            }
        }

        private func read() {
            guard let window else { return }
            var found: [DemoTour.Target: CGRect] = [:]
            if let view = ColumnItems.view(id, in: window) { found[target] = view.convert(view.bounds, to: nil) }
            guard found != last else { return }
            last = found
            onChange(found)
        }
    }
}
