import Foundation

public struct TerminalConfigSandwichRenderer: Sendable {
  public init() {}

  public func render(_ request: TerminalConfigSandwichRequest) -> EffectiveTerminalConfiguration {
    var preRecursiveSections: [(name: String, lines: [String])] = []
    var postRecursiveSections: [(name: String, lines: [String])] = []
    preRecursiveSections.append(
      ("ibudo_defaults", ["# ibudo defaults", "cursor-style = block", "cursor-style-blink = true",
        "clipboard-read = deny"]))

    if request.shouldReadImportedGhosttyConfig, let path = request.importedGhosttyConfigPath, !path.isEmpty {
      preRecursiveSections.append(("imported_ghostty", [#"config-file = "\#(escape(path))""#]))
    }

    let ibudoLines = request.explicitIbudoOverrides.flatMap(renderLines)
    if !ibudoLines.isEmpty {
      postRecursiveSections.append(("ibudo_toml", ibudoLines))
    }

    let appearanceLines = request.appearanceOverrides.flatMap(renderLines)
    if !appearanceLines.isEmpty {
      postRecursiveSections.append(("ibudo_appearance", appearanceLines))
    }

    let paneLines = request.paneOverrides.flatMap(renderLines)
    if !paneLines.isEmpty {
      postRecursiveSections.append(("pane_overrides", paneLines))
    }

    postRecursiveSections.append(("runtime_overrides", runtimeOverrideLines(environment: request.runtimeEnvironment)))

    let sections = preRecursiveSections + postRecursiveSections
    let preRecursiveContents = renderSections(preRecursiveSections)
    let postRecursiveContents = renderSections(postRecursiveSections)
    let contents = renderSections(sections)

    return EffectiveTerminalConfiguration(
      contents: contents,
      fingerprint: stableFingerprint(contents),
      layerNames: sections.map(\.name),
      preRecursiveContents: preRecursiveContents,
      postRecursiveContents: postRecursiveContents,
      diagnostics: request.diagnostics
    )
  }

  public func appendingRuntimeEnvironment(
    _ environment: [String: String],
    to configuration: EffectiveTerminalConfiguration,
    layerName: String
  ) -> EffectiveTerminalConfiguration {
    guard !environment.isEmpty else {
      return configuration
    }

    let lines = runtimeOverrideLines(environment: environment)
    let contents = appendingSection(layerName: layerName, lines: lines, to: configuration.contents)
    let postRecursiveContents =
      configuration.usesRecursiveConfigSandwich
      ? appendingSection(layerName: layerName, lines: lines, to: configuration.postRecursiveContents)
      : nil

    return EffectiveTerminalConfiguration(
      contents: contents,
      fingerprint: stableFingerprint(contents),
      layerNames: configuration.layerNames + [layerName],
      preRecursiveContents: configuration.usesRecursiveConfigSandwich
        ? configuration.preRecursiveContents : nil,
      postRecursiveContents: postRecursiveContents,
      diagnostics: configuration.diagnostics
    )
  }

  public func replacingContents(
    _ contents: String,
    of configuration: EffectiveTerminalConfiguration,
    layerName: String,
    diagnostics: [TerminalConfigDiagnostic]
  ) -> EffectiveTerminalConfiguration {
    EffectiveTerminalConfiguration(
      contents: contents,
      fingerprint: stableFingerprint(contents),
      layerNames: [layerName],
      diagnostics: configuration.diagnostics + diagnostics
    )
  }

  private func renderLines(_ override: TerminalConfigOverride) -> [String] {
    // Ghostty appends repeated font-family lines; an empty value resets the inherited list. The
    // imported bold/italic families and named styles belong to the replaced family, so reset them too.
    if case .fontFamily = override { return Self.fontFamilyResets + [render(override)] }
    return [render(override)]
  }

  private static let fontFamilyResets =
    ["", "-bold", "-italic", "-bold-italic"].map { #"font-family\#($0) = """# }
    + ["", "-bold", "-italic", "-bold-italic"].map { "font-style\($0) = default" }

  private func render(_ override: TerminalConfigOverride) -> String {
    switch override {
    case .fontFamily(let value):
      #"font-family = "\#(escape(value))""#
    case .fontSize(let value):
      "font-size = \(format(value))"
    case .fontWeight(let value):
      "font-variation = wght=\(value)"
    case .fontStyle(let value):
      #"font-style = "\#(escape(value))""#
    case .shellIntegration(let enabled):
      "shell-integration = \(enabled ? "detect" : "none")"
    case .background(let hex): "background = \(hex)"
    case .foreground(let hex): "foreground = \(hex)"
    case .cursorColor(let hex): "cursor-color = \(hex)"
    case .cursorText(let hex): "cursor-text = \(hex)"
    case .selectionBackground(let hex): "selection-background = \(hex)"
    case .selectionForeground(let hex): "selection-foreground = \(hex)"
    case .palette(let index, let hex): "palette = \(index)=\(hex)"
    case .custom(let key, let value):
      "\(key) = \(value)"
    }
  }

  private func renderSections(_ sections: [(name: String, lines: [String])]) -> String {
    guard !sections.isEmpty else {
      return ""
    }
    return sections
      .flatMap { section in ["# \(section.name)"] + section.lines }
      .joined(separator: "\n") + "\n"
  }

  private func appendingSection(layerName: String, lines: [String], to contents: String) -> String {
    let section = renderSections([(layerName, lines)])
    let trimmed = contents.trimmingCharacters(in: .newlines)
    guard !trimmed.isEmpty else {
      return section
    }
    return trimmed + "\n" + section
  }

  private func runtimeOverrideLines(environment: [String: String]) -> [String] {
    var lines = [
      "background-opacity = 0",
      "background-blur = 0",
    ]
    for pair in environment.sorted(by: { $0.key < $1.key }) {
      guard canRenderEnvKey(pair.key), canRenderEnvValue(pair.value) else {
        continue
      }
      lines.append("env = \(pair.key)=\(pair.value)")
    }
    return lines
  }

  private func canRenderEnvKey(_ value: String) -> Bool {
    canRenderEnvValue(value) && !value.isEmpty && !value.contains("=")
  }

  private func canRenderEnvValue(_ value: String) -> Bool {
    !value.contains("\n") && !value.contains("\r") && !value.contains("\0")
  }

  private func escape(_ value: String) -> String {
    value.replacingOccurrences(of: #"\"#, with: #"\\"#)
      .replacingOccurrences(of: #"""#, with: #"\""#)
      .replacingOccurrences(of: "\n", with: #"\n"#)
      .replacingOccurrences(of: "\r", with: #"\r"#)
      .replacingOccurrences(of: "\0", with: #"\0"#)
  }

  private func format(_ value: Double) -> String {
    value.rounded() == value ? "\(Int(value))" : "\(value)"
  }

  private func stableFingerprint(_ contents: String) -> String {
    var hash: UInt64 = 14_695_981_039_346_656_037
    for byte in contents.utf8 {
      hash ^= UInt64(byte)
      hash &*= 1_099_511_628_211
    }
    return String(hash, radix: 16)
  }
}
