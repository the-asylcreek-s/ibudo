import IbudoCore
import IbudoPaneRuntime
import IbudoServices

struct GitFocusedRepoIssuedStashConfirmation {
  let service: GitStashMutationService
  let action: GitStashActionKind
  let target: GitFocusedRepoStashActionTarget
}

@MainActor
extension GitFocusedRepoRuntimeStore {
  func beginStashMutation(
    _ operationID: GitOperationID,
    model _: GitFocusedRepoRuntimeModel,
    repositoryID: GitRepositoryID
  ) -> Bool {
    guard stashMutationOwnership.claim(repositoryID, operationID: operationID) else {
      return false
    }
    let matchingModels = models.filter {
      $0.value.state.resolvedContext?.repositoryID == repositoryID
    }
    var begunTabIDs: Set<WorkspaceTabID> = []
    for (tabID, model) in matchingModels {
      guard model.mutationCoordinator.beginStashMutation(operationID) else {
        for begunTabID in begunTabIDs {
          models[begunTabID]?.mutationCoordinator.finishStashMutation(operationID)
          models[begunTabID]?.finishStashOperation(operationID)
        }
        stashMutationOwnership.release(repositoryID, operationID: operationID)
        return false
      }
      model.beginStashOperation(operationID)
      begunTabIDs.insert(tabID)
    }
    guard !begunTabIDs.isEmpty else {
      stashMutationOwnership.release(repositoryID, operationID: operationID)
      return false
    }
    stashMutationModelOwners[operationID] = begunTabIDs
    return true
  }

  func finishStashMutation(
    _ operationID: GitOperationID,
    model _: GitFocusedRepoRuntimeModel,
    repositoryID: GitRepositoryID
  ) {
    stashMutationOwnership.release(repositoryID, operationID: operationID)
    let tabIDs = stashMutationModelOwners.removeValue(forKey: operationID) ?? []
    for tabID in tabIDs {
      models[tabID]?.mutationCoordinator.finishStashMutation(operationID)
      models[tabID]?.finishStashOperation(operationID)
    }
  }

  func withStashMutation<Result>(
    _ operationID: GitOperationID,
    model: GitFocusedRepoRuntimeModel,
    repositoryID: GitRepositoryID,
    unavailable: @autoclosure () -> Result,
    operation: () async -> Result
  ) async -> Result {
    guard beginStashMutation(operationID, model: model, repositoryID: repositoryID) else {
      return unavailable()
    }
    executionRuntime?.bindOperation(operationID, bundle: model.executionBundle)
    defer { executionRuntime?.bindOperation(operationID, bundle: nil) }
    await beginCoordinatedMutation?(repositoryID, operationID)
    let result = await operation()
    await endCoordinatedMutation?(repositoryID, operationID)
    finishStashMutation(operationID, model: model, repositoryID: repositoryID)
    return result
  }
}
