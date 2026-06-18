import Foundation
import IbudoCore

public enum TerminalShellIntegrationConfigScanner {
  public static func explicitStatus(
    in configuration: EffectiveTerminalConfiguration
  ) -> TerminalShellIntegrationStatus? {
    scan(configuration.postRecursiveContents)
      ?? scan(configuration.preRecursiveContents)
  }

  private static func scan(_ contents: String) -> TerminalShellIntegrationStatus? {
    contents
      .split(separator: "\n", omittingEmptySubsequences: false)
      .compactMap(status)
      .last
  }

  private static func status(_ line: Substring) -> TerminalShellIntegrationStatus? {
    let setting = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
    let pair = setting.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
    guard pair.count == 2 else {
      return nil
    }
    guard pair[0].trimmingCharacters(in: .whitespaces) == "shell-integration" else {
      return nil
    }

    switch normalizedValue(pair[1]) {
    case "none", "false":
      return .disabled
    case "detect", "true":
      return .requested
    default:
      return nil
    }
  }

  private static func normalizedValue(_ value: Substring) -> String {
    value
      .trimmingCharacters(in: .whitespaces)
      .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
      .lowercased()
  }
}
