import SwiftUI

/// Where each tour target is on screen, from the views that mark themselves.
struct TourTargetsKey: PreferenceKey {
    static let defaultValue: [DemoTour.Target: Anchor<CGRect>] = [:]
    static func reduce(value: inout [DemoTour.Target: Anchor<CGRect>], nextValue: () -> [DemoTour.Target: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    /// Marks this view as `target` for the tour's hints.
    func tourTarget(_ target: DemoTour.Target) -> some View {
        anchorPreference(key: TourTargetsKey.self, value: .bounds) { [target: $0] }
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
                    DemoTourOverlay(tour: tour, targets: targets, barAtTop: inViewer, stop: { model.stopTour() })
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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

    /// What VoiceOver hears when the tour moves on.
    private var announcement: String? {
        if let hint = tour.hint {
            return [hint.text, hint.why].compactMap { $0 }.joined(separator: ". ")
        }
        if case .chapterDone(let c) = tour.phase {
            return "\(tour.chapterTitle): done. \(DemoTour.chapters[c].summary)"
        }
        return nil
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                if let hint = tour.hint {
                    // A target scrolled out of view: the hint goes mid-screen.
                    let rect = targets[hint.target].map { proxy[$0] }
                        .flatMap { CGRect(origin: .zero, size: proxy.size).intersects($0) ? $0 : nil }
                    hintLayer(hint, rect: rect, in: proxy.size)
                        .allowsHitTesting(false)
                }
                if case .chapterDone = tour.phase {
                    // Low on the screen: the photo just zoomed to 100% stays in view.
                    chapterCard
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, 120)
                }
                bar(in: proxy.size)
            }
        }
        .onChange(of: announcement, initial: true) { _, text in
            guard let text else { return }
            // After the screen change a step often brings (grid to viewer),
            // which would otherwise cut it off.
            var spoken = AttributedString(text)
            spoken.accessibilitySpeechAnnouncementPriority = .high
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                AccessibilityNotification.Announcement(spoken).post()
            }
        }
    }

    // MARK: Hint

    @ViewBuilder
    private func hintLayer(_ hint: DemoTour.Hint, rect: CGRect?, in size: CGSize) -> some View {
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
        label(hint)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: min(size.width - 32, 420))
            .position(x: min(max(point.x, min(180, size.width / 2)), max(size.width - 180, size.width / 2)),
                      y: labelY(point: point, rect: wide ? nil : rect, in: size))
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
                Text(hint.text).fontWeight(.semibold)
                if let key = hint.key, keysShown {
                    Text(key).font(.caption.monospaced().weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.white.opacity(0.18), in: .rect(cornerRadius: 5))
                }
                if let progress = tour.progress, !hint.detour {
                    Text(progress).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            if let why = hint.why {
                Text(why).font(.footnote).foregroundStyle(.secondary)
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
            Image(systemName: "checkmark.circle.fill").font(.title).foregroundStyle(.green)
            Text("\(tour.chapterTitle): done").font(.headline)
            if case .chapterDone(let c) = tour.phase {
                Text(DemoTour.chapters[c].summary).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            if tour.hasNextChapter {
                Button("Next chapter") { tour.nextChapter() }
                    .buttonStyle(.glassProminent)
                    .accessibilityIdentifier("demo.nextChapter")
            } else {
                Text("More chapters are on the way. Keep trying things on the demo shoot.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Done", action: stop)
                    .buttonStyle(.glassProminent)
                    .accessibilityIdentifier("demo.done")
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
                let period = gesture == .doubleTap ? 1.4 : 1.6
                let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
                frame(progress: t)
            }
        }
    }

    private var travel: CGSize {
        switch gesture {
        case .swipeLeft: CGSize(width: -110, height: 0)
        case .swipeUp: CGSize(width: 0, height: -90)
        case .swipeDown: CGSize(width: 0, height: 90)
        case .tap, .doubleTap: .zero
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
            } else {
                // Taps: a ring that pulses out (twice for a double tap).
                let pulse = gesture == .doubleTap ? (t < 0.5 ? t * 2 : (t - 0.5) * 2) : t
                Circle()
                    .stroke(.white, lineWidth: 3)
                    .frame(width: 30 + 50 * pulse, height: 30 + 50 * pulse)
                    .opacity(still ? 0.8 : 1 - pulse)
            }
            Image(systemName: "hand.point.up.left.fill")
                .font(.system(size: 44))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.5), radius: 6, y: 2)
                .offset(x: 14 + (still ? 0 : offset.width), y: 22 + (still ? 0 : offset.height))
                .opacity(moving && !still && t > 0.85 ? (1 - t) / 0.15 : 1)
        }
    }

    private var arrowSymbol: String {
        switch gesture {
        case .swipeLeft: "arrow.left"
        case .swipeUp: "arrow.up"
        default: "arrow.down"
        }
    }
}
