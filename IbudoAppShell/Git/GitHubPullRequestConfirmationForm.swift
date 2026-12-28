import Observation
import SwiftUI

@MainActor
@Observable
public final class GitHubPullRequestConfirmationFormState {
  public let title: String
  public let message: String
  public var feedback: String?
  public var isPending = false
  public var isTerminal = false

  public init(title: String, message: String) {
    self.title = title
    self.message = message
  }
}

public struct GitHubPullRequestConfirmationFormView: View {
  @Bindable private var state: GitHubPullRequestConfirmationFormState
  private let submit: @MainActor () -> Void
  private let cancel: @MainActor () -> Void

  public init(
    state: GitHubPullRequestConfirmationFormState,
    submit: @escaping @MainActor () -> Void,
    cancel: @escaping @MainActor () -> Void
  ) {
    self.state = state
    self.submit = submit
    self.cancel = cancel
  }

  public var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text(state.title)
          .font(AppChromeStyle.titleFont(size: 14))
        Spacer(minLength: 0)
      }
      .padding(AppChromeStyle.innerPadding)
      .overlay(alignment: .bottom) { SeparatorLine(axis: .horizontal) }

      VStack(alignment: .leading, spacing: 12) {
        Text(state.message)
          .font(AppChromeStyle.bodyFont(size: 12))
          .foregroundStyle(AppChromeStyle.secondaryText)
          .accessibilityIdentifier("github-confirmation-message")

        if let feedback = state.feedback {
          Text(feedback)
            .font(AppChromeStyle.bodyFont(size: 11))
            .foregroundStyle(IbudoTheme.error)
            .accessibilityIdentifier("github-confirmation-feedback")
        }

        Spacer(minLength: 0)
      }
      .padding(AppChromeStyle.innerPadding)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

      HStack(spacing: 10) {
        Spacer(minLength: 0)
        Button(action: cancel) { Text("Cancel").font(AppChromeStyle.bodyFont(size: 12)) }
          .keyboardShortcut(.cancelAction)
          .disabled(state.isPending)
          .accessibilityIdentifier("github-modal-cancel")
        Button(action: submit) { Text("Confirm").font(AppChromeStyle.bodyFont(size: 12)) }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
          .disabled(state.isPending || state.isTerminal)
          .accessibilityIdentifier("github-confirmation-submit")
      }
      .padding(AppChromeStyle.innerPadding)
      .overlay(alignment: .top) { SeparatorLine(axis: .horizontal) }
    }
    .font(AppChromeStyle.bodyFont(size: 12))
    .frame(width: 520)
    .frame(minHeight: 240, maxHeight: .infinity)
    .background {
      WindowGlassBackground()
        .ignoresSafeArea()
    }
  }
}
