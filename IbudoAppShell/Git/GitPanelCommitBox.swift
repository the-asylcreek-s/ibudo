import IbudoCommands
import IbudoCore
import SwiftUI

struct GitPanelCommitBox: View {
  let model: GitPanelModel
  let dispatch: (ActionRequest) -> ActionDispatchResult
  let updateCommitDraft: (String) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      ZStack(alignment: .topLeading) {
        if model.commitDraft.isEmpty {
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
            get: { model.commitDraft },
            set: { draft in updateCommitDraft(draft) }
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
      }
      .frame(minHeight: 64, alignment: .topLeading)

      HStack(spacing: 7) {
        Spacer(minLength: 0)
        HStack(spacing: 0) {
          Button {
            if let request = model.request(for: "git.commit") {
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
            model.isCommitEnabled ? AppChromeStyle.selectedText : AppChromeStyle.tertiaryText
          )
          .buttonStyle(.plain)
          .disabled(!model.isCommitEnabled)
          .accessibilityLabel("Commit")
          .pointingHandCursor()

          Rectangle()
            .fill(AppChromeStyle.selectedTabStroke)
            .frame(width: 1)

          Menu {
            Button("Amend Last Commit") {
              if let request = model.request(for: "git.amend") { _ = dispatch(request) }
            }
            .disabled(model.request(for: "git.amend") == nil)
          } label: {
            Image(systemName: "chevron.down")
              .font(AppChromeStyle.labelFont(size: 10, weight: .semibold))
          }
          .menuStyle(.borderlessButton)
          .menuIndicator(.hidden)
          .frame(width: 28, height: AppChromeStyle.controlHeight)
          .accessibilityLabel("Commit options")
          .help("Amend replaces the last commit using the message above and staged changes.")
        }
        .frame(height: AppChromeStyle.controlHeight)
        .background(
          model.isCommitEnabled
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
