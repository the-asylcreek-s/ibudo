import IbudoCore
import Observation
import SwiftUI

public struct GitHubMergePullRequestFormPresentation: Equatable, Sendable {
  public let targetTitle: String
  public let baseTitle: String
  public let headTitle: String
  public let allowedMethods: [GitHubMergeMethod]
  public let selectedMethod: GitHubMergeMethod?
  public let queueStatusTitle: String?
  public let isSubmissionEnabled: Bool
  public let canDeleteLocalHead: Bool
  public let canDeleteRemoteHead: Bool
  public let requiresSwitchForLocalDeletion: Bool
  public let switchTargets: [String]
  public let selectedSwitchTarget: String?
  /// Why the local branch cannot be deleted, shown under the disabled option.
  public let localDeletionNote: String?
  /// Why the base branch is not among the switch targets.
  public let switchNote: String?
  public let pullRequestNumber: Int?
  public let headShortSHA: String?
  /// Why GitHub would refuse the merge now; Merge stays disabled while any remain.
  public let blockers: [GitHubMergeBlocker]

  public init(
    targetTitle: String, baseTitle: String, headTitle: String,
    allowedMethods: [GitHubMergeMethod], selectedMethod: GitHubMergeMethod?,
    queueStatusTitle: String? = nil, isSubmissionEnabled: Bool = true,
    canDeleteLocalHead: Bool = false,
    canDeleteRemoteHead: Bool = false,
    requiresSwitchForLocalDeletion: Bool = false,
    switchTargets: [String] = [], selectedSwitchTarget: String? = nil,
    localDeletionNote: String? = nil, switchNote: String? = nil,
    pullRequestNumber: Int? = nil, headShortSHA: String? = nil,
    blockers: [GitHubMergeBlocker] = []
  ) {
    self.targetTitle = targetTitle
    self.baseTitle = baseTitle
    self.headTitle = headTitle
    self.allowedMethods = allowedMethods
    self.selectedMethod = selectedMethod
    self.queueStatusTitle = queueStatusTitle
    self.isSubmissionEnabled = isSubmissionEnabled
    self.canDeleteLocalHead = canDeleteLocalHead
    self.canDeleteRemoteHead = canDeleteRemoteHead
    self.requiresSwitchForLocalDeletion = requiresSwitchForLocalDeletion
    self.switchTargets = switchTargets
    self.selectedSwitchTarget = selectedSwitchTarget
    self.localDeletionNote = localDeletionNote
    self.switchNote = switchNote
    self.pullRequestNumber = pullRequestNumber
    self.headShortSHA = headShortSHA
    self.blockers = blockers
  }
}

public struct GitHubMergePullRequestFormValue: Equatable, Sendable {
  public let method: GitHubMergeMethod?
  public let deleteLocalHead: Bool
  public let deleteRemoteHead: Bool
  public let switchTarget: String?

  public init(
    method: GitHubMergeMethod?, deleteLocalHead: Bool,
    deleteRemoteHead: Bool, switchTarget: String?
  ) {
    self.method = method
    self.deleteLocalHead = deleteLocalHead
    self.deleteRemoteHead = deleteRemoteHead
    self.switchTarget = switchTarget
  }
}

public enum GitHubMergeStep: Hashable, Sendable {
  case merge
  case cleanup(GitHubCleanupStep)
  case refresh
}

public struct GitHubMergeStepRow: Equatable, Sendable {
  public enum Status: Equatable, Sendable {
    case pending
    case done(TimeInterval)
    case failed
  }

  public let step: GitHubMergeStep
  public let title: String
  public var status: Status
}

@MainActor
@Observable
public final class GitHubMergePullRequestFormState {
  public private(set) var presentation: GitHubMergePullRequestFormPresentation
  public var selectedMethod: GitHubMergeMethod?
  public var deleteLocalHead = false
  public var deleteRemoteHead = false
  public var switchesBranch = false
  public var switchTarget: String?
  public var feedback: String?
  public private(set) var resultTitle: String?
  public private(set) var resultDetails: String?
  public var isPending = false
  public var isTerminal = false
  public private(set) var isLoading: Bool
  public var locksOptions = false
  public var submitTitle: String
  /// The work a submitted merge runs, in the order the owner runs it. Empty before submission.
  public private(set) var steps: [GitHubMergeStepRow] = []
  /// The merge is on GitHub; the sheet stays open while cleanup and the refresh finish.
  public private(set) var isMerged = false
  /// A background re-read of GitHub is running; Merge waits for it.
  public var isRefreshing = false
  /// Asks the sheet's refresh loop to re-read GitHub now; Merge waits for that too.
  public var refreshRequested = false
  private var lastStepAt = Date()

