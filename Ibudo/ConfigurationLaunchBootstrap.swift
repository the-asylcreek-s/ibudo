import Foundation
import IbudoAppShell
import IbudoStorage

enum ConfigurationLaunchBootstrap {
  static func bootstrap(
    bootstrapper: ConfigurationBootstrapper = ConfigurationBootstrapper(),
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared
  ) {
    bootstrap(load: { try bootstrapper.bootstrap() }, recorder: recorder)
  }

  static func bootstrap(
    load: () throws -> ConfigurationBootstrapResult,
    recorder: AppLifecycleRecording
  ) {
    do {
      let result = try load()
      recorder.record(.configurationBootstrapLoaded(summaryDetail(result)))

      if !result.diagnostics.isEmpty {
        recorder.record(.configurationBootstrapWarning(diagnosticDetail(result.diagnostics)))
      }
    } catch {
      recorder.record(.configurationBootstrapWarning(failureDetail(error)))
    }
  }

  static func summaryDetail(_ result: ConfigurationBootstrapResult) -> String {
    [
      "config=\(result.configState.rawValue)",
      "keymap=\(result.keymapState.rawValue)",
      "diagnostics=\(result.diagnostics.count)",
      "created=\(result.createdFiles.count)"
    ].joined(separator: " ")
  }

  static func diagnosticDetail(_ diagnostics: [ConfigurationDiagnostic]) -> String {
    Dictionary(grouping: diagnostics) { diagnostic in
      "\(diagnostic.domain.rawValue):\(diagnostic.severity.rawValue)"
    }
    .map { key, values in "\(key)=\(values.count)" }
    .sorted()
    .joined(separator: " ")
  }

  static func failureDetail(_ error: Error) -> String {
    let nsError = error as NSError
    return "error_domain=\(sanitizedToken(nsError.domain)) error_code=\(nsError.code)"
  }

  private static func sanitizedToken(_ value: String) -> String {
    let allowedCharacters = CharacterSet(
      charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")

    return String(
      value.unicodeScalars.map { scalar in
        allowedCharacters.contains(scalar) ? Character(scalar) : "_"
      }
    )
  }
}
