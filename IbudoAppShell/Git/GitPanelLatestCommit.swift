import AppKit
import IbudoCore
import SwiftUI

struct GitPanelLatestCommit: View {
  let commit: GitHistoryEntry
  let openDiff: (() -> Void)?
  @State private var isPresented = false
  @State private var isFooterHovered = false
  @State private var isCardHovered = false
  @State private var hoverTask: Task<Void, Never>?

  var body: some View {
    Button {
      dismiss()
      openDiff?()
    } label: {
      Text(commit.subject)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
    .buttonStyle(GitPanelButtonStyle())
    .font(AppChromeStyle.bodyFont(size: 10))
    .foregroundStyle(AppChromeStyle.tertiaryText)
    .accessibilityLabel("Last commit: \(commit.subject)")
    .accessibilityHint("Open commit diff in a Changes pane")
    .accessibilityIdentifier("git-latest-commit")
    .onHover { hovering in
      isFooterHovered = hovering
      updatePresentation()
    }
    .popover(isPresented: $isPresented, arrowEdge: .bottom) {
      GitLatestCommitCard(commit: commit)
        .onHover { hovering in
          isCardHovered = hovering
          updatePresentation()
        }
        .onDisappear { isCardHovered = false }
    }
    .onChange(of: commit.hash) { dismiss() }
    .onDisappear { dismiss() }
  }

  private func updatePresentation() {
    hoverTask?.cancel()
    if isCardHovered { return }
    let shouldPresent = isFooterHovered
    hoverTask = Task { @MainActor in
      do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
      isPresented = shouldPresent
    }
  }

  private func dismiss() {
    hoverTask?.cancel()
    hoverTask = nil
    isPresented = false
    isFooterHovered = false
    isCardHovered = false
  }
}

private struct GitLatestCommitCard: View {
  let commit: GitHistoryEntry
  @State private var copiedHash = false

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Text(initials)
          .font(AppChromeStyle.labelFont(size: 10, weight: .semibold))
          .frame(width: 24, height: 24)
          .background(AppChromeStyle.selectedTabFill, in: Circle())
          .accessibilityHidden(true)
        Text(commit.authorName)
          .fontWeight(.semibold)
          .lineLimit(1)
        if let email = commit.authorEmail {
          Spacer(minLength: 12)
          Text(email)
            .foregroundStyle(AppChromeStyle.secondaryText)
            .lineLimit(1)
            .help(email)
        }
      }
      .textSelection(.enabled)

      SeparatorLine(axis: .horizontal)
      ViewThatFits(in: .vertical) {
        message.fixedSize(horizontal: false, vertical: true)
        ScrollView { message }
      }
      .frame(maxHeight: 240)
      .fixedSize(horizontal: false, vertical: true)
      SeparatorLine(axis: .horizontal)

      HStack {
        if let date = commit.authoredAt {
          Text(date, format: .dateTime.day().month(.abbreviated).year())
            .help(date.formatted(date: .complete, time: .complete))
        }
        Spacer(minLength: 12)
        Text(commit.shortHash ?? String(commit.hash.prefix(7)))
          .font(.system(size: 11, design: .monospaced))
          .textSelection(.enabled)
        Button {
          NSPasteboard.general.clearContents()
          copiedHash = NSPasteboard.general.setString(commit.hash, forType: .string)
        } label: {
          Image(systemName: copiedHash ? "checkmark" : "doc.on.doc")
            .frame(width: 20, height: 20)
        }
        .buttonStyle(GitPanelButtonStyle())
        .help(copiedHash ? "Copied commit hash" : "Copy commit hash")
        .accessibilityLabel(copiedHash ? "Copied commit hash" : "Copy commit hash")
        .accessibilityIdentifier("git-latest-commit-copy-hash")
      }
      .foregroundStyle(AppChromeStyle.secondaryText)
    }
    .font(AppChromeStyle.bodyFont(size: 12))
    .foregroundStyle(AppChromeStyle.primaryText)
    .padding(14)
    .frame(width: 480)
    .accessibilityIdentifier("git-latest-commit-details")
  }

  private var message: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(commit.subject)
      if let body = commit.body { Text(body) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .textSelection(.enabled)
  }

  private var initials: String {
    String(commit.authorName.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first))
      .uppercased()
  }
}
