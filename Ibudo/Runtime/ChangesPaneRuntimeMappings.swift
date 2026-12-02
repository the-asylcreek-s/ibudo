import IbudoCore
import IbudoServices

extension GitChangesFileActionOperation {
  var operationFamily: GitOperationFamily {
    switch self {
    case .stage: .stage
    case .unstage: .unstage
    }
  }
}
