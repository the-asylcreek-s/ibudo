import AppKit
import IbudoCore
import Observation
import SwiftUI

public struct GitHubCreatePullRequestFormPresentation: Equatable, Sendable {
  public let repositoryTitle: String
  public let headTitle: String
  public let defaultBaseRefName: String
  public let initialTitle: String
  public let initialBody: String
  public let remoteNames: [String]
  public let selectedRemoteName: String?
  public let consequenceTitle: String
  public let headBranches: [GitHubCreateBranchChoice]
  public let baseBranches: [GitHubCreateBranchChoice]
  public let selectedHeadFullRef: String?
  public let selectedBaseFullRef: String?

  public init(
    repositoryTitle: String, headTitle: String, defaultBaseRefName: String,
    initialTitle: String = "", initialBody: String = "",
    remoteNames: [String] = [], selectedRemoteName: String? = nil,
    consequenceTitle: String = "Create PR",
    headBranches: [GitHubCreateBranchChoice] = [],
    baseBranches: [GitHubCreateBranchChoice] = [],
    selectedHeadFullRef: String? = nil,
    selectedBaseFullRef: String? = nil
  ) {
    self.repositoryTitle = repositoryTitle
    self.headTitle = headTitle
    self.defaultBaseRefName = defaultBaseRefName
    self.initialTitle = initialTitle
    self.initialBody = initialBody
    self.remoteNames = remoteNames
    self.selectedRemoteName = selectedRemoteName
    self.consequenceTitle = consequenceTitle
    self.headBranches = headBranches
    self.baseBranches = baseBranches
    self.selectedHeadFullRef = selectedHeadFullRef
    self.selectedBaseFullRef = selectedBaseFullRef
  }
}

public struct GitHubCreatePullRequestFormValidation: Equatable, Sendable {
  public let consequenceTitle: String
  public let selectionIsValid: Bool
  public let feedback: String?
  public let feedbackKind: GitHubCreatePullRequestFormFeedbackKind

  public init(
    consequenceTitle: String, selectionIsValid: Bool, feedback: String? = nil,
    feedbackKind: GitHubCreatePullRequestFormFeedbackKind = .error
  ) {
    self.consequenceTitle = consequenceTitle
    self.selectionIsValid = selectionIsValid
    self.feedback = feedback
    self.feedbackKind = feedbackKind
  }
}

public enum GitHubCreatePullRequestFormFeedbackKind: Equatable, Sendable {
  case info
  case warning
  case error
}

public struct GitHubCreatePullRequestFormValue: Equatable, Sendable {
  public let title: String
  public let body: String
  public let baseRefName: String
  public let draft: Bool
  public let remoteName: String?
  public let headBranch: GitHubCreateBranchChoice?
  public let baseBranch: GitHubCreateBranchChoice?
  public let reviewerHandles: [String]
  public let assigneeLogins: [String]
  public let labelNames: [String]

  public init(
    title: String, body: String, baseRefName: String, draft: Bool,
    remoteName: String?, headBranch: GitHubCreateBranchChoice? = nil,
    baseBranch: GitHubCreateBranchChoice? = nil, reviewerHandles: [String] = [],
    assigneeLogins: [String] = [], labelNames: [String] = []
  ) {
    self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    self.body = body
    self.baseRefName = baseRefName.trimmingCharacters(in: .whitespacesAndNewlines)
    self.draft = draft
    self.remoteName = remoteName?.trimmingCharacters(in: .whitespacesAndNewlines)
    self.headBranch = headBranch
    self.baseBranch = baseBranch
    self.reviewerHandles = reviewerHandles
    self.assigneeLogins = assigneeLogins
    self.labelNames = labelNames
  }

  public var isValid: Bool {
    !title.isEmpty && !baseRefName.isEmpty
  }
}

@MainActor
@Observable
public final class GitHubCreatePullRequestFormState {
  private enum DefaultLabelLoad {
    case ready
    case pending
    case finished
  }

