import IbudoCommands
import IbudoCore
import SwiftUI

struct GitPanelCommitBox: View {
  let model: GitPanelModel
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let updateCommitDraft: (String) -> Void
  @State private var showsOptions = false

  var body: some View {
    let draft = model.liveCommitDraft
    let isCommitEnabled = model.isLiveCommitEnabled
    let amendRequest = model.liveCommitRequest(for: "git.amend")
    VStack(alignment: .leading, spacing: 7) {
      ZStack(alignment: .topLeading) {
        if draft.isEmpty {
          Text("Message (staged changes only)")
            .font(AppChromeStyle.bodyFont(size: 11))
            .foregroundStyle(AppChromeStyle.tertiaryText)
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .allowsHitTesting(false)
        }

        TextField(
          "",
          text: Binding(
            get: { draft },
            set: { nextDraft in updateCommitDraft(nextDraft) }
          ),
          axis: .vertical
        )
        .textFieldStyle(.plain)
        .font(AppChromeStyle.bodyFont(size: 11))
        .foregroundStyle(AppChromeStyle.primaryText)
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .lineLimit(3...5)
        .accessibilityLabel("Commit message")
        .sidebarKeyboardTarget()
      }
      .frame(minHeight: 64, alignment: .topLeading)

      HStack(spacing: 7) {
        Spacer(minLength: 0)
        HStack(spacing: 0) {
          Button {
            if let request = model.liveCommitRequest(for: "git.commit") {
              _ = dispatch(request)
            }
          } label: {
            Text("Commit")
              .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
              .padding(.horizontal, 12)
              .frame(height: AppChromeStyle.controlHeight)
              .contentShape(Rectangle())
          }
          .foregroundStyle(
            isCommitEnabled ? AppChromeStyle.selectedText : AppChromeStyle.tertiaryText
          )
          .buttonStyle(GitPanelButtonStyle())
          .disabled(!isCommitEnabled)
          .accessibilityLabel("Commit")

          Rectangle()
            .fill(AppChromeStyle.selectedTabStroke)
            .frame(width: 1)

          GitPanelRemoteSyncButton(
            title: "", systemImageName: "chevron.down",
            help: "Commit options", accessibilityIdentifier: "git.commit.menu",
            accessibilityLabel: "Commit options", isEnabled: true
          ) {
            showsOptions.toggle()
          }
          .frame(width: 28, height: AppChromeStyle.controlHeight)
          .popover(isPresented: $showsOptions, arrowEdge: .bottom) {
            GitPanelRemoteSyncButton(
              title: "Amend Last Commit",
              help: "Replace the last commit using the message above and staged changes.",
              accessibilityIdentifier: "git.commit.amend",
              accessibilityLabel: "Amend Last Commit",
              isEnabled: amendRequest != nil,
              focusesOnPresentation: true,
              cancelPicker: { showsOptions = false }
            ) {
              showsOptions = false
              if let request = model.liveCommitRequest(for: "git.amend") { _ = dispatch(request) }
            }
            .disabled(amendRequest == nil)
            .frame(width: 160, height: AppChromeStyle.controlHeight)
            .padding(6)
            .onKeyPress(.escape) { showsOptions = false; return .handled }
          }
        }
        .frame(height: AppChromeStyle.controlHeight)
        .background(
          isCommitEnabled
            ? AppChromeStyle.selectedTabFill : AppChromeStyle.disabledControlFill
        )
        .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))
        .overlay {
          RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius)
            .stroke(AppChromeStyle.selectedTabStroke, lineWidth: 1)
        }
      }
      .padding(8)
    }
    .background(AppChromeStyle.regionRaisedFill)
    .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))
  }
}
