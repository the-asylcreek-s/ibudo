import Foundation
import GhosttyTerminal
import IbudoCore
import os

@MainActor
final class LocalServerTerminalSession {
  struct ManagedResource: Equatable, Sendable {
    let connectionID: String
    let generation: String
  }

  struct PaneIdentity {
    let workspaceID: WorkspaceID
    let workspaceTabID: WorkspaceTabID
    let paneIndex: Int
  }

  let managedResource: ManagedResource?
  private let paneIdentity: PaneIdentity?
  private var environmentOverrides: [String: String]
  let serverConnection: ServerConnection
  let terminalID: String
  private(set) var transferIdentity = SSHProcessGeneration()
  /// The pane's current directory, sent with every attach so a recreated shell starts where the pane was.
  var cwd: String?
  let environment: [String: String]
  weak var controller: TerminalController?
  var onConnectionStatus: ((String?) -> Void)?
  var recoveryDirectory: (() -> String?)?
  var onForwardedWorkingDirectory: ((String) -> Void)?
  var onForwardedStatus: ((ForwardedTerminalStatus?) -> Void)?
  private(set) var forwardedStatus: ForwardedTerminalStatus? {
    didSet {
      if forwardedStatus != oldValue { onForwardedStatus?(forwardedStatus) }
    }
  }
  var acceptsInput: Bool { receivedSnapshot && !terminating }
  var canStartNewShell: Bool { lost && managedResource == nil }
  /// Starting a replacement for a lost shell failed. Nothing respawns until `startNewShell`.
  var onRecreateFailed: ((String) -> Void)?
  /// The managed SSH connection behind this viewer is gone. Nothing reattaches; the pane needs a new connection.
  var onManagedConnectionLost: (() -> Void)?
  /// The server refused to send a snapshot over the size limit. Nothing reattaches until `retryAttach()`.
  var onSnapshotTooLarge: (() -> Void)?
  var onExit: ((TerminalProcessExitReport) -> Void)?
  // Ghostty's IO thread and the socket reader share these with the main actor.
  private let state = LocalServerStreamState()
  private(set) var busy: Bool {
    get { state.route.withLock { $0.busy } }
    set { state.route.withLock { $0.busy = newValue } }
  }
  private(set) var hasStarted: Bool {
    get { state.route.withLock { $0.hasStarted } }
    set { state.route.withLock { $0.hasStarted = newValue } }
  }
  private var connection: LocalServerConnection? {
    get { state.route.withLock { $0.connection } }
    set {
      let transport = serverConnection.isLocal ? "local" : "forwarded"
      state.route.withLock {
        $0.connection = newValue
        $0.transport = transport
      }
    }
  }
  private var requestedGrid: Grid?
  private var acknowledgedGrid: Grid?
  private var sizeOwner: Bool?
  private var proposedSize: (grid: Grid, cells: CellSize)?
  private var resizeSnapshot: (id: String, grid: Grid, sendAfter: ContinuousClock.Instant?)?
  private var outputMirror: LocalServerOutputMirror { state.mirror }
  /// The server sequence of the last output or snapshot fed to the surface.
  private var lastOutputSequence: UInt64? {
    get { outputMirror.sequence }
    set { outputMirror.sequence = newValue }
  }
  private(set) var presentationGrid: Grid? {
    didSet {
      let following = presentationGrid != nil
      state.route.withLock { $0.following = following }
    }
  }
  var onPresentationGridChanged: (() -> Void)?
  private var screenReply: (@MainActor (TerminalScreen) -> Void)?
  private var waitingForGrid: (grid: Grid, timeout: Task<Void, Never>, finish: (Bool) -> Void)?
  private var gridWaitBypassedFor: Grid?
  private var surfaceAttached: Bool {
    get { state.route.withLock { $0.surfaceAttached } }
    set { state.route.withLock { $0.surfaceAttached = newValue } }
  }
  private var retired = false
  /// The surface holds a snapshot's screen, which stays readable after the stream is lost.
  private(set) var hasScreen = false
  private var terminating: Bool {
    get { state.route.withLock { $0.terminating } }
    set { state.route.withLock { $0.terminating = newValue } }
  }
  private var generation: Int {
    get { state.route.withLock { $0.generation } }
    set { state.route.withLock { $0.generation = newValue } }
  }
  private var retryCount = 0
  private var connectionTask: Task<Void, Never>?
  private var startupToken: UUID?
  private var lost = false
  private var snapshotTooLarge = false
  private var recreate = false
  var forwardedReplyTimeout: Duration = .seconds(20)
  var retryDelayUnit: Duration = .seconds(1)
  /// Forwarded connections only: asks for status when the server has been silent.
  private var statusTask: Task<Void, Never>?
  private var resizeSnapshotTask: Task<Void, Never>?
  private var forwardedDeadline: ContinuousClock.Instant?
  private var forwardedDeadlineTask: Task<Void, Never>?
  private var awaitingStatus = false
  private var detachedProbe: DetachedListWaiter?
  private let detachedListTimeout: TimeInterval
  var pasteAcknowledgementTimeout: Duration = .seconds(5)
  private var retryTask: Task<Void, Never>?
  private var receivedSnapshot: Bool {
    get { state.route.withLock { $0.receivedSnapshot } }
    set { state.route.withLock { $0.receivedSnapshot = newValue } }
  }
  private var supportsInputAcknowledgements: Bool {
    get { state.route.withLock { $0.supportsInputAcknowledgements } }
    set { state.route.withLock { $0.supportsInputAcknowledgements = newValue } }
  }
  private var startingPaste = false
  private var nextPasteID: UInt64 = 0
  private var pendingPaste:
    (
      id: UInt64, timeout: Task<Void, Never>, finish: (TerminalPasteAcknowledgement) -> Void
    )?

