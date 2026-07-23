import Darwin
import Foundation
import IbudoCore
import Security

public struct SSHRemoteHelperSelfCheck: Sendable, Codable, Equatable {
  public let helperName: String
  public let helperVersion: String
  public let protocolVersion: UInt16
  public let platform: SSHRemoteHelperPlatform
  public let buildDigest: String
  public let capabilities: [SSHRemoteHelperCapability]

  public init(
    helperName: String,
    helperVersion: String,
    protocolVersion: UInt16,
    platform: SSHRemoteHelperPlatform,
    buildDigest: String,
    capabilities: [SSHRemoteHelperCapability]
  ) {
    self.helperName = helperName
    self.helperVersion = helperVersion
    self.protocolVersion = protocolVersion
    self.platform = platform
    self.buildDigest = buildDigest
    self.capabilities = capabilities
  }
}

public enum SSHRemoteHelperBootstrapError: Error, Sendable, Equatable {
  case invalidLocalManifest
  case unsupportedPlatform
  case manualConfigDrift
  case localProcessLaunchFailure
  case preHandshakeUnavailable
}

public enum SSHRemoteCapabilityDiagnosticOperation: String, Sendable, CaseIterable {
  case evaluateConfiguration = "evaluate_configuration"
  case probeHelper = "probe_helper"
  case uploadHelper = "upload_helper"
  case bootstrapHelper = "bootstrap_helper"
  case startPrimaryTransport = "start_primary_transport"
  case startFilesystemTransport = "start_filesystem_transport"
  case cleanupHelper = "cleanup_helper"
  case sessionTransition = "session_transition"
}

public enum SSHRemoteCapabilityDiagnosticResult: String, Sendable, CaseIterable {
  case started
  case succeeded
  case failed
  case degraded
  case ended
}

public struct SSHRemoteCapabilityDiagnosticEvent: Sendable, Equatable {
  public static let maximumDurationMilliseconds = 300_000

  public let operation: SSHRemoteCapabilityDiagnosticOperation
  public let role: SSHCapabilityProcessRole?
  public let state: SSHRemoteCapabilityState
  public let result: SSHRemoteCapabilityDiagnosticResult
  public let diagnostic: SSHRemoteCapabilityDiagnostic?
  public let durationMilliseconds: Int?
  public let protocolCategory: SSHRemoteCapabilityProtocolCategory?
  public let helperVersionCategory: SSHRemoteHelperVersionCategory?
  public let capabilityCount: Int?

  public init(
    operation: SSHRemoteCapabilityDiagnosticOperation,
    role: SSHCapabilityProcessRole?,
    state: SSHRemoteCapabilityState,
    result: SSHRemoteCapabilityDiagnosticResult,
    diagnostic: SSHRemoteCapabilityDiagnostic? = nil,
    durationMilliseconds: Int? = nil,
    protocolCategory: SSHRemoteCapabilityProtocolCategory? = nil,
    helperVersionCategory: SSHRemoteHelperVersionCategory? = nil,
    capabilityCount: Int? = nil
  ) {
    self.operation = operation
    self.role = role
    self.state = state
    self.result = result
    self.diagnostic = diagnostic
    self.durationMilliseconds = durationMilliseconds.map {
      min(max($0, 0), Self.maximumDurationMilliseconds)
    }
    self.protocolCategory = protocolCategory
    self.helperVersionCategory = helperVersionCategory
    self.capabilityCount = capabilityCount.map {
      min(max($0, 0), SSHRemoteHelperCapability.allCases.count)
    }
  }
}

struct SSHRemoteHelperShellCommand: Sendable, Equatable {
  let text: String

  init(script: String, arguments: [String]) throws {
    guard !script.isEmpty, !script.contains("\0"), !arguments.contains(where: { $0.contains("\0") })
    else {
      throw SSHRemoteHelperBootstrapError.invalidLocalManifest
    }
    text = (["sh", "-c", Self.quote(script), "sh"] + arguments.map(Self.quote))
      .joined(separator: " ")
  }

  private static func quote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
  }
}

public struct SSHRemoteHelperProcessRequest: Sendable, Equatable {
  public let role: SSHCapabilityProcessRole
  public let remoteCommand: String
  public let stdin: Data?
  fileprivate let shellCommand: SSHRemoteHelperShellCommand

  init(
    role: SSHCapabilityProcessRole,
    shellCommand: SSHRemoteHelperShellCommand,
    stdin: Data? = nil
  ) {
    self.role = role
    remoteCommand = shellCommand.text
    self.stdin = stdin
    self.shellCommand = shellCommand
  }
}

public struct SSHRemoteHelperProcessOutput: Sendable, Equatable {
  public let stdout: Data
  public let processID: pid_t?
  public let processGroupID: pid_t?

