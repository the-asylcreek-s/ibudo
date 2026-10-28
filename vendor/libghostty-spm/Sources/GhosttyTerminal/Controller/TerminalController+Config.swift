//
//  TerminalController+Config.swift
//  libghostty-spm
//

import Foundation
import GhosttyKit

extension TerminalController {
    @discardableResult
    public func updateConfigSource(_ source: ConfigSource) -> Bool {
        switch Self.prepareConfig(source: source) {
        case let .success(value):
            // Appearance changes must resolve from the last accepted reload.
            baseConfigSource = source
            baseConfigTemplate = value.renderedContents
            applyPreparedConfigToRuntime(value, source: source)
            return true

        case let .failure(issue):
            lastConfigurationIssue = issue.description
            Self.reportConfigurationIssue(issue.description)
            return false
        }
    }

    func applyResolvedConfig(
        _ resolved: (source: ConfigSource, contents: String),
        willChange: (() -> Void)?,
        applyState: () -> Void = {}
    ) -> Bool {
        guard resolved.source != configSource else {
            // ObservableObject subscribers expect will-change semantics.
            willChange?()
            applyState()
            renderedConfigContents = resolved.contents
            return true
        }

        switch Self.prepareConfig(source: resolved.source) {
        case let .success(prepared):
            // Notify after validation succeeds, but before committed state
            // changes become visible through computed TerminalViewState APIs.
            willChange?()
            applyState()
            applyPreparedConfigToRuntime(prepared, source: resolved.source)
            return true

        case let .failure(issue):
            lastConfigurationIssue = issue.description
            Self.reportConfigurationIssue(issue.description)
            return false
        }
    }

    private func applyPreparedConfigToRuntime(_ prepared: PreparedConfig, source: ConfigSource) {
        let previousConfig = config
        let previousManagedConfigURLs = managedConfigURLs
        let nextConfig = prepared.rawValue

        if let app {
            ghostty_app_update_config(app, nextConfig)
        }

        for bridge in retainedBridges {
            guard let surface = bridge.rawSurface else { continue }
            ghostty_surface_update_config(surface, nextConfig)
        }

        applyPreparedConfig(prepared, source: source)

        if let previousConfig {
            ghostty_config_free(previousConfig)
        }

        for previousManagedConfigURL in previousManagedConfigURLs
        where !managedConfigURLs.contains(previousManagedConfigURL) {
            try? FileManager.default.removeItem(at: previousManagedConfigURL)
        }
    }

    func applyInitialConfig(source: ConfigSource) {
        switch Self.prepareConfig(source: source) {
        case let .success(prepared):
            applyPreparedConfig(prepared, source: source)

        case let .failure(issue):
            lastConfigurationIssue = issue.description
            Self.reportConfigurationIssue(issue.description)

            guard source != .none else { return }
            guard case let .success(fallback) = Self.prepareConfig(source: ConfigSource.none) else {
                return
            }
            applyPreparedConfig(fallback, source: .none)
        }
    }

    func createApp() {
        guard let cfg = config else { return }

        let userdata = Unmanaged.passUnretained(self).toOpaque()

        var runtimeConfig = ghostty_runtime_config_s()
        runtimeConfig.userdata = userdata
        runtimeConfig.supports_selection_clipboard = false
        runtimeConfig.wakeup_cb = terminalControllerWakeupCallback
        runtimeConfig.action_cb = terminalControllerActionCallback
        runtimeConfig.close_surface_cb = terminalControllerCloseSurfaceCallback
        runtimeConfig.write_clipboard_cb = terminalControllerWriteClipboardCallback
        runtimeConfig.read_clipboard_cb = terminalControllerReadClipboardCallback
        runtimeConfig.confirm_read_clipboard_cb = terminalControllerConfirmReadClipboardCallback

        app = ghostty_app_new(&runtimeConfig, cfg)
    }