  public private(set) var presentation: GitHubCreatePullRequestFormPresentation
  public private(set) var isLoading: Bool
  public var title: String {
    didSet {
      if suggestedDescriptionIsActive, title != presentation.initialTitle {
        suggestedDescriptionIsActive = false
      }
    }
  }
  public var body: String {
    didSet {
      if suggestedDescriptionIsActive, body != presentation.initialBody {
        suggestedDescriptionIsActive = false
      }
    }
  }
  public var headBranches: [GitHubCreateBranchChoice] { presentation.headBranches }
  public var baseBranches: [GitHubCreateBranchChoice] { presentation.baseBranches }
  public var headFullRef: String {
    didSet {
      guard headFullRef != oldValue else { return }
      clearSuggestedDescription()
      reconcileRemoteSelection(resetUnpublishedChoice: true)
    }
  }
  public var baseFullRef: String {
    didSet {
      guard baseFullRef != oldValue else { return }
      clearSuggestedDescription()
    }
  }
  private var legacyHeadRefName: String
  private var legacyBaseRefName: String
  public var draft = false
  public var remoteName: String?
  public var selectedReviewers: [GitHubCreateMetadataOption] = []
  public var selectedAssignees = [
    GitHubCreateMetadataOption(value: "@me", displayName: "@me")
  ]
  public var selectedLabels: [GitHubCreateMetadataOption] = [] {
    didSet {
      if selectedLabels != oldValue { defaultLabelLoad = .finished }
    }
  }
  private var defaultLabelLoad = DefaultLabelLoad.ready
  private var suggestedDescriptionIsActive = false
  public var feedback: String?
  public var feedbackKind: GitHubCreatePullRequestFormFeedbackKind = .error
  public var isPending = false
  public var canSubmit = false
  public var submitTitle: String
  public var titleFocusRequest = 0

  public init(
    presentation: GitHubCreatePullRequestFormPresentation, isLoading: Bool = false
  ) {
    self.presentation = presentation
    self.isLoading = isLoading
    title = presentation.initialTitle
    body = presentation.initialBody
    headFullRef =
      presentation.selectedHeadFullRef ?? presentation.headBranches.first?.fullRefName ?? ""
    baseFullRef =
      presentation.selectedBaseFullRef ?? presentation.baseBranches.first?.fullRefName ?? ""
    legacyHeadRefName = presentation.headTitle
    legacyBaseRefName = presentation.defaultBaseRefName
    remoteName = presentation.selectedRemoteName
    submitTitle = presentation.consequenceTitle
    suggestedDescriptionIsActive = !presentation.initialTitle.isEmpty
    reconcileRemoteSelection()
  }

  public var headRefName: String {
    get { selectedHead?.refName ?? legacyHeadRefName }
    set {
      if let branch = headBranches.first(where: { $0.refName == newValue }) {
        headFullRef = branch.fullRefName
      } else {
        legacyHeadRefName = newValue
      }
    }
  }

  public var baseRefName: String {
    get { selectedBase?.refName ?? legacyBaseRefName }
    set {
      if let branch = baseBranches.first(where: { $0.refName == newValue }) {
        baseFullRef = branch.fullRefName
      } else {
        legacyBaseRefName = newValue
      }
    }
  }

  public var baseRefNames: [String] {
    baseBranches.isEmpty ? [legacyBaseRefName] : baseBranches.map(\.refName)
  }

  public var selectedHead: GitHubCreateBranchChoice? {
    headBranches.first { $0.fullRefName == headFullRef }
  }

  public var selectedBase: GitHubCreateBranchChoice? {
    baseBranches.first { $0.fullRefName == baseFullRef }
  }

  public var showsRemotePicker: Bool {
    guard let head = selectedHead else { return presentation.remoteNames.count > 1 }
    return head.kind == .local
      && selectedHeadPublishedRemoteName == nil
      && presentation.remoteNames.count > 1
  }

  public var value: GitHubCreatePullRequestFormValue {
    GitHubCreatePullRequestFormValue(
      title: title,
      body: body,
      baseRefName: baseRefName,
      draft: draft,
      remoteName: selectedHead?.kind == .remoteTracking
        ? selectedHead?.remoteName : remoteName,
      headBranch: selectedHead,
      baseBranch: selectedBase,
      reviewerHandles: selectedReviewers.map(\.value),
      assigneeLogins: selectedAssignees.map(\.value),
      labelNames: selectedLabels.map(\.value))
  }

