import IbudoCommands
import IbudoCore
import Testing

struct ActionRootSearchSourcePaletteOptionsSwiftPMTests {
  private static let fetchVariants = [
    ActionPaletteVariant(
      title: "Fetch and Prune", request: ActionRequest(id: "git.fetch_prune")),
    ActionPaletteVariant(
      title: "Fetch All Remotes", request: ActionRequest(id: "git.fetch_all")),
  ]

  @Test
  func variantsBecomeCommandKActionsAndReplaceThePlaceholder() throws {
    let source = try makeSource([
      Self.descriptor("git.fetch", "Fetch", options: .init(
        primaryDisabledReason: nil, variants: Self.fetchVariants)),
      Self.descriptor("git.fetch_prune", "Fetch and Prune", listsInPaletteRoot: false),
      Self.descriptor("git.fetch_all", "Fetch All Remotes", listsInPaletteRoot: false),
      Self.descriptor("diagnostics.copy_action_context", "Copy Action Context"),
    ])

    let rows = source.rows(context: .empty)

    // The variants' own IDs stay out of the root list.
    #expect(rows.map(\.id) == ["action:git.fetch", "action:diagnostics.copy_action_context"])
    let fetch = rows[0]
    #expect(fetch.primaryAction.title == "Open Command" && fetch.primaryAction.enabled)
    #expect(fetch.secondaryActions.map(\.title) == ["Fetch and Prune", "Fetch All Remotes"])
    #expect(fetch.secondaryActions.map(\.actionID) == ["git.fetch_prune", "git.fetch_all"])
    #expect(fetch.secondaryActions.allSatisfy { $0.enabled })
    // Rows without options keep the disabled placeholder.
    #expect(rows[1].secondaryActions.map(\.title) == ["Actions"])
    #expect(rows[1].secondaryActions.allSatisfy { !$0.enabled })
  }

  @Test
  func variantsThatCannotRunAreLeftOut() throws {
    let source = try makeSource(
      [
        Self.descriptor("git.fetch", "Fetch", options: .init(
          primaryDisabledReason: nil, variants: Self.fetchVariants)),
        Self.descriptor("git.fetch_prune", "Fetch and Prune", listsInPaletteRoot: false),
        Self.descriptor(
          "git.fetch_all", "Fetch All Remotes", listsInPaletteRoot: false,
          availability: { _, _ in .unavailable(Self.refusal) }),
      ])

    let row = try #require(source.rows(context: .empty).first)

    #expect(row.secondaryActions.map(\.title) == ["Fetch and Prune"])
  }

  @Test
  func rowsNeedingARemoteShowADisabledPrimaryAndPerRemoteVariants() throws {
    let perRemote = [
      ActionPaletteVariant(
        title: "Fetch origin", request: Self.request("git.fetch", remote: "origin")),
      ActionPaletteVariant(
        title: "Fetch backup and Prune",
        request: Self.request("git.fetch_prune", remote: "backup")),
    ]
    let publishVariants = [
      ActionPaletteVariant(
        title: "Publish to origin", request: Self.request("git.publish", remote: "origin"))
    ]
    let source = try makeSource([
      // The plain action is refused until a remote is named, as in the real handlers.
      Self.descriptor(
        "git.fetch", "Fetch",
        options: .init(primaryDisabledReason: "Choose a remote", variants: perRemote),
        availability: Self.requiresRemote),
      Self.descriptor("git.fetch_prune", "Fetch and Prune", listsInPaletteRoot: false),
      Self.descriptor(
        "git.publish", "Publish",
        options: .init(primaryDisabledReason: "Choose a remote", variants: publishVariants),
        availability: Self.requiresRemote),
    ])

    let rows = source.rows(context: .empty)

    #expect(rows.map(\.id) == ["action:git.fetch", "action:git.publish"])
    for row in rows {
      #expect(row.primaryAction.title == "Choose a remote: ⌘K")
      #expect(!row.primaryAction.enabled && row.primaryAction.actionID == nil)
      #expect(row.primaryAction.unavailableReason != nil)
    }
    #expect(rows[0].secondaryActions.map(\.title) == ["Fetch origin", "Fetch backup and Prune"])
    #expect(rows[0].secondaryActions[1].payload == ["remote": .string("backup")])
    #expect(rows[1].secondaryActions.map(\.title) == ["Publish to origin"])
    #expect(rows[1].secondaryActions[0].actionID == "git.publish")
  }

  @Test
  func aRowThatNeedsARemoteIsHiddenWhenNoVariantCanRun() throws {
    let source = try makeSource([
      Self.descriptor(
        "git.publish", "Publish",
        options: .init(primaryDisabledReason: "Choose a remote", variants: []),
        availability: Self.requiresRemote)
    ])

    #expect(source.rows(context: .empty).isEmpty)
  }

  @Test
  func aForwardedRegistrySuppliesTheOptions() throws {
    let local = try makeSource([
      Self.descriptor("git.fetch", "Fetch", options: .init(
        primaryDisabledReason: nil,
        variants: [.init(title: "Local only", request: ActionRequest(id: "git.fetch_all"))])),
      Self.descriptor("git.fetch_all", "Fetch All Remotes", listsInPaletteRoot: false),
      Self.descriptor("git.fetch_prune", "Fetch and Prune", listsInPaletteRoot: false),
    ])
    let forwarded = try ActionRegistry(descriptors: [
      Self.descriptor("git.fetch", "Fetch", options: .init(
        primaryDisabledReason: nil, variants: Self.fetchVariants))
    ])

    let row = try #require(local.usingPaletteOptions(from: forwarded).rows(context: .empty).first)

    #expect(row.secondaryActions.map(\.title) == ["Fetch and Prune", "Fetch All Remotes"])
    #expect(local.rows(context: .empty).first?.secondaryActions.map(\.title) == ["Local only"])
  }

  private static let refusal = ActionUnavailable(reason: "Not now.", diagnosticCode: "x")

  /// Like the real Fetch and Publish: refused until a remote is named.
  private static let requiresRemote: ActionAvailabilityEvaluator = { request, _ in
    request.payload["remote"] == nil ? .unavailable(refusal) : .available
  }

  private static func request(_ id: ActionID, remote: String) -> ActionRequest {
    ActionRequest(id: id, payload: ["remote": .string(remote)])
  }

  private func makeSource(_ descriptors: [ActionDescriptor]) throws -> ActionRootSearchSource {
    ActionRootSearchSource(
      registry: try ActionRegistry(descriptors: descriptors), shortcutLabels: [:])
  }

  private static func descriptor(
    _ id: ActionID,
    _ title: String,
    options: ActionPaletteOptions? = nil,
    listsInPaletteRoot: Bool = true,
    availability: @escaping ActionAvailabilityEvaluator = { _, _ in .available }
  ) -> ActionDescriptor {
    let provider: (@Sendable (ActionContextSnapshot) -> ActionPaletteOptions)? =
      options.map { value in { @Sendable _ in value } }
    return ActionDescriptor(
      id: id, title: title, category: .git, context: .workspace,
      payloadSchema: ActionPayloadSchema(fields: ["remote": ActionPayloadField(.string, required: false)]),
      sideEffects: [], requiresConfirmation: false, recordsActivity: false,
      availability: availability,
      paletteOptions: provider,
      listsInPaletteRoot: listsInPaletteRoot,
      handler: { request, _, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) })
  }
}