  var canTrackPaste: Bool {
    acceptsInput && supportsInputAcknowledgements && !startingPaste && pendingPaste == nil
  }

  struct Grid: Equatable {
    let columns: Int
    let rows: Int
  }

  /// The surface's cell size in pixels. The server needs it for the PTY's pixel size and pixel size queries.
  private struct CellSize: Equatable {
    var width = 0
    var height = 0
  }

  /// The server sequence the surface had fully parsed at one moment. `nil` when output was still
  /// unparsed or no sequence is known, which makes the server repair the screen.
  struct ParsedOutput {
    var sequence: UInt64?
  }

  private var cellSize = CellSize()

  // Its resize callback only reads columns and rows, so sub-cell drags need not repaint.
  lazy var memory = state.makeMemory(
    acknowledge: { [weak self] columns, rows, parsedOutput in
      self?.acknowledge(columns: columns, rows: rows, parsedOutput: parsedOutput)
    },
    finishPaste: { [weak self] in self?.finishPaste($0) })

  func trackPaste(
    start: (UInt64) -> Bool, onTimeout: @escaping () -> Void,
    finish: @escaping (TerminalPasteAcknowledgement) -> Void
  ) -> Bool {
    guard canTrackPaste, let stream = connection else { return false }
    startingPaste = true
    defer { startingPaste = false }
    nextPasteID += 1
    let id = nextPasteID
    // Ghostty's IO thread can deliver the paste before `start` returns.
    state.route.withLock { $0.pendingPasteID = id }
    guard start(id), connection === stream, acceptsInput else {
      state.route.withLock { $0.pendingPasteID = nil }
      return false
    }
    let timeout = Task { @MainActor [pasteAcknowledgementTimeout] in
      try? await Task.sleep(for: pasteAcknowledgementTimeout)
      guard !Task.isCancelled else { return }
      // The owner can still acknowledge this write on the current stream.
      onTimeout()
    }
    pendingPaste = (id, timeout, finish)
    return true
  }

  private func finishPaste(_ acknowledgement: TerminalPasteAcknowledgement) {
    guard let pendingPaste else { return }
    self.pendingPaste = nil
    state.route.withLock { $0.pendingPasteID = nil }
    pendingPaste.timeout.cancel()
    pendingPaste.finish(acknowledgement)
  }

  init(
    serverConnection: ServerConnection, terminalID: String, cwd: String?,
    environment: [String: String],
    managedResource: ManagedResource? = nil,
    paneIdentity: PaneIdentity? = nil,
    environmentOverrides: [String: String] = [:],
    detachedListTimeout: TimeInterval = 2
  ) {
    self.paneIdentity = paneIdentity
    self.environmentOverrides = environmentOverrides
    self.managedResource = managedResource
    self.serverConnection = serverConnection
    self.terminalID = terminalID
    self.cwd = cwd
    self.environment = environment
    self.detachedListTimeout = detachedListTimeout
    _ = memory
    probeStatus()
  }

  deinit { state.gate.release() }