  public func finishLoading(_ loaded: GitHubCreatePullRequestFormPresentation) {
    presentation = loaded
    isLoading = false
    // A retained or user-chosen branch wins over the loaded default while it still exists.
    if !loaded.headBranches.contains(where: { $0.fullRefName == headFullRef }) {
      headFullRef = loaded.selectedHeadFullRef ?? headFullRef
    }
    if !loaded.baseBranches.contains(where: { $0.fullRefName == baseFullRef }) {
      baseFullRef = loaded.selectedBaseFullRef ?? baseFullRef
    }
    if title.isEmpty, body.isEmpty {
      title = loaded.initialTitle
      body = loaded.initialBody
      suggestedDescriptionIsActive = !title.isEmpty
    }
    submitTitle = loaded.consequenceTitle
    reconcileRemoteSelection()
  }

  public func failLoading(_ message: String) {
    isLoading = false
    canSubmit = false
    feedback = message
    feedbackKind = .error
  }

  public func apply(_ value: GitHubCreatePullRequestFormValue) {
    defaultLabelLoad = .finished
    suggestedDescriptionIsActive = false
    title = value.title
    body = value.body
    // While loading, the branch lists are partial; finishLoading checks the choice against the full lists.
    if let head = value.headBranch,
      isLoading || headBranches.contains(head)
    {
      headFullRef = head.fullRefName
    }
    if let base = value.baseBranch,
      isLoading || baseBranches.contains(base)
    {
      baseFullRef = base.fullRefName
    } else {
      baseRefName = value.baseRefName
    }
    draft = value.draft
    remoteName = value.remoteName
    selectedReviewers = value.reviewerHandles.map(Self.retainedMetadataOption)
    selectedAssignees = value.assigneeLogins.map(Self.retainedMetadataOption)
    selectedLabels = value.labelNames.map(Self.retainedMetadataOption)
    reconcileRemoteSelection()
  }

  private func clearSuggestedDescription() {
    guard suggestedDescriptionIsActive else { return }
    suggestedDescriptionIsActive = false
    title = ""
    body = ""
  }

  func beginDefaultLabelLoad() -> Bool {
    guard defaultLabelLoad == .ready else { return false }
    defaultLabelLoad = .pending
    return true
  }

  func finishDefaultLabelLoad(with options: [GitHubCreateMetadataOption]) {
    guard defaultLabelLoad == .pending else { return }
    defaultLabelLoad = .finished
    guard
      let label = options.first(where: {
        $0.value.caseInsensitiveCompare("enhancement") == .orderedSame
      })
    else { return }
    selectedLabels = [label]
  }

  public func clear() {
    title = ""
    body = ""
    selectedReviewers = []
    selectedAssignees = []
    selectedLabels = []
  }

  public func requestTitleFocus() {
    titleFocusRequest += 1
  }

  public func reconcileRemoteSelection(resetUnpublishedChoice: Bool = false) {
    guard let head = selectedHead else { return }
    if head.kind == .remoteTracking {
      remoteName = head.remoteName
      return
    }
    if let selectedHeadPublishedRemoteName {
      remoteName = selectedHeadPublishedRemoteName
    } else if isLoading {
      // The remote list is not final yet, so a chosen remote is kept.
    } else if presentation.remoteNames.count == 1 {
      remoteName = presentation.remoteNames[0]
    } else if resetUnpublishedChoice || !presentation.remoteNames.contains(remoteName ?? "") {
      remoteName = nil
    }
  }

  private var selectedHeadPublishedRemoteName: String? {
    guard let upstream = selectedHead?.upstreamFullRefName else { return nil }
    return presentation.remoteNames.first {
      upstream.hasPrefix("refs/remotes/\($0)/")
    }
  }

  private static func retainedMetadataOption(_ value: String) -> GitHubCreateMetadataOption {
    GitHubCreateMetadataOption(value: value, displayName: value)
  }
}

public struct GitHubCreatePullRequestFormView: View {
  private enum FocusField: String, Hashable {
    case head = "github-create-head"
    case base = "github-create-base"
    case remote = "github-create-remote"
    case title = "github-create-title"
    case description = "github-create-body"
    case reviewers = "github-create-reviewers"
    case assignees = "github-create-assignees"
    case labels = "github-create-labels"
    case draft = "github-create-draft"
    case submit = "github-create-submit"
    case cancel = "github-modal-cancel"
  }

