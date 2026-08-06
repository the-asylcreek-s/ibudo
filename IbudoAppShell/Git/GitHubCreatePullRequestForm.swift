import IbudoCore
import Observation
import SwiftUI

public struct GitHubCreatePullRequestFormPresentation: Equatable, Sendable {
  public let repositoryTitle: String
  public let headTitle: String
  public let defaultBaseRefName: String
  public let remoteNames: [String]
  public let selectedRemoteName: String?
  public let consequenceTitle: String
  public let headBranches: [GitHubCreateBranchChoice]
  public let baseBranches: [GitHubCreateBranchChoice]
  public let selectedHeadFullRef: String?
  public let selectedBaseFullRef: String?

  public init(
    repositoryTitle: String, headTitle: String, defaultBaseRefName: String,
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

  public init(
    title: String, body: String, baseRefName: String, draft: Bool,
    remoteName: String?, headBranch: GitHubCreateBranchChoice? = nil,
    baseBranch: GitHubCreateBranchChoice? = nil
  ) {
    self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    self.body = body
    self.baseRefName = baseRefName.trimmingCharacters(in: .whitespacesAndNewlines)
    self.draft = draft
    self.remoteName = remoteName?.trimmingCharacters(in: .whitespacesAndNewlines)
    self.headBranch = headBranch
    self.baseBranch = baseBranch
  }

  public var isValid: Bool {
    !title.isEmpty && !baseRefName.isEmpty
  }
}

@MainActor
@Observable
public final class GitHubCreatePullRequestFormState {
  public let presentation: GitHubCreatePullRequestFormPresentation
  public var title = ""
  public var body = ""
  public let headBranches: [GitHubCreateBranchChoice]
  public let baseBranches: [GitHubCreateBranchChoice]
  public var headFullRef: String {
    didSet {
      guard headFullRef != oldValue else { return }
      reconcileRemoteSelection(resetUnpublishedChoice: true)
    }
  }
  public var baseFullRef: String
  private var legacyHeadRefName: String
  private var legacyBaseRefName: String
  public var draft = false
  public var remoteName: String?
  public var reviewers = ""
  public var assignees = ""
  public var labels = ""
  public var feedback: String?
  public var feedbackKind: GitHubCreatePullRequestFormFeedbackKind = .error
  public var isPending = false
  public var canSubmit = false
  public var submitTitle: String
  public var titleFocusRequest = 0

  public init(presentation: GitHubCreatePullRequestFormPresentation) {
    self.presentation = presentation
    headBranches = presentation.headBranches
    baseBranches = presentation.baseBranches
    headFullRef =
      presentation.selectedHeadFullRef ?? presentation.headBranches.first?.fullRefName ?? ""
    baseFullRef =
      presentation.selectedBaseFullRef ?? presentation.baseBranches.first?.fullRefName ?? ""
    legacyHeadRefName = presentation.headTitle
    legacyBaseRefName = presentation.defaultBaseRefName
    remoteName = presentation.selectedRemoteName
    submitTitle = presentation.consequenceTitle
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
      baseBranch: selectedBase)
  }

  public func apply(_ value: GitHubCreatePullRequestFormValue) {
    title = value.title
    body = value.body
    if let head = value.headBranch,
      headBranches.contains(head)
    {
      headFullRef = head.fullRefName
    }
    if let base = value.baseBranch,
      baseBranches.contains(base)
    {
      baseFullRef = base.fullRefName
    } else {
      baseRefName = value.baseRefName
    }
    draft = value.draft
    remoteName = value.remoteName
    reconcileRemoteSelection()
  }

  public func clear() {
    title = ""
    body = ""
    reviewers = ""
    assignees = ""
    labels = ""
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
    } else if presentation.remoteNames.count == 1 {
      remoteName = presentation.remoteNames[0]
    } else if resetUnpublishedChoice
      || !presentation.remoteNames.contains(remoteName ?? "")
    {
      remoteName = nil
    }
  }

  private var selectedHeadPublishedRemoteName: String? {
    guard let upstream = selectedHead?.upstreamFullRefName else { return nil }
    return presentation.remoteNames.first {
      upstream.hasPrefix("refs/remotes/\($0)/")
    }
  }
}

public struct GitHubCreatePullRequestFormView: View {
  private enum FocusField: Hashable {
    case title
    case description
    case reviewers
    case assignees
    case labels
    case draft
    case submit
    case cancel
  }

  @Bindable private var state: GitHubCreatePullRequestFormState
  @FocusState private var focusedField: FocusField?
  private let changed: @MainActor () -> Void
  private let selectionChanged: @MainActor () -> Void
  private let submit: @MainActor () -> Void
  private let cancel: @MainActor () -> Void

  public init(
    state: GitHubCreatePullRequestFormState,
    changed: @escaping @MainActor () -> Void,
    selectionChanged: @escaping @MainActor () -> Void,
    submit: @escaping @MainActor () -> Void,
    cancel: @escaping @MainActor () -> Void
  ) {
    self.state = state
    self.changed = changed
    self.selectionChanged = selectionChanged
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
    .onAppear { requestTitleFocus() }
    .onChange(of: state.titleFocusRequest) { _, _ in requestTitleFocus() }
    .onChange(of: state.title) { _, _ in changed() }
    .onChange(of: state.body) { _, _ in changed() }
    .onChange(of: state.headFullRef) { _, _ in
      selectionChanged()
    }
    .onChange(of: state.baseFullRef) { _, _ in selectionChanged() }
    .onChange(of: state.draft) { _, _ in changed() }
    .onChange(of: state.remoteName) { _, _ in selectionChanged() }
    .onKeyPress(.tab, phases: .down) { press in
      guard press.modifiers.isEmpty || press.modifiers == .shift else { return .ignored }
      moveFocus(backward: press.modifiers.contains(.shift))
      return .handled
    }
  }