  /// A pane that is not attached must still confirm a running job when closed. A failed probe keeps
  /// the current, conservative state.
  private func probeStatus() {
    guard !retired, !terminating else { return }
    let expectedGeneration = generation
    detachedProbe?.cancel()
    detachedProbe = serverConnection.listTerminals(timeout: detachedListTimeout) {
      [weak self] reply in
      // A connect or disconnect since the request began makes its reply stale; attach events are authoritative.
      guard let self, generation == expectedGeneration, !terminating, !retired, !lost,
        case .success(let terminals) = reply
      else { return }
      let entry = terminals[terminalID]
      let running = entry.map { $0.pid > 0 && !$0.exited } ?? false
      if running { hasStarted = true }
      busy = running && (entry?.busy ?? true)
    }
  }

  func attachSurface() {
    surfaceAttached = true
    outputMirror.attach(memory)
    connectWhenReady()
  }

  /// One attach attempt after `snapshot_too_large`; the shell may have exited or the server restarted since.
  func retryAttach() {
    snapshotTooLarge = false
    if case .launchFailed = forwardedStatus, !lost { forwardedStatus = nil }
    connectWhenReady()
  }

  func resizeRequested(_ size: TerminalGridMetrics, claimOwnership: Bool = false) {
    let grid = Grid(columns: Int(size.columns), rows: Int(size.rows))
    requestedGrid = grid
    let cells = CellSize(width: Int(size.cellWidthPixels), height: Int(size.cellHeightPixels))
    let cellsChanged = cells != cellSize
    cellSize = cells
    if claimOwnership, acceptsInput {
      // Ownership may have transferred since the last status.
      // An owner claiming a grid its surface already applies has nothing to reflow later.
      let appliedByOwner = sizeOwner == true && presentationGrid == nil && acknowledgedGrid == grid
      sendResize(grid, claim: true, reportsOutputSequence: appliedByOwner)
    } else if presentationGrid != nil {
      proposePaneGridIfFollowing()
    } else if cellsChanged, let acknowledgedGrid {
      // A font or display change can alter the cell size after the grid was acknowledged, or without changing it.
      sendResize(acknowledgedGrid, reportsOutputSequence: true)
    }
    connectWhenReady()
  }

  /// `parsedOutput` is what the surface had parsed when it applied the grid; without it, what it has parsed now.
  func acknowledge(columns: Int, rows: Int, parsedOutput: ParsedOutput? = nil) {
    let grid = Grid(columns: columns, rows: rows)
    let gridChanged = acknowledgedGrid != grid
    acknowledgedGrid = grid
    if gridWaitBypassedFor == grid { gridWaitBypassedFor = nil }
    if waitingForGrid?.grid == grid { finishWaitingForGrid(deliver: true) }
    if connection != nil, presentationGrid == nil {
      sendResize(grid, reportsOutputSequence: true, parsedOutput: parsedOutput)
      if gridChanged, sizeOwner == true { scheduleResizeSnapshot(for: grid) }
    } else if connection == nil {
      connectWhenReady()
    }
  }

  /// Called at the user input entry point, before Ghostty can write to the stream.
  func claimSizeForUserInput() {
    guard acceptsInput, sizeOwner == false, let requestedGrid else { return }
    sendResize(requestedGrid, claim: true)
  }

  private func proposePaneGridIfFollowing() {
    guard sizeOwner == true, let requestedGrid, requestedGrid != presentationGrid else { return }
    sendResize(requestedGrid)
  }

  /// `reportsOutputSequence` is for a grid the surface already applies, also in a claim.
  /// Without it the server repairs the screen, because the surface may reflow after the server.
  private func sendResize(
    _ grid: Grid, claim: Bool = false, reportsOutputSequence: Bool = false,
    parsedOutput: ParsedOutput? = nil
  ) {
    guard let connection, grid.columns > 0, grid.rows > 0, sizeOwner != false || claim else {
      return
    }
    if !claim, sizeOwner != nil, proposedSize?.grid == grid, proposedSize?.cells == cellSize {
      return
    }
    proposedSize = (grid, cellSize)
    var request: [String: Any] = [
      "op": "resize", "cols": grid.columns, "rows": grid.rows,
      "cellWidth": cellSize.width, "cellHeight": cellSize.height,
    ]
    if claim { request["claim"] = true }
    // Output queued or being parsed may land on either side of the surface's resize.
    if reportsOutputSequence, let sequence = (parsedOutput ?? outputMirror.parsedOutput()).sequence
    {
      request["outputSequence"] = sequence
    }
    connection.send(request)
  }

