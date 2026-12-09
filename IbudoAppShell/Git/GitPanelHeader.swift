import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI

private final class GitPanelWindowReference {
  weak var window: NSWindow?

  init(_ window: NSWindow) {
    self.window = window
  }
}

private final class GitPanelBranchButtonReference {
  weak var button: GitBranchButtonView?

  init(_ button: GitBranchButtonView) {
    self.button = button
  }
}

struct GitPanelHeader: View {
  let model: GitPanelModel
  let currentActionContext: () -> ActionContextSnapshot
  let dispatchBranchAction: GitBranchPickerDispatch
  let dispatchRemoteSyncAction: GitPanelRemoteSyncDispatch
  let updateInteraction: (GitPanelInteraction) -> Void
  @State private var isBranchPickerPresented = false
  @State private var branchPickerSession: GitBranchPickerSession?
  @State private var resolvedWindow: GitPanelWindowReference?
  @State private var branchButton: GitPanelBranchButtonReference?

  var body: some View {
    VStack(spacing: 8) {
      HStack(spacing: 4) {
        Image(systemName: "arrow.trianglehead.branch")
          .foregroundStyle(AppChromeStyle.secondaryText)
          .accessibilityHidden(true)
        if model.repositoryPicker.identity != nil {
          GitPanelRepositoryControl(
            model: model.repositoryPicker,
            title: model.title,
            currentActionContext: currentActionContext,
            select: { repositoryID, context in
              updateInteraction(.selectRepository(repositoryID, context: context))
            })
          Text("/")
            .foregroundStyle(AppChromeStyle.tertiaryText)
            .accessibilityHidden(true)
        }
        GitBranchButton(
          title: model.branchTitle ?? "Branches",
          isEnabled: model.branchPicker.repositoryID != nil,
          resolve: { button in
            if branchButton?.button !== button {
              branchButton = GitPanelBranchButtonReference(button)
            }
            if let window = button.window, resolvedWindow?.window !== window {
              resolvedWindow = GitPanelWindowReference(window)
            }
          }
        ) {
          if isBranchPickerPresented {
            isBranchPickerPresented = false
            branchPickerSession = nil
          } else if let identity = model.branchPicker.identity {
            let context = currentActionContext()
            guard identity.matches(context) else { return }
            let focusOrigin: GitPanelFocusOrigin?
            if let window = resolvedWindow?.window, let button = branchButton?.button {
              _ = window.makeFirstResponder(button)
              focusOrigin = GitPanelFocusOrigin(
                window: window,
                responder: button
              )
            } else {
              focusOrigin = nil
            }
            branchPickerSession = GitBranchPickerSession(
              identity: identity,
              context: context,
              focusOrigin: focusOrigin
            )
            isBranchPickerPresented = true
          }
        }
        .disabled(model.branchPicker.repositoryID == nil)
        .frame(minWidth: 30)
        .popover(isPresented: $isBranchPickerPresented, arrowEdge: .bottom) {
          if let branchPickerSession {
            GitBranchPicker(
              model: model.branchPicker,
              session: branchPickerSession,
              dispatch: dispatchBranchAction,
              close: {
                isBranchPickerPresented = false
                self.branchPickerSession = nil
              }
            )
            .id(branchPickerSession.identity)
          }
        }
        .onChange(of: isBranchPickerPresented) { _, presented in
          if !presented {
            branchPickerSession = nil
          }
        }
        .onChange(of: model.branchPicker.identity) { _, identity in
          if let branchPickerSession,
            identity != nil,
            identity != branchPickerSession.identity
          {
            isBranchPickerPresented = false
            self.branchPickerSession = nil
          } else if identity == nil && !retainsUnavailableBranchPicker {
            isBranchPickerPresented = false
            self.branchPickerSession = nil
          }
        }
        .onChange(of: model.branchPicker.state) { _, _ in
          if model.branchPicker.identity == nil && !retainsUnavailableBranchPicker {
            isBranchPickerPresented = false
            branchPickerSession = nil
          }
        }
        Spacer(minLength: 0)
        if let remoteSync = model.remoteSync {
          GitPanelRemoteSyncRow(
            model: remoteSync,
            currentActionContext: currentActionContext,
            dispatchCaptured: dispatchRemoteSyncAction)
            .frame(width: 106)
        }
      }
      .frame(height: AppChromeStyle.controlHeight)
      if let remoteSync = model.remoteSync, let outcome = remoteSync.outcomeTitle {
        VStack(alignment: .leading, spacing: 4) {
          Text(outcome).accessibilityIdentifier("git.remote.outcome")
          if let detail = remoteSync.outcomeDetail {
            Text(detail).accessibilityIdentifier("git.remote.outcome.detail")
          }
        }
        .font(AppChromeStyle.bodyFont(size: 10))
        .foregroundStyle(AppChromeStyle.secondaryText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(AppChromeStyle.innerPadding)
    .background(
      WindowAccessor { window in
        resolvedWindow = GitPanelWindowReference(window)
      }
    )
  }

  private var retainsUnavailableBranchPicker: Bool {
    model.branchPicker.state == .repositoryUnavailable
      || model.branchPicker.state == .remoteUnavailable
  }
}

private struct GitBranchButton: NSViewRepresentable {
  @Environment(\.isEnabled) private var environmentIsEnabled
  let title: String
  let isEnabled: Bool
  let resolve: (GitBranchButtonView) -> Void
  let activate: () -> Void

  func makeNSView(context: Context) -> GitBranchButtonView {
    let button = GitBranchButtonView()
    configure(button)
    DispatchQueue.main.async { resolve(button) }
    return button
  }

  func updateNSView(_ button: GitBranchButtonView, context: Context) {
    configure(button)
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize, nsView: GitBranchButtonView, context: Context
  ) -> CGSize? {
    let idealWidth = nsView.intrinsicContentSize.width
    let width = proposal.width.map { min($0, idealWidth) } ?? idealWidth
    return CGSize(width: max(30, width), height: AppChromeStyle.controlHeight)
  }

  private func configure(_ button: GitBranchButtonView) {
    button.title = title
    button.image = nil
    button.imagePosition = .noImage
    button.alignment = .left
    button.lineBreakMode = .byTruncatingTail
    button.isBordered = false
    button.isEnabled = isEnabled && environmentIsEnabled
    button.setAccessibilityLabel("Choose Git branch")
    button.setAccessibilityValue(title)
    button.setAccessibilityIdentifier("git.branch.choose")
    button.activate = activate
  }
}

final class GitBranchButtonView: GitPanelActionButton, ThemeRefreshing {
  var activate: () -> Void = {}

  func refreshTheme() {
    contentTintColor = IbudoTheme.nsForeground.withAlphaComponent(0.62)
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    font = IbudoTheme.uiFont(size: 12)
    contentTintColor = IbudoTheme.nsForeground.withAlphaComponent(0.62)
    target = self
    action = #selector(runAction)
    setButtonType(.momentaryPushIn)
  }

  required init?(coder: NSCoder) {
    nil
  }

  override func keyDown(with event: NSEvent) {
    if event.charactersIgnoringModifiers == " "
      || event.charactersIgnoringModifiers == "\r"
    {
      performClick(nil)
      return
    }
    super.keyDown(with: event)
  }

  @objc private func runAction() {
    activate()
  }
}
