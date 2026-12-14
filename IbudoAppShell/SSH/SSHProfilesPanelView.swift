import IbudoCommands
import IbudoCore
import SwiftUI

public struct SSHProfilesPanelView: View {
  private let model: SSHProfilesPanelModel
  @Bindable private var state: SSHProfilesPanelState
  private let context: () -> ActionContextSnapshot
  private let dispatch:
    (ActionRequest, ActionContextSnapshot, ActionDispatchConfirmation) -> ActionDispatchResult
  private let dispatchAsync: SSHProfilesPanelAsyncActionDispatch
  private let refresh: () -> Void
  private let allowsViewerActions: Bool
  private let unavailableActions: Set<ActionID>
  @FocusState private var searchFocused: Bool

  public init(
    model: SSHProfilesPanelModel,
    state: SSHProfilesPanelState,
    context: @escaping () -> ActionContextSnapshot,
    dispatch:
      @escaping (
        ActionRequest,
        ActionContextSnapshot,
        ActionDispatchConfirmation
      ) -> ActionDispatchResult,
    dispatchAsync: @escaping SSHProfilesPanelAsyncActionDispatch = { _, _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Action dispatch unavailable",
          diagnosticCode: "dispatch_unavailable"
        )
      )
    },
    refresh: @escaping () -> Void,
    allowsViewerActions: Bool = true,
    unavailableActions: Set<ActionID> = []
  ) {
    self.model = model
    self.state = state
    self.context = context
    self.dispatch = dispatch
    self.dispatchAsync = dispatchAsync
    self.refresh = refresh
    self.allowsViewerActions = allowsViewerActions
    self.unavailableActions = unavailableActions
  }

  public var body: some View {
    VStack(spacing: 0) {
      toolbar
      if let failure = SSHProfilesPanelActionFailurePresentation(state: state) {
        SSHProfilesPanelActionFailure(
          presentation: failure,
          retry: failure.offersRetry
            ? {
              Task { try? await state.retryFailureAsync(context: context(), using: dispatchAsync) }
            }
            : nil,
          dismiss: state.dismissFailure
        )
      }
      if let message = state.credentialResultMessage, state.failureMessage == nil {
        SSHCredentialResultBanner(message: message)
      }
      content
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(AppChromeStyle.regionSunkenFill)
  }

  private var toolbar: some View {
    VStack(spacing: 8) {
      HStack(spacing: 8) {
        Image(systemName: "lock.rectangle.stack")
          .foregroundStyle(AppChromeStyle.secondaryText)
        Text("SSH Profiles")
          .font(AppChromeStyle.titleFont(size: 13))
        Spacer(minLength: 0)
        if allowsViewerActions {
          toolbarButton("square.and.arrow.down", label: "Import") {
            perform(ActionRequest(id: "ssh.import_openssh_config"))
          }
        }
        toolbarButton("plus", label: "Create") {
          perform(ActionRequest(id: "ssh.open_create_profile_modal"))
        }
        .disabled(unavailableActions.contains("ssh.open_create_profile_modal"))
      }

      ZStack(alignment: .leading) {
        if state.query.isEmpty {
          Text("Search profiles")
            .font(AppChromeStyle.bodyFont(size: 12))
            .foregroundStyle(AppChromeStyle.tertiaryText)
            .allowsHitTesting(false)
        }

        TextField("", text: $state.query)
          .focused($searchFocused)
          .textFieldStyle(.plain)
          .font(AppChromeStyle.bodyFont(size: 12))
          .foregroundStyle(AppChromeStyle.primaryText)
          .accessibilityLabel("Search profiles")
      }
      .padding(.horizontal, 8)
      .frame(height: AppChromeStyle.controlHeight)
      .background(AppChromeStyle.disabledControlFill)
      .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))

      filters
    }
    .padding(.horizontal, AppChromeStyle.innerPadding)
    .padding(.vertical, 8)
    .overlay(alignment: .bottom) { SeparatorLine(axis: .horizontal) }
  }

  private var filters: some View {
    HStack(spacing: 8) {
      HStack(spacing: 8) {
        Button {
          state.favoritesOnly.toggle()
        } label: {
          Image(systemName: state.favoritesOnly ? "star.fill" : "star")
            .frame(width: 16, height: 16)
        }
        .buttonStyle(.plain)
        .foregroundStyle(
          state.favoritesOnly ? IbudoTheme.accent : AppChromeStyle.secondaryText
        )
        .help("Favorites")
        .accessibilityLabel("Favorites")
        .accessibilityValue(state.favoritesOnly ? "On" : "Off")

        if !model.availableTags.isEmpty {
          ScrollView(.horizontal) {
            HStack(spacing: 6) {
              ForEach(model.availableTags, id: \.self) { tag in
                tagButton(tag)
              }
            }
          }
          .scrollIndicators(.hidden)
          .frame(maxWidth: .infinity)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      if hasActiveFilters {
        Button(action: state.clearFilters) {
          Image(systemName: "xmark")
            .frame(width: 16, height: 16)
        }
        .buttonStyle(.plain)
        .foregroundStyle(AppChromeStyle.secondaryText)
        .help("Clear filters")
        .accessibilityLabel("Clear search and filters")
      }
    }
    .font(AppChromeStyle.bodyFont(size: 11))
  }

  private var hasActiveFilters: Bool {
    !state.query.isEmpty || state.favoritesOnly || !state.selectedTags.isEmpty
  }

  private func tagButton(_ tag: String) -> some View {
    let selected = state.selectedTags.contains(tag)
    return Button {
      if selected {
        state.selectedTags.remove(tag)
      } else {
        state.selectedTags.insert(tag)
      }
    } label: {
      Text(tag)
        .lineLimit(1)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .foregroundStyle(
          selected ? AppChromeStyle.selectedText : AppChromeStyle.secondaryText
        )
        .background(selected ? AppChromeStyle.selectedTabFill : AppChromeStyle.disabledControlFill)
        .clipShape(Capsule())
    }
    .buttonStyle(.plain)
    .accessibilityValue(selected ? "Selected" : "Not selected")
  }

  @ViewBuilder
  private var content: some View {
    switch model.content {
    case .loading:
      SSHProfilesPanelMessage(title: "Loading profiles", showsProgress: true)
        .transition(ChromeMotion.fade)
    case .refreshFailed(let hasLastSafeRows):
      VStack(spacing: 0) {
        SSHProfilesPanelFailure(refresh: refresh)
        if hasLastSafeRows { rows }
      }
      .transition(ChromeMotion.fade)
    case .empty:
      SSHProfilesPanelEmpty(
        create: unavailableActions.contains("ssh.open_create_profile_modal")
          ? nil : { perform(ActionRequest(id: "ssh.open_create_profile_modal")) },
        importProfiles: allowsViewerActions
          ? { perform(ActionRequest(id: "ssh.import_openssh_config")) } : nil
      )
      .transition(ChromeMotion.fade)
    case .noResults:
      SSHProfilesPanelNoResults(clear: state.clearFilters)
        .transition(ChromeMotion.fade)
    case .rows:
      rows.transition(ChromeMotion.fade)
    }
  }

  private var rows: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        ForEach(model.filteredProjection?.validRows ?? [], id: \.profile.id) { row in
          SSHProfilePanelRow(
            row: row,
            selected: state.selectedProfileID == row.profile.id,
            select: { state.selectedProfileID = row.profile.id },
            connect: { request in
              // A button click keeps the search field editing; the new terminal must get the keyboard.
              guard !state.mutationPending else { return }
              searchFocused = false
              performAsync(request)
            },
            perform: perform,
            allowsViewerActions: allowsViewerActions,
            unavailableActions: unavailableActions
          )
        }

        if let invalidRows = model.filteredProjection?.invalidRows, !invalidRows.isEmpty {
          SSHInvalidProfilesSection(
            rows: invalidRows, allowsViewerActions: allowsViewerActions,
            perform: { request in perform(request) })
        }
      }
    }
  }

  private func toolbarButton(
    _ symbol: String,
    label: String,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .imageScale(.medium)
        .padding(3)
    }
    .buttonStyle(.plain)
    .help(label)
    .accessibilityLabel(label)
    .pointingHandCursor()
  }

  private func perform(_ request: ActionRequest) {
    performAsync(request)
  }

  private func performAsync(_ request: ActionRequest) {
    Task { @MainActor in
      try? await state.dispatchAsync(request, context: context(), using: dispatchAsync)
    }
  }

  private static func relativeFormatter(_ style: RelativeDateTimeFormatter.DateTimeStyle)
    -> RelativeDateTimeFormatter
  {
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .abbreviated
    formatter.dateTimeStyle = style
    return formatter
  }

  // Formatters are costly to build and every row asks on each timeline tick.
  private static let namedRelativeFormatter = relativeFormatter(.named)
  private static let numericRelativeFormatter = relativeFormatter(.numeric)

  static func lastOpenedText(at lastLaunchAttemptAt: Date, now: Date) -> String {
    let date = min(lastLaunchAttemptAt, now)
    // Numeric formatting displays zero seconds as a future time.
    let formatter =
      now.timeIntervalSince(date) < 1 ? namedRelativeFormatter : numericRelativeFormatter
    return formatter.localizedString(for: date, relativeTo: now)
  }
}

