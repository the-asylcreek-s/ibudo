import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI

enum GitBranchPickerProjectionState: Sendable, Equatable {
  case firstLoad
  case ready
  case noLocalBranches
  case noRemoteBranches
  case detached
  case revalidating
  case pendingMutation
  case retainedFailure
  case repositoryUnavailable
  case remoteUnavailable
}

struct GitBranchPickerIdentity: Sendable, Hashable {
  let repositoryID: GitRepositoryID
  let workspaceID: WorkspaceID
  let workspaceTabID: WorkspaceTabID
  let sourcePaneContentID: PaneContentID
  let contextGeneration: Int

  func matches(_ context: ActionContextSnapshot) -> Bool {
    context.workspace?.id == workspaceID
      && context.workspaceTab?.id == workspaceTabID
      && (repositoryID.endpoint == .local || context.repo?.sourcePaneContentID == sourcePaneContentID)
      && context.repo?.root == repositoryID.root
      && context.repo?.contextGeneration == contextGeneration
  }
}

@MainActor
public final class GitPanelFocusOrigin {
  private struct Identity {
    let windowID: String?
    let workspaceID: WorkspaceID?
    let workspaceTabID: WorkspaceTabID?
    let repositoryRoot: String?
    let contextGeneration: Int?

    init(_ context: ActionContextSnapshot) {
      windowID = context.focusedWindowID
      workspaceID = context.workspace?.id
      workspaceTabID = context.workspaceTab?.id
      repositoryRoot = context.repo.map { GitRepositoryPath.canonicalRoot($0.root) }
      contextGeneration = context.repo?.contextGeneration
    }

    func matches(_ context: ActionContextSnapshot) -> Bool {
      context.focusedWindowID == windowID
        && context.workspace?.id == workspaceID
        && context.workspaceTab?.id == workspaceTabID
        && context.repo.map { GitRepositoryPath.canonicalRoot($0.root) } == repositoryRoot
        && context.repo?.contextGeneration == contextGeneration
    }
  }

  private weak var window: NSWindow?
  private weak var responder: NSResponder?
  private let identity: Identity?

  public init(
    window: NSWindow, responder: NSResponder,
    context: ActionContextSnapshot? = nil
  ) {
    self.window = window
    self.responder = responder
    identity = context.map(Identity.init)
  }

  @discardableResult
  public func restore() -> Bool {
    guard let window, let responder, FocusResponderAdapter.window(containing: responder) === window
    else { return false }
    window.makeKey()
    // Focusing a text field again selects all its text.
    if FocusResponderAdapter.textInputRestoreTarget(for: window.firstResponder, in: window)
      === responder
    {
      return true
    }
    return window.makeFirstResponder(responder)
  }

  public func isValid(for context: ActionContextSnapshot) -> Bool {
    guard let window, responder != nil, window.isVisible else { return false }
    if let identity {
      guard identity.matches(context),
        let live = AppShellRouteContextProvider.actionContext(for: window),
        identity.matches(live)
      else { return false }
    }
    if context.focusedWindowID == "main-window" {
      return AppShellRouteContextProvider.actionContext(for: window)?.focusedWindowID
        == "main-window"
    }
    return context.focusedWindowID == String(window.windowNumber)
  }

  public var windowForPresentation: NSWindow? {
    window
  }

  @discardableResult
  public func centerForPresentation(_ presentedWindow: NSWindow) -> Bool {
    guard let window, window.isVisible else { return false }
    presentedWindow.setFrameOrigin(
      NSPoint(
        x: window.frame.midX - presentedWindow.frame.width / 2,
        y: window.frame.midY - presentedWindow.frame.height / 2
      )
    )
    return true
  }
}

struct GitBranchPickerSession {
  let identity: GitBranchPickerIdentity
  let context: ActionContextSnapshot
  let focusOrigin: GitPanelFocusOrigin?
}

enum GitBranchPickerRowPrimaryActivation: Sendable, Equatable {
  case closePicker
  case dispatch(ActionRequest)
  case unavailable
}

