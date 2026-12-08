import Foundation
import GhosttyKit

/// Resolved defaults shared with a host-owned terminal parser.
public struct TerminalResolvedAppearance: Codable, Sendable {
    public var colors: [String: String]
    public var palette: [String: String]
    public var cursorStyle: String
    public var cursorBlink: Bool
}

public struct TerminalResolvedCommand: Codable, Sendable {
    public var kind: String
    public var value: String?
    public var arguments: [String]?
}

/// Values from Ghostty's finalized configuration, including recursive imports.
public struct TerminalResolvedHostConfiguration: Codable, Sendable {
    public var command: TerminalResolvedCommand?
    public var environment: [String: String]
    public var cursorColor: String?
    public var cursorText: String?
    /// Ghostty's `scrollback-limit`, in bytes.
    public var scrollbackLimit: UInt
    /// Ghostty's `scrollback-limit-lines`; nil when unlimited.
    public var scrollbackLimitLines: UInt?
    /// Ghostty's `font-family` list; empty means unset. Nil when the framework predates the field.
    public var fontFamily: [String]?
    /// Ghostty's `font-size`. Nil when the framework predates the field.
    public var fontSize: Double?
}

extension TerminalController {
    public var resolvedHostConfiguration: TerminalResolvedHostConfiguration? {
        #if GHOSTTY_HOST_CONFIGURATION
        guard let config else { return nil }
        let exported = ghostty_config_host_configuration(config)
        defer { ghostty_string_free(exported) }
        guard let pointer = exported.ptr else { return nil }
        let data = Data(bytes: pointer, count: Int(exported.len))
        return try? JSONDecoder().decode(TerminalResolvedHostConfiguration.self, from: data)
        #else
        return nil
        #endif
    }

    public var resolvedAppearance: TerminalResolvedAppearance? {
        guard let config else { return nil }
        func read<T>(_ key: String, into value: inout T) -> Bool {
            key.withCString { ghostty_config_get(config, &value, $0, UInt(key.utf8.count)) }
        }
        func hex(_ color: ghostty_config_color_s) -> String {
            String(format: "#%02x%02x%02x", color.r, color.g, color.b)
        }
        var colors: [String: String] = [:]
        for key in ["foreground", "background"] {
            var color = ghostty_config_color_s()
            if read(key, into: &color) { colors[key] = hex(color) }
        }
        guard colors["foreground"] != nil, colors["background"] != nil else { return nil }
        colors["cursor-color"] = resolvedHostConfiguration?.cursorColor
        var paletteValue = ghostty_config_palette_s()
        var palette: [String: String] = [:]
        if read("palette", into: &paletteValue) {
            withUnsafeBytes(of: paletteValue.colors) { bytes in
                for (index, color) in bytes.bindMemory(to: ghostty_config_color_s.self).enumerated() {
                    palette[String(index)] = hex(color)
                }
            }
        }
        var style: UnsafePointer<CChar>?
        let cursorStyle = read("cursor-style", into: &style) ? style.map { String(cString: $0) } : nil
        var blink = true
        _ = read("cursor-style-blink", into: &blink)
        return TerminalResolvedAppearance(
            colors: colors, palette: palette,
            cursorStyle: cursorStyle == "bar" || cursorStyle == "underline" ? cursorStyle! : "block",
            cursorBlink: blink
        )
    }
}