  public init(stdout: Data, processID: pid_t? = nil, processGroupID: pid_t? = nil) {
    self.stdout = stdout
    self.processID = processID
    self.processGroupID = processGroupID
  }
}

public protocol SSHRemoteHelperStreamingHandle: AnyObject, Sendable {
  var role: SSHCapabilityProcessRole { get }
  var processID: pid_t { get }
  var processGroupID: pid_t { get }
  func write(_ data: Data) async throws
  func read(maxBytes: Int) async throws -> Data?
  func acceptHandshake() async -> Bool
  func closeStdin() async
  func waitUntilExit(before deadline: ContinuousClock.Instant) async -> Bool
  func cancel()
  func wait() async -> SSHCapabilityProcessResult
}

public protocol SSHRemoteHelperProcessExecuting: Sendable {
  func run(_ request: SSHRemoteHelperProcessRequest) async throws -> SSHRemoteHelperProcessOutput
  func start(_ request: SSHRemoteHelperProcessRequest) async throws
    -> any SSHRemoteHelperStreamingHandle
}

extension SSHCapabilityStreamingProcess: SSHRemoteHelperStreamingHandle {
  public var role: SSHCapabilityProcessRole { identity.role }
}

public struct SSHRemoteHelperAdapterExecutor: SSHRemoteHelperProcessExecuting {
  private let contract: SSHCapabilityResolvedContract
  private let adapter: SSHCapabilityProcessAdapter

  public init(contract: SSHCapabilityResolvedContract, adapter: SSHCapabilityProcessAdapter) {
    self.contract = contract
    self.adapter = adapter
  }

  public func run(_ request: SSHRemoteHelperProcessRequest) async throws
    -> SSHRemoteHelperProcessOutput
  {
    let prepared: SSHCapabilityPreparedDestination
    do {
      prepared = try prepare(request)
    } catch {
      throw SSHRemoteHelperBootstrapCoordinator.bootstrapError(for: error)
    }
    let result: SSHCapabilityProcessResult
    do {
      result = try await adapter.run(prepared, stdin: request.stdin)
    } catch {
      throw SSHRemoteHelperBootstrapCoordinator.bootstrapError(for: error)
    }
    if Self.preHandshakeDiagnostic(for: result) != nil {
      throw SSHRemoteHelperBootstrapError.preHandshakeUnavailable
    }
    return SSHRemoteHelperProcessOutput(
      stdout: result.stdout,
      processID: result.processID,
      processGroupID: result.processGroupID
    )
  }

  static func preHandshakeDiagnostic(
    for result: SSHCapabilityProcessResult
  ) -> SSHRemoteCapabilityDiagnostic? {
    guard result.exitCode == 0, !result.timedOut, !result.cancelled,
      !result.stdoutTruncated, !result.stderrTruncated, result.stderr.isEmpty
    else {
      return .preHandshakeUnavailable
    }
    return nil
  }

  public func start(_ request: SSHRemoteHelperProcessRequest) async throws
    -> any SSHRemoteHelperStreamingHandle
  {
    guard request.role == .primary || request.role == .filesystem else {
      throw SSHRemoteHelperBootstrapError.preHandshakeUnavailable
    }
    do {
      return try await adapter.startStreaming(prepare(request))
    } catch {
      throw SSHRemoteHelperBootstrapCoordinator.bootstrapError(for: error)
    }
  }

  private func prepare(_ request: SSHRemoteHelperProcessRequest) throws
    -> SSHCapabilityPreparedDestination
  {
    let kind: SSHCapabilityDestinationCommandKind
    switch request.role {
    case .probe: kind = .probe
    case .upload: kind = .upload
    case .bootstrap: kind = .bootstrap
    case .cleanup: kind = .cleanup
    case .primary: kind = .primary
    case .filesystem: kind = .filesystem
    case .evaluation:
      throw SSHRemoteHelperBootstrapError.preHandshakeUnavailable
    }
    return try contract.prepareDestination(commandKind: kind)
      .appendingRemoteCommand(request.shellCommand)
  }
}

public final class SSHRemoteHelperBootstrapResult: @unchecked Sendable {
  public let selection: SSHRemoteHelperVerifiedArtifact
  public let primary: any SSHRemoteHelperStreamingHandle
  public let filesystem: any SSHRemoteHelperStreamingHandle
  private let onTransportsReady: @Sendable () async -> Void

  fileprivate init(
    selection: SSHRemoteHelperVerifiedArtifact,
    primary: any SSHRemoteHelperStreamingHandle,
    filesystem: any SSHRemoteHelperStreamingHandle,
    readiness: SSHRemoteHelperReadinessContinuation
  ) {
    self.selection = selection
    self.primary = primary
    self.filesystem = filesystem
    onTransportsReady = { await readiness.markReady() }
  }

