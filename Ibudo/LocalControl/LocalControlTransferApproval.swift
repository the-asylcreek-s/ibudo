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
    let paneID: PaneContentID
    let host: String
    let destination: String
    let policy: SSHFileUploadCollisionPolicy
  }

  var now: () -> ContinuousClock.Instant = { ContinuousClock().now }
  let present: (Request, ContinuousClock.Instant) async -> Bool

  func start(
    _ request: Request,
    matches: () -> Bool,
    copy: (Request) async throws -> UUID?
  ) async throws -> UUID? {
    let deadline = now() + .seconds(120)
    let approved = await present(request, deadline)
    guard now() < deadline else { throw LocalControlRequestError(code: .approvalExpired) }
    guard approved else { throw LocalControlRequestError(code: .approvalDenied) }
    try Task.checkCancellation()
    guard matches() else { throw LocalControlRequestError(code: .approvalMismatch) }
    return try await copy(request)
  }

  static func present(
    _ request: Request, deadline: ContinuousClock.Instant, parent: NSWindow
  ) async -> Bool {
    guard parent.isVisible, parent.attachedSheet == nil else { return false }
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
        SSH host: \(request.host.debugDescription)
        Pane: \(request.paneID.rawValue)
        Destination: \(request.destination.debugDescription)
        Collision policy: \(request.policy.rawValue)

        Source files (\(request.paths.count)):
        \(request.paths.map(\.debugDescription).joined(separator: "\n"))
        """
    }
    alert.accessoryView = details
    let sheet = alert.window
    return await withCheckedContinuation { continuation in
      var pending: CheckedContinuation<Bool, Never>? = continuation
      func finish(_ approved: Bool) {
        let result = pending
        pending = nil
        result?.resume(returning: approved)
      }
      let timeout = Task {
        do { try await ContinuousClock().sleep(until: deadline) } catch { return }
        if parent.attachedSheet === sheet {
          parent.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        }
        finish(false)
      }
      alert.beginSheetModal(for: parent) { response in
        timeout.cancel()
        finish(response == .alertSecondButtonReturn)
      }
      deny.keyEquivalent = "\u{1b}"
      sheet.defaultButtonCell = deny.cell as? NSButtonCell
    }
  }
}
