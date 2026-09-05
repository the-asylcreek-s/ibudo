import Foundation

public enum TmuxPaneEvent: Equatable, Sendable {
  case commandFinished(exitCode: Int?, durationNanos: UInt64)
  case desktopNotification(title: String, body: String)
}

public enum TmuxControlEvent: Equatable, Sendable {
  case pane(paneID: String, kind: TmuxPaneEvent)
  case clientDetached(name: String)
  case clientSessionChanged(name: String, sessionID: String)
}

public struct TmuxControlEventParser: Sendable {
  private enum Mode: Sendable {
    case ground, escape, osc, oscEscape, discardedOSC, discardedOSCEscape, string, stringEscape
  }

  private struct PaneState: Sendable {
    var mode = Mode.ground
    var payload: [UInt8] = []
    var commandStartedAt: UInt64?
  }

  private let maximumControlLineBytes: Int
  private let maximumOSCPayloadBytes: Int
  private let maximumPaneCount: Int
  private var line: [UInt8] = []
  private var discardingLine = false
  private var insideCommandResponse = false
  private var panes: [String: PaneState] = [:]
  private var paneOrder: [String] = []

  public init(
    maximumControlLineBytes: Int = 65_536,
    maximumOSCPayloadBytes: Int = 4_096,
    maximumPaneCount: Int = 256
  ) {
    self.maximumControlLineBytes = max(1, maximumControlLineBytes)
    self.maximumOSCPayloadBytes = max(1, maximumOSCPayloadBytes)
    self.maximumPaneCount = max(1, maximumPaneCount)
  }

  public mutating func consume(_ data: Data, nowNanoseconds: UInt64) -> [TmuxControlEvent] {
    var events: [TmuxControlEvent] = []
    for byte in data {
      if byte == 10 {
        if !discardingLine { consumeLine(now: nowNanoseconds, events: &events) }
        line.removeAll(keepingCapacity: true)
        discardingLine = false
      } else if !discardingLine {
        if line.count < maximumControlLineBytes {
          line.append(byte)
        } else {
          line.removeAll(keepingCapacity: true)
          panes.removeAll()
          paneOrder.removeAll()
          discardingLine = true
        }
      }
    }
    return events
  }

  private mutating func consumeLine(now: UInt64, events: inout [TmuxControlEvent]) {
    if line.starts(with: "%end ".utf8) || line.starts(with: "%error ".utf8) {
      insideCommandResponse = false
      return
    }
    guard !insideCommandResponse else { return }
    if line.starts(with: "%begin ".utf8) {
      insideCommandResponse = true
      return
    }
    let fields = line.split(separator: 32, maxSplits: 2, omittingEmptySubsequences: false)
    if fields.count >= 2, fields[0].elementsEqual("%client-detached".utf8) {
      let name = String(decoding: line.dropFirst("%client-detached ".utf8.count), as: UTF8.self)
      if !name.isEmpty { events.append(.clientDetached(name: name)) }
      return
    }
    if fields.count == 3, fields[0].elementsEqual("%client-session-changed".utf8) {
      let session = fields[2].prefix { $0 != 32 }
      guard !fields[1].isEmpty, session.first == 36, session.count > 1,
        session.dropFirst().allSatisfy({ (48...57).contains($0) }) else { return }
      events.append(.clientSessionChanged(
        name: String(decoding: fields[1], as: UTF8.self),
        sessionID: String(decoding: session, as: UTF8.self)))
      return
    }
    guard fields.count == 3, fields[0].elementsEqual("%output".utf8),
      fields[1].first == 37, fields[1].count > 1,
      fields[1].dropFirst().allSatisfy({ (48...57).contains($0) }), fields[1].count <= 21
    else { return }
    let paneID = String(decoding: fields[1], as: UTF8.self)
    guard let bytes = decodeOutput(fields[2]) else {
      panes.removeValue(forKey: paneID)
      paneOrder.removeAll { $0 == paneID }
      return
    }
    var state = panes[paneID] ?? PaneState()
    for byte in bytes {
      consume(byte, state: &state, paneID: paneID, now: now, events: &events)
    }
    paneOrder.removeAll { $0 == paneID }
    if panes[paneID] == nil, paneOrder.count >= maximumPaneCount {
      panes.removeValue(forKey: paneOrder.removeFirst())
    }
    paneOrder.append(paneID)
    panes[paneID] = state
  }