  init(
    selection: SSHRemoteHelperVerifiedArtifact,
    primary: any SSHRemoteHelperStreamingHandle,
    filesystem: any SSHRemoteHelperStreamingHandle,
    onTransportsReady: @escaping @Sendable () async -> Void = {}
  ) {
    self.selection = selection
    self.primary = primary
    self.filesystem = filesystem
    self.onTransportsReady = onTransportsReady
  }

  public func markTransportsReady() async {
    await onTransportsReady()
  }
}

public struct SSHRemoteHelperBootstrapCoordinator: Sendable {
  private let bundleRootURL: URL
  let executor: any SSHRemoteHelperProcessExecuting
  private let randomHex: @Sendable () -> String
  private let diagnosticHandler: @Sendable (SSHRemoteCapabilityDiagnosticEvent) -> Void

  public init(
    bundleRootURL: URL,
    executor: any SSHRemoteHelperProcessExecuting,
    diagnosticHandler: @escaping @Sendable (SSHRemoteCapabilityDiagnosticEvent) -> Void = { _ in }
  ) {
    self.init(
      bundleRootURL: bundleRootURL,
      executor: executor,
      randomHex: Self.random128BitHex,
      diagnosticHandler: diagnosticHandler
    )
  }

  init(
    bundleRootURL: URL,
    executor: any SSHRemoteHelperProcessExecuting,
    randomHex: @escaping @Sendable () -> String,
    diagnosticHandler: @escaping @Sendable (SSHRemoteCapabilityDiagnosticEvent) -> Void = { _ in }
  ) {
    self.bundleRootURL = bundleRootURL
    self.executor = executor
    self.randomHex = randomHex
    self.diagnosticHandler = diagnosticHandler
  }

  public func start() async throws -> SSHRemoteHelperBootstrapResult {
    let catalog: SSHRemoteHelperVerifiedCatalog
    do {
      catalog = try SSHRemoteHelperBundleLocator(rootURL: bundleRootURL).load()
    } catch SSHRemoteHelperBundleLocatorError.unsupportedPlatform {
      throw SSHRemoteHelperBootstrapError.unsupportedPlatform
    } catch {
      throw SSHRemoteHelperBootstrapError.invalidLocalManifest
    }

    do {
      let nonce = try validatedNonce()
      let probe = try await runProbe(appVersion: catalog.manifest.appVersion)
      let selection = try catalog.select(platform: probe.platform)
      let expected = SSHRemoteHelperExpectation(selection: selection.selection)
      if probe.selfCheck != expected.selfCheck || probe.selfCheckOutput != expected.reuseOutput {
        try await install(selection: selection, expected: expected, nonce: nonce)
      }
      await installShellIntegrationBestEffort(
        selection: selection.selection,
        expected: expected,
        nonce: nonce
      )
      let primary = try await startTransport(.primary, expected: expected)
      let filesystem: any SSHRemoteHelperStreamingHandle
      do {
        filesystem = try await startTransport(.filesystem, expected: expected)
      } catch {
        primary.cancel()
        throw error
      }
      let readiness = SSHRemoteHelperReadinessContinuation(
        executor: executor,
        cleanup: try Self.cleanupRequest(expected: expected, nonce: nonce),
        diagnosticHandler: diagnosticHandler
      )
      return SSHRemoteHelperBootstrapResult(
        selection: selection,
        primary: primary,
        filesystem: filesystem,
        readiness: readiness
      )
    } catch let error as SSHRemoteHelperBootstrapError {
      throw error
    } catch SSHRemoteHelperBundleLocatorError.unsupportedPlatform {
      throw SSHRemoteHelperBootstrapError.unsupportedPlatform
    } catch {
      throw Self.bootstrapError(for: error)
    }
  }

  private func runProbe(appVersion: String) async throws -> SSHRemoteHelperProbe {
    let command = try SSHRemoteHelperShellCommand(
      script: Self.probeScript,
      arguments: [appVersion]
    )
    let output = try await run(
      SSHRemoteHelperProcessRequest(role: .probe, shellCommand: command),
      operation: .probeHelper,
      state: .probing
    )
    return try SSHRemoteHelperProbe.decode(output.stdout)
  }

