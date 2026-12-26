import IbudoCommands
import IbudoCore
import SwiftUI

/// Where a row leaves room for its bars.
struct GitPanelPullRequestBarsAnchor: PreferenceKey {
  static let defaultValue: Anchor<CGRect>? = nil

  static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
    value = value ?? nextValue()
  }
}

/// The three bars of an open pull request and the one popover that explains them.
struct GitPanelPullRequestBarGroup: View {
  let row: GitPanelPullRequestRow
  let model: GitPanelPullRequestModel
  let popovers: GitPanelPullRequestPopovers
  let workspaceTabID: WorkspaceTabID?
  let dispatch: (ActionRequest) -> ActionDispatchResult

  var body: some View {
    let openTab = popovers.selection.flatMap { $0.id == row.id ? $0.tab : nil }
    let arrowEdge = popovers.arrowEdge
    HStack(spacing: 0) {
      ForEach(Array(zip(GitPanelPullRequestTab.allCases, row.bars)), id: \.0) { tab, bar in
        GitPanelPullRequestBarButton(
          bar: bar, isOpen: openTab == tab,
          press: { popovers.pin(tab, of: row.id) },
          hover: { popovers.hover(tab, of: row.id, isInside: $0) }
        )
        .accessibilityIdentifier("github-pull-request-row-\(row.id.number)-bar-\(tab.title)")
      }
    }
    // AppKit swallows a click on a popover's anchor, so the anchor is a strip beside the bars.
    .overlay(alignment: arrowEdge == .top ? .top : .bottom) {
      Color.clear
        .frame(height: 1)
        .allowsHitTesting(false)
        .popover(
          isPresented: Binding(
            get: { popovers.selection?.id == row.id },
            set: { if !$0 { popovers.close(row.id) } }),
          arrowEdge: arrowEdge
        ) {
          GitPanelPullRequestCard(
            row: row, model: model, popovers: popovers, workspaceTabID: workspaceTabID,
            dispatch: dispatch
          )
          // A hover popover closes when the pointer leaves. Dismissing it on the click that
          // pins it would close and reopen it.
          .interactiveDismissDisabled(popovers.selection?.isPinned == false)
        }
        .alignmentGuide(.top) { $0.height }
        .alignmentGuide(.bottom) { _ in 0 }
    }
    .onDisappear { popovers.close(row.id) }
  }
}

private struct GitPanelPullRequestBarButton: View {
  let bar: GitPanelPullRequestBar
  let isOpen: Bool
  let press: () -> Void
  let hover: (Bool) -> Void
  @State private var isHovered = false

  var body: some View {
    Button(action: press) {
      GitPanelPullRequestBarSlot(tone: bar.tone, isRinged: isOpen || isHovered)
        .contentShape(Rectangle())
    }
    .buttonStyle(GitPanelButtonStyle())
    .onHover {
      isHovered = $0
      hover($0)
    }
    .accessibilityLabel(bar.label)
  }
}

struct GitPanelPullRequestCard: View {
  let row: GitPanelPullRequestRow
  let model: GitPanelPullRequestModel
  let popovers: GitPanelPullRequestPopovers
  let workspaceTabID: WorkspaceTabID?
  let dispatch: (ActionRequest) -> ActionDispatchResult
  @Environment(\.gitPullRequestDetailProvider) private var provider
  @FocusState private var isFocused: Bool

