import IbudoCore

extension BuiltInActions {
  static func gitRemoteSyncDescriptors(
    actions: GitRemoteSyncActionHandlers
  ) -> [ActionDescriptor] {
    [
      remoteSyncDescriptor(
        id: "git.fetch", title: "Fetch", payloadSchema: selectedRemoteSchema,
        actions: actions, handler: actions.fetch,
        paletteOptions: { fetchOptions(actions.variants($0)) }),
      remoteSyncDescriptor(
        id: "git.fetch_prune", title: "Fetch and Prune", payloadSchema: selectedRemoteSchema,
        actions: actions, handler: actions.fetchPrune,
        listsInPaletteRoot: false),
      remoteSyncDescriptor(
        id: "git.fetch_all", title: "Fetch All Remotes",
        actions: actions, handler: actions.fetchAll, listsInPaletteRoot: false),
      remoteSyncDescriptor(
        id: "git.pull", title: "Pull", actions: actions, handler: actions.pull,
        paletteOptions: { context in pullOptions(actions.variants(context), context: context) }),
      remoteSyncDescriptor(
        id: "git.pull_merge", title: "Pull (Merge)", actions: actions, handler: actions.pullMerge,
        listsInPaletteRoot: false),
      remoteSyncDescriptor(
        id: "git.pull_rebase", title: "Pull (Rebase)", actions: actions, handler: actions.pullRebase,
        listsInPaletteRoot: false),
      remoteSyncDescriptor(
        id: "git.push", title: "Push", actions: actions, handler: actions.push,
        paletteOptions: { context in pushOptions(actions.variants(context), context: context) }),
      remoteSyncDescriptor(
        id: "git.publish", title: "Publish Branch", payloadSchema: selectedRemoteSchema,
        actions: actions, handler: actions.publish,
        paletteOptions: { publishOptions(actions.variants($0)) }),
      descriptor(
        id: "git.copy_remote_url", title: "Copy Remote URL", category: .git, context: .gitPanel,
        payloadSchema: ActionPayloadSchema(fields: ["remote": ActionPayloadField(.string)]),
        sideEffects: [.mutatesExternalState], recordsActivity: false,
        handlesUnavailableAsyncDispatch: true,
        availability: GitRemoteSyncActionHandlers.copyRemoteURLAvailability,
        listsInPaletteRoot: false, asyncHandler: actions.copyRemoteURL),
    ]
  }

  private static func remoteSyncDescriptor(
    id: ActionID,
    title: String,
    payloadSchema: ActionPayloadSchema = .empty,
    actions: GitRemoteSyncActionHandlers,
    handler: @escaping AsyncActionHandler,
    paletteOptions: (@Sendable (ActionContextSnapshot) -> ActionPaletteOptions)? = nil,
    listsInPaletteRoot: Bool = true
  ) -> ActionDescriptor {
    descriptor(
      id: id,
      title: title,
      category: .git,
      context: .gitPanel,
      payloadSchema: payloadSchema,
      sideEffects: [.mutatesExternalState],
      recordsActivity: true,
      handlesUnavailableAsyncDispatch: true,
      availability: actions.availability,
      paletteOptions: paletteOptions,
      listsInPaletteRoot: listsInPaletteRoot,
      asyncHandler: handler)
  }

  private static let chooseRemoteReason = "Choose a remote"

  private static func fetchOptions(
    _ variants: GitRemoteSyncVariantAvailability
  ) -> ActionPaletteOptions {
    ActionPaletteOptions(
      primaryDisabledReason: variants.fetchRequiresRemote ? chooseRemoteReason : nil,
      variants: variants.fetch.compactMap { variant in
        switch variant {
        case .fetch(let remote):
          return .init(
            title: "Fetch \(remote.rawValue)", request: remoteRequest("git.fetch", remote))
        case .fetchPrune(let remote?):
          return .init(
            title: "Fetch \(remote.rawValue) and Prune",
            request: remoteRequest("git.fetch_prune", remote))
        case .fetchPrune(nil):
          return .init(title: "Fetch and Prune", request: ActionRequest(id: "git.fetch_prune"))
        case .fetchAll:
          return .init(title: "Fetch All Remotes", request: ActionRequest(id: "git.fetch_all"))
        default:
          return nil
        }
      })
  }

  private static func pullOptions(
    _ variants: GitRemoteSyncVariantAvailability, context: ActionContextSnapshot
  ) -> ActionPaletteOptions {
    ActionPaletteOptions(
      primaryDisabledReason: nil,
      variants: variants.pull.compactMap { variant in
        switch variant {
        case .pullMerge:
          return .init(title: "Pull (Merge)", request: ActionRequest(id: "git.pull_merge"))
        case .pullRebase:
          return .init(title: "Pull (Rebase)", request: ActionRequest(id: "git.pull_rebase"))
        case .fastForwardOnly(let ref, let upstream):
          guard let repository = context.repo?.repositoryID else { return nil }
          return .init(
            title: "Fast-forward to \(upstream)",
            request: ActionRequest(
              id: .init(GitBranchActionID.fastForwardBranch.rawValue),
              payload: [
                "repository_id": .string(repository.root),
                "full_ref_name": .string(ref.rawValue),
              ]))
        default:
          return nil
        }
      })
  }

  private static func pushOptions(
    _ variants: GitRemoteSyncVariantAvailability, context: ActionContextSnapshot
  ) -> ActionPaletteOptions {
    ActionPaletteOptions(
      primaryDisabledReason: nil,
      variants: variants.push.compactMap { variant in
        switch variant {
        case .chooseUpstream:
          return .init(title: "Set Upstream…", request: ActionRequest(id: "palette.scope.branches"))
        case .unsetUpstream(let ref):
          guard let repository = context.repo?.repositoryID else { return nil }
          return .init(
            title: "Unset Upstream",
            request: ActionRequest(
              id: .init(GitBranchActionID.unsetUpstream.rawValue),
              payload: [
                "repository_id": .string(repository.root),
                "full_ref_name": .string(ref.rawValue),
              ]))
        default:
          return nil
        }
      })
  }

  private static func publishOptions(
    _ variants: GitRemoteSyncVariantAvailability
  ) -> ActionPaletteOptions {
    ActionPaletteOptions(
      primaryDisabledReason: variants.publishRequiresRemote ? chooseRemoteReason : nil,
      variants: variants.publish.compactMap { variant in
        guard case .publish(let remote) = variant else { return nil }
        return .init(
          title: "Publish to \(remote.rawValue)", request: remoteRequest("git.publish", remote))
      })
  }

  private static func remoteRequest(_ id: ActionID, _ remote: GitRemoteName) -> ActionRequest {
    ActionRequest(id: id, payload: ["remote": .string(remote.rawValue)])
  }

  private static let selectedRemoteSchema = ActionPayloadSchema(fields: [
    "remote": ActionPayloadField(.string, required: false)
  ])
}