  private func install(
    selection: SSHRemoteHelperVerifiedArtifact,
    expected: SSHRemoteHelperExpectation,
    nonce: String
  ) async throws {
    let candidate = "ibudo-upload-\(nonce)"
    let upload = try SSHRemoteHelperShellCommand(
      script: Self.uploadScript,
      arguments: [expected.appVersion, expected.platform.rawValue, candidate]
    )
    do {
      let uploadOutput = try await run(
        SSHRemoteHelperProcessRequest(
          role: .upload,
          shellCommand: upload,
          stdin: selection.bytes
        ),
        operation: .uploadHelper,
        state: .bootstrapping
      )
      guard uploadOutput.stdout.isEmpty else {
        throw SSHRemoteHelperBootstrapError.preHandshakeUnavailable
      }
    } catch {
      await removeCandidateBestEffort(expected: expected, candidate: candidate)
      throw Self.bootstrapError(for: error)
    }

    let bootstrap = try SSHRemoteHelperShellCommand(
      script: Self.bootstrapScript,
      arguments: [
        expected.appVersion, expected.platform.rawValue, candidate,
        expected.canonicalSelfCheck,
      ]
    )
    do {
      let bootstrapOutput = try await run(
        SSHRemoteHelperProcessRequest(role: .bootstrap, shellCommand: bootstrap),
        operation: .bootstrapHelper,
        state: .bootstrapping
      )
      guard bootstrapOutput.stdout.isEmpty else {
        throw SSHRemoteHelperBootstrapError.preHandshakeUnavailable
      }
    } catch {
      await removeCandidateBestEffort(expected: expected, candidate: candidate)
      throw Self.bootstrapError(for: error)
    }
  }

  private func removeCandidateBestEffort(
    expected: SSHRemoteHelperExpectation,
    candidate: String
  ) async {
    guard
      let command = try? SSHRemoteHelperShellCommand(
        script: Self.candidateRemovalScript,
        arguments: [expected.appVersion, expected.platform.rawValue, candidate]
      )
    else { return }
    _ = try? await run(
      SSHRemoteHelperProcessRequest(role: .cleanup, shellCommand: command),
      operation: .cleanupHelper,
      state: .bootstrapping
    )
  }

  private func startTransport(
    _ transport: RemoteCapabilityTransport,
    expected: SSHRemoteHelperExpectation
  ) async throws -> any SSHRemoteHelperStreamingHandle {
    let role: SSHCapabilityProcessRole = transport == .primary ? .primary : .filesystem
    let command = try SSHRemoteHelperShellCommand(
      script: Self.transportScript,
      arguments: [expected.appVersion, expected.platform.rawValue, transport.rawValue]
    )
    let operation: SSHRemoteCapabilityDiagnosticOperation =
      role == .primary ? .startPrimaryTransport : .startFilesystemTransport
    return try await start(
      SSHRemoteHelperProcessRequest(role: role, shellCommand: command),
      operation: operation
    )
  }

  private func run(
    _ request: SSHRemoteHelperProcessRequest,
    operation: SSHRemoteCapabilityDiagnosticOperation,
    state: SSHRemoteCapabilityState
  ) async throws -> SSHRemoteHelperProcessOutput {
    let start = ContinuousClock.now
    diagnosticHandler(
      SSHRemoteCapabilityDiagnosticEvent(
        operation: operation, role: request.role, state: state, result: .started))
    do {
      let output = try await executor.run(request)
      diagnosticHandler(
        SSHRemoteCapabilityDiagnosticEvent(
          operation: operation,
          role: request.role,
          state: state,
          result: .succeeded,
          durationMilliseconds: Self.elapsedMilliseconds(since: start)
        ))
      return output
    } catch {
      let error = Self.bootstrapError(for: error)
      diagnosticHandler(
        SSHRemoteCapabilityDiagnosticEvent(
          operation: operation,
          role: request.role,
          state: state,
          result: .failed,
          diagnostic: Self.diagnostic(for: error),
          durationMilliseconds: Self.elapsedMilliseconds(since: start)
        ))
      throw error
    }
  }

  private func start(
    _ request: SSHRemoteHelperProcessRequest,
    operation: SSHRemoteCapabilityDiagnosticOperation
  ) async throws -> any SSHRemoteHelperStreamingHandle {
    let start = ContinuousClock.now
    diagnosticHandler(
      SSHRemoteCapabilityDiagnosticEvent(
        operation: operation, role: request.role, state: .startingHelper, result: .started))
    do {
      let handle = try await executor.start(request)
      diagnosticHandler(
        SSHRemoteCapabilityDiagnosticEvent(
          operation: operation,
          role: request.role,
          state: .startingHelper,
          result: .succeeded,
          durationMilliseconds: Self.elapsedMilliseconds(since: start)
        ))
      return handle
    } catch {
      let error = Self.bootstrapError(for: error)
      diagnosticHandler(
        SSHRemoteCapabilityDiagnosticEvent(
          operation: operation,
          role: request.role,
          state: .startingHelper,
          result: .failed,
          diagnostic: Self.diagnostic(for: error),
          durationMilliseconds: Self.elapsedMilliseconds(since: start)
        ))
      throw error
    }
  }

  static func bootstrapError(for error: Error) -> SSHRemoteHelperBootstrapError {
    if let error = error as? SSHRemoteHelperBootstrapError { return error }
    if error is CancellationError { return .preHandshakeUnavailable }
    if let error = error as? SSHCapabilityLaunchResolverError,
      error == .manualConfigDrift
    {
      return .manualConfigDrift
    }
    return .localProcessLaunchFailure
  }

