import SwiftUI

struct WorkspaceSidebarView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(IbudoTheme.accent)
                    .frame(width: 7, height: 24)

                Text("Ibudo")
                    .font(AppChromeStyle.titleFont(size: 18))
            }

            VStack(alignment: .leading, spacing: 8) {
                Label("Workspaces", systemImage: "rectangle.stack")
                    .font(AppChromeStyle.labelFont())
                    .foregroundStyle(IbudoTheme.foreground.opacity(0.72))

                ShellPill(title: "Current", subtitle: "Shell preview", isSelected: true)
            }

            Spacer(minLength: 0)
        }
        .padding(AppChromeStyle.innerPadding)
        .background(AppChromeStyle.regionRaisedFill)
        .overlay(ShellRegionBorder())
    }
}

struct ContextHeaderView: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.split.2x2")
                .font(.system(size: AppChromeStyle.toolbarIconSize, weight: .medium))
                .foregroundStyle(IbudoTheme.accent)

            Text("Workspace")
            Text(">")
                .foregroundStyle(IbudoTheme.foreground.opacity(0.42))
            Text("Tab")

            Spacer(minLength: 0)

            Text("No cwd")
                .foregroundStyle(IbudoTheme.foreground.opacity(0.58))
        }
        .font(AppChromeStyle.bodyFont(size: 13, weight: .medium))
        .padding(.horizontal, AppChromeStyle.innerPadding)
        .background(AppChromeStyle.regionFill)
        .overlay(ShellRegionBorder())
    }
}

struct WorkspaceTabStripView: View {
    var body: some View {
        HStack(spacing: 8) {
            ShellTab(title: "Shell", isSelected: true)

            Spacer(minLength: 0)

            Image(systemName: "plus")
                .font(.system(size: AppChromeStyle.toolbarIconSize, weight: .semibold))
                .foregroundStyle(IbudoTheme.foreground.opacity(0.42))
        }
        .padding(.horizontal, AppChromeStyle.innerPadding)
        .background(AppChromeStyle.regionFill)
        .overlay(ShellRegionBorder())
    }
}

struct PaneCanvasView: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "rectangle.split.3x1")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(IbudoTheme.accent)

            Text("Pane runtime pending")
                .font(AppChromeStyle.titleFont(size: 16))

            Text("No pane surface is attached to this shell yet.")
                .font(AppChromeStyle.bodyFont(size: 13))
                .foregroundStyle(IbudoTheme.foreground.opacity(0.64))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 520)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppChromeStyle.regionFill)
        .overlay(ShellRegionBorder())
    }
}

struct RightSidebarView: View {
    let modes: [RightSidebarModeDescriptor]
    let activeMode: RightSidebarModeDescriptor

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Right Sidebar")
                .font(AppChromeStyle.labelFont())
                .foregroundStyle(IbudoTheme.foreground.opacity(0.58))

            HStack(spacing: 6) {
                ForEach(modes) { mode in
                    Image(systemName: mode.symbolName)
                        .font(.system(size: AppChromeStyle.toolbarIconSize, weight: .medium))
                        .foregroundStyle(mode.id == activeMode.id ? IbudoTheme.accent : IbudoTheme.foreground.opacity(0.48))
                        .frame(width: AppChromeStyle.controlHeight, height: AppChromeStyle.controlHeight)
                        .background(mode.id == activeMode.id ? AppChromeStyle.selectedFill : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.regionCornerRadius))
                }
            }

            Divider()
                .overlay(IbudoTheme.foreground.opacity(0.12))

            Text(activeMode.label)
                .font(AppChromeStyle.titleFont(size: 15))

            UnavailableStateView(title: activeMode.unavailableTitle, detail: activeMode.unavailableDetail)

            Spacer(minLength: 0)
        }
        .padding(AppChromeStyle.innerPadding)
        .background(AppChromeStyle.regionRaisedFill)
        .overlay(ShellRegionBorder())
    }
}

struct ComposerDrawerView: View {
    let state: ComposerEmptyState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(state.targetLabel, systemImage: "paperplane")
                    .font(AppChromeStyle.labelFont())
                    .foregroundStyle(IbudoTheme.foreground.opacity(0.64))

                Spacer(minLength: 0)

                Text("Send")
                    .font(AppChromeStyle.labelFont())
                    .foregroundStyle(IbudoTheme.foreground.opacity(state.canSend ? 0.88 : 0.34))
                    .padding(.horizontal, 10)
                    .frame(height: AppChromeStyle.controlHeight)
                    .background(AppChromeStyle.unavailableFill)
                    .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.regionCornerRadius))
            }

            Text(state.detail)
                .font(AppChromeStyle.bodyFont(size: 13))
                .foregroundStyle(IbudoTheme.foreground.opacity(0.58))

            RoundedRectangle(cornerRadius: AppChromeStyle.regionCornerRadius)
                .stroke(IbudoTheme.foreground.opacity(0.10), lineWidth: 1)
                .frame(height: 34)
                .overlay(
                    Text("Composer input pending terminal target")
                        .font(AppChromeStyle.bodyFont(size: 13))
                        .foregroundStyle(IbudoTheme.foreground.opacity(0.36))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                )
        }
        .padding(AppChromeStyle.innerPadding)
        .background(AppChromeStyle.regionFill)
        .overlay(ShellRegionBorder())
    }
}

struct StatusBarView: View {
    let modes: [RightSidebarModeDescriptor]
    let activeMode: RightSidebarModeDescriptor

    var body: some View {
        HStack(spacing: 10) {
            Text("Shell ready")
                .font(AppChromeStyle.labelFont(size: 11))
                .foregroundStyle(IbudoTheme.foreground.opacity(0.62))

            Spacer(minLength: 0)

            ForEach(modes) { mode in
                Image(systemName: mode.symbolName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(mode.id == activeMode.id ? IbudoTheme.accent : IbudoTheme.foreground.opacity(0.44))
                    .frame(width: 22, height: 20)
            }
        }
        .padding(.horizontal, AppChromeStyle.innerPadding)
        .background(AppChromeStyle.regionRaisedFill)
        .overlay(ShellRegionBorder())
    }
}

struct ShellPill: View {
    let title: String
    let subtitle: String
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(AppChromeStyle.labelFont(size: 12, weight: .semibold))
            Text(subtitle)
                .font(AppChromeStyle.bodyFont(size: 11))
                .foregroundStyle(IbudoTheme.foreground.opacity(0.54))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .background(isSelected ? AppChromeStyle.selectedFill : AppChromeStyle.unavailableFill)
        .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.regionCornerRadius))
    }
}

struct ShellTab: View {
    let title: String
    let isSelected: Bool

    var body: some View {
        Text(title)
            .font(AppChromeStyle.labelFont(size: 12, weight: .semibold))
            .padding(.horizontal, 12)
            .frame(height: 26)
            .background(isSelected ? AppChromeStyle.selectedFill : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.regionCornerRadius))
    }
}

struct UnavailableStateView: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(AppChromeStyle.labelFont(size: 13, weight: .semibold))
            Text(detail)
                .font(AppChromeStyle.bodyFont(size: 12))
                .foregroundStyle(IbudoTheme.foreground.opacity(0.58))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(AppChromeStyle.unavailableFill)
        .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.regionCornerRadius))
    }
}

struct ShellRegionBorder: View {
    var body: some View {
        RoundedRectangle(cornerRadius: AppChromeStyle.regionCornerRadius)
            .stroke(AppChromeStyle.windowOverlay, lineWidth: 1)
    }
}
