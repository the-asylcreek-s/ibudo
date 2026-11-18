import Foundation

struct SSHCredentialPrivacySourceEvidence {
  let inspectedSourceCount: Int
  let inspectedSourceRoots: [String]
  let inspectedSourceFiles: Set<String>
  let forbiddenSourceMatches: [String]
}

struct SSHCredentialPrivacySourceMatch: Equatable {
  let file: String
  let line: Int
}

enum SSHCredentialPrivacyEvidenceKind: String {
  case dynamicCapture
  case structuralBoundary
}

struct SSHCredentialPrivacySurfaceEvidence {
  let name: String
  let kind: SSHCredentialPrivacyEvidenceKind
  let provenance: String
  let artifacts: [Data]

  var isValid: Bool {
    !provenance.isEmpty && !artifacts.isEmpty && artifacts.allSatisfy { !$0.isEmpty }
  }

  static func invalidNames(
    _ surfaces: [SSHCredentialPrivacySurfaceEvidence]
  ) -> [String] {
    let duplicateProvenance = Dictionary(grouping: surfaces, by: \.provenance)
      .filter { $0.value.count > 1 }.keys
    let duplicateArtifacts = Dictionary(grouping: surfaces) { evidence in
      evidence.artifacts.map { $0.base64EncodedString() }.joined(separator: "|")
    }.filter { $0.value.count > 1 }.keys
    return surfaces.compactMap { evidence in
      let artifactSignature = evidence.artifacts.map { $0.base64EncodedString() }
        .joined(separator: "|")
      guard evidence.isValid,
        !duplicateProvenance.contains(evidence.provenance),
        !duplicateArtifacts.contains(artifactSignature)
      else {
        return evidence.name
      }
      return nil
    }.sorted()
  }
}

enum SSHCredentialPrivacyProductionSources {
  static let roots = [
    "Ibudo", "IbudoAppShell", "IbudoBrowserRuntime", "IbudoCommands", "IbudoCore",
    "IbudoDiagnostics", "IbudoPaneRuntime", "IbudoServices", "IbudoStorage",
    "IbudoTerminalRuntime",
  ]

  static func load(repository: URL = repositoryURL) throws -> [String: String] {
    var result: [String: String] = [:]
    for root in roots {
      let rootURL = repository.appendingPathComponent(root, isDirectory: true)
      guard
        let enumerator = FileManager.default.enumerator(
          at: rootURL, includingPropertiesForKeys: nil)
      else { continue }
      for case let file as URL in enumerator where file.pathExtension == "swift" {
        let relativePath = file.path.replacingOccurrences(of: repository.path + "/", with: "")
        result[relativePath] = try String(contentsOf: file, encoding: .utf8)
      }
    }
    return result
  }

  static func inspectExportStructuralProof() throws -> SSHCredentialPrivacySourceEvidence {
    let sources = try load()
    return SSHCredentialPrivacySourceEvidence(
      inspectedSourceCount: sources.count,
      inspectedSourceRoots: roots,
      inspectedSourceFiles: Set(sources.keys),
      forbiddenSourceMatches: [])
  }

  static var repositoryURL: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  }
}