struct GitBranchPickerRow: Identifiable, Sendable, Equatable {
  let branch: GitBranchEntry
  let title: String
  let iconName: String
  let isCurrent: Bool
  let primaryRequest: ActionRequest?
  let secondaryRequest: ActionRequest?
  let mutationsEnabled: Bool
  var worktreePath: String?

  var id: String { branch.fullRefName }
  var trailingLabels: [String] { [] }
  var accessibilityLabel: String { "\(title), \(accessibilityKind)" }
  var helpText: String? {
    worktreePath.map { "Open a terminal in this worktree: \($0)" }
  }
  var primaryActivation: GitBranchPickerRowPrimaryActivation {
    if isCurrent { return .closePicker }
    guard let primaryRequest else { return .unavailable }
    return .dispatch(primaryRequest)
  }

  private var accessibilityKind: String {
    if isCurrent { return "current branch" }
    if worktreePath != nil { return "checked out in another worktree, opens a terminal" }
    return branch.kind == .local ? "local branch" : "remote branch"
  }
}

enum GitBranchPickerLayout {
  enum Section: Equatable {
    case header
    case boundedList
    case fixedSearchFooter
  }

  enum FocusTarget: Equatable {
    case searchFooter
  }

  static let sections: [Section] = [.header, .boundedList, .fixedSearchFooter]
  static let initialFocus: FocusTarget = .searchFooter

  static func maximumListHeight(availableHeight: CGFloat) -> CGFloat {
    min(420, max(180, availableHeight * 0.6))
  }
}

struct GitBranchPickerModel: Sendable, Equatable {
  let repositoryID: GitRepositoryID?
  let identity: GitBranchPickerIdentity?
  let status: GitBranchSnapshot
  let rows: [GitBranchPickerRow]
  let state: GitBranchPickerProjectionState
  let failure: GitPanelInlineFailure?
  let mutationsEnabled: Bool
  let isRefreshing: Bool

  init(
    state panelState: GitFocusedRepoPanelState,
    transient: GitPanelTransientState = GitPanelTransientState()
  ) {
    let context: GitFocusedRepoContext?
    switch panelState {
    case .resolved(let resolved), .refreshFailed(let resolved, _):
      context = resolved
    case .resolving, .unavailable:
      context = nil
    }
    let snapshot = context?.snapshot
    repositoryID = context?.repositoryID
    identity = context.map {
      GitBranchPickerIdentity(
        repositoryID: $0.repositoryID,
        workspaceID: $0.workspaceID,
        workspaceTabID: $0.workspaceTabID,
        sourcePaneContentID: $0.sourcePaneContentID,
        contextGeneration: $0.contextGeneration
      )
    }
    status = snapshot?.branch ?? GitBranchSnapshot()
    failure = transient.branchInlineNotification
    mutationsEnabled = context != nil && !transient.isBranchMutationPending
    isRefreshing =
      transient.branchRefreshPhase == .loading
      || transient.branchRefreshPhase == .revalidating
    let branches = snapshot?.branches ?? []
    rows = Self.projectRows(
      branches,
      status: status,
      repositoryID: context?.repositoryID,
      mutationsEnabled: mutationsEnabled
    )
    self.state = Self.projectionState(
      panelState,
      status: status,
      branches: branches,
      transient: transient
    )
  }

  var refreshRequest: ActionRequest? {
    guard identity != nil, mutationsEnabled, !isRefreshing else { return nil }
    return ActionRequest(id: "git.refresh")
  }

  var listMessage: String? {
    switch state {
    case .firstLoad:
      "Loading branches…"
    case .noLocalBranches:
      "No local branches"
    case .noRemoteBranches:
      "No remote branches"
    case .detached:
      "Detached HEAD"
    case .repositoryUnavailable:
      "Repository unavailable"
    case .remoteUnavailable:
      "Remote branches unavailable"
    case .retainedFailure:
      failure == nil ? "Could not refresh branches." : nil
    case .revalidating, .pendingMutation, .ready:
      nil
    }
  }

  func filteredRows(query: String) -> [GitBranchPickerRow] {
    guard !query.isEmpty else { return rows }
    return rows.filter {
      $0.branch.searchText.localizedCaseInsensitiveContains(query)
        || $0.title.localizedCaseInsensitiveContains(query)
    }
  }