  public init(
    presentation: GitHubMergePullRequestFormPresentation,
    isLoading: Bool = false
  ) {
    self.presentation = presentation
    self.isLoading = isLoading
    selectedMethod = presentation.selectedMethod
    switchTarget = presentation.selectedSwitchTarget
    submitTitle = presentation.queueStatusTitle == nil ? "Merge" : "Queue Merge"
  }

  public var value: GitHubMergePullRequestFormValue {
    GitHubMergePullRequestFormValue(
      method: selectedMethod,
      deleteLocalHead: deleteLocalHead,
      deleteRemoteHead: deleteRemoteHead,
      switchTarget: switchesBranch ? switchTarget : nil)
  }

  public var canDeleteLocalHead: Bool {
    presentation.canDeleteLocalHead
      && (!presentation.requiresSwitchForLocalDeletion || validSwitchTarget != nil)
  }

  public var canSubmit: Bool {
    guard resultDetails == nil, !isLoading, !isRefreshing, !refreshRequested,
      presentation.isSubmissionEnabled
    else {
      return false
    }
    if deleteLocalHead && !canDeleteLocalHead { return false }
    if deleteRemoteHead && !presentation.canDeleteRemoteHead { return false }
    if switchesBranch && validSwitchTarget == nil { return false }
    return true
  }

  public func reconcile() {
    if !canDeleteLocalHead {
      deleteLocalHead = false
    }
    if !presentation.canDeleteRemoteHead {
      deleteRemoteHead = false
    }
    if presentation.switchTargets.isEmpty {
      switchesBranch = false
    }
  }

  public func apply(_ presentation: GitHubMergePullRequestFormPresentation) {
    self.presentation = presentation
    selectedMethod = presentation.selectedMethod
    switchTarget = presentation.selectedSwitchTarget
    submitTitle = presentation.queueStatusTitle == nil ? "Merge" : "Queue Merge"
    isLoading = false
    feedback = nil
    reconcile()
  }

  /// Takes fresh GitHub facts while keeping the user's choices that still apply.
  public func refresh(_ presentation: GitHubMergePullRequestFormPresentation) {
    let method = selectedMethod
    let target = switchTarget
    // New blockers explain a refused merge better than its message does.
    if presentation.blockers != self.presentation.blockers { feedback = nil }
    self.presentation = presentation
    submitTitle = presentation.queueStatusTitle == nil ? "Merge" : "Queue Merge"
    selectedMethod =
      method.map(presentation.allowedMethods.contains) == true ? method : presentation.selectedMethod
    switchTarget =
      target.map(presentation.switchTargets.contains) == true
      ? target : presentation.selectedSwitchTarget
    reconcile()
  }

  public func failLoading(_ message: String) {
    isLoading = false
    isTerminal = true
    feedback = message
  }

  public func showResult(title: String, details: String) {
    resultTitle = title
    resultDetails = details
    feedback = nil
    isPending = false
    isTerminal = true
  }

  public func beginProgress(at date: Date = Date()) {
    lastStepAt = date
    isMerged = false
    var steps = [GitHubMergeStepRow(step: .merge, title: "Merge on GitHub", status: .pending)]
    if let target = value.switchTarget {
      steps.append(
        .init(
          step: .cleanup(.switchBranch), title: "Switch to \(target) and pull", status: .pending))
    }
    if deleteLocalHead {
      steps.append(
        .init(step: .cleanup(.deleteLocalHead), title: "Delete local branch", status: .pending))
    }
    if deleteRemoteHead {
      steps.append(
        .init(step: .cleanup(.deleteRemoteHead), title: "Delete branch on GitHub", status: .pending)
      )
    }
    steps.append(.init(step: .refresh, title: "Refresh pull request list", status: .pending))
    self.steps = steps
  }

  /// Steps finish in order, so each one's time runs from the end of the one before.
  public func finishStep(_ step: GitHubMergeStep, failed: Bool = false, at date: Date = Date()) {
    guard let index = steps.firstIndex(where: { $0.step == step }),
      steps[index].status == .pending
    else { return }
    steps[index].status = failed ? .failed : .done(date.timeIntervalSince(lastStepAt))
    lastStepAt = date
  }

  public func showMerged() {
    isMerged = true
  }

