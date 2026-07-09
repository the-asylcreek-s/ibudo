import IbudoCommands
import IbudoCore
import SwiftUI

struct GitPanelView: View {
  let model: GitPanelModel
  let dispatch: (ActionRequest) -> ActionDispatchResult

  var body: some View {
    VStack(spacing: 0) {
      GitPanelToolbar(title: model.title)

      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          GitPanelStatus(title: model.statusTitle, detail: model.statusDetail)

          if !model.rows.isEmpty {
            VStack(spacing: 0) {
              ForEach(model.rows) { row in
                GitPanelInfoRow(row: row)
              }
            }
          }

          if let actionTitle = model.primaryActionTitle,
            let request = model.openChangesRequest()
          {
            Button {
              _ = dispatch(request)
            } label: {
              HStack(spacing: 7) {
                Image(systemName: "doc.text.magnifyingglass")
                Text(actionTitle)
                  .lineLimit(1)
                Spacer(minLength: 0)
              }
              .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
              .foregroundStyle(AppChromeStyle.selectedText)
              .padding(.horizontal, 9)
              .frame(height: AppChromeStyle.controlHeight)
              .frame(maxWidth: .infinity)
              .background(AppChromeStyle.selectedFill)
              .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(actionTitle)
            .pointingHandCursor()
          }
        }
        .padding(AppChromeStyle.innerPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

private struct GitPanelToolbar: View {
  let title: String

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "point.3.connected.trianglepath.dotted")
        .font(.system(size: AppChromeStyle.toolbarIconSize, weight: .medium))
        .foregroundStyle(AppChromeStyle.secondaryText)

      Text(title)
        .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
        .foregroundStyle(AppChromeStyle.secondaryText)
        .lineLimit(1)
        .truncationMode(.middle)

      Spacer(minLength: 0)
    }
    .padding(.horizontal, AppChromeStyle.innerPadding)
    .padding(.vertical, 8)
    .overlay(alignment: .bottom) {
      SeparatorLine(axis: .horizontal)
    }
  }
}

private struct GitPanelStatus: View {
  let title: String
  let detail: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title)
        .font(AppChromeStyle.labelFont(size: 12, weight: .semibold))
        .foregroundStyle(AppChromeStyle.primaryText)
        .lineLimit(2)
        .fixedSize(horizontal: false, vertical: true)

      if let detail {
        Text(detail)
          .font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(AppChromeStyle.tertiaryText)
          .lineLimit(3)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct GitPanelInfoRow: View {
  let row: GitPanelRow

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(row.label)
        .font(AppChromeStyle.bodyFont(size: 10))
        .foregroundStyle(AppChromeStyle.tertiaryText)
        .lineLimit(1)

      Text(row.value)
        .font(AppChromeStyle.bodyFont(size: 11))
        .foregroundStyle(AppChromeStyle.primaryText)
        .lineLimit(2)
        .truncationMode(.middle)
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.vertical, 8)
    .overlay(alignment: .bottom) {
      SeparatorLine(axis: .horizontal)
    }
  }
}