  func createRequest(query: String) -> ActionRequest? {
    guard mutationsEnabled, !query.isEmpty, let repositoryID else { return nil }
    guard query == query.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
    guard filteredRows(query: query).isEmpty else { return nil }
    return ActionRequest(
      id: ActionID(GitBranchActionID.createBranch.rawValue),
      payload: [
        "repository_id": .string(repositoryID.root),
        "name": .string(query),
      ]
    )
  }

  private static func projectRows(
    _ branches: [GitBranchEntry],
    status: GitBranchSnapshot,
    repositoryID: GitRepositoryID?,
    mutationsEnabled: Bool
  ) -> [GitBranchPickerRow] {
    guard let repositoryID else { return [] }
    let index = GitBranchPolicyIndex(branches: branches, checkCancellation: {})
    return branches.sorted {
      branchOrder($0, $1, status: status)
    }.map { branch in
      let policy = GitBranchRowPolicy.policy(
        for: branch,
        index: index,
        status: status,
        repositoryID: repositoryID
      )
      var row = GitBranchPickerRow(
        branch: branch,
        title: branch.remoteQualifiedDisplayName,
        iconName: iconName(branch, status: status),
        isCurrent: isCurrent(branch, status: status),
        primaryRequest: mutationsEnabled ? request(policy.primary) : nil,
        secondaryRequest: mutationsEnabled ? policy.secondaries.first.map(request) : nil,
        mutationsEnabled: mutationsEnabled
      )
      if case .checkedOutInOtherWorktree(let path) = policy.availability { row.worktreePath = path }
      return row
    }
  }

  private static func branchOrder(
    _ lhs: GitBranchEntry,
    _ rhs: GitBranchEntry,
    status: GitBranchSnapshot
  ) -> Bool {
    let lhsIsCurrent = isCurrent(lhs, status: status)
    let rhsIsCurrent = isCurrent(rhs, status: status)
    if lhsIsCurrent != rhsIsCurrent { return lhsIsCurrent }
    return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
  }

  private static func iconName(_ branch: GitBranchEntry, status: GitBranchSnapshot) -> String {
    if isCurrent(branch, status: status) { return "checkmark" }
    if branch.checkedOutWorktreePath != nil { return "suitcase.fill" }
    return branch.kind == .local ? "arrow.trianglehead.branch" : "cloud.fill"
  }

  private static func isCurrent(
    _ branch: GitBranchEntry,
    status: GitBranchSnapshot
  ) -> Bool {
    !status.isDetached
      && status.currentName.map { "refs/heads/\($0)" } == branch.fullRefName
  }

  private static func request(_ action: GitBranchPrimaryAction) -> ActionRequest? {
    switch action {
    case .unavailable:
      nil
    case .switchLocal(let target):
      ActionRequest(
        id: ActionID(GitBranchActionID.switchBranch.rawValue),
        payload: [
          "repository_id": .string(target.repositoryID.root),
          "full_ref_name": .string(target.fullRefName),
        ]
      )
    case .checkoutRemote(let target):
      ActionRequest(
        id: ActionID(GitBranchActionID.checkoutRemoteBranch.rawValue),
        payload: [
          "repository_id": .string(target.repositoryID.root),
          "remote_full_ref_name": .string(target.remoteFullRefName),
          "local_name": .string(target.localName),
        ]
      )
    case .openWorktree(let target):
      target.openTerminalRequest
    }
  }

  private static func request(_ action: GitBranchSecondaryAction) -> ActionRequest {
    switch action {
    case .openRenameCurrentBranchModal(let target):
      ActionRequest(
        id: ActionID(GitBranchActionID.openRenameCurrentBranchModal.rawValue),
        payload: [
          "repository_id": .string(target.repositoryID.root),
          "current_full_ref_name": .string(target.fullRefName),
        ]
      )
    case .openCheckoutRemoteBranchModal(let target):
      ActionRequest(
        id: ActionID(GitBranchActionID.openCheckoutRemoteBranchModal.rawValue),
        payload: [
          "repository_id": .string(target.repositoryID.root),
          "remote_full_ref_name": .string(target.fullRefName),
          "proposed_local_name": .string(target.proposedLocalName),
        ]
      )
    case .deleteLocal(let target):
      ActionRequest(
        id: ActionID(GitBranchActionID.deleteBranch.rawValue),
        payload: [
          "repository_id": .string(target.repositoryID.root),
          "full_ref_name": .string(target.fullRefName),
          "object_id": .string(target.objectID.rawValue),
        ]
      )
    }
  }