  var body: some View {
    let isPinned = popovers.selection?.isPinned == true
    let tab = popovers.selection?.tab ?? .checks
    let answer = popovers.details.answer(for: row)
    let isLoading = popovers.details.isLoading(row)
    let page = GitPanelPullRequestPage(tab, row: row, answer: answer, isLoading: isLoading)
    VStack(alignment: .leading, spacing: 0) {
      tabs(selected: tab)
      ViewThatFits(in: .vertical) {
        lines(page).fixedSize(horizontal: false, vertical: true)
        ScrollView { lines(page) }
      }
      .frame(maxHeight: IbudoTheme.scaled(240))
      .fixedSize(horizontal: false, vertical: true)
      if let footer = page.footer {
        SeparatorLine(axis: .horizontal)
        Text(footer)
          .font(AppChromeStyle.bodyFont(size: 10))
          .foregroundStyle(AppChromeStyle.tertiaryText)
          .padding(.top, 8)
          .transition(.opacity)
      }
    }
    .font(AppChromeStyle.bodyFont(size: 10.5))
    .foregroundStyle(AppChromeStyle.primaryText)
    .padding(.horizontal, 12)
    .padding(.top, 11)
    .padding(.bottom, 9)
    .frame(width: IbudoTheme.scaled(258), alignment: .leading)
    .chromeAnimation(value: answer)
    .chromeAnimation(value: isLoading)
    .contentShape(Rectangle())
    // A clicked popover takes the keyboard so Escape closes it. A hovered one leaves it alone.
    .focusable(isPinned)
    .focusEffectDisabled()
    .focused($isFocused)
    .onKeyPress(.escape) {
      popovers.close(row.id)
      return .handled
    }
    .onChange(of: isPinned, initial: true) { isFocused = isPinned }
    .onHover { popovers.hoverCard($0) }
    .onDisappear { popovers.cardDisappeared() }
    // Runs on every open, and again when the row's checks or reviews change.
    .task(id: row.statusFacts) { await read() }
  }

  private func read() async {
    guard let repositoryID = model.repositoryID else { return }
    let load = provider.load
    let id = row.id
    guard await popovers.details.read(row, load: { await load(repositoryID, id) }),
      popovers.details.showsOutOfDate(row),
      let request = model.loadOnOpenRequest
    else { return }
    _ = dispatch(request)
  }

  private func tabs(selected: GitPanelPullRequestTab) -> some View {
    HStack(spacing: 5) {
      ForEach(Array(zip(GitPanelPullRequestTab.allCases, row.bars)), id: \.0) { tab, bar in
        Button {
          popovers.select(tab)
        } label: {
          VStack(spacing: 5) {
            GitPanelPullRequestBarShape(tone: bar.tone)
              .frame(height: IbudoTheme.scaled(4))
            Text(tab.title)
              .font(
                AppChromeStyle.bodyFont(size: 10, weight: tab == selected ? .semibold : .regular))
          }
          .frame(maxWidth: .infinity)
          .padding(.vertical, 2)
          .contentShape(Rectangle())
        }
        .buttonStyle(GitPanelButtonStyle())
        .foregroundStyle(tab == selected ? AppChromeStyle.primaryText : AppChromeStyle.tertiaryText)
        .onHover { if $0 { popovers.select(tab) } }
        .accessibilityLabel(bar.label)
        .accessibilityAddTraits(tab == selected ? .isSelected : [])
      }
    }
  }

