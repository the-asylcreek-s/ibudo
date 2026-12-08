import IbudoCore
import SwiftUI

public struct SSHImportPreviewView: View {
  public static let executableRiskAcknowledgement =
    "I understand ProxyCommand runs locally before connection and LocalCommand can run locally after connection."

  @Bindable private var state: SSHImportPreviewState
  private let cancel: () -> Void
  private let confirm: SSHImportConfirmation

  public init(
    state: SSHImportPreviewState,
    cancel: @escaping () -> Void,
    confirm: @escaping SSHImportConfirmation
  ) {
    self.state = state
    self.cancel = cancel
    self.confirm = confirm
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Import OpenSSH Config")
        .font(AppChromeStyle.titleFont(size: 14))

      HStack(spacing: 16) {
        count("Accepted", state.acceptedCount)
        count("Warnings", state.warnedCount)
        count("Rejected", state.rejectedCount)
        Spacer()
        Text("\(state.selectedCount) selected")
          .foregroundStyle(IbudoTheme.secondaryText)
      }

      if let rootFailureMessage = state.rootFailureMessage {
        ContentUnavailableView(
          "Import Preview Unavailable",
          systemImage: "exclamationmark.triangle",
          description: Text(rootFailureMessage)
        )
      } else if state.preview?.outcomes.isEmpty != false {
        ContentUnavailableView(
          "No SSH Hosts Found",
          systemImage: "network",
          description: Text("The config contains no importable host declarations.")
        )
      } else {
        List {
          ForEach(Array((state.preview?.outcomes ?? []).enumerated()), id: \.offset) {
            _, outcome in
            outcomeRow(outcome)
          }
        }
      }

      if let failure = state.confirmationFailureMessage {
        Text(failure)
          .foregroundStyle(IbudoTheme.error)
          .lineLimit(3)
      }

      HStack {
        Spacer()
        Button(action: cancel) { Text("Cancel").font(AppChromeStyle.bodyFont(size: 12)) }
          .disabled(state.isConfirming)
        Button {
          Task { await state.confirm(using: confirm) }
        } label: {
          Text(state.isConfirming ? "Importing…" : "Import").font(AppChromeStyle.bodyFont(size: 12))
        }
        .keyboardShortcut(.defaultAction)
        .disabled(!state.canConfirm)
      }
    }
    .font(AppChromeStyle.bodyFont(size: 12))
    .padding(20)
    .frame(width: 620, height: 520)
    .foregroundStyle(IbudoTheme.foreground).tint(IbudoTheme.accent)
  }

  private func count(_ title: String, _ value: Int) -> some View {
    Text("\(title) \(value)")
      .font(AppChromeStyle.labelFont(size: 12, weight: .medium))
  }

  @ViewBuilder
  private func outcomeRow(_ outcome: SSHImportOutcome) -> some View {
    switch outcome {
    case .accepted(let candidate):
      Toggle(
        isOn: Binding(
          get: { state.acceptedProfileIDs.contains(candidate.profile.id) },
          set: { state.setAcceptedSelected(candidate.profile.id, selected: $0) }
        )
      ) {
        profileSummary(candidate.profile)
      }
    case .warned(let candidate):
      VStack(alignment: .leading, spacing: 8) {
        Toggle(
          isOn: Binding(
            get: { state.warnedProfileIDs.contains(candidate.profile.id) },
            set: { _ = state.setWarnedSelected(candidate.profile.id, selected: $0) }
          )
        ) {
          profileSummary(candidate.profile)
        }
        Toggle(
          riskAcknowledgement(candidate.reasonCodes),
          isOn: Binding(
            get: {
              state.acknowledgedExecutableRiskProfileIDs.contains(candidate.profile.id)
            },
            set: {
              state.setExecutableRiskAcknowledged(candidate.profile.id, acknowledged: $0)
            }
          )
        )
        .font(AppChromeStyle.bodyFont(size: 11))
        Text(reasonSummary(candidate.reasonCodes))
          .font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(IbudoTheme.warning)
      }
    case .rejected(let rejection):
      VStack(alignment: .leading, spacing: 4) {
        Label("Rejected", systemImage: "xmark.circle")
        Text(locationSummary(rejection.location))
          .font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(IbudoTheme.secondaryText)
        Text(reasonSummary(rejection.reasonCodes))
          .font(AppChromeStyle.bodyFont(size: 11))
          .foregroundStyle(IbudoTheme.error)
      }
    }
  }

  private func profileSummary(_ profile: SSHProfile) -> some View {
    let summary = SSHImportCandidateSummary(profile: profile)
    return VStack(alignment: .leading, spacing: 4) {
      Text(profile.displayName)
      Text(summary.destination)
        .font(AppChromeStyle.bodyFont(size: 11))
        .foregroundStyle(IbudoTheme.secondaryText)
        .lineLimit(1)
      Text(summary.supportedOptions)
        .font(AppChromeStyle.bodyFont(size: 11))
        .foregroundStyle(IbudoTheme.secondaryText)
        .lineLimit(2)
      if let provenance = profile.sourceProvenance {
        Text("Declared: \(locationSummary(provenance.declaration))")
          .font(AppChromeStyle.bodyFont(size: 10))
          .foregroundStyle(IbudoTheme.secondaryText)
        ForEach(Array(provenance.contributingSpans.enumerated()), id: \.offset) { _, span in
          Text("Contributes: \(locationSummary(span))")
            .font(AppChromeStyle.bodyFont(size: 10))
            .foregroundStyle(IbudoTheme.secondaryText)
        }
      }
    }
  }

  private func locationSummary(_ span: SSHSourceSpan) -> String {
    String("\(span.sourceID):\(span.startLine)-\(span.endLine)".prefix(512))
  }

  private func reasonSummary(_ reasons: [SSHImportReasonCode]) -> String {
    String(reasons.map { reason in
      reason == .weakenedHostKeyVerification
        ? "SSH host key settings weaken protection against server impersonation."
        : reason.rawValue
    }.joined(separator: ", ").prefix(512))
  }

  private func riskAcknowledgement(_ reasons: [SSHImportReasonCode]) -> String {
    guard reasons.contains(.weakenedHostKeyVerification) else {
      return Self.executableRiskAcknowledgement
    }
    let hostKeyAcknowledgement = "I understand that these settings weaken SSH host key verification."
    if reasons.contains(.proxyCommandExecution) || reasons.contains(.localCommandExecution) {
      return "\(Self.executableRiskAcknowledgement) \(hostKeyAcknowledgement)"
    }
    return hostKeyAcknowledgement
  }
}