  private static func projectionState(
    _ panelState: GitFocusedRepoPanelState,
    status: GitBranchSnapshot,
    branches: [GitBranchEntry],
    transient: GitPanelTransientState
  ) -> GitBranchPickerProjectionState {
    if transient.isBranchMutationPending { return .pendingMutation }
    if transient.branchInlineNotification != nil { return .retainedFailure }
    if transient.branchRefreshPhase == .loading { return .firstLoad }
    if transient.branchRefreshPhase == .revalidating { return .revalidating }
    if transient.branchRefreshPhase == .failed { return .retainedFailure }
    switch panelState {
    case .resolving:
      return .firstLoad
    case .unavailable(let unavailable):
      return unavailable.reason == .remoteGitUnavailable
        ? .remoteUnavailable : .repositoryUnavailable
    case .resolved, .refreshFailed:
      if status.isDetached { return .detached }
      if !branches.contains(where: { $0.kind == .local }) { return .noLocalBranches }
      if !branches.contains(where: { $0.kind == .remoteTracking }) { return .noRemoteBranches }
      return .ready
    }
  }
}

public typealias GitBranchPickerCompletion =
  @MainActor @Sendable (ActionDispatchResult) -> Void
public typealias GitBranchPickerDispatch =
  @MainActor (
    ActionRequest,
    ActionContextSnapshot,
    GitPanelFocusOrigin?,
    @escaping GitBranchPickerCompletion
  ) -> Void

struct GitBranchPickerCompletionResolution: Equatable {
  let closesPicker: Bool
  let feedback: String?

  static func closesImmediately(_ request: ActionRequest) -> Bool {
    switch request.id.rawValue {
    case GitBranchActionID.switchBranch.rawValue,
      GitBranchActionID.checkoutRemoteBranch.rawValue:
      true
    default:
      false
    }
  }

  static func resolve(
    request: ActionRequest,
    result: ActionDispatchResult
  ) -> Self {
    switch result {
    case .succeeded:
      return Self(
        closesPicker: request.id != ActionID(GitBranchActionID.deleteBranch.rawValue),
        feedback: nil
      )
    case .unavailable(let unavailable):
      return Self(closesPicker: false, feedback: unavailable.reason)
    case .requiresConfirmation:
      // The native dispatcher already presented the prompt and returns it when cancelled.
      return Self(closesPicker: false, feedback: nil)
    case .failed(let failure):
      return Self(closesPicker: false, feedback: failure.message)
    }
  }
}

struct GitBranchPickerKeyboardSelection {
  private(set) var selectedID: String?

  mutating func reconcile(rows: [GitBranchPickerRow]) {
    guard !rows.isEmpty else {
      selectedID = nil
      return
    }
    if let selectedID, rows.contains(where: { $0.id == selectedID }) {
      return
    }
    selectedID = rows.first?.id
  }

  mutating func move(by offset: Int, rows: [GitBranchPickerRow]) {
    guard !rows.isEmpty else {
      selectedID = nil
      return
    }
    guard let selectedID, let index = rows.firstIndex(where: { $0.id == selectedID }) else {
      self.selectedID = rows.first?.id
      return
    }
    self.selectedID = rows[min(max(index + offset, 0), rows.count - 1)].id
  }

  func primaryRequest(rows: [GitBranchPickerRow]) -> ActionRequest? {
    guard let selectedID else { return nil }
    return rows.first(where: { $0.id == selectedID })?.primaryRequest
  }
}

@MainActor
private final class GitBranchPickerWindowReference {
  weak var window: NSWindow?
}