  static func diagnostic(
    for error: SSHRemoteHelperBootstrapError
  ) -> SSHRemoteCapabilityDiagnostic {
    switch error {
    case .manualConfigDrift: .manualConfigDrift
    case .localProcessLaunchFailure: .localProcessLaunchFailure
    case .preHandshakeUnavailable: .preHandshakeUnavailable
    case .invalidLocalManifest: .invalidLocalManifest
    case .unsupportedPlatform: .unsupportedPlatform
    }
  }

  static func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Int {
    let components = start.duration(to: .now).components
    let seconds = max(components.seconds, 0)
    let milliseconds = seconds.multipliedReportingOverflow(by: 1_000)
    guard !milliseconds.overflow else {
      return SSHRemoteCapabilityDiagnosticEvent.maximumDurationMilliseconds
    }
    let attoseconds = max(components.attoseconds, 0) / 1_000_000_000_000_000
    return min(
      Int(milliseconds.partialValue) + Int(attoseconds),
      SSHRemoteCapabilityDiagnosticEvent.maximumDurationMilliseconds
    )
  }

  private static func cleanupRequest(expected: SSHRemoteHelperExpectation, nonce: String) throws
    -> SSHRemoteHelperProcessRequest
  {
    let command = try SSHRemoteHelperShellCommand(
      script: cleanupScript,
      arguments: [expected.appVersion, expected.platform.rawValue, nonce]
    )
    return SSHRemoteHelperProcessRequest(role: .cleanup, shellCommand: command)
  }

  private static func random128BitHex() -> String {
    var bytes = [UInt8](repeating: 0, count: 16)
    let status = bytes.withUnsafeMutableBytes {
      SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!)
    }
    precondition(status == errSecSuccess)
    return bytes.map { String(format: "%02x", $0) }.joined()
  }

  private func validatedNonce() throws -> String {
    let nonce = randomHex()
    guard nonce.utf8.count == 32,
      nonce.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
    else {
      throw SSHRemoteHelperBootstrapError.invalidLocalManifest
    }
    return nonce
  }
}

private actor SSHRemoteHelperReadinessContinuation {
  private let executor: any SSHRemoteHelperProcessExecuting
  private let cleanup: SSHRemoteHelperProcessRequest
  private let diagnosticHandler: @Sendable (SSHRemoteCapabilityDiagnosticEvent) -> Void
  private var ran = false

  init(
    executor: any SSHRemoteHelperProcessExecuting,
    cleanup: SSHRemoteHelperProcessRequest,
    diagnosticHandler: @escaping @Sendable (SSHRemoteCapabilityDiagnosticEvent) -> Void
  ) {
    self.executor = executor
    self.cleanup = cleanup
    self.diagnosticHandler = diagnosticHandler
  }

  func markReady() async {
    guard !ran else { return }
    ran = true
    let start = ContinuousClock.now
    diagnosticHandler(
      SSHRemoteCapabilityDiagnosticEvent(
        operation: .cleanupHelper,
        role: .cleanup,
        state: .ready,
        result: .started
      ))
    do {
      _ = try await executor.run(cleanup)
      diagnosticHandler(
        SSHRemoteCapabilityDiagnosticEvent(
          operation: .cleanupHelper,
          role: .cleanup,
          state: .ready,
          result: .succeeded,
          durationMilliseconds: SSHRemoteHelperBootstrapCoordinator.elapsedMilliseconds(
            since: start)
        ))
    } catch {
      let error = SSHRemoteHelperBootstrapCoordinator.bootstrapError(for: error)
      diagnosticHandler(
        SSHRemoteCapabilityDiagnosticEvent(
          operation: .cleanupHelper,
          role: .cleanup,
          state: .ready,
          result: .failed,
          diagnostic: SSHRemoteHelperBootstrapCoordinator.diagnostic(for: error),
          durationMilliseconds: SSHRemoteHelperBootstrapCoordinator.elapsedMilliseconds(
            since: start)
        ))
    }
  }
}

private struct SSHRemoteHelperProbe {
  let platform: SSHRemoteHelperPlatform
  let selfCheck: SSHRemoteHelperSelfCheck?
  let selfCheckOutput: Data