  /// A failed submission returns to the options so the user can retry.
  public func endProgress() {
    steps = []
    isMerged = false
  }

  public func isFinished(_ step: GitHubMergeStep) -> Bool {
    steps.contains { $0.step == step && $0.status != .pending }
  }

  public var hasPendingCleanup: Bool {
    steps.contains {
      if case .cleanup = $0.step { $0.status == .pending } else { false }
    }
  }

  private var validSwitchTarget: String? {
    guard switchesBranch, let switchTarget,
      presentation.switchTargets.contains(switchTarget)
    else { return nil }
    return switchTarget
  }
}

public struct GitHubMergePullRequestFormView: View {
  @Bindable private var state: GitHubMergePullRequestFormState
  private let changed: @MainActor () -> Void
  private let submit: @MainActor () -> Void
  private let cancel: @MainActor () -> Void

  public init(
    state: GitHubMergePullRequestFormState,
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
    .frame(width: 520)
    .fixedSize(horizontal: false, vertical: true)
    .background {
      WindowGlassBackground()
        .ignoresSafeArea()
    }
    .onChange(of: state.selectedMethod) { _, _ in changed() }
    .onChange(of: state.deleteLocalHead) { _, _ in changed() }
    .onChange(of: state.deleteRemoteHead) { _, _ in changed() }
    .onChange(of: state.switchesBranch) { _, _ in changed() }
    .onChange(of: state.switchTarget) { _, _ in changed() }
  }

  private var header: some View {
    HStack(alignment: .top, spacing: 8) {
      headerText
      if !state.isLoading, !showsProgress, state.resultDetails == nil,
        !state.presentation.blockers.isEmpty || (state.feedback != nil && !state.isTerminal)
      {
        refreshButton
      }
    }
    .padding(AppChromeStyle.innerPadding)
  }