  private var header: some View {
    HStack(spacing: 10) {
      Text("Create Pull Request")
        .font(AppChromeStyle.titleFont(size: 14))

      Spacer(minLength: 12)

      Text(state.presentation.repositoryTitle)
        .font(AppChromeStyle.bodyFont(size: 11))
        .foregroundStyle(AppChromeStyle.secondaryText)
        .lineLimit(1)

      HStack(spacing: 6) {
        Picker("Head branch", selection: $state.headFullRef) {
          if state.headBranches.isEmpty {
            Text(state.presentation.headTitle).tag("")
          } else {
            ForEach(state.headBranches) { branch in
              Text(branch.displayName).tag(branch.fullRefName)
            }
          }
        }
        .labelsHidden()
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityIdentifier("github-create-head")

        Image(systemName: "arrow.right")
          .foregroundStyle(AppChromeStyle.secondaryText)

        Picker("Base branch", selection: $state.baseFullRef) {
          if state.baseBranches.isEmpty {
            Text(state.presentation.defaultBaseRefName).tag("")
          } else {
            ForEach(state.baseBranches) { branch in
              Text(branch.displayName).tag(branch.fullRefName)
            }
          }
        }
        .labelsHidden()
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityIdentifier("github-create-base")
      }
    }
    .padding(AppChromeStyle.innerPadding)
    .accessibilityIdentifier("github-create-context")
  }

  private var form: some View {
    HStack(alignment: .top, spacing: 0) {
      VStack(alignment: .leading, spacing: 12) {
        fieldLabel("Title")
        TextField("Add a title", text: $state.title)
          .textFieldStyle(.roundedBorder)
          .focused($focusedField, equals: .title)
          .accessibilityIdentifier("github-create-title")

        fieldLabel("Description")
        TextField("Add a description", text: $state.body, axis: .vertical)
          .textFieldStyle(.roundedBorder)
          .lineLimit(10...14)
          .focused($focusedField, equals: .description)
          .accessibilityIdentifier("github-create-body")
      }
      .frame(width: 400)
      .padding(AppChromeStyle.innerPadding)

      SeparatorLine(axis: .vertical)

      VStack(alignment: .leading, spacing: 14) {
        metadataField(
          "Reviewers", placeholder: "Search reviewers…", text: $state.reviewers,
          focus: .reviewers
        )
        .accessibilityIdentifier("github-create-reviewers")
        metadataField(
          "Assignees", placeholder: "Search assignees…", text: $state.assignees,
          focus: .assignees
        )
        .accessibilityIdentifier("github-create-assignees")
        metadataField(
          "Labels", placeholder: "Search labels…", text: $state.labels,
          focus: .labels
        )
        .accessibilityIdentifier("github-create-labels")
        Spacer(minLength: 0)
      }
      .padding(AppChromeStyle.innerPadding)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    .disabled(state.isPending)
  }

  private var footer: some View {
    HStack(spacing: 10) {
      Toggle("Draft", isOn: $state.draft)
        .toggleStyle(.checkbox)
        .focused($focusedField, equals: .draft)
        .disabled(state.isPending)
        .accessibilityIdentifier("github-create-draft")

      if state.showsRemotePicker {
        Picker(
          "Remote",
          selection: Binding(
            get: { state.remoteName ?? "" },
            set: { state.remoteName = $0.isEmpty ? nil : $0 })
        ) {
          Text("Select remote…").tag("")
          ForEach(state.presentation.remoteNames, id: \.self) { remote in
            Text(remote).tag(remote)
          }
        }
        .frame(width: 190)
        .disabled(state.isPending)
        .accessibilityIdentifier("github-create-remote")
      }

      Spacer(minLength: 0)

      Button("Cancel", action: cancel)
        .keyboardShortcut(.cancelAction)
        .focused($focusedField, equals: .cancel)
        .disabled(state.isPending)
        .accessibilityIdentifier("github-modal-cancel")

      Button(state.submitTitle, action: submit)
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.defaultAction)
        .focused($focusedField, equals: .submit)
        .disabled(state.isPending || !state.canSubmit)
        .accessibilityIdentifier("github-create-submit")
    }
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

  private func metadataField(
    _ title: String, placeholder: String, text: Binding<String>, focus: FocusField
  ) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      fieldLabel(title)
      TextField(placeholder, text: text)
        .textFieldStyle(.roundedBorder)
        .focused($focusedField, equals: focus)
    }
  }

  private func requestTitleFocus() {
    Task { @MainActor in
      await Task.yield()
      focusedField = .title
    }
  }

  private func moveFocus(backward: Bool) {
    let fields = focusOrder.filter(isFocusable)
    guard !fields.isEmpty else { return }
    guard let focusedField, let index = fields.firstIndex(of: focusedField) else {
      self.focusedField = backward ? fields.last : fields.first
      return
    }
    let offset = backward ? fields.count - 1 : 1
    self.focusedField = fields[(index + offset) % fields.count]
  }

  private var focusOrder: [FocusField] {
    [.title, .description, .reviewers, .assignees, .labels, .draft, .submit, .cancel]
  }

  private func isFocusable(_ field: FocusField) -> Bool {
    guard !state.isPending else { return false }
    return field != .submit || state.canSubmit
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

  fileprivate var foregroundColor: Color {
    switch self {
    case .info: Color(hex: IbudoTheme.paletteHex(at: 12))
    case .warning: Color(hex: IbudoTheme.paletteHex(at: 11))
    case .error: Color(hex: IbudoTheme.paletteHex(at: 9))
    }
  }
}