private struct GitBranchPickerWindowResolver: NSViewRepresentable {
  let reference: GitBranchPickerWindowReference

  func makeNSView(context: Context) -> GitBranchPickerWindowResolvingView {
    GitBranchPickerWindowResolvingView(reference: reference)
  }

  func updateNSView(_ nsView: GitBranchPickerWindowResolvingView, context: Context) {
    nsView.reference = reference
  }
}

private final class GitBranchPickerWindowResolvingView: NSView {
  var reference: GitBranchPickerWindowReference

  init(reference: GitBranchPickerWindowReference) {
    self.reference = reference
    super.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    reference.window = window
  }
}

@MainActor
private final class GitBranchPickerDismissalGate: NSObject {
  private weak var pickerWindow: NSWindow?
  private weak var originWindow: NSWindow?
  private var continuation: CheckedContinuation<Bool, Never>?
  private var result: Bool?

  init(pickerWindow: NSWindow, originWindow: NSWindow) {
    self.pickerWindow = pickerWindow
    self.originWindow = originWindow
    super.init()
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(originWindowWillClose),
      name: NSWindow.willCloseNotification,
      object: originWindow
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(pickerWindowDidResignKey),
      name: NSWindow.didResignKeyNotification,
      object: pickerWindow
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(pickerWindowDidDismiss),
      name: NSWindow.willCloseNotification,
      object: pickerWindow
    )
  }

  func wait() async -> Bool {
    if let result {
      return result
    }
    if pickerWindow?.isVisible != true {
      return originWindow?.isVisible == true
    }
    return await withCheckedContinuation { continuation = $0 }
  }

  func pickerDidDisappear() {
    Task { @MainActor [weak self] in
      await Task.yield()
      guard let self else { return }
      // A closed SwiftUI popover releases its window, so a nil picker window means dismissed.
      finish(pickerWindow?.isVisible != true && pickerWindow !== originWindow)
    }
  }

  func cancel() {
    finish(false)
  }

  @objc private func originWindowWillClose() {
    finish(false)
  }

  @objc private func pickerWindowDidResignKey() {
    Task { @MainActor [weak self] in
      await Task.yield()
      guard self?.pickerWindow?.isVisible == false else { return }
      self?.pickerWindowDidDismiss()
    }
  }

  @objc private func pickerWindowDidDismiss() {
    finish(pickerWindow !== originWindow)
  }

  private func finish(_ result: Bool) {
    guard self.result == nil else { return }
    self.result = result
    NotificationCenter.default.removeObserver(self)
    continuation?.resume(returning: result)
    continuation = nil
  }
}

@MainActor
final class GitBranchPickerDeferredPresentation {
  private var task: Task<Void, Never>?
  private var gate: GitBranchPickerDismissalGate?

  func schedule(
    request: ActionRequest,
    session: GitBranchPickerSession,
    pickerWindow: NSWindow?,
    dispatch: @escaping GitBranchPickerDispatch,
    close: () -> Void
  ) {
    cancel()
    guard
      session.identity.matches(session.context),
      let focusOrigin = session.focusOrigin,
      focusOrigin.isValid(for: session.context),
      let pickerWindow,
      let originWindow = focusOrigin.windowForPresentation
    else {
      return
    }
    let gate = GitBranchPickerDismissalGate(
      pickerWindow: pickerWindow,
      originWindow: originWindow
    )
    self.gate = gate
    task = Task { @MainActor [weak self] in
      guard await gate.wait(), !Task.isCancelled else {
        self?.clear(gate)
        return
      }
      guard
        session.identity.matches(session.context),
        focusOrigin.isValid(for: session.context)
      else {
        self?.clear(gate)
        return
      }
      dispatch(request, session.context, focusOrigin) { _ in }
      self?.clear(gate)
    }
    close()
  }

  func pickerDidDisappear() {
    gate?.pickerDidDisappear()
  }

  func cancel() {
    gate?.cancel()
    gate = nil
    task?.cancel()
    task = nil
  }

  private func clear(_ completedGate: GitBranchPickerDismissalGate) {
    guard gate === completedGate else { return }
    gate = nil
    task = nil
  }
}