  private var headerText: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(state.resultTitle ?? mergeTitle)
        .font(AppChromeStyle.titleFont(size: 14))
      if !showsProgress {
        Text(state.presentation.targetTitle)
          .font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(AppChromeStyle.secondaryText)
          .lineLimit(1)
      }
      HStack(spacing: 6) {
        BranchChip(name: state.presentation.baseTitle)
        Text("←")
        BranchChip(name: state.presentation.headTitle)
        if !showsProgress, let sha = state.presentation.headShortSHA {
          Text(sha).foregroundStyle(AppChromeStyle.tertiaryText)
        }
      }
      .font(AppChromeStyle.bodyFont(size: 11))
      .foregroundStyle(AppChromeStyle.secondaryText)
      .padding(.top, 3)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityIdentifier("github-merge-context")
  }

  private var refreshButton: some View {
    Button {
      state.refreshRequested = true
    } label: {
      Image(systemName: "arrow.clockwise")
        .symbolEffect(.rotate, isActive: state.isRefreshing)
        .frame(width: 20, height: 20)
    }
    .buttonStyle(GitPanelButtonStyle())
    .foregroundStyle(AppChromeStyle.secondaryText)
    .disabled(state.isRefreshing)
    .help("Check GitHub again")
    .accessibilityLabel("Check GitHub again")
    .accessibilityIdentifier("github-merge-refresh")
  }

  private var mergeTitle: String {
    guard let number = state.presentation.pullRequestNumber else {
      return showsProgress ? "Merging Pull Request…" : "Merge Pull Request"
    }
    return showsProgress ? "Merging #\(number)…" : "Merge #\(number)"
  }

  private var showsProgress: Bool {
    !state.steps.isEmpty && state.resultDetails == nil
  }

  private var stepList: some View {
    // Rows may still update after a refusal empties `steps`, so they must not index into it.
    let steps = state.steps
    let current = steps.firstIndex { $0.status == .pending }
    return VStack(alignment: .leading, spacing: 10) {
      ForEach(Array(steps.enumerated()), id: \.offset) { index, row in
        let isCurrent = index == current
        HStack(spacing: 8) {
          stepIcon(row.status, isCurrent: isCurrent)
            .frame(width: 11)
          Text(row.title)
            .foregroundStyle(
              row.status == .pending && !isCurrent
                ? AppChromeStyle.secondaryText : AppChromeStyle.primaryText)
          Spacer(minLength: 0)
          if case .done(let seconds) = row.status {
            Text(String(format: "%.1fs", seconds))
              .font(AppChromeStyle.bodyFont(size: 10.5))
              .foregroundStyle(AppChromeStyle.secondaryText)
          }
        }
        .font(AppChromeStyle.bodyFont(size: 11.5))
      }
    }
    .accessibilityIdentifier("github-merge-steps")
  }

  @ViewBuilder
  private func stepIcon(_ status: GitHubMergeStepRow.Status, isCurrent: Bool) -> some View {
    switch status {
    case .done: Text("✓").foregroundStyle(IbudoTheme.success)
    case .failed: Text("✕").foregroundStyle(IbudoTheme.error)
    case .pending where isCurrent: ProgressView().controlSize(.mini)
    case .pending: Text("○").foregroundStyle(AppChromeStyle.secondaryText)
    }
  }

  private var form: some View {
    VStack(alignment: .leading, spacing: 16) {
      if let resultDetails = state.resultDetails {
        ScrollView {
          Text(resultDetails)
            .font(AppChromeStyle.bodyFont(size: 12))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxHeight: 240)
        .accessibilityIdentifier("github-merge-result")
      } else if showsProgress {
        stepList
      } else {
        if !state.isLoading, !state.presentation.blockers.isEmpty {
          blockerList
          SeparatorLine(axis: .horizontal)
        }
        if state.isLoading {
          HStack(spacing: 8) {
            ProgressView()
              .controlSize(.small)
            Text("Loading merge options…")
              .font(AppChromeStyle.bodyFont(size: 12))
              .foregroundStyle(AppChromeStyle.secondaryText)
          }
          .accessibilityIdentifier("github-merge-loading")
        } else if state.presentation.allowedMethods.isEmpty {
          Text(state.presentation.queueStatusTitle ?? "Merge queue method is fixed.")
            .font(AppChromeStyle.bodyFont(size: 12))
            .foregroundStyle(AppChromeStyle.secondaryText)
            .accessibilityIdentifier("github-merge-queue-status")
        } else {
          HStack(spacing: 8) {
            Text("Method")
            IbudoPopUpButton(
              selection: $state.selectedMethod,
              options: state.presentation.allowedMethods.map { (Optional($0), $0.displayTitle) },
              fontSize: 12,
              accessibilityLabel: "Merge method",
              accessibilityIdentifier: "github-merge-method"
            )
            .fixedSize()
          }
        }

        Toggle("Delete branch on GitHub", isOn: $state.deleteRemoteHead)
          .disabled(
            state.isPending || state.locksOptions
              || !state.presentation.canDeleteRemoteHead
          )
          .accessibilityIdentifier("github-merge-delete-remote")

        VStack(alignment: .leading, spacing: 2) {
          Toggle("Delete local branch", isOn: $state.deleteLocalHead)
            .disabled(state.isPending || state.locksOptions || !state.canDeleteLocalHead)
            .accessibilityIdentifier("github-merge-delete-local")
          if let note = localDeletionNote {
            Text(note)
              .font(AppChromeStyle.bodyFont(size: 11))
              .foregroundStyle(AppChromeStyle.secondaryText)
              .padding(.leading, 20)
              .accessibilityIdentifier("github-merge-delete-local-note")
          }
        }

        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 6) {
            Toggle("Then switch to", isOn: $state.switchesBranch)
              .disabled(
                state.isPending || state.locksOptions
                  || state.presentation.switchTargets.isEmpty
              )
              .accessibilityIdentifier("github-merge-switch")

            IbudoPopUpButton(
              selection: $state.switchTarget,
              options: switchTargetOptions,
              fontSize: 12,
              accessibilityLabel: "Switch target",
              accessibilityIdentifier: "github-merge-switch-target"
            )
            .fixedSize()
            .disabled(state.isPending || state.locksOptions || !state.switchesBranch)
            Text("and pull")
              .foregroundStyle(
                state.presentation.switchTargets.isEmpty
                  ? AppChromeStyle.tertiaryText
                  : state.switchesBranch ? AppChromeStyle.primaryText : AppChromeStyle.secondaryText)
          }
          if let note = state.presentation.switchNote {
            Text(note)
              .font(AppChromeStyle.bodyFont(size: 11))
              .foregroundStyle(AppChromeStyle.secondaryText)
              .padding(.leading, 20)
              .accessibilityIdentifier("github-merge-switch-note")
          }
        }
      }
    }
    .font(AppChromeStyle.bodyFont(size: 12))
    .toggleStyle(.checkbox)
    .padding(AppChromeStyle.innerPadding)
    .frame(maxWidth: .infinity, alignment: .topLeading)
  }

  private var blockerList: some View {
    VStack(alignment: .leading, spacing: 6) {
      ForEach(Array(state.presentation.blockers.enumerated()), id: \.offset) { _, blocker in
        let text = blockerText(blocker)
        HStack(spacing: 8) {
          Text(blocker.isWaiting ? "○" : "✕")
            .foregroundStyle(blocker.isWaiting ? IbudoTheme.warning : IbudoTheme.error)
            .frame(width: 11)
          Text(text.title)
          Spacer(minLength: 0)
          if let detail = text.detail {
            Text(detail)
              .font(AppChromeStyle.bodyFont(size: 10.5))
              .foregroundStyle(AppChromeStyle.secondaryText)
          }
        }
      }
    }
    .font(AppChromeStyle.bodyFont(size: 11.5))
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("github-merge-blockers")
  }

  private func blockerText(_ blocker: GitHubMergeBlocker) -> (title: String, detail: String?) {
    let base = state.presentation.baseTitle
    switch blocker {
    case .draft: return ("Draft pull request", nil)
    case .conflicts: return ("Conflicts with \(base)", nil)
    case .checkingMergeability: return ("GitHub is checking mergeability", nil)
    case .reviewRequired: return ("Needs an approving review", "required by \(base)")
    case .changesRequested: return ("Changes requested", nil)
    case .checksRunning(let done, let total): return ("Checks running", "\(done) of \(total) done")
    case .checksFailing(let failed, let total):
      return ("Checks failing", "\(failed) of \(total) failed")
    case .behind: return ("Behind \(base)", "update the branch first")
    case .blockedByRules: return ("Blocked by \(base)'s rules", nil)
    }
  }

  private var localDeletionNote: String? {
    if let note = state.presentation.localDeletionNote { return note }
    if state.presentation.requiresSwitchForLocalDeletion && !state.canDeleteLocalHead {
      return "Checked out here; switch branches to delete it"
    }
    return nil
  }

  private var switchTargetOptions: [(value: String?, title: String)] {
    let targets = state.presentation.switchTargets.map { (value: Optional($0), title: $0) }
    if targets.isEmpty { return [(nil, state.presentation.baseTitle)] }
    return state.switchTarget == nil ? [(nil, "Choose a branch")] + targets : targets
  }

  @ViewBuilder
  private var footer: some View {
    if showsProgress {
      progressFooter
    } else {
      optionsFooter
    }
  }

  private var progressFooter: some View {
    HStack(spacing: 10) {
      if state.isMerged {
        Text("Merged. You can close this.")
          .font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(AppChromeStyle.secondaryText)
      }
      Spacer(minLength: 0)
      Button(action: cancel) { Text("Close").font(AppChromeStyle.bodyFont(size: 12)) }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.cancelAction)
        .disabled(!state.isMerged)
        .accessibilityIdentifier("github-modal-cancel")
    }
    .font(AppChromeStyle.bodyFont(size: 12))
    .padding(AppChromeStyle.innerPadding)
  }

  private var optionsFooter: some View {
    HStack(spacing: 10) {
      if let feedback = state.feedback {
        Text(feedback)
          .font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(IbudoTheme.error)
          .lineLimit(2)
          .accessibilityIdentifier("github-merge-feedback")
      }

      Spacer(minLength: 0)

      Button(action: cancel) {
        Text(state.resultDetails == nil ? "Cancel" : "Close")
          .font(AppChromeStyle.bodyFont(size: 12))
      }
      .keyboardShortcut(.cancelAction)
      .disabled(state.isPending)
      .accessibilityIdentifier("github-modal-cancel")

      if state.resultDetails == nil {
        Button(action: submit) { Text(state.submitTitle).font(AppChromeStyle.bodyFont(size: 12)) }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
          .disabled(state.isPending || state.isTerminal || !state.canSubmit)
          .accessibilityIdentifier("github-merge-submit")
      }
    }
    .font(AppChromeStyle.bodyFont(size: 12))
    .padding(AppChromeStyle.innerPadding)
  }
}

private struct BranchChip: View {
  let name: String

  var body: some View {
    Text(name)
      .lineLimit(1)
      .truncationMode(.middle)
      .padding(.horizontal, 6)
      .padding(.vertical, 1)
      .background(AppChromeStyle.chipFill, in: RoundedRectangle(cornerRadius: 5))
  }
}

extension GitHubMergeMethod {
  fileprivate var displayTitle: String {
    switch self {
    case .mergeCommit: "Merge commit"
    case .squash: "Squash"
    case .rebase: "Rebase"
    }
  }
}
