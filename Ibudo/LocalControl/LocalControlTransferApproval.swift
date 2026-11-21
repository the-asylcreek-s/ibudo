import AppKit
import IbudoCommands
import IbudoCore

@MainActor
struct LocalControlTransferApproval {
  static let dispatchConfirmation = ActionDispatchConfirmation.confirmed("local_control_transfer")

  @TaskLocal static var sourceTool: String?

  struct Request {
    let tool: String
    let paths: [String]
    let profileLabel: String
    let sshAddress: String
    let paneTitle: String
    let destination: String
    let policy: SSHFileUploadCollisionPolicy
  }

  var now: () -> ContinuousClock.Instant = { ContinuousClock().now }
  let present: (Request, ContinuousClock.Instant) async throws -> Bool

  func authorize(
    _ request: Request,
    matches: () -> Bool
  ) async throws {
    let deadline = now() + .seconds(120)
    let approved = try await present(request, deadline)
    guard now() < deadline else { throw LocalControlRequestError(code: .approvalExpired) }
    guard approved else { throw LocalControlRequestError(code: .approvalDenied) }
    try Task.checkCancellation()
    guard matches() else { throw LocalControlRequestError(code: .approvalMismatch) }
  }

  static func startApprovedTransfer(
    sessionIsValid: () -> Bool, _ start: () async throws -> UUID?
  ) async throws -> UUID? {
    do {
      return try await start()
    } catch SSHFileUploadError.staleSession, SSHFileUploadError.sourceChanged {
      throw LocalControlRequestError(code: .approvalMismatch)
    } catch SSHFileUploadError.helperUnavailable where !sessionIsValid() {
      throw LocalControlRequestError(code: .approvalMismatch)
    }
  }

  static var unavailable: LocalControlRequestError {
    LocalControlRequestError(code: .controlUnavailable, diagnosticCode: "approval_unavailable")
  }

  static func canPresent(in parent: NSWindow) -> Bool {
    parent.isVisible && parent.attachedSheet == nil
  }

  static func present(
    _ request: Request, deadline: ContinuousClock.Instant, parent: NSWindow
  ) async throws -> Bool {
    guard canPresent(in: parent) else { throw unavailable }
    let alert = NSAlert()
    alert.messageText = "Allow this file transfer?"
    alert.informativeText = "Review the files and SSH destination before approving."
    alert.alertStyle = .warning
    let deny = alert.addButton(withTitle: "Deny")
    alert.addButton(withTitle: "Approve").keyEquivalent = ""
    let details = NSTextView.scrollableTextView()
    details.frame = NSRect(x: 0, y: 0, width: 420, height: 180)
    if let text = details.documentView as? NSTextView {
      text.isEditable = false
      text.string = """
        Requesting tool: \(request.tool)
        SSH profile: \(request.profileLabel.debugDescription)
        SSH address: \(request.sshAddress.debugDescription)
        Pane: \(request.paneTitle.debugDescription)
        Destination: \(request.destination.debugDescription)
        Collision policy: \(request.policy.rawValue)

        Source files (\(request.paths.count)):
        \(request.paths.map(\.debugDescription).joined(separator: "\n"))
        """
    }
    alert.accessoryView = details
    let sheet = alert.window
    let response: NSApplication.ModalResponse = await withCheckedContinuation { continuation in
      var pending: CheckedContinuation<NSApplication.ModalResponse, Never>? = continuation
      func finish(_ response: NSApplication.ModalResponse) {
        let result = pending
        pending = nil
        result?.resume(returning: response)
      }
      let timeout = Task {
        do { try await ContinuousClock().sleep(until: deadline) } catch { return }
        if parent.attachedSheet === sheet {
          parent.endSheet(sheet, returnCode: .abort)
        }
        finish(.abort)
      }
      alert.beginSheetModal(for: parent) { response in
        timeout.cancel()
        finish(response)
      }
      deny.keyEquivalent = "\u{1b}"
      sheet.defaultButtonCell = deny.cell as? NSButtonCell
    }
    switch response {
    case .alertFirstButtonReturn:
      return false
    case .abort where ContinuousClock().now >= deadline:
      return false
    case .alertSecondButtonReturn:
      return true
    default:
      throw unavailable
    }
  }
}