  @Bindable private var state: GitHubCreatePullRequestFormState
  @State private var focusedField: FocusField?
  @FocusState private var swiftUIFocusedField: FocusField?
  @State private var tabFocusMonitor = GitHubCreatePullRequestTabFocusMonitor()
  private let changed: @MainActor () -> Void
  private let selectionChanged: @MainActor () -> Void
  private let searchMetadata:
    @MainActor @Sendable (GitHubCreateMetadataField, String) async throws
      -> [GitHubCreateMetadataOption]
  private let submit: @MainActor () -> Void
  private let cancel: @MainActor () -> Void

  public init(
    state: GitHubCreatePullRequestFormState,
    changed: @escaping @MainActor () -> Void,
    selectionChanged: @escaping @MainActor () -> Void,
    searchMetadata:
      @escaping @MainActor @Sendable (GitHubCreateMetadataField, String) async throws
      -> [GitHubCreateMetadataOption] = { _, _ in [] },
    submit: @escaping @MainActor () -> Void,
    cancel: @escaping @MainActor () -> Void
  ) {
    self.state = state
    self.changed = changed
    self.selectionChanged = selectionChanged
    self.searchMetadata = searchMetadata
    self.submit = submit
    self.cancel = cancel
  }

  public var body: some View {
    VStack(spacing: 0) {
      header
      SeparatorLine(axis: .horizontal)
      form
      SeparatorLine(axis: .horizontal)
      if state.feedback != nil {
        feedbackBanner
        SeparatorLine(axis: .horizontal)
      }
      footer
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background {
      WindowGlassBackground()
        .ignoresSafeArea()
    }
    .background(WindowAccessor { tabFocusMonitor.window = $0 })
    .onAppear {
      requestTitleFocus()
      tabFocusMonitor.start { identifier, backward in
        guard
          let field = FocusField(rawValue: identifier) ?? (identifier.isEmpty ? focusedField : nil)
        else { return false }
        moveFocus(from: field, backward: backward)
        return true
      }
    }
    // Label search needs the repository the sheet loads, so the default label waits for it.
    .task(id: state.isLoading) {
      if !state.isLoading { await loadDefaultLabel() }
    }
    .onChange(of: swiftUIFocusedField) { _, field in
      if let field { focusedField = field }
    }
    .onChange(of: state.titleFocusRequest) { _, _ in requestTitleFocus() }
    .onChange(of: state.title) { _, _ in changed() }
    .onChange(of: state.body) { _, _ in changed() }
    .onChange(of: state.headFullRef) { _, _ in
      selectionChanged()
    }
    .onChange(of: state.baseFullRef) { _, _ in selectionChanged() }
    .onChange(of: state.draft) { _, _ in changed() }
    .onChange(of: state.remoteName) { _, _ in selectionChanged() }
    .onDisappear {
      tabFocusMonitor.stop()
    }
    .onKeyPress(keys: [.tab, KeyEquivalent("\u{19}")], phases: .down) { press in
      guard press.modifiers.isEmpty || press.modifiers == .shift else { return .ignored }
      moveFocus(backward: press.modifiers.contains(.shift))
      return .handled
    }
  }

  private var header: some View {
    HStack(spacing: 10) {
      Text("Create Pull Request")
        .font(AppChromeStyle.titleFont(size: 14))
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)

      Spacer(minLength: 12)

      Text(state.presentation.repositoryTitle)
        .font(AppChromeStyle.bodyFont(size: 11))
        .foregroundStyle(AppChromeStyle.secondaryText)
        .lineLimit(1)
        .truncationMode(.middle)
        .frame(maxWidth: 140)

      HStack(spacing: 6) {
        IbudoPopUpButton(
          selection: $state.headFullRef,
          options: state.headBranches.isEmpty
            ? [("", state.presentation.headTitle)]
            : state.headBranches.map { ($0.fullRefName, $0.displayName) },
          fontSize: 12,
          accessibilityLabel: "Head branch",
          accessibilityIdentifier: "github-create-head"
        )
        .frame(minWidth: 100, maxWidth: 160)
        .disabled(state.isLoading)
        .focusable()
        .focused($swiftUIFocusedField, equals: .head)
        .onKeyPress(keys: [.space, .downArrow], phases: .down) { activate(.head, press: $0) }

        Image(systemName: "arrow.right")
          .foregroundStyle(AppChromeStyle.secondaryText)

        IbudoPopUpButton(
          selection: $state.baseFullRef,
          options: state.baseBranches.isEmpty
            ? [("", state.presentation.defaultBaseRefName)]
            : state.baseBranches.map { ($0.fullRefName, $0.displayName) },
          fontSize: 12,
          accessibilityLabel: "Base branch",
          accessibilityIdentifier: "github-create-base"
        )
        .frame(minWidth: 100, maxWidth: 160)
        .disabled(state.isLoading)
        .focusable()
        .focused($swiftUIFocusedField, equals: .base)
        .onKeyPress(keys: [.space, .downArrow], phases: .down) { activate(.base, press: $0) }
      }
    }
    .font(AppChromeStyle.bodyFont(size: 12))
    .padding(AppChromeStyle.innerPadding)
  }