    private static func prepareConfig(
        source: ConfigSource
    ) -> Result<PreparedConfig, ConfigurationIssue> {
        let resolvedContents: String
        let configPath: String
        let postRecursiveConfigPath: String?
        let managedConfigURLs: [URL]

        switch source {
        case .none:
            resolvedContents = defaultRenderedConfig
            switch writeManagedConfig(contents: resolvedContents) {
            case let .success(url):
                managedConfigURLs = [url]
                configPath = url.path
                postRecursiveConfigPath = nil
            case let .failure(issue):
                return .failure(issue)
            }

        case let .generated(contents):
            resolvedContents = contents
            switch writeManagedConfig(contents: contents) {
            case let .success(url):
                managedConfigURLs = [url]
                configPath = url.path
                postRecursiveConfigPath = nil
            case let .failure(issue):
                return .failure(issue)
            }

        case let .generatedSandwich(preRecursive, postRecursive):
            resolvedContents = Self.renderedSandwichContents(
                preRecursive: preRecursive,
                postRecursive: postRecursive
            )
            switch writeManagedConfig(contents: preRecursive) {
            case let .success(preRecursiveURL):
                switch writeManagedConfig(contents: postRecursive) {
                case let .success(postRecursiveURL):
                    managedConfigURLs = [preRecursiveURL, postRecursiveURL]
                    configPath = preRecursiveURL.path
                    postRecursiveConfigPath = postRecursiveURL.path
                case let .failure(issue):
                    try? FileManager.default.removeItem(at: preRecursiveURL)
                    return .failure(issue)
                }
            case let .failure(issue):
                return .failure(issue)
            }

        case let .file(path):
            do {
                resolvedContents = try String(contentsOfFile: path, encoding: .utf8)
            } catch {
                return .failure(ConfigurationIssue("failed to load ghostty config template: \(error)"))
            }
            managedConfigURLs = []
            configPath = path
            postRecursiveConfigPath = nil
        }

        guard let rawValue = ghostty_config_new() else {
            removeManagedConfigURLs(managedConfigURLs)
            return .failure(ConfigurationIssue("ghostty_config_new returned nil"))
        }

        ghostty_config_load_file(rawValue, configPath)
        ghostty_config_load_recursive_files(rawValue)
        if let postRecursiveConfigPath {
            ghostty_config_load_file(rawValue, postRecursiveConfigPath)
        }
        ghostty_config_finalize(rawValue)

        let diagnostics = configDiagnostics(from: rawValue)
        guard diagnostics.isEmpty else {
            ghostty_config_free(rawValue)
            removeManagedConfigURLs(managedConfigURLs)
            return .failure(
                ConfigurationIssue("ghostty config diagnostics: \(diagnostics.joined(separator: " | "))")
            )
        }

        return .success(
            PreparedConfig(
                rawValue: rawValue,
                managedConfigURLs: managedConfigURLs,
                renderedContents: resolvedContents
            )
        )
    }

    private static func writeManagedConfig(contents: String) -> Result<URL, ConfigurationIssue> {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ghostty-config-\(UUID().uuidString)")
            .appendingPathExtension("conf")

        do {
            try contents.write(to: url, atomically: true, encoding: .utf8)
            return .success(url)
        } catch {
            return .failure(ConfigurationIssue("failed to write generated ghostty config: \(error)"))
        }
    }

    private static func removeManagedConfigURLs(_ urls: [URL]) {
        for url in urls {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private static func configDiagnostics(from config: ghostty_config_t) -> [String] {
        let count = ghostty_config_diagnostics_count(config)
        guard count > 0 else { return [] }

        return (0 ..< count).compactMap { index in
            let diagnostic = ghostty_config_get_diagnostic(config, index)
            guard let message = diagnostic.message else { return nil }
            return String(cString: message)
        }
    }

    private static func reportConfigurationIssue(_ message: String) {
        NSLog("GhosttyTerminal configuration issue: %@", message)
    }

    private func applyPreparedConfig(_ prepared: PreparedConfig, source: ConfigSource) {
        config = prepared.rawValue
        managedConfigURLs = prepared.managedConfigURLs
        renderedConfigContents = prepared.renderedContents
        configSource = source
        lastConfigurationIssue = nil
    }
}