struct GitBranchPicker: View {
  let model: GitBranchPickerModel
  let session: GitBranchPickerSession
  let dispatch: GitBranchPickerDispatch
  let close: () -> Void
  @State private var query = ""
  @State private var keyboardSelection = GitBranchPickerKeyboardSelection()
  @State private var pendingActionID: ActionID?
  @State private var feedback: String?
  @State private var resolvedWindow = GitBranchPickerWindowReference()
  @State private var deferredPresentation = GitBranchPickerDeferredPresentation()
  @FocusState private var searchFocused: Bool

  init(
    model: GitBranchPickerModel,
    session: GitBranchPickerSession,
    dispatch: @escaping GitBranchPickerDispatch,
    close: @escaping () -> Void
  ) {
    self.model = model
    self.session = session
    self.dispatch = dispatch
    self.close = close
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Text("Branches")
          .font(AppChromeStyle.titleFont(size: 12))

        Spacer(minLength: 0)

        Button(action: refreshBranches) {
          Image(systemName: "arrow.clockwise")
            .symbolEffect(.rotate, isActive: model.isRefreshing)
            .frame(width: 20, height: 20)
        }
        .buttonStyle(GitPanelButtonStyle())
        .foregroundStyle(AppChromeStyle.secondaryText)
        .disabled(model.refreshRequest == nil)
        .help("Refresh branches")
        .accessibilityLabel("Refresh branches")
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(AppChromeStyle.innerPadding)

      ScrollView {
        LazyVStack(spacing: 2) {
          if let listMessage = model.listMessage {
            Text(listMessage)
              .font(AppChromeStyle.bodyFont(size: 11))
              .foregroundStyle(AppChromeStyle.secondaryText)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(8)
          }
          if let failure = model.failure {
            GitPanelInlineFailureView(failure: failure)
          }
          if let feedback {
            Text(feedback)
              .font(AppChromeStyle.bodyFont(size: 11))
              .foregroundStyle(IbudoTheme.error)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(8)
          }
          ForEach(model.filteredRows(query: query)) { row in
            GitBranchPickerRowView(row: row, selected: keyboardSelection.selectedID == row.id) {
              activate(row)
            } activateSecondary: {
              run(row.secondaryRequest)
            }
          }
          if pendingActionID == nil, let create = model.createRequest(query: query) {
            Button("New Branch “\(query)”") { run(create) }
              .buttonStyle(GitPanelButtonStyle())
              .font(AppChromeStyle.bodyFont(size: 12))
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(8)
          }
        }
        .padding(6)
      }
      .frame(
        maxHeight: GitBranchPickerLayout.maximumListHeight(
          availableHeight: NSScreen.main?.visibleFrame.height ?? 600
        )
      )

      Divider()
      TextField("Search branches", text: $query)
        .textFieldStyle(.plain)
        .font(AppChromeStyle.bodyFont(size: 12))
        .focused($searchFocused)
        .padding(AppChromeStyle.innerPadding)
        .accessibilityLabel("Search branches")
        .onSubmit { runSelected() }
        .onKeyPress(.escape) {
          close()
          return .handled
        }
        .onKeyPress(.upArrow) {
          moveSelection(by: -1)
          return .handled
        }
        .onKeyPress(.downArrow) {
          moveSelection(by: 1)
          return .handled
        }
    }
    .frame(width: 300)
    .background(
      GitBranchPickerWindowResolver(reference: resolvedWindow)
    )
    .onAppear {
      reconcileSelection()
      searchFocused = true
    }
    .onChange(of: query) { _, _ in
      reconcileSelection()
    }
    .onChange(of: model.rows) { _, _ in
      reconcileSelection()
    }
    .onChange(of: model.identity) { _, identity in
      if identity != nil && identity != session.identity {
        close()
      } else if identity == nil && !retainsUnavailableSession {
        close()
      }
    }
    .onChange(of: model.state) { _, _ in
      if model.identity == nil && !retainsUnavailableSession {
        close()
      }
    }
    .onDisappear {
      deferredPresentation.pickerDidDisappear()
    }
  }

  private func runSelected() {
    let rows = model.filteredRows(query: query)
    if let selectedID = keyboardSelection.selectedID,
      let row = rows.first(where: { $0.id == selectedID })
    {
      activate(row)
    } else {
      run(model.createRequest(query: query))
    }
  }

  private func activate(_ row: GitBranchPickerRow) {
    switch row.primaryActivation {
    case .closePicker:
      close()
    case .dispatch(let request):
      run(request)
    case .unavailable:
      break
    }
  }

  private func refreshBranches() {
    guard
      let request = model.refreshRequest,
      model.identity == session.identity
    else {
      return
    }
    feedback = nil
    dispatch(request, session.context, session.focusOrigin) { result in
      guard model.identity == session.identity else {
        close()
        return
      }
      feedback =
        GitBranchPickerCompletionResolution.resolve(
          request: request,
          result: result
        ).feedback
    }
  }

  private func moveSelection(by offset: Int) {
    keyboardSelection.move(by: offset, rows: model.filteredRows(query: query))
  }

  private func reconcileSelection() {
    keyboardSelection.reconcile(rows: model.filteredRows(query: query))
  }

  private func run(_ request: ActionRequest?) {
    guard
      let request,
      pendingActionID == nil,
      model.identity == session.identity
    else {
      if model.identity != session.identity && !retainsUnavailableSession {
        close()
      }
      return
    }
    feedback = nil
    if isPresentationAction(request.id) {
      deferredPresentation.schedule(
        request: request,
        session: session,
        pickerWindow: resolvedWindow.window,
        dispatch: dispatch,
        close: close
      )
      return
    }
    pendingActionID = request.id
    let closesImmediately = GitBranchPickerCompletionResolution.closesImmediately(request)
    dispatch(request, session.context, session.focusOrigin) { result in
      pendingActionID = nil
      guard !closesImmediately else { return }
      guard model.identity == session.identity else {
        close()
        return
      }
      let resolution = GitBranchPickerCompletionResolution.resolve(
        request: request,
        result: result
      )
      feedback = resolution.feedback
      if resolution.closesPicker {
        close()
      }
    }
    if closesImmediately {
      close()
    }
  }

  /// Actions that move the keyboard elsewhere, so the popover closes first.
  private func isPresentationAction(_ actionID: ActionID) -> Bool {
    actionID == ActionID(GitBranchActionID.openRenameCurrentBranchModal.rawValue)
      || actionID == ActionID(GitBranchActionID.openCheckoutRemoteBranchModal.rawValue)
      || actionID == "terminal.new_pane" || actionID == "ssh.connect_profile"
  }

  private var retainsUnavailableSession: Bool {
    guard model.identity == nil else { return false }
    return model.state == .repositoryUnavailable || model.state == .remoteUnavailable
  }

}

