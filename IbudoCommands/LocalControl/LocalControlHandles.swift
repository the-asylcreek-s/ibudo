import Foundation

public enum LocalControlHandle: Equatable, Sendable {
  public static let maxRawLength = 256
  public static let maxIdentityLength = 192

  case window(String)
  case workspace(String)
  case tab(String)
  case slot(String)
  case pane(String)

  public var rawValue: String {
    switch self {
    case .window(let id): "window:\(id)"
    case .workspace(let id): "workspace:\(id)"
    case .tab(let id): "tab:\(id)"
    case .slot(let id): "slot:\(id)"
    case .pane(let id): "pane:\(id)"
    }
  }

  public static func parse(_ rawValue: String) throws -> LocalControlHandle {
    guard rawValue.count <= maxRawLength else {
      throw LocalControlRequestError(code: .invalidSelector)
    }

    let parts = rawValue.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2, let prefix = parts.first, let value = parts.last else {
      throw LocalControlRequestError(code: .invalidSelector)
    }

    let id = String(value)
    guard isValidIdentity(id) else {
      throw LocalControlRequestError(code: .invalidSelector)
    }

    switch prefix {
    case "window":
      return .window(id)
    case "workspace":
      return .workspace(id)
    case "tab":
      return .tab(id)
    case "slot":
      return .slot(id)
    case "pane":
      return .pane(id)
    default:
      throw LocalControlRequestError(code: .invalidSelector)
    }
  }

  private static func isValidIdentity(_ value: String) -> Bool {
    guard !value.isEmpty, value.count <= maxIdentityLength, !value.hasPrefix("#"),
      !value.hasPrefix("%")
    else {
      return false
    }
    return value.allSatisfy { character in
      character.isLetter || character.isNumber || character == "-" || character == "_"
        || character == "."
    }
  }
}

public enum LocalControlSelector: Equatable, Sendable {
  case windowMain
  case workspaceActive
  case workspaceIndex(Int)
  case tabActive
  case tabIndex(Int)
  case paneFocused
  case paneLastTerminal
  case paneIndex(Int)

  public static func parse(_ rawValue: String) throws -> LocalControlSelector {
    guard rawValue.count <= LocalControlHandle.maxRawLength else {
      throw LocalControlRequestError(code: .invalidSelector)
    }

    switch rawValue {
    case "window:main":
      return .windowMain
    case "workspace:active":
      return .workspaceActive
    case "tab:active":
      return .tabActive
    case "pane:focused":
      return .paneFocused
    case "pane:last_terminal":
      return .paneLastTerminal
    default:
      break
    }

    if let index = parseIndex(rawValue, prefix: "workspace:#") {
      return .workspaceIndex(index)
    }
    if let index = parseIndex(rawValue, prefix: "tab:#") {
      return .tabIndex(index)
    }
    if let index = parseIndex(rawValue, prefix: "pane:#") {
      return .paneIndex(index)
    }
    throw LocalControlRequestError(code: .invalidSelector)
  }

  private static func parseIndex(_ rawValue: String, prefix: String) -> Int? {
    guard rawValue.hasPrefix(prefix) else {
      return nil
    }
    let suffix = rawValue.dropFirst(prefix.count)
    guard let index = Int(suffix), index > 0, String(index) == suffix else {
      return nil
    }
    return index
  }
}
