import IbudoCore

extension BuiltInActions {
  static func gitRemoteSyncDescriptors(
    actions: GitRemoteSyncActionHandlers
  ) -> [ActionDescriptor] {
    [
      remoteSyncDescriptor(
        id: "git.fetch", title: "Fetch", payloadSchema: selectedRemoteSchema,
        actions: actions, handler: actions.fetch),
      remoteSyncDescriptor(
        id: "git.pull", title: "Pull", actions: actions, handler: actions.pull),
      remoteSyncDescriptor(
        id: "git.push", title: "Push", actions: actions, handler: actions.push),
      remoteSyncDescriptor(
        id: "git.publish", title: "Publish", payloadSchema: selectedRemoteSchema,
        actions: actions, handler: actions.publish),
    ]
  }

  private static func remoteSyncDescriptor(
    id: ActionID,
    title: String,
    payloadSchema: ActionPayloadSchema = .empty,
    actions: GitRemoteSyncActionHandlers,
    handler: @escaping AsyncActionHandler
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
      asyncHandler: handler)
  }

  private static let selectedRemoteSchema = ActionPayloadSchema(fields: [
    "remote": ActionPayloadField(.string, required: false)
  ])
}