  static func decode(_ data: Data) throws -> Self {
    guard data.count <= 64 * 1_024 else {
      throw SSHRemoteHelperBootstrapError.preHandshakeUnavailable
    }
    let fields = data.split(separator: 0, omittingEmptySubsequences: false)
    guard fields.count == 5, fields.last?.isEmpty == true,
      let os = String(data: fields[0], encoding: .utf8),
      let arch = String(data: fields[1], encoding: .utf8),
      let home = String(data: fields[2], encoding: .utf8),
      home.hasPrefix("/"), home.utf8.count <= 4_096
    else {
      throw SSHRemoteHelperBootstrapError.preHandshakeUnavailable
    }
    let platform: SSHRemoteHelperPlatform
    switch (os, arch) {
    case ("Linux", "x86_64"), ("Linux", "amd64"):
      platform = .linuxAMD64
    case ("Linux", "aarch64"), ("Linux", "arm64"):
      platform = .linuxARM64
    case ("Darwin", "arm64"):
      platform = .darwinARM64
    default:
      throw SSHRemoteHelperBootstrapError.unsupportedPlatform
    }
    let rawCheck = Data(fields[3])
    let check = rawCheck.isEmpty ? nil : try? decodeSelfCheck(rawCheck)
    return Self(platform: platform, selfCheck: check, selfCheckOutput: rawCheck)
  }

  private static func decodeSelfCheck(_ data: Data) throws -> SSHRemoteHelperSelfCheck {
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      Set(object.keys) == [
        "helperName", "helperVersion", "protocolVersion", "platform", "buildDigest",
        "capabilities",
      ]
    else {
      throw SSHRemoteHelperBootstrapError.preHandshakeUnavailable
    }
    do {
      return try JSONDecoder().decode(SSHRemoteHelperSelfCheck.self, from: data)
    } catch {
      throw SSHRemoteHelperBootstrapError.preHandshakeUnavailable
    }
  }
}

struct SSHRemoteHelperExpectation {
  let appVersion: String
  let platform: SSHRemoteHelperPlatform
  let selfCheck: SSHRemoteHelperSelfCheck

  init(selection: SSHRemoteHelperSelection) {
    appVersion = selection.appVersion
    platform = selection.platform
    selfCheck = SSHRemoteHelperSelfCheck(
      helperName: "ibudo-remote",
      helperVersion: selection.helperVersion,
      protocolVersion: selection.protocolVersion,
      platform: selection.platform,
      buildDigest: selection.sha256,
      capabilities: selection.capabilities
    )
  }

  var canonicalSelfCheck: String {
    let capabilities = selfCheck.capabilities.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
    return
      "{\"helperName\":\"ibudo-remote\",\"helperVersion\":\"\(selfCheck.helperVersion)\",\"protocolVersion\":\(selfCheck.protocolVersion),\"platform\":\"\(platform.rawValue)\",\"buildDigest\":\"\(selfCheck.buildDigest)\",\"capabilities\":[\(capabilities)]}"
  }

  var reuseOutput: Data { Data((canonicalSelfCheck + "\n").utf8) }
}

extension SSHRemoteHelperBootstrapCoordinator {
  fileprivate static let probeScript = """
    set -f
    os=$(uname -s) || exit 1
    arch=$(uname -m) || exit 1
    case "$os:$arch" in
      Linux:x86_64|Linux:amd64) platform=linux-amd64 ;;
      Linux:aarch64|Linux:arm64) platform=linux-arm64 ;;
      Darwin:arm64) platform=darwin-arm64 ;;
      *) platform=unsupported ;;
    esac
    home=${HOME-}
    case "$home" in /*) ;; *) exit 1 ;; esac
    for directory in "$home/.ibudo" "$home/.ibudo/bin" "$home/.ibudo/bin/ibudo-remote" "$home/.ibudo/bin/ibudo-remote/$1" "$home/.ibudo/bin/ibudo-remote/$1/$platform"; do
      if [ -e "$directory" ]; then
        [ -d "$directory" ] && [ ! -L "$directory" ] || exit 1
      fi
    done
    printf '%s\\0%s\\0%s\\0' "$os" "$arch" "$home"
    installed="$home/.ibudo/bin/ibudo-remote/$1/$platform/ibudo-remote"
    if [ -f "$installed" ] && [ ! -L "$installed" ] && [ -x "$installed" ]; then
      captured=$("$installed" self-check --format json 2>/dev/null; status=$?; printf '__ibudo_probe_status_%s' "$status")
      marker=__ibudo_probe_status_0
      case "$captured" in
        *"$marker") printf '%s' "${captured%"$marker"}" ;;
      esac
    fi
    printf '\\0'
    """

  fileprivate static let uploadScript = """
    set -f
    directory=$HOME
    for component in .ibudo bin ibudo-remote "$1" "$2"; do
      next="$directory/$component"
      [ ! -L "$next" ] || exit 1
      if [ ! -d "$next" ]; then mkdir "$next" || exit 1; fi
      [ -d "$next" ] && [ ! -L "$next" ] || exit 1
      directory=$next
    done
    candidate="$directory/$3"
    mkdir -p "$directory" || exit 1
    umask 077
    trap 'rm -f "$candidate"' 0 1 2 3 15
    cat > "$candidate" || exit 1
    chmod 600 "$candidate" || exit 1
    trap - 0 1 2 3 15
    """

