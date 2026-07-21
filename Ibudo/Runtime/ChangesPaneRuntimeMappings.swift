import IbudoCore
import IbudoServices

extension ChangesPaneDiffMode {
  var gitChangesSourceMode: GitChangesDiffSourceMode {
    switch self {
    case .workingTreeCombined: .workingTreeCombined
    case .workingTree: .workingTree
    case .staged: .staged
    }
  }
}

extension GitChangesFileActionOperation {
  var operationFamily: GitOperationFamily {
    switch self {
    case .stage: .stage
    case .unstage: .unstage
    }
  }
}