  private var form: some View {
    HStack(alignment: .top, spacing: 0) {
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 6) {
          fieldLabel("Title")
          if state.isLoading {
            ProgressView()
              .controlSize(.small)
              .accessibilityLabel("Loading suggested title")
              .accessibilityIdentifier("github-create-title-loading")
          }
        }
        TextField("Add a title", text: $state.title)
          .textFieldStyle(.roundedBorder)
          .focused($swiftUIFocusedField, equals: .title)
          .accessibilityIdentifier("github-create-title")

        fieldLabel("Description")
        TextField("Add a description", text: $state.body, axis: .vertical)
          .textFieldStyle(.roundedBorder)
          .lineLimit(10...14)
          .focused($swiftUIFocusedField, equals: .description)
          .accessibilityIdentifier("github-create-body")
      }
      .frame(width: 400)
      .padding(AppChromeStyle.innerPadding)

      SeparatorLine(axis: .vertical)

      VStack(alignment: .leading, spacing: 14) {
        reviewerField
          .accessibilityIdentifier("github-create-reviewers")
        assigneeField
          .accessibilityIdentifier("github-create-assignees")
        labelField
          .accessibilityIdentifier("github-create-labels")
        Spacer(minLength: 0)
      }
      .padding(AppChromeStyle.innerPadding)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    .font(AppChromeStyle.bodyFont(size: 12))
    .disabled(state.isPending)
  }

  private var footer: some View {
    HStack(spacing: 10) {
      Toggle("Draft", isOn: $state.draft)
        .toggleStyle(.checkbox)
        .focusable()
        .focused($swiftUIFocusedField, equals: .draft)
        .onKeyPress(.space, phases: .down) { activate(.draft, press: $0) }
        .disabled(state.isPending)
        .accessibilityIdentifier("github-create-draft")

      if state.isLoading && state.presentation.remoteNames.isEmpty {
        HStack(spacing: 8) {
          ProgressView()
            .controlSize(.small)
          Text("Loading remotes…")
            .foregroundStyle(AppChromeStyle.secondaryText)
        }
        .accessibilityIdentifier("github-create-remote-loading")
      } else if state.showsRemotePicker {
        HStack(spacing: 6) {
          Text("Remote")
          IbudoPopUpButton(
            selection: state.remoteName ?? "",
            options: [("", "Select remote…")] + state.presentation.remoteNames.map { ($0, $0) },
            fontSize: 12,
            accessibilityLabel: "Remote",
            accessibilityIdentifier: "github-create-remote"
          ) { state.remoteName = $0.isEmpty ? nil : $0 }
        }
        .frame(width: 190)
        .disabled(state.isPending)
        .focusable()
        .focused($swiftUIFocusedField, equals: .remote)
        .onKeyPress(keys: [.space, .downArrow], phases: .down) { activate(.remote, press: $0) }
      }

      Spacer(minLength: 0)

      Button(action: cancel) { Text("Cancel").font(AppChromeStyle.bodyFont(size: 12)) }
        .keyboardShortcut(.cancelAction)
        .focusable()
        .focused($swiftUIFocusedField, equals: .cancel)
        .onKeyPress(.space, phases: .down) { activate(.cancel, press: $0) }
        .disabled(state.isPending)
        .accessibilityIdentifier("github-modal-cancel")

      Button(action: submit) { Text(state.submitTitle).font(AppChromeStyle.bodyFont(size: 12)) }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.defaultAction)
        .focusable()
        .focused($swiftUIFocusedField, equals: .submit)
        .onKeyPress(.space, phases: .down) { activate(.submit, press: $0) }
        .disabled(state.isPending || !state.canSubmit)
        .accessibilityIdentifier("github-create-submit")
    }
    .font(AppChromeStyle.bodyFont(size: 12))
    .padding(AppChromeStyle.innerPadding)
  }

  private var feedbackBanner: some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: state.feedbackKind.systemImage)
        .accessibilityHidden(true)
      Text(state.feedback ?? "")
        .font(AppChromeStyle.bodyFont(size: 11))
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
    .foregroundStyle(state.feedbackKind.foregroundColor)
    .padding(.horizontal, AppChromeStyle.innerPadding)
    .padding(.vertical, 9)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(state.feedbackKind.foregroundColor.opacity(0.10))
    .accessibilityIdentifier("github-create-feedback")
  }

  private func fieldLabel(_ title: String) -> some View {
    Text(title)
      .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
      .foregroundStyle(AppChromeStyle.secondaryText)
  }

  private var reviewerField: some View {
    VStack(alignment: .leading, spacing: 6) {
      fieldLabel("Reviewers")
      ChipSearchField(
        selection: $state.selectedReviewers,
        isFocused: Binding(
          get: { focusedField == .reviewers },
          set: { shouldFocus in
            if shouldFocus {
              focus(.reviewers)
            } else if focusedField == .reviewers {
              focusedField = nil
            }
          }),
        prompt: "Search reviewers…",
        accessibilityLabel: "Reviewers",
        accessibilityIdentifier: "github-create-reviewers-search",
        displayName: \.displayName,
        search: { query in
          try await searchMetadata(.reviewer, query)
        },
        onSelectionChange: { _ in changed() },
        onMoveFocus: { moveFocus(from: .reviewers, backward: $0) })
    }
  }

  private var assigneeField: some View {
    VStack(alignment: .leading, spacing: 6) {
      fieldLabel("Assignees")
      ChipSearchField(
        selection: $state.selectedAssignees,
        isFocused: Binding(
          get: { focusedField == .assignees },
          set: { shouldFocus in
            if shouldFocus {
              focus(.assignees)
            } else if focusedField == .assignees {
              focusedField = nil
            }
          }),
        prompt: "Search assignees…",
        accessibilityLabel: "Assignees",
        accessibilityIdentifier: "github-create-assignees-search",
        displayName: \.displayName,
        search: { query in
          try await searchMetadata(.assignee, query)
        },
        onSelectionChange: { _ in changed() },
        onMoveFocus: { moveFocus(from: .assignees, backward: $0) })
    }
  }

  private var labelField: some View {
    VStack(alignment: .leading, spacing: 6) {
      fieldLabel("Labels")
      ChipSearchField(
        selection: $state.selectedLabels,
        isFocused: Binding(
          get: { focusedField == .labels },
          set: { shouldFocus in
            if shouldFocus {
              focus(.labels)
            } else if focusedField == .labels {
              focusedField = nil
            }
          }),
        prompt: "Search labels…",
        accessibilityLabel: "Labels",
        accessibilityIdentifier: "github-create-labels-search",
        displayName: \.displayName,
        search: { query in
          try await searchMetadata(.label, query)
        },
        onSelectionChange: { _ in changed() },
        onMoveFocus: { moveFocus(from: .labels, backward: $0) })
    }
  }

  private func requestTitleFocus() {
    Task { @MainActor in
      await Task.yield()
      focus(.title)
    }
  }

  private func loadDefaultLabel() async {
    guard state.beginDefaultLabelLoad() else { return }
    let options = (try? await searchMetadata(.label, "enhancement")) ?? []
    state.finishDefaultLabelLoad(with: options)
  }

  private func moveFocus(backward: Bool) {
    moveFocus(from: focusedField, backward: backward)
  }

  private func moveFocus(from source: FocusField?, backward: Bool) {
    let fields = focusOrder.filter(isFocusable)
    guard !fields.isEmpty else { return }
    guard let source, let index = fields.firstIndex(of: source) else {
      focus(backward ? fields.last : fields.first)
      return
    }
    let offset = backward ? fields.count - 1 : 1
    focus(fields[(index + offset) % fields.count])
  }

  private func focus(_ field: FocusField?) {
    focusedField = field
    switch field {
    case .reviewers, .assignees, .labels:
      swiftUIFocusedField = nil
    default:
      swiftUIFocusedField = field
    }
  }

  private func activate(_ field: FocusField, press: KeyPress) -> KeyPress.Result {
    guard press.modifiers.isEmpty, isFocusable(field) else { return .ignored }
    switch field {
    case .head, .base, .remote:
      return GitHubCreatePullRequestTabFocusMonitor.activatePicker(
        identifier: field.rawValue, in: NSApp.keyWindow) ? .handled : .ignored
    case .draft:
      state.draft.toggle()
    case .cancel:
      cancel()
    case .submit:
      submit()
    default:
      return .ignored
    }
    return .handled
  }

  private var focusOrder: [FocusField] {
    [
      .head, .base, .title, .description, .reviewers, .assignees, .labels, .draft, .remote, .cancel,
      .submit,
    ]
  }

  private func isFocusable(_ field: FocusField) -> Bool {
    if field == .head || field == .base { return !state.isLoading }
    guard !state.isPending else { return false }
    if field == .remote { return state.showsRemotePicker }
    return field != .submit || state.canSubmit
  }
}