private struct SSHProfilePanelRow: View {
  let row: SSHProfilesPanelValidRow
  let selected: Bool
  let select: () -> Void
  let connect: (ActionRequest) -> Void
  let perform: (ActionRequest) -> Void
  let allowsViewerActions: Bool
  let unavailableActions: Set<ActionID>

  var body: some View {
    let credentialPresentation = SSHCredentialProfileRowPresentation(profile: row.profile)
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 7) {
        Button {
          perform(
            SSHProfilesPanelActionRequests.favorite(
              row.profile,
              isFavorite: !row.profile.isFavorite
            ))
        } label: {
          Image(systemName: row.profile.isFavorite ? "star.fill" : "star")
        }
        .buttonStyle(.plain)
        .accessibilityLabel(row.profile.isFavorite ? "Remove favorite" : "Add favorite")
        .disabled(unavailableActions.contains("ssh.set_profile_favorite"))

        Button(action: select) {
          Text(row.profile.displayName)
            .font(AppChromeStyle.labelFont(size: 12, weight: .semibold))
            .foregroundStyle(AppChromeStyle.primaryText)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)

        IbudoMenuButton(items: {
          var items: [IbudoMenuItem] = [
            .action(title: "Edit", isEnabled: !unavailableActions.contains("ssh.edit_profile")) {
              perform(SSHProfilesPanelActionRequests.edit(row.profile.id))
            },
            .action(
              title: "Duplicate",
              isEnabled: !unavailableActions.contains("ssh.duplicate_profile")
            ) {
              perform(SSHProfilesPanelActionRequests.duplicate(row.profile))
            },
          ]
          if allowsViewerActions {
            for action in credentialPresentation.deleteActions {
              items.append(.action(title: action.title) { perform(action.request) })
            }
          }
          items.append(.separator)
          items.append(
            .action(
              title: "Delete",
              isEnabled: !unavailableActions.contains("ssh.delete_profile")
                && (allowsViewerActions || row.profile.credentialLinks.isEmpty)
            ) {
              perform(SSHProfilesPanelActionRequests.delete(row.profile))
            })
          return items
        }) {
          Image(systemName: "ellipsis")
        }
      }

