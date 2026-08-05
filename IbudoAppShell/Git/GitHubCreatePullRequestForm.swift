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

  public init(
    repositoryTitle: String, headTitle: String, defaultBaseRefName: String,
    remoteNames: [String] = [], selectedRemoteName: String? = nil,
    consequenceTitle: String = "Create PR"
  ) {
    self.repositoryTitle = repositoryTitle
    self.headTitle = headTitle
    self.defaultBaseRefName = defaultBaseRefName
    self.remoteNames = remoteNames
    self.selectedRemoteName = selectedRemoteName
    self.consequenceTitle = consequenceTitle
  }
}

public struct GitHubCreatePullRequestFormValidation: Equatable, Sendable {
  public let consequenceTitle: String
  public let canSubmit: Bool

  public init(consequenceTitle: String, canSubmit: Bool) {
    self.consequenceTitle = consequenceTitle
    self.canSubmit = canSubmit
  }
}

public struct GitHubCreatePullRequestFormValue: Equatable, Sendable {
  public let title: String
  public let body: String
  public let baseRefName: String
  public let draft: Bool
  public let remoteName: String?

  public init(
    title: String, body: String, baseRefName: String, draft: Bool,
    remoteName: String?
  ) {
    self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    self.body = body
    self.baseRefName = baseRefName.trimmingCharacters(in: .whitespacesAndNewlines)
    self.draft = draft
    self.remoteName = remoteName?.trimmingCharacters(in: .whitespacesAndNewlines)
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
  public var headRefName: String
  public var baseRefName: String
  public var baseRefNames: [String]
  public var draft = false
  public var remoteName: String?
  public var reviewers = ""
  public var assignees = ""
  public var labels = ""
  public var feedback: String?
  public var isPending = false
  public var canSubmit = false
  public var submitTitle: String
  public var titleFocusRequest = 0

  public init(presentation: GitHubCreatePullRequestFormPresentation) {
    self.presentation = presentation
    headRefName = presentation.headTitle
    baseRefName = presentation.defaultBaseRefName
    baseRefNames = [presentation.defaultBaseRefName]
    remoteName = presentation.selectedRemoteName
    submitTitle = presentation.consequenceTitle
  }

  public var value: GitHubCreatePullRequestFormValue {
    GitHubCreatePullRequestFormValue(
      title: title,
      body: body,
      baseRefName: baseRefName,
      draft: draft,
      remoteName: remoteName)
  }

  public func apply(_ value: GitHubCreatePullRequestFormValue) {
    title = value.title
    body = value.body
    if !baseRefNames.contains(value.baseRefName) {
      baseRefNames.append(value.baseRefName)
    }
    baseRefName = value.baseRefName
    draft = value.draft
    remoteName = value.remoteName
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
  private let submit: @MainActor () -> Void
  private let cancel: @MainActor () -> Void

  public init(
    state: GitHubCreatePullRequestFormState,
    changed: @escaping @MainActor () -> Void,
    submit: @escaping @MainActor () -> Void,
    cancel: @escaping @MainActor () -> Void
  ) {
    self.state = state
    self.changed = changed
    self.submit = submit
    self.cancel = cancel
  }

  public var body: some View {
    VStack(spacing: 0) {
      header
      SeparatorLine(axis: .horizontal)
      form
      SeparatorLine(axis: .horizontal)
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
    .onChange(of: state.baseRefName) { _, _ in changed() }
    .onChange(of: state.draft) { _, _ in changed() }
    .onChange(of: state.remoteName) { _, _ in changed() }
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
        Picker("Head branch", selection: $state.headRefName) {
          Text(state.presentation.headTitle).tag(state.presentation.headTitle)
        }
        .labelsHidden()
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityIdentifier("github-create-head")

        Image(systemName: "arrow.right")
          .foregroundStyle(AppChromeStyle.secondaryText)

        Picker("Base branch", selection: $state.baseRefName) {
          ForEach(state.baseRefNames, id: \.self) { branch in
            Text(branch).tag(branch)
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

      if !state.presentation.remoteNames.isEmpty {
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

      if let feedback = state.feedback {
        Text(feedback)
          .font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(.red)
          .lineLimit(2)
          .accessibilityIdentifier("github-create-feedback")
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