private struct GitBranchPickerRowView: View {
  let row: GitBranchPickerRow
  let selected: Bool
  let activate: () -> Void
  let activateSecondary: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: row.iconName).frame(width: 14)
      Text(row.title).lineLimit(1)
      Spacer(minLength: 0)
      if let request = row.secondaryRequest {
        IbudoMenuButton(items: {
          [.action(title: secondaryTitle(request), action: activateSecondary)]
        }) {
          Image(systemName: "ellipsis")
        }
        .modifier(GitPanelActionCursor())
      }
    }
    .font(AppChromeStyle.bodyFont(size: 12))
    .padding(7)
    .background(selected ? AppChromeStyle.selectedTabFill : Color.clear)
    .contentShape(Rectangle())
    .onTapGesture(perform: activate)
    .modifier(GitPanelActionCursor())
    .help(row.helpText ?? "")
    .accessibilityLabel(row.accessibilityLabel)
  }

  private func secondaryTitle(_ request: ActionRequest) -> String {
    switch request.id.rawValue {
    case GitBranchActionID.openRenameCurrentBranchModal.rawValue:
      "Rename"
    case GitBranchActionID.openCheckoutRemoteBranchModal.rawValue:
      "Check Out as Local Branch"
    case GitBranchActionID.deleteBranch.rawValue:
      "Delete"
    default:
      request.id.rawValue
    }
  }
}