  private func lines(_ page: GitPanelPullRequestPage) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      ForEach(Array(page.lines.enumerated()), id: \.offset) { _, line in
        lineView(line)
      }
    }
    .padding(.top, 10)
    .padding(.bottom, 9)
    .frame(maxWidth: .infinity, minHeight: IbudoTheme.scaled(58), alignment: .topLeading)
  }

  @ViewBuilder
  private func lineView(_ line: GitPanelPullRequestLine) -> some View {
    switch line {
    case .check(let name, let outcome, let note, let url, let awaitsLink):
      HStack(spacing: 7) {
        GitPanelPullRequestCheckMark(outcome: outcome)
        Text(name).lineLimit(1).help(name)
        Spacer(minLength: 0)
        if let note {
          Text(note).foregroundStyle(AppChromeStyle.tertiaryText).fixedSize()
        }
        if let url {
          Button("Open") {
            if let workspaceTabID { provider.openCheckLink(url, workspaceTabID) }
          }
          .buttonStyle(GitPanelButtonStyle())
          .foregroundStyle(IbudoTheme.accent)
          .fixedSize()
          .accessibilityLabel("Open \(name)")
          .transition(.opacity)
        } else if awaitsLink {
          ProgressView().controlSize(.mini).transition(.opacity)
        }
      }
    case .loading(let text):
      HStack(spacing: 7) {
        ProgressView().controlSize(.mini).frame(width: IbudoTheme.scaled(14))
        Text(text).foregroundStyle(AppChromeStyle.tertiaryText)
      }
      .accessibilityElement(children: .combine)
      .transition(.opacity)
    case .rest(let text, let isEverything):
      HStack(spacing: 7) {
        Image(systemName: "checkmark")
          .frame(width: IbudoTheme.scaled(12))
          .foregroundStyle(AppChromeStyle.tertiaryText)
          .accessibilityHidden(true)
        Text(text)
          .foregroundStyle(
            isEverything ? AppChromeStyle.primaryText : AppChromeStyle.tertiaryText)
      }
    case .message(let title, let detail, let action):
      HStack(spacing: 7) {
        VStack(alignment: .leading, spacing: 1) {
          Text(title)
          if let detail {
            Text(detail).foregroundStyle(AppChromeStyle.tertiaryText)
          }
        }
        .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        if let action { actionButton(action) }
      }
    case .person(let name, let avatarURL, let verdict, let requestsChanges, let age, let body):
      VStack(alignment: .leading, spacing: 4) {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
          GitAuthorAvatar(
            name: name,
            source: avatarURL.map { .image(host: row.summary.id.repositoryID.host, url: $0) },
            size: IbudoTheme.scaled(14)
          )
          .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
          Text("\(name) \(verdictText(verdict, requestsChanges: requestsChanges))")
            .fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 0)
          if let age {
            Text(age)
              .foregroundStyle(AppChromeStyle.tertiaryText)
              .fixedSize()
              .transition(.opacity)
          }
        }
        if let body {
          Text(body)
            .foregroundStyle(AppChromeStyle.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, IbudoTheme.scaled(14) + 7)
            .transition(.opacity)
        }
      }
    }
  }

  private func verdictText(_ verdict: String, requestsChanges: Bool) -> Text {
    Text(verdict)
      .foregroundStyle(requestsChanges ? IbudoTheme.error : AppChromeStyle.secondaryText)
  }

  private func actionButton(_ actionID: ActionID) -> some View {
    let title = actionID == "github.checkout_pull_request" ? "Checkout" : "Merge"
    return Button {
      popovers.close(row.id)
      if let request = model.request(for: row, actionID: actionID) { _ = dispatch(request) }
    } label: {
      Text(title)
        .font(AppChromeStyle.bodyFont(size: 10.5, weight: .semibold))
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
        .background(
          IbudoTheme.foreground.opacity(0.13), in: RoundedRectangle(cornerRadius: 5))
    }
    .buttonStyle(GitPanelButtonStyle())
    .fixedSize()
    .accessibilityIdentifier("github-pull-request-popover-\(title.lowercased())")
  }
}

private struct GitPanelPullRequestCheckMark: View {
  let outcome: GitHubCheck.Outcome

  var body: some View {
    Group {
      switch outcome {
      case .failed, .cancelled:
        Image(systemName: "xmark").foregroundStyle(IbudoTheme.error)
      case .running:
        Circle()
          .trim(from: 0, to: 0.75)
          .stroke(
            AppChromeStyle.secondaryText, style: StrokeStyle(lineWidth: 1.25, lineCap: .round)
          )
          .rotationEffect(.degrees(-90))
          .padding(1.5)
      }
    }
    .frame(width: IbudoTheme.scaled(12), height: IbudoTheme.scaled(12))
    .accessibilityLabel(
      outcome == .failed ? "Failed" : outcome == .cancelled ? "Cancelled" : "Running")
  }
}
