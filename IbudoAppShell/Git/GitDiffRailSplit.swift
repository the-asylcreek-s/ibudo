import SwiftUI

/// Diff content beside a resizable file rail that slides in and out from the trailing edge.
/// HSplitView adds and removes panes without animating, so this split is drawn in SwiftUI.
struct GitDiffRailSplit<Content: View, Rail: View>: View {
  private static var minimumWidth: CGFloat { 120 }
  private static var maximumRailWidth: CGFloat { 500 }
  /// The rail never takes more than this share of the split, so it gives way before the content.
  private static var maximumRailShare: CGFloat { 0.4 }

  let isRailPresented: Bool
  @ViewBuilder let content: Content
  @ViewBuilder let rail: Rail

  @State private var railWidth: CGFloat = 220
  @State private var dragStartWidth: CGFloat?

  var body: some View {
    // Read the offered width, not the stack's own: a stack wider than its offer would feed back.
    GeometryReader { geometry in
      let totalWidth = geometry.size.width
      let shownRailWidth = displayedRailWidth(in: totalWidth)
      HStack(spacing: 0) {
        // Like split view panes, each side clips content that does not fit its column.
        content.frame(maxWidth: .infinity).clipped()
        if isRailPresented {
          HStack(spacing: 0) {
            Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1)
            rail.frame(width: shownRailWidth).clipped()
              .overlay(alignment: .leading) { resizeHandle(from: shownRailWidth, in: totalWidth) }
          }
          .transition(.move(edge: .trailing))
        }
      }
      .chromeAnimation(value: isRailPresented)
    }
    .clipped()
  }

  private func displayedRailWidth(in totalWidth: CGFloat) -> CGFloat {
    clampedRailWidth(railWidth, in: totalWidth)
  }

  /// Keeps the rail within its limits; below them the content keeps its minimum width.
  private func clampedRailWidth(_ width: CGFloat, in totalWidth: CGFloat) -> CGFloat {
    let limit = min(Self.maximumRailWidth, totalWidth * Self.maximumRailShare)
    return max(
      0, min(totalWidth - Self.minimumWidth - 1, max(Self.minimumWidth, min(limit, width))))
  }

  private func resizeHandle(from displayedWidth: CGFloat, in totalWidth: CGFloat) -> some View {
    Color.clear
      .frame(width: 5)
      .contentShape(Rectangle())
      .pointerStyle(.frameResize(position: .leading))
      .gesture(
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
          .onChanged { value in
            let start = dragStartWidth ?? displayedWidth
            dragStartWidth = start
            railWidth = clampedRailWidth(start - value.translation.width, in: totalWidth)
          }
          .onEnded { _ in dragStartWidth = nil }
      )
  }
}