  fileprivate static let bootstrapScript = """
    set -f
    directory="$HOME/.ibudo/bin/ibudo-remote/$1/$2"
    for checked in "$HOME/.ibudo" "$HOME/.ibudo/bin" "$HOME/.ibudo/bin/ibudo-remote" "$HOME/.ibudo/bin/ibudo-remote/$1" "$directory"; do
      [ -d "$checked" ] && [ ! -L "$checked" ] || exit 1
    done
    candidate="$directory/$3"
    installed="$directory/ibudo-remote"
    trap 'rm -f "$candidate"' 0 1 2 3 15
    [ -f "$candidate" ] && [ ! -L "$candidate" ] || exit 1
    chmod 700 "$candidate" || exit 1
    actual=$("$candidate" self-check --format json; status=$?; printf '__ibudo_status_%s' "$status")
    expected="$4
    __ibudo_status_0"
    [ "$actual" = "$expected" ] || exit 1
    chmod 755 "$candidate" || exit 1
    if [ -L "$installed" ] || { [ -e "$installed" ] && [ ! -f "$installed" ]; }; then
      rm -f "$installed" || exit 1
    fi
    [ ! -L "$installed" ] || exit 1
    if [ -e "$installed" ]; then [ -f "$installed" ] || exit 1; fi
    mv -f "$candidate" "$installed" || exit 1
    trap - 0 1 2 3 15
    """

  fileprivate static let transportScript = """
    set -f
    for checked in "$HOME/.ibudo" "$HOME/.ibudo/bin" "$HOME/.ibudo/bin/ibudo-remote" "$HOME/.ibudo/bin/ibudo-remote/$1" "$HOME/.ibudo/bin/ibudo-remote/$1/$2"; do
      [ -d "$checked" ] && [ ! -L "$checked" ] || exit 1
    done
    helper="$HOME/.ibudo/bin/ibudo-remote/$1/$2/ibudo-remote"
    exec "$helper" serve --stdio --transport "$3"
    """

  fileprivate static let candidateRemovalScript = """
    set -f
    directory="$HOME/.ibudo/bin/ibudo-remote/$1/$2"
    for checked in "$HOME/.ibudo" "$HOME/.ibudo/bin" "$HOME/.ibudo/bin/ibudo-remote" "$HOME/.ibudo/bin/ibudo-remote/$1" "$directory"; do
      [ -d "$checked" ] && [ ! -L "$checked" ] || exit 0
    done
    case "$3" in
      ibudo-upload-????????????????????????????????)
        nonce=${3#ibudo-upload-}
        case "$nonce" in *[!0-9a-f]*) exit 0 ;; esac ;;
      *) exit 0 ;;
    esac
    candidate="$directory/$3"
    [ -f "$candidate" ] && [ ! -L "$candidate" ] || exit 0
    rm -f "$candidate" || true
    exit 0
    """