  /// Repair once the owner's grid settles. Older servers answer with status as usual.
  private func sendResizeSnapshotRequestIfDue() -> Bool {
    guard receivedSnapshot, let connection, let snapshot = resizeSnapshot,
      let sendAfter = snapshot.sendAfter, ContinuousClock.now >= sendAfter,
      requestedGrid == snapshot.grid, acknowledgedGrid == snapshot.grid
    else { return false }
    resizeSnapshot?.sendAfter = nil
    connection.send([
      "op": "status", "resizeSnapshotID": snapshot.id,
      "cols": snapshot.grid.columns, "rows": snapshot.grid.rows,
    ])
    return true
  }

  /// Checks only while a repair is pending: every other status change is pushed by the server.
  private func scheduleResizeSnapshot(for grid: Grid) {
    resizeSnapshot = (UUID().uuidString, grid, .now + .milliseconds(250))
    resizeSnapshotTask?.cancel()
    resizeSnapshotTask = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled, let self, resizeSnapshot?.sendAfter != nil else { return }
        if sendResizeSnapshotRequestIfDue() { return }
      }
    }
  }

  /// Reads the screen as the server holds it, without touching the terminal.
  func requestScreen(_ deliver: @escaping @MainActor (TerminalScreen) -> Void) {
    guard let connection, receivedSnapshot else { return }
    screenReply = deliver
    connection.send(["op": "context"])
  }

  private func deliverScreen(_ event: [String: Any]) {
    guard let context = event["context"] as? [String: Any], let text = context["text"] as? String
    else { return }
    screenReply?(
      TerminalScreen(
        text: text, isAlternate: context["screen"] as? String == "alternate",
        isAtPrompt: context["atPrompt"] as? Bool == true))
  }

  func detachSurface() {
    surfaceAttached = false
    requestedGrid = nil
    disconnect()
    if hasScreen {
      hasScreen = false
      // The freed surface took the screen with it, so the offline status is drawn again without one.
      if forwardedStatus == .offline { onForwardedStatus?(forwardedStatus) }
    }
    // Like a pane restored without being shown, a detached pane asks the server whether a job is running.
    probeStatus()
  }

  func retire() {
    retired = true
    disconnect()
  }

  func terminate() {
    // A committed layout removal retires the managed connection on the server.
    guard managedResource == nil else {
      retire()
      return
    }
    terminating = true
    let request: [String: Any] = ["op": "terminate", "terminalID": terminalID]
    if let connection {
      // Keep termination behind an in-flight first attach on the same ordered stream.
      connection.send(request)
      return
    }
    // An explicit close must also work between renderer attachments.
    connectionTask?.cancel()
    let terminalID = terminalID
    serverConnection.withDetachedTerminalStream { control in
      control.start(receive: { _ in }, ended: {})
      // Close remains committed even if renderer disposal retires the session during verification.
      control.send(["op": "terminate", "terminalID": terminalID])
      control.stop()
    }
  }

  func startNewShell() {
    guard canStartNewShell else { return }
    transferIdentity = SSHProcessGeneration()
    lost = false
    recreate = true
    if serverConnection.isLocal {
      onConnectionStatus?(nil)
    } else {
      forwardedStatus = nil
    }
    connectWhenReady()
  }

  /// Tells the server this viewer's theme after a reload. The server applies it only while this
  /// viewer is the pane's size owner.
  func sendAppearance() {
    guard let appearance = appearanceObject() else { return }
    connection?.send(["op": "appearance", "appearance": appearance])
  }

  private func appearanceObject() -> [String: Any]? {
    guard let appearance = controller?.resolvedAppearance,
      let data = try? JSONEncoder().encode(appearance)
    else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
  }

  private func connectWhenReady() {
    switch forwardedStatus {
    case .updateRequired, .launchFailed: return
    default: break
    }
    guard !retired, !terminating, !lost, !snapshotTooLarge,
      surfaceAttached, connection == nil,
      connectionTask == nil, retryTask == nil,
      let requestedGrid, presentationGrid != nil || requestedGrid == acknowledgedGrid,
      requestedGrid.columns > 0, requestedGrid.rows > 0
    else { return }
    let token = UUID()
    startupToken = token
    connectionTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        if startupToken == token {
          connectionTask = nil
          startupToken = nil
        }
      }
      await connectToServer(token: token)
    }
  }

  /// Connects to the socket directly; only a failed connect pays for the `--ensure` helper process.
  private func openTerminalStream(token: UUID) async throws -> (
    stream: LocalServerConnection, supportsInputAcknowledgements: Bool
  )? {
    do {
      return try await serverConnection.openTerminalStream()
    } catch {
      guard case .local(let server) = serverConnection else { throw error }
      // `ensureRunning` ignores cancellation, so quitting must not start a server.
      try Task.checkCancellation()
      do {
        try await server.ensureRunning()
      } catch {
        guard !Task.isCancelled, startupToken == token else { return nil }
        onConnectionStatus?("Local server unavailable. Retrying…\n\(error.localizedDescription)")
        retryConnection()
        return nil
      }
      guard !Task.isCancelled, startupToken == token, !retired, !terminating, surfaceAttached
      else { return nil }
      return try await serverConnection.openTerminalStream()
    }
  }

  private func connectToServer(token: UUID) async {
    do {
      guard let (client, supportsAcknowledgements) = try await openTerminalStream(token: token)
      else { return }
      guard !Task.isCancelled, startupToken == token, !retired, !terminating, surfaceAttached,
        connection == nil, let requestedGrid,
        presentationGrid != nil || requestedGrid == acknowledgedGrid
      else {
        client.stop()
        return
      }
      guard let hostConfiguration = controller?.resolvedHostConfiguration else {
        client.stop()
        onConnectionStatus?("Resolved Ghostty configuration is unavailable. Reinstall ibùdó.")
        return
      }
      detachedProbe?.cancel()
      detachedProbe = nil
      generation += 1
      let expectedGeneration = generation
      connection = client
      supportsInputAcknowledgements = supportsAcknowledgements
      let filter = LocalServerQueryFilter()
      state.route.withLock { $0.filter = filter }
      receivedSnapshot = false
      let epoch = state.gate.currentEpoch
      client.start(
        receive: { [weak self, state] line in
          // Parsing and plain output stay on the reader. Everything else waits for the main actor,
          // which also holds the reader back until AppKit consumes the event.
          state.ingest(
            line, generation: expectedGeneration, filter: filter, epoch: epoch,
            workingDirectories: { directories in
              DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                  guard let self, self.generation == expectedGeneration else { return }
                  for directory in directories { self.onForwardedWorkingDirectory?(directory) }
                }
              }
            },
            mainActor: { frame, delivered in
              Task { @MainActor [weak self] in
                guard let self, generation == expectedGeneration else {
                  delivered()
                  return
                }
                receive(frame, delivered: delivered)
              }
            })
        },
        ended: { [weak self] in
          Task { @MainActor [weak self] in
            guard let self, generation == expectedGeneration else { return }
            if !serverConnection.isLocal {
              forwardedConnectionEnded()
              return
            }
            connection = nil
            statusTask?.cancel()
            statusTask = nil
            busy = true
            receivedSnapshot = false
            lastOutputSequence = nil
            finishPaste(.outcomeUnknown)
            resetSizeOwnership()
            onConnectionStatus?(reconnectingMessage)
            retryConnection()
          }
        })
      var request: [String: Any] = [
        "op": "attach", "backend": "ghostty", "terminalID": terminalID,
        "cols": requestedGrid.columns, "rows": requestedGrid.rows,
        "cellWidth": cellSize.width, "cellHeight": cellSize.height,
      ]
      if serverConnection.isLocal, paneIdentity == nil || managedResource != nil {
        request["scrollbackLimit"] = hostConfiguration.scrollbackLimit
        if let lines = hostConfiguration.scrollbackLimitLines {
          request["scrollbackLimitLines"] = lines
        }
      }
      if let managedResource {
        request["managed"] = [
          "connectionID": managedResource.connectionID, "generation": managedResource.generation,
        ]
      } else if let paneIdentity {
        request["hostDefaults"] = true
        request["cwd"] = cwd
        request["paneIdentity"] = [
          "workspaceID": paneIdentity.workspaceID.rawValue,
          "workspaceTabID": paneIdentity.workspaceTabID.rawValue,
          "paneID": terminalID,
          "paneIndex": paneIdentity.paneIndex,
        ]
        if recreate {
          request["recreate"] = true
        } else if !environmentOverrides.isEmpty {
          request["environmentOverrides"] = environmentOverrides
        }
      } else if serverConnection.isLocal && !recreate {
        request["environment"] = environment.merging(hostConfiguration.environment) {
          _, configured in configured
        }
        if let command = hostConfiguration.command,
          let data = try? JSONEncoder().encode(command),
          let object = try? JSONSerialization.jsonObject(with: data)
        {
          request["command"] = object
        }
        // Like production launches, start in the home directory when the pane's directory is gone.
        var isDirectory: ObjCBool = false
        if let cwd, FileManager.default.fileExists(atPath: cwd, isDirectory: &isDirectory),
          isDirectory.boolValue
        {
          request["cwd"] = cwd
        }
      } else {
        request["hostDefaults"] = true
        if let cwd { request["cwd"] = cwd }
        if recreate { request["recreate"] = true }
      }
      if let appearance = appearanceObject() { request["appearance"] = appearance }
      if !serverConnection.isLocal {
        request["catchUp"] = true
        watchForwardedReplies(generation: expectedGeneration)
      }
      client.send(request)
      statusTask?.cancel()
      statusTask = nil
      if !serverConnection.isLocal { startForwardedHeartbeat(generation: expectedGeneration) }
    } catch {
      guard !Task.isCancelled, startupToken == token else { return }
      if serverConnection.isLocal {
        onConnectionStatus?("Local server disconnected. Reconnecting…")
        retryConnection()
      } else if error as? ForwardedTerminalError == .updateRequired {
        forwardedStatus = .updateRequired
      } else {
        forwardedConnectionEnded()
      }
    }
  }

  /// The server pushes status when anything changes, so a quiet forwarded stream asks only to
  /// prove the peer still answers. A local socket reports its own loss.
  private func startForwardedHeartbeat(generation expectedGeneration: Int) {
    // Silent for a quarter of the deadline is long enough to ask; checking every eighth keeps the
    // request well inside it.
    let silence = forwardedReplyTimeout / 4
    let tick = forwardedReplyTimeout / 8
    statusTask = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: tick)
        guard !Task.isCancelled, let self, generation == expectedGeneration else { return }
        // Status requires an attached terminal; a failed attach would answer with an error.
        guard receivedSnapshot, !awaitingStatus, let deadline = forwardedDeadline,
          ContinuousClock.now >= deadline - forwardedReplyTimeout + silence
        else { continue }
        awaitingStatus = true
        connection?.send(["op": "status"])
      }
    }
  }

  private func watchForwardedReplies(generation expectedGeneration: Int) {
    let clock = ContinuousClock()
    forwardedDeadline = clock.now + forwardedReplyTimeout
    forwardedDeadlineTask = Task { @MainActor [weak self] in
      while let deadline = self?.forwardedDeadline {
        try? await clock.sleep(until: deadline)
        guard !Task.isCancelled, let self, generation == expectedGeneration,
          var currentDeadline = forwardedDeadline
        else { return }
        // A long history is one frame, which a slow link needs more than the limit for.
        if let partial = connection?.lastPartialFrame {
          currentDeadline = max(currentDeadline, partial + forwardedReplyTimeout)
          forwardedDeadline = currentDeadline
        }
        if clock.now >= currentDeadline {
          forwardedConnectionEnded()
          return
        }
      }
    }
  }

  private func forwardedConnectionEnded() {
    // A follower's surface stays at the owner's grid, so its screen does not reflow while offline.
    disconnect(keepingGrid: true)
    guard !terminating else { return }
    forwardedStatus = .offline
    retryConnection()
  }

  private func retryConnection() {
    guard !retired, !terminating, surfaceAttached, retryTask == nil else { return }
    retryCount = min(retryCount + 1, 5)
    let delay = retryCount
    retryTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: (self?.retryDelayUnit ?? .seconds(1)) * delay)
      guard !Task.isCancelled, let self else { return }
      retryTask = nil
      connectWhenReady()
    }
  }

  /// Skips what is left of the backoff.
  func reconnectNow() {
    guard retryTask != nil else { return }
    retryTask?.cancel()
    retryTask = nil
    retryCount = 0
    connectWhenReady()
  }

  private func disconnect(keepingGrid: Bool = false) {
    generation += 1
    startupToken = nil
    connectionTask?.cancel()
    connectionTask = nil
    statusTask?.cancel()
    statusTask = nil
    resizeSnapshotTask?.cancel()
    resizeSnapshotTask = nil
    state.gate.release()
    forwardedDeadlineTask?.cancel()
    forwardedDeadlineTask = nil
    forwardedDeadline = nil
    awaitingStatus = false
    detachedProbe?.cancel()
    detachedProbe = nil
    retryTask?.cancel()
    retryTask = nil
    connection?.stop()
    connection = nil
    busy = !terminating && !lost
    receivedSnapshot = false
    lastOutputSequence = nil
    finishPaste(.outcomeUnknown)
    resetSizeOwnership(keepingGrid: keepingGrid)
  }

  private func resetSizeOwnership(keepingGrid: Bool = false) {
    finishWaitingForGrid(deliver: false)
    resizeSnapshot = nil
    resizeSnapshotTask?.cancel()
    resizeSnapshotTask = nil
    gridWaitBypassedFor = nil
    sizeOwner = nil
    proposedSize = nil
    if !keepingGrid, presentationGrid != nil {
      presentationGrid = nil
      onPresentationGridChanged?()
    }
  }

  private func finishWaitingForGrid(deliver: Bool) {
    guard let waitingForGrid else { return }
    self.waitingForGrid = nil
    waitingForGrid.timeout.cancel()
    waitingForGrid.finish(deliver)
  }

  private var reconnectingMessage: String {
    serverConnection.isLocal ? "Reconnecting to local server…" : "Reconnecting to linked server…"
  }

  func receive(_ line: Data, delivered: @escaping () -> Void = {}) {
    guard let frame = LocalServerFrame(line) else {
      delivered()
      return
    }
    receive(frame, delivered: delivered)
  }

  private func receive(_ frame: LocalServerFrame, delivered: @escaping () -> Void) {
    var deferred = false
    defer { if !deferred { delivered() } }
    let event = frame.event
    let type = frame.type
    if type == "inputAck" || (type == "error" && event["inputID"] != nil) {
      if let pendingPaste, event["inputID"] as? String == String(pendingPaste.id) {
        finishPaste(type == "inputAck" ? .delivered : .outcomeUnknown)
      }
      return
    }
    if type == "context" { return deliverScreen(event) }
    if type == "snapshot", let id = event["resizeSnapshotID"] as? String {
      if sizeOwner == false {
        guard let grid = presentationGrid, event["sizeOwner"] as? Bool == false,
          event["cols"] as? Int == grid.columns, event["rows"] as? Int == grid.rows
        else { return }
      } else {
        guard let snapshot = resizeSnapshot, snapshot.id == id, snapshot.sendAfter == nil,
          sizeOwner == true, event["sizeOwner"] as? Bool == true,
          requestedGrid == snapshot.grid, acknowledgedGrid == snapshot.grid,
          event["cols"] as? Int == snapshot.grid.columns,
          event["rows"] as? Int == snapshot.grid.rows
        else { return }
        resizeSnapshot = nil
      }
    }
    if type == "lost", managedResource != nil {
      disconnect()
      lost = true
      busy = false
      onManagedConnectionLost?()
      return
    }
    if type == "lost" {
      disconnect()
      if let directory = recoveryDirectory?() { cwd = directory }
      lost = true
      startNewShell()
      return
    }
    if type == "status", receivedSnapshot, !serverConnection.isLocal {
      // The server also pushes status after grid changes.
      awaitingStatus = false
      forwardedDeadline = ContinuousClock.now + forwardedReplyTimeout
    }
    if (event["pid"] as? Int ?? 0) > 0 { hasStarted = true }
    busy = event["busy"] as? Bool ?? busy
    if type == "exited" {
      // Committed layout removal clears the ordinary terminal's exit record.
      terminating = true
      finishPaste(.outcomeUnknown)
      if serverConnection.isLocal {
        onConnectionStatus?(nil)
      } else {
        disconnect()
        forwardedStatus = nil
      }
      let code = Int32(event["exitCode"] as? Int ?? 0)
      onExit?(
        .statusOnly(code < 0 ? .signaled(signal: -code) : .exited(code: code)))
      return
    }
    if type == "error" {
      if event["code"] as? String == "snapshot_too_large" {
        snapshotTooLarge = true
        disconnect()
        if serverConnection.isLocal {
          onSnapshotTooLarge?()
        } else {
          forwardedStatus = .snapshotTooLarge
        }
        return
      }
      if event["code"] as? String == "attach_retry" {
        disconnect()
        if serverConnection.isLocal { onConnectionStatus?(reconnectingMessage) }
        retryConnection()
        return
      }
      if managedResource != nil, !receivedSnapshot {
        disconnect()
        lost = true
        busy = false
        onManagedConnectionLost?()
        return
      }
      if recreate, !receivedSnapshot {
        disconnect()
        lost = true
        busy = false
        let message = event["message"] as? String ?? "request failed"
        if serverConnection.isLocal {
          onRecreateFailed?(message)
        } else {
          forwardedStatus = .launchFailed(message)
        }
        return
      }
      if !serverConnection.isLocal, !receivedSnapshot {
        disconnect()
        forwardedStatus = .launchFailed(event["message"] as? String ?? "request failed")
        return
      }
      // Keep transport failures separate from real child exit.
      feed(Data("\r\n[ibùdó server: \(event["message"] as? String ?? "request failed")]\r\n".utf8))
      return
    }
    let wasFollowing = presentationGrid != nil
    if type == "snapshot" || type == "status" {
      let previousGrid = presentationGrid
      applySizeObservation(event)
      if presentationGrid != previousGrid { gridWaitBypassedFor = nil }
      if presentationGrid != previousGrid, let onPresentationGridChanged {
        // Finish bytes from the previous grid before asking AppKit to resize.
        let eventGeneration = generation
        memory.waitForPendingOutput()
        // A detach closes this stream. Its replacement starts with a fresh snapshot.
        guard generation == eventGeneration, surfaceAttached else { return }
        onPresentationGridChanged()
      }
    }
    if wasFollowing || presentationGrid != nil, onPresentationGridChanged != nil,
      let expectedGrid = presentationGrid ?? requestedGrid, acknowledgedGrid != expectedGrid,
      gridWaitBypassedFor != expectedGrid
    {
      // Only a matching callback confirms the parser reached the intended grid.
      deferred = true
      let timeout = Task { @MainActor [weak self] in
        // Ghostty coalesces resizes over 25 ms and may skip the expected grid.
        // Bound the wait in case the matching callback never arrives.
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        if let self {
          finishWaitingForGrid(deliver: true)
        } else {
          delivered()
        }
      }
      waitingForGrid = (
        expectedGrid, timeout,
        { [weak self] ready in
          if ready, let self {
            // Keep subsequent frames moving while this grid remains unresolved.
            if acknowledgedGrid != expectedGrid { gridWaitBypassedFor = expectedGrid }
            receiveOutput(event, type: type)
          }
          delivered()
        }
      )
      return
    }
    receiveOutput(event, type: type)
  }

  private func applySizeObservation(_ event: [String: Any]) {
    let previouslyFollowing = presentationGrid != nil
    sizeOwner = event["sizeOwner"] as? Bool
    guard let sizeOwner, let columns = event["cols"] as? Int, let rows = event["rows"] as? Int,
      columns > 0, rows > 0
    else {
      presentationGrid = nil
      return
    }
    let grid = Grid(columns: columns, rows: rows)
    if !sizeOwner {
      resizeSnapshot = nil
      proposedSize = nil
      presentationGrid = grid
    } else if previouslyFollowing, requestedGrid != grid {
      // A reconnect can be promoted at the old owner's grid. Keep parsing at
      // that grid until the server reports the newly proposed pane size.
      presentationGrid = grid
      proposePaneGridIfFollowing()
    } else {
      if let previousGrid = presentationGrid {
        proposedSize = (grid, cellSize)
        // The grid may already have been acknowledged before the claim was confirmed.
        if previousGrid != grid { scheduleResizeSnapshot(for: grid) }
      }
      presentationGrid = nil
    }
  }

  private func receiveOutput(_ event: [String: Any], type: String) {
    guard let encoded = event["data"] as? String, let data = Data(base64Encoded: encoded) else {
      return
    }
    // A lagging viewer's resync snapshot follows skipped output; drop any partial escape it left behind.
    let filter = state.route.withLock { $0.filter }
    if type == "output" {
      let (echo, transport) = state.route.withLock { ($0.echo.output(.now), $0.transport) }
      if let echo { PerfTiming.logEcho(transport: transport, elapsed: echo) }
    }
    if type == "snapshot" { filter.reset() }
    feed(
      filter.receive(data, reportWorkingDirectory: onForwardedWorkingDirectory),
      isSnapshot: type == "snapshot")
    // After the feed: a resize callback on the surface's thread must never see a sequence
    // whose bytes are not yet queued as unparsed output.
    lastOutputSequence = event["sequence"] as? UInt64
    if type == "snapshot" {
      hasScreen = surfaceAttached
      if !receivedSnapshot, !serverConnection.isLocal {
        forwardedDeadline = ContinuousClock.now + forwardedReplyTimeout
      }
      if !receivedSnapshot {
        PerfTiming.logFirstSnapshotOnce()
        supportsInputAcknowledgements =
          supportsInputAcknowledgements && (event["inputAcknowledgements"] as? Bool == true)
      }
      receivedSnapshot = true
      environmentOverrides.removeAll()
      recreate = false
      retryCount = 0
      if serverConnection.isLocal {
        onConnectionStatus?(nil)
      } else {
        forwardedStatus = nil
      }
    }
  }

  /// One write per server message keeps a redraw from being drawn half-done. A full app mailbox
  /// parks the session's output queue, not the main thread, until the wakeup tick drains it.
  private func feed(_ data: Data, isSnapshot: Bool = false) {
    guard surfaceAttached else { return }
    if isSnapshot {
      memory.receiveReplay(data)
    } else {
      memory.receive(data)
    }
  }
}
