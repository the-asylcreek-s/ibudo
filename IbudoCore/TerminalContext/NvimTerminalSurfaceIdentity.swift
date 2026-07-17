import Foundation

public struct NvimTmuxTerminalSurfaceIdentity: Sendable, Codable, Equatable, Hashable {
  public var socketPath: String
  public var serverPID: Int
  public var tmuxPaneID: String

  public init(
    socketPath: String,
    serverPID: Int,
    tmuxPaneID: String
  ) {
    self.socketPath = TerminalContextProviderDetailLimits.bounded(socketPath) ?? ""
    self.serverPID = serverPID
    self.tmuxPaneID = TerminalContextProviderDetailLimits.bounded(tmuxPaneID) ?? ""
  }

  private enum CodingKeys: String, CodingKey {
    case socketPath
    case serverPID
    case tmuxPaneID
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      socketPath: try container.decode(String.self, forKey: .socketPath),
      serverPID: try container.decode(Int.self, forKey: .serverPID),
      tmuxPaneID: try container.decode(String.self, forKey: .tmuxPaneID)
    )
  }
}

public enum NvimTerminalSurfaceIdentity: Sendable, Codable, Equatable, Hashable {
  case local
  case tmux(NvimTmuxTerminalSurfaceIdentity)
}