  fileprivate static let cleanupScript = """
    set +f
    LC_ALL=C
    export LC_ALL
    root="$HOME/.ibudo/bin/ibudo-remote"
    active=$1
    platform=$2
    marker_nonce=$3
    removed=0
    previous=

    exists() { [ -e "$1" ] || [ -L "$1" ]; }
    safe_component() {
      case "$1" in ''|.|..|*[!A-Za-z0-9._-]*) return 1 ;; *) return 0 ;; esac
    }
    safe_nonce() {
      case "$1" in
        ????????????????????????????????)
          case "$1" in *[!0-9a-f]*) return 1 ;; *) return 0 ;; esac ;;
        *) return 1 ;;
      esac
    }
    safe_digest() {
      case "$1" in
        ????????????????????????????????????????????????????????????????)
          case "$1" in *[!0-9a-f]*) return 1 ;; *) return 0 ;; esac ;;
        *) return 1 ;;
      esac
    }
    safe_platform() {
      case "$1" in linux-amd64|linux-arm64|darwin-arm64) return 0 ;; *) return 1 ;; esac
    }
    valid_marker() {
      [ -f "$1" ] && [ ! -L "$1" ] || return 1
      mode=$(find "$1" -prune -type f -perm 0600 -exec printf x \\;) || return 1
      [ "$mode" = x ] || return 1
      value=$(cat "$1"; printf x) || return 1
      [ "$value" = 'ibudo-remote-success-v1
    x' ]
    }
    valid_helper() {
      [ -f "$1" ] && [ ! -L "$1" ] || return 1
      mode=$(find "$1" -prune -type f -perm 0755 -exec printf x \\;) || return 1
      [ "$mode" = x ]
    }
    safe_platform_tree() {
      directory=$1
      [ -d "$directory" ] && [ ! -L "$directory" ] || return 1
      helper_seen=0
      for entry in "$directory"/* "$directory"/.[!.]* "$directory"/..?*; do
        exists "$entry" || continue
        name=${entry##*/}
        case "$name" in
          ibudo-remote)
            valid_helper "$entry" || return 1
            helper_seen=1 ;;
          ibudo-remote-*)
            digest=${name#ibudo-remote-}
            safe_digest "$digest" && valid_helper "$entry" || return 1 ;;
          .ibudo-success)
            valid_marker "$entry" || return 1 ;;
          ibudo-upload-*)
            nonce=${name#ibudo-upload-}
            safe_nonce "$nonce" && [ -f "$entry" ] && [ ! -L "$entry" ] || return 1 ;;
          .ibudo-success-*.tmp)
            nonce=${name#.ibudo-success-}
            nonce=${nonce%.tmp}
            safe_nonce "$nonce" && [ -f "$entry" ] && [ ! -L "$entry" ] || return 1 ;;
          *) return 1 ;;
        esac
      done
      [ "$helper_seen" -eq 1 ]
    }
    safe_app_tree() {
      app=$1
      [ -d "$app" ] && [ ! -L "$app" ] || return 1
      platform_seen=0
      for child in "$app"/* "$app"/.[!.]* "$app"/..?*; do
        exists "$child" || continue
        name=${child##*/}
        safe_platform "$name" || return 1
        safe_platform_tree "$child" || return 1
        platform_seen=1
      done
      [ "$platform_seen" -eq 1 ]
    }
    successful_install() {
      app=$1
      safe_app_tree "$app" || return 1
      target="$app/$platform"
      [ -d "$target" ] && [ ! -L "$target" ] || return 1
      valid_helper "$target/ibudo-remote" || return 1
      valid_marker "$target/.ibudo-success"
    }
    remove_safe_app() {
      app=$1
      safe_app_tree "$app" || return 1
      for directory in "$app"/* "$app"/.[!.]* "$app"/..?*; do
        exists "$directory" || continue
        for entry in "$directory"/* "$directory"/.[!.]* "$directory"/..?*; do
          exists "$entry" || continue
          [ -f "$entry" ] && [ ! -L "$entry" ] || return 1
          rm -f "$entry" || return 1
        done
        rmdir "$directory" || return 1
      done
      rmdir "$app"
    }

    for checked in "$HOME/.ibudo" "$HOME/.ibudo/bin" "$root"; do
      [ -d "$checked" ] && [ ! -L "$checked" ] || exit 0
    done
    safe_component "$active" && safe_platform "$platform" && safe_nonce "$marker_nonce" || exit 0
    active_app="$root/$active"
    active_platform="$active_app/$platform"
    safe_app_tree "$active_app" || exit 0
    [ -d "$active_platform" ] && [ ! -L "$active_platform" ] || exit 0
    valid_helper "$active_platform/ibudo-remote" || exit 0
    marker="$active_platform/.ibudo-success"
    marker_temp="$active_platform/.ibudo-success-$marker_nonce.tmp"
    if exists "$marker" && { [ ! -f "$marker" ] || [ -L "$marker" ]; }; then exit 0; fi
    exists "$marker_temp" && exit 0
    umask 077
    (set -C; printf 'ibudo-remote-success-v1\n' > "$marker_temp") || exit 0
    chmod 600 "$marker_temp" || { rm -f "$marker_temp"; exit 0; }
    mv -f "$marker_temp" "$marker" || { rm -f "$marker_temp"; exit 0; }

    for path in "$root"/* "$root"/.[!.]* "$root"/..?*; do
      exists "$path" || continue
      [ -d "$path" ] && [ ! -L "$path" ] || continue
      name=${path##*/}
      safe_component "$name" || continue
      [ "$name" = "$active" ] && continue
      version=$name
      if [ -z "$previous" ] && successful_install "$path"; then
        previous=$version
      fi
    done

    for candidate in "$active_platform"/ibudo-upload-* "$active_platform"/.ibudo-success-*.tmp; do
      [ "$removed" -lt 8 ] || break
      [ -f "$candidate" ] && [ ! -L "$candidate" ] || continue
      name=${candidate##*/}
      case "$name" in
        ibudo-upload-*) nonce=${name#ibudo-upload-} ;;
        .ibudo-success-*.tmp) nonce=${name#.ibudo-success-}; nonce=${nonce%.tmp} ;;
        *) continue ;;
      esac
      safe_nonce "$nonce" || continue
      rm -f "$candidate" && removed=$((removed + 1))
    done

    for path in "$root"/* "$root"/.[!.]* "$root"/..?*; do
      [ "$removed" -lt 8 ] || break
      exists "$path" || continue
      [ -d "$path" ] && [ ! -L "$path" ] || continue
      name=${path##*/}
      safe_component "$name" || continue
      [ "$name" = "$active" ] && continue
      [ "$name" = "$previous" ] && continue
      remove_safe_app "$path" && removed=$((removed + 1))
    done
    exit 0
    """
}
