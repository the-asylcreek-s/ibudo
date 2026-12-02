import Foundation
import IbudoCore

extension ChangesPaneRuntimeModel {
  /// The ref picker's branches, read through the pane's own execution when a picker first opens and
  /// again after a manual refresh.
  func branchScopeRefList() async -> GitBranchScopeRefList? {
    if let branchRefList { return branchRefList }
    guard case .branch = context.capturedSource, !isClosed else { return nil }
    guard let entries = try? await dependencies.readBranches(context.repoRoot, GitRequestID(UUID().uuidString)),
      !isClosed
    else { return nil }
    let list = GitBranchScopeRefList(entries: entries)
    branchRefList = list
    return list
  }

  /// "Compare snapshots directly" after a read found no common history.
  func compareBranchDirectly() {
    guard case .branch = context.capturedSource, !isClosed, !comparesBranchDirectly else { return }
    comparesBranchDirectly = true
    startCapturedRefresh(trigger: .userAction)
  }
}