      Text(endpoint)
        .font(AppChromeStyle.bodyFont(size: 11))
        .foregroundStyle(AppChromeStyle.secondaryText)
        .lineLimit(1)

      if !row.profile.tags.isEmpty { tags }
      footer
    }
    .font(AppChromeStyle.bodyFont(size: 10))
    .foregroundStyle(AppChromeStyle.tertiaryText)
    .padding(.horizontal, AppChromeStyle.innerPadding)
    .padding(.vertical, 9)
    .background(selected ? AppChromeStyle.selectedFill : Color.clear)
    .overlay(alignment: .bottom) { SeparatorLine(axis: .horizontal) }
    .contentShape(Rectangle())
    .onTapGesture(perform: select)
  }

  private var endpoint: String {
    let host = row.profile.username.map { "\($0)@\(row.profile.address)" } ?? row.profile.address
    return row.profile.port.map { "\(host):\($0)" } ?? host
  }

  private var tags: some View {
    let presentation = SSHProfileTagsPresentation(tags: row.profile.tags)
    return HStack(spacing: 5) {
      ForEach(presentation.visibleChips) { chip in
        Text(chip.name)
          .padding(.horizontal, 5)
          .padding(.vertical, 2)
          .background(AppChromeStyle.disabledControlFill)
          .clipShape(Capsule())
          .help(chip.name)
      }
      if presentation.overflowCount > 0 {
        Text("+\(presentation.overflowCount)")
          .accessibilityLabel("\(presentation.overflowCount) additional tags")
          .accessibilityValue(presentation.accessibilityText)
          .help(presentation.accessibilityText)
      }
    }
  }

  private var footer: some View {
    HStack(spacing: 8) {
      if let lastLaunchAttemptAt = row.profile.lastLaunchAttemptAt {
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
          Label(
            SSHProfilesPanelView.lastOpenedText(at: lastLaunchAttemptAt, now: timeline.date),
            systemImage: "clock"
          )
        }
        Text("|")
          .accessibilityHidden(true)
      }

      Label("\(row.processCounts.totalCount)", systemImage: "desktopcomputer")
        .accessibilityLabel("Open panes")
        .accessibilityValue("\(row.processCounts.totalCount)")

      Spacer(minLength: 8)

      if !unavailableActions.contains("ssh.connect_profile") {
        Button {
          connect(SSHProfilesPanelActionRequests.connect(row.profile))
        } label: {
          Text("Connect").font(AppChromeStyle.bodyFont(size: 11))
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
      }
    }
  }
}