  private func decodeOutput(_ encoded: ArraySlice<UInt8>) -> [UInt8]? {
    var decoded: [UInt8] = []
    var index = encoded.startIndex
    while index < encoded.endIndex {
      let byte = encoded[index]
      index += 1
      if byte != 92 {
        decoded.append(byte)
        continue
      }
      guard encoded.endIndex - index >= 3 else { return nil }
      let digits = encoded[index..<(index + 3)]
      guard digits.allSatisfy({ (48...55).contains($0) }), digits.first! <= 51 else { return nil }
      decoded.append(digits.reduce(UInt8(0)) { $0 * 8 + ($1 - 48) })
      index += 3
    }
    return decoded
  }

  private func consume(
    _ byte: UInt8, state: inout PaneState, paneID: String, now: UInt64,
    events: inout [TmuxControlEvent]
  ) {
    switch state.mode {
    case .ground:
      if byte == 27 { state.mode = .escape }
    case .escape:
      switch byte {
      case 93: state.mode = .osc
      case 80, 88, 94, 95: state.mode = .string
      case 27: break
      default: state.mode = .ground
      }
    case .string:
      if byte == 27 { state.mode = .stringEscape }
    case .stringEscape:
      state.mode = byte == 92 ? .ground : .string
    case .osc:
      if byte == 7 {
        finishOSC(state: &state, paneID: paneID, now: now, events: &events)
      } else if byte == 27 {
        state.mode = .oscEscape
      } else if state.payload.count < maximumOSCPayloadBytes {
        state.payload.append(byte)
      } else {
        state.payload.removeAll(keepingCapacity: true)
        state.commandStartedAt = nil
        state.mode = .discardedOSC
      }
    case .oscEscape:
      if byte == 92 {
        finishOSC(state: &state, paneID: paneID, now: now, events: &events)
      } else {
        state.payload.removeAll(keepingCapacity: true)
        state.mode = byte == 7 ? .ground : .discardedOSC
      }
    case .discardedOSC:
      if byte == 7 { state.mode = .ground }
      if byte == 27 { state.mode = .discardedOSCEscape }
    case .discardedOSCEscape:
      state.mode = (byte == 92 || byte == 7) ? .ground : .discardedOSC
    }
  }

  private func finishOSC(
    state: inout PaneState, paneID: String, now: UInt64, events: inout [TmuxControlEvent]
  ) {
    defer {
      state.mode = .ground
      state.payload.removeAll(keepingCapacity: true)
    }
    guard let payload = String(bytes: state.payload, encoding: .utf8) else { return }
    let fields = payload.split(separator: ";", maxSplits: 3, omittingEmptySubsequences: false)
    guard fields.count >= 2 else { return }
    switch fields[0] {
    case "9":
      guard fields[1] != "4" else { return }
      let body = String(payload.dropFirst(2))
      guard !body.isEmpty else { return }
      events.append(.pane(paneID: paneID, kind: .desktopNotification(title: "", body: body)))
    case "777":
      guard fields.count == 4, fields[1] == "notify" else { return }
      let title = String(fields[2]), body = String(fields[3])
      guard !title.isEmpty || !body.isEmpty else { return }
      events.append(.pane(paneID: paneID, kind: .desktopNotification(title: title, body: body)))
    case "133":
      switch fields[1] {
      case "A": state.commandStartedAt = nil
      case "C": state.commandStartedAt = now
      case "D":
        let startedAt = state.commandStartedAt
        state.commandStartedAt = nil
        guard let startedAt, now >= startedAt else { return }
        var exitCode: Int?
        if fields.count >= 3, !fields[2].isEmpty {
          guard fields[2].allSatisfy({ $0.isASCII && $0.isNumber }),
            let value = Int(fields[2]) else { return }
          exitCode = value
        }
        events.append(.pane(paneID: paneID, kind: .commandFinished(
          exitCode: exitCode, durationNanos: now - startedAt)))
      default: break
      }
    default: break
    }
  }
}