@MainActor
final class GitHubCreatePullRequestTabFocusMonitor {
  private var monitor: Any?
  weak var window: NSWindow?

  var onMoveFocus: (String, Bool) -> Bool = { _, _ in false }

  func start(onMoveFocus: @escaping (String, Bool) -> Bool) {
    stop()
    self.onMoveFocus = onMoveFocus
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self else { return event }
      return self.handle(event)
    }
  }

  func handle(_ event: NSEvent) -> NSEvent? {
    guard event.keyCode == 48, let window, event.window === window,
      !CommandPaletteKeyboardInput.owns(window) else { return event }
    let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    let editor = window.firstResponder as? NSTextView
    guard modifiers.isEmpty || modifiers == .shift, editor?.hasMarkedText() != true else {
      return event
    }
    var source = (editor?.delegate as? NSView) ?? (window.firstResponder as? NSView)
    while let view = source {
      let identifier = view.identifier?.rawValue ?? view.accessibilityIdentifier()
      let fieldIdentifier =
        identifier.hasSuffix("-search")
        ? String(identifier.dropLast("-search".count)) : identifier
      if !fieldIdentifier.isEmpty, onMoveFocus(fieldIdentifier, modifiers == .shift) { return nil }
      source = view.superview
    }
    return onMoveFocus("", modifiers == .shift) ? nil : event
  }

  func stop() {
    onMoveFocus = { _, _ in false }
    guard let monitor else { return }
    NSEvent.removeMonitor(monitor)
    self.monitor = nil
  }

  static func activatePicker(identifier: String, in window: NSWindow?) -> Bool {
    guard let content = window?.contentView else { return false }
    return pressAccessibilityElement(in: content, identifier: identifier, depth: 0)
  }

  private static func pressAccessibilityElement(
    in element: Any, identifier: String, depth: Int
  ) -> Bool {
    guard depth < 20, let element = element as? any NSAccessibilityProtocol else { return false }
    if element.accessibilityIdentifier() == identifier, element.isAccessibilityEnabled() {
      if let picker = element as? NSPopUpButton, picker.isEnabled {
        picker.performClick(nil)
        return true
      }
      if element.accessibilityPerformPress() { return true }
    }
    let children = (element.accessibilityChildren() ?? []) + ((element as? NSView)?.subviews ?? [])
    return children.contains {
      pressAccessibilityElement(in: $0, identifier: identifier, depth: depth + 1)
    }
  }

  private func labelsField(in view: NSView) -> NSTextField? {
    if let field = view as? NSTextField, field.identifier?.rawValue == "github-create-labels-search"
    {
      return field
    }
    return view.subviews.lazy.compactMap(labelsField).first
  }

  func focusLabels(in window: NSWindow) -> Bool {
    guard let contentView = window.contentView else { return false }
    return focus(labelsField(in: contentView), in: window)
  }

  private func focus(_ field: NSTextField?, in window: NSWindow) -> Bool {
    guard let field else { return false }
    return window.makeFirstResponder(field)
  }

}

extension GitHubCreatePullRequestFormFeedbackKind {
  fileprivate var systemImage: String {
    switch self {
    case .info: "info.circle"
    case .warning: "exclamationmark.triangle"
    case .error: "xmark.circle"
    }
  }

  @MainActor fileprivate var foregroundColor: Color {
    switch self {
    case .info: Color(hex: IbudoTheme.paletteHex(at: 12))
    case .warning: Color(hex: IbudoTheme.paletteHex(at: 11))
    case .error: Color(hex: IbudoTheme.paletteHex(at: 9))
    }
  }
}