private struct SSHCredentialResultBanner: View {
  let message: String

  var body: some View {
    Text(message)
      .font(AppChromeStyle.bodyFont(size: 11))
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(AppChromeStyle.innerPadding)
      .background(AppChromeStyle.disabledControlFill)
  }
}

private struct SSHInvalidProfilesSection: View {
  let rows: [SSHProfilesPanelInvalidRow]
  let allowsViewerActions: Bool
  let perform: (ActionRequest) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("Needs attention")
        .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
        .foregroundStyle(AppChromeStyle.secondaryText)
        .padding(AppChromeStyle.innerPadding)

      ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
        HStack(alignment: .top, spacing: 8) {
          Image(systemName: "exclamationmark.triangle")
            .foregroundStyle(IbudoTheme.accent)
          VStack(alignment: .leading, spacing: 4) {
            Text("Invalid profile")
              .font(AppChromeStyle.labelFont(size: 12, weight: .semibold))
            Text(row.input.reasonCodes.map(\.rawValue).joined(separator: ", "))
              .font(AppChromeStyle.bodyFont(size: 10))
              .foregroundStyle(AppChromeStyle.tertiaryText)
              .lineLimit(2)
            processFacts(row.processCounts)
          }
          Spacer(minLength: 0)
          if allowsViewerActions, let profileID = row.input.profileID {
            Button {
              perform(SSHProfilesPanelActionRequests.edit(profileID))
            } label: {
              Text("Review").font(AppChromeStyle.bodyFont(size: 11))
            }
            .controlSize(.small)
          } else if allowsViewerActions {
            Button {
              perform(ActionRequest(id: "ssh.import_openssh_config"))
            } label: {
              Text("Re-import").font(AppChromeStyle.bodyFont(size: 11))
            }
            .controlSize(.small)
          }
        }
        .padding(.horizontal, AppChromeStyle.innerPadding)
        .padding(.vertical, 9)
        .overlay(alignment: .bottom) { SeparatorLine(axis: .horizontal) }
      }
    }
  }

  private func processFacts(_ counts: SSHProfileProcessCounts) -> some View {
    Text(
      counts.presentationFacts.map {
        $0.count == 0 ? $0.label : "\($0.label) \($0.count)"
      }.joined(separator: " · ")
    )
    .font(AppChromeStyle.bodyFont(size: 10))
    .foregroundStyle(AppChromeStyle.tertiaryText)
  }
}

private struct SSHProfilesPanelFailure: View {
  let refresh: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      Text("Profiles could not be refreshed.")
      Spacer(minLength: 0)
      Button(action: refresh) { Text("Retry").font(AppChromeStyle.bodyFont(size: 11)) }
    }
    .font(AppChromeStyle.bodyFont(size: 11))
    .padding(AppChromeStyle.innerPadding)
    .background(AppChromeStyle.disabledControlFill)
  }
}

struct SSHProfilesPanelActionFailurePresentation: Equatable {
  let message: String
  let offersRetry: Bool
  let retryRequiresConfirmation: Bool

  @MainActor
  init?(state: SSHProfilesPanelState) {
    guard state.editor == nil, let message = state.failureMessage else { return nil }
    self.message = message
    offersRetry = state.failedRequest != nil
    retryRequiresConfirmation = state.failedRequestNeedsConfirmation
  }

