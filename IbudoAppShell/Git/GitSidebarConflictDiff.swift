import IbudoCore
import SwiftUI

struct GitSidebarConflictDiff: View {
  let presentation: GitSidebarConflictPresentation
  let width: CGFloat
  let pendingRegionIDs: Set<Int>
  let isFileActionPending: Bool
  let failure: String?
  let perform: (GitSidebarConflictAction) -> Void

  private var snapshot: GitConflictFileSnapshot { presentation.snapshot }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let notice = presentation.isBlocked ? (presentation.notice ?? failure) : (failure ?? presentation.notice) {
        Text(notice).font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(AppChromeStyle.secondaryText)
          .fixedSize(horizontal: false, vertical: true).padding(10)
      }
      ForEach(GitSidebarConflictSection.sections(snapshot: snapshot)) { section in
        VStack(alignment: .leading, spacing: 0) {
          if let region = section.region {
            choiceControls(region)
          }
          GitSidebarDiffText(hunks: section.hunks, conflictRegion: section.region).frame(width: width)
        }
      }
    }
  }

  private func choiceControls(_ region: GitConflictRegion) -> some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) { choiceButtons(region) }
      VStack(alignment: .leading, spacing: 6) { choiceButtons(region) }
    }
    .buttonStyle(GitPanelButtonStyle())
    .foregroundStyle(IbudoTheme.accent)
    .disabled(pendingRegionIDs.contains(region.id) || isFileActionPending || presentation.isBlocked)
    .font(AppChromeStyle.bodyFont(size: 11))
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 10)
    .padding(.vertical, 5)
  }

  @ViewBuilder private func choiceButtons(_ region: GitConflictRegion) -> some View {
    HStack(spacing: 8) {
      Button("Use current") { perform(.accept(regionID: region.id, choice: .current)) }
        .accessibilityLabel("Use current at line \(region.lineRange.lowerBound) in \(snapshot.path)")
      actionSeparator
    }
    HStack(spacing: 8) {
      Button("Use incoming") { perform(.accept(regionID: region.id, choice: .incoming)) }
        .accessibilityLabel("Use incoming at line \(region.lineRange.lowerBound) in \(snapshot.path)")
      actionSeparator
    }
    Button("Use both") { perform(.accept(regionID: region.id, choice: .both)) }
      .help("Keep current content followed by incoming content")
      .accessibilityLabel("Use both at line \(region.lineRange.lowerBound) in \(snapshot.path)")
  }

  private var actionSeparator: some View {
    Text("|")
      .foregroundStyle(AppChromeStyle.secondaryText)
      .accessibilityHidden(true)
  }
}
