import IbudoCore

extension BuiltInActions {
  static func gitHubDescriptors(actions: GitHubActionHandlers) -> [ActionDescriptor] {
    [
      mutationDescriptor(
        id: "github.refresh_pull_requests", title: "Sync Pull Requests",
        fields: ["target_id"], external: false, actions: actions,
        handler: actions.refreshPullRequests),
      mutationDescriptor(
        id: "github.select_pull_request_list", title: "Select Pull Request List",
        fields: ["target_id", "filter", "current_branch"], optionalFields: ["only_unsettled"],
        external: false, recordsActivity: false,
        actions: actions, handler: actions.selectPullRequestList),
      presentationDescriptor(
        id: "github.open_create_pull_request_modal", title: "Create Pull Request",
        actions: actions, handler: actions.openCreatePullRequestModal),
      mutationDescriptor(
        id: "github.create_pull_request", title: "Create Pull Request",
        fields: ["target_id", "form_id"], actions: actions,
        handler: actions.createPullRequest),
      presentationDescriptor(
        id: "github.open_pull_request", title: "Open Pull Request",
        optionalFields: ["destination"], actions: actions, handler: actions.openPullRequest),
      presentationDescriptor(
        id: "github.copy_pull_request_url", title: "Copy Pull Request URL",
        sideEffects: [.mutatesExternalState], actions: actions,
        handler: actions.copyPullRequestURL),
      mutationDescriptor(
        id: "github.checkout_pull_request", title: "Checkout Pull Request",
        fields: ["target_id"], actions: actions,
        handler: actions.checkoutPullRequest),
      asyncPresentationDescriptor(
        id: "github.cancel_checkout", title: "Cancel Pull Request Checkout",
        actions: actions, handler: actions.cancelCheckout),
      mutationDescriptor(
        id: "github.close_pull_request", title: "Close Pull Request",
        fields: ["target_id"], actions: actions,
        handler: actions.closePullRequest),
      asyncPresentationDescriptor(
        id: "github.open_merge_pull_request_modal", title: "Merge Pull Request",
        actions: actions, handler: actions.openMergePullRequestModal),
      mutationDescriptor(
        id: "github.merge_pull_request", title: "Merge Pull Request",
        fields: ["target_id", "form_id"], actions: actions,
        handler: actions.mergePullRequest),
    ]
  }

  private static func presentationDescriptor(
    id: ActionID, title: String, optionalFields: [String] = [],
    sideEffects: ActionSideEffects = [.mutatesSession], actions: GitHubActionHandlers,
    handler: @escaping ActionHandler
  ) -> ActionDescriptor {
    descriptor(
      id: id, title: title, category: .git, context: .gitPanel,
      payloadSchema: githubPayloadSchema(["target_id"], optionalFields: optionalFields),
      sideEffects: sideEffects, availability: actions.availability, handler: handler)
  }

  private static func mutationDescriptor(
    id: ActionID, title: String, fields: [String], optionalFields: [String] = [],
    external: Bool = true, recordsActivity: Bool = true,
    actions: GitHubActionHandlers, handler: @escaping AsyncActionHandler
  ) -> ActionDescriptor {
    descriptor(
      id: id, title: title, category: .git, context: .gitPanel,
      payloadSchema: githubPayloadSchema(fields, optionalFields: optionalFields),
      sideEffects: external ? [.mutatesExternalState] : [], recordsActivity: recordsActivity,
      handlesUnavailableAsyncDispatch: true,
      availability: actions.availability, asyncHandler: handler)
  }

  private static func asyncPresentationDescriptor(
    id: ActionID, title: String, actions: GitHubActionHandlers,
    handler: @escaping AsyncActionHandler
  ) -> ActionDescriptor {
    descriptor(
      id: id, title: title, category: .git, context: .gitPanel,
      payloadSchema: githubPayloadSchema(["target_id"]),
      sideEffects: [.mutatesSession], handlesUnavailableAsyncDispatch: true,
      availability: actions.availability, asyncHandler: handler)
  }

  private static func githubPayloadSchema(
    _ fields: [String], optionalFields: [String] = []
  ) -> ActionPayloadSchema {
    ActionPayloadSchema(
      fields: Dictionary(
        uniqueKeysWithValues:
          fields.map { ($0, ActionPayloadField(.string)) }
          + optionalFields.map { ($0, ActionPayloadField(.string, required: false)) }))
  }
}
