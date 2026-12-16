import SwiftUI
import UIKit

// The iPhone Duo's column: iOS's vertical bar of toolbar items, along one
// side of the screen (closed; open in landscape). It shows only standard
// toolbar items with an icon and a title, in a NavigationStack. PhotoX puts
// its grid's and viewer's buttons there only where the system has such a
// bar (`toolbarVerticalEdge` isn't nil); everywhere else (iPads, other
// iPhones, the Duo open in portrait) the stack's bars stay hidden and the
// screens keep their own buttons, exactly as before.

extension EnvironmentValues {
    /// The side of the screen the system's column of toolbar items is on;
    /// nil where there is none, and nothing changes.
    @Entry var barColumn: HorizontalEdge? = nil
}

/// A NavigationStack used only to hold the column's toolbar items. Always
/// there (a fold or a turn mustn't rebuild what's inside it); its bars are
/// hidden unless the system shows a column.
struct ColumnBarHost<Content: View>: View {
    @ViewBuilder var content: Content
    /// The window's own top inset, outside the stack.
    @State private var top: CGFloat = 0

    var body: some View {
        NavigationStack { ColumnBarContent(content: content, top: top) }
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { top = $0 }
    }
}

private struct ColumnBarContent<Content: View>: View {
    let content: Content
    let top: CGFloat
    @Environment(\.toolbarVerticalEdge) private var edge
    @Environment(WindowModel.self) private var model

    var body: some View {
        Group {
            if edge != nil {
                // With items in it, the stack adds an empty band of top inset
                // (24 pt): the window's own top inset instead.
                content
                    .ignoresSafeArea(.container, edges: .top)
                    .safeAreaPadding(.top, top)
            } else {
                content
            }
        }
        .environment(\.barColumn, edge)
        .columnBarVisibility(edge)
        .onChange(of: edge, initial: true) { model.barColumn = edge }
    }
}

extension View {
    /// The stack's bars: shown only with a column (they then hold just the
    /// column's items), else hidden, so they add no bar and no inset.
    func columnBarVisibility(_ column: HorizontalEdge?) -> some View {
        toolbar(column != nil ? .automatic : .hidden, for: .navigationBar, .bottomBar)
    }
}

/// The glass of PhotoX's own icon buttons; none on an item in the column,
/// which the system draws.
struct GlassUnlessInColumn: ViewModifier {
    var inColumn: Bool

    func body(content: Content) -> some View {
        if inColumn { content } else { content.buttonStyle(.glass) }
    }
}

/// The views the system draws for the column's items.
enum ColumnItems {
    /// The view showing the item with accessibility identifier `id` in
    /// `window`, if there is one.
    @MainActor static func view(_ id: String, in window: UIWindow?) -> UIView? {
        guard let window else { return nil }
        var stack: [UIView] = [window]
        while let view = stack.popLast() {
            if view.accessibilityIdentifier == id, view.window != nil, !view.isHidden { return view }
            stack.append(contentsOf: view.subviews)
        }
        return nil
    }
}

/// Room to keep controls clear of the screen's cameras (the iPhone Duo's
/// outer screen has one in a corner): for each region that reaches into a
/// view of `size`, the inset from the edge it's nearest to.
enum Occlusions {
    static func insets(_ regions: [CGRect], in size: CGSize) -> EdgeInsets {
        var insets = EdgeInsets()
        let bounds = CGRect(origin: .zero, size: size)
        for r in regions where r.intersects(bounds) && !r.isEmpty {
            let top = r.maxY, bottom = size.height - r.minY
            let leading = r.maxX, trailing = size.width - r.minX
            switch min(top, bottom, leading, trailing) {
            case top: insets.top = max(insets.top, top)
            case bottom: insets.bottom = max(insets.bottom, bottom)
            case leading: insets.leading = max(insets.leading, leading)
            default: insets.trailing = max(insets.trailing, trailing)
            }
        }
        return insets
    }
}

extension View {
    /// Reports `Occlusions.insets` for this view's frame, where the Duo's
    /// column shows (elsewhere: none, and nothing is read).
    func occlusionInsets(_ column: HorizontalEdge?, _ action: @escaping (EdgeInsets) -> Void) -> some View {
        onGeometryChange(for: EdgeInsets.self) { proxy in
            column == nil ? EdgeInsets()
                : Occlusions.insets(proxy.reservedRegions(kind: .occlusion).map(\.frame), in: proxy.size)
        } action: { action($0) }
    }
}
