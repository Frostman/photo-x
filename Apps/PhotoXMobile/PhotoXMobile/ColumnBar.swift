import SwiftUI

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

    var body: some View {
        NavigationStack { ColumnBarContent(content: content) }
    }
}

private struct ColumnBarContent<Content: View>: View {
    let content: Content
    @Environment(\.toolbarVerticalEdge) private var edge

    var body: some View {
        content
            .environment(\.barColumn, edge)
            .columnBarVisibility(edge)
    }
}

extension View {
    /// The stack's bars: shown only with a column (they then hold just the
    /// column's items), else hidden, so they add no bar and no inset.
    func columnBarVisibility(_ column: HorizontalEdge?) -> some View {
        toolbar(column != nil ? .automatic : .hidden, for: .navigationBar, .bottomBar)
    }
}
