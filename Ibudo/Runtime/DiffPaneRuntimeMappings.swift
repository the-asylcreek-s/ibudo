import IbudoCore
import IbudoServices

extension GitWorkingTreeFileActionOperation {
  var operationFamily: GitOperationFamily {
    switch self {
    case .stage: .stage
    case .unstage: .unstage
    }
  }
}
