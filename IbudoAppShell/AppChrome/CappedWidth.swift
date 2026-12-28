import SwiftUI

/// The content's own width up to `maximum`; `frame(maxWidth:)` would take all of it.
struct CappedWidth: Layout {
  let maximum: CGFloat
  /// Lets the content get narrower where there is less room.
  var shrinks = false

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let content = subviews.first else { return .zero }
    let limit = shrinks ? min(maximum, proposal.width ?? maximum) : maximum
    let width = min(content.sizeThatFits(.unspecified).width, limit)
    return content.sizeThatFits(ProposedViewSize(width: width, height: proposal.height))
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
  }
}