  var guidance: String {
    if retryRequiresConfirmation {
      return "Review and confirm the action again, or dismiss this message."
    }
    return offersRetry
      ? "Try the action again, or dismiss this message."
      : "Dismiss this message after reviewing the issue."
  }
}

private struct SSHProfilesPanelActionFailure: View {
  let presentation: SSHProfilesPanelActionFailurePresentation
  let retry: (() -> Void)?
  let dismiss: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(presentation.message)
      Text(presentation.guidance)
        .foregroundStyle(AppChromeStyle.tertiaryText)
      HStack(spacing: 8) {
        if let retry {
          Button(action: retry) { Text("Retry").font(AppChromeStyle.bodyFont(size: 11)) }
        }
        Button(action: dismiss) { Text("Dismiss").font(AppChromeStyle.bodyFont(size: 11)) }
      }
    }
    .font(AppChromeStyle.bodyFont(size: 11))
    .padding(AppChromeStyle.innerPadding)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(AppChromeStyle.disabledControlFill)
  }
}

private struct SSHProfilesPanelEmpty: View {
  let create: (() -> Void)?
  let importProfiles: (() -> Void)?

  var body: some View {
    VStack(spacing: 10) {
      Text("No SSH profiles")
      HStack {
        if let create { Button(action: create) { Text("Create").font(AppChromeStyle.bodyFont(size: 12)) } }
        if let importProfiles { Button(action: importProfiles) { Text("Import").font(AppChromeStyle.bodyFont(size: 12)) } }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

private struct SSHProfilesPanelNoResults: View {
  let clear: () -> Void

  var body: some View {
    VStack(spacing: 8) {
      Text("No matching profiles")
      Button(action: clear) { Text("Clear filters").font(AppChromeStyle.bodyFont(size: 12)) }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

private struct SSHProfilesPanelMessage: View {
  let title: String
  let showsProgress: Bool

  var body: some View {
    VStack(spacing: 8) {
      if showsProgress { ProgressView() }
      Text(title)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

extension View {
  func sshProfileConfirmationDialog(
    state: SSHProfilesPanelState,
    presentsForEditor: Bool,
    context: @escaping () -> ActionContextSnapshot,
    dispatch:
      @escaping (
        ActionRequest,
        ActionContextSnapshot,
        ActionDispatchConfirmation
      ) -> ActionDispatchResult,
    dispatchAsync: SSHProfilesPanelAsyncActionDispatch? = nil
  ) -> some View {
    modifier(
      SSHProfileConfirmationDialogModifier(
        state: state,
        presentsForEditor: presentsForEditor,
        context: context,
        dispatch: dispatch,
        dispatchAsync: dispatchAsync
      ))
  }
}

private struct SSHProfileConfirmationDialogModifier: ViewModifier {
  @Bindable var state: SSHProfilesPanelState
  let presentsForEditor: Bool
  let context: () -> ActionContextSnapshot
  let dispatch:
    (ActionRequest, ActionContextSnapshot, ActionDispatchConfirmation) -> ActionDispatchResult
  let dispatchAsync: SSHProfilesPanelAsyncActionDispatch?

  func body(content: Content) -> some View {
    content.confirmationDialog(
      state.pendingConfirmation?.prompt.title ?? "",
      isPresented: isPresented,
      titleVisibility: .visible,
      presenting: state.pendingConfirmation?.prompt
    ) { prompt in
      Button(
        state.confirmationActionTitle,
        role: prompt.destructive ? .destructive : nil
      ) {
        if let dispatchAsync {
          guard let captured = state.capturePendingConfirmationForAsyncDispatch() else { return }
          let capturedContext = context()
          Task { @MainActor in
            try? await state.confirmCapturedAsync(
              captured,
              context: capturedContext,
              using: dispatchAsync)
          }
        } else {
          state.confirmPending(context: context(), using: dispatch)
        }
      }
      .disabled(state.mutationPending)
      Button("Cancel", role: .cancel) {
        state.cancelConfirmation()
      }
    } message: { prompt in
      Text(prompt.message)
    }
  }

  private var isPresented: Binding<Bool> {
    Binding {
      state.pendingConfirmation != nil && (state.editor != nil) == presentsForEditor
    } set: { value in
      if !value { state.cancelConfirmation() }
    }
  }
}
