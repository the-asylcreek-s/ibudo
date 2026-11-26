import CryptoKit
import Foundation
import IbudoCore
import IbudoServices
import Testing

@testable import IbudoTerminalRuntime

@Suite struct HostFileCopyTimingTests {
  private static let bytes = 100 * 1024 * 1024
  private static let chunkSize = 64 * 1024
  private static let environment = ProcessInfo.processInfo.environment

  @Test(.enabled(if: environment["IBUDO_COPY_SOCKET"] != nil))
  func measures100MiBThroughForwardedSocket() async throws {
    let socket = try #require(Self.environment["IBUDO_COPY_SOCKET"])
    let installation = try #require(Self.environment["IBUDO_COPY_SERVER_ID"])
    let path = try #require(Self.environment["IBUDO_COPY_REMOTE_PATH"])
    let root = (path as NSString).deletingLastPathComponent
    let expectedDigest = try #require(Self.environment["IBUDO_COPY_SHA256"]).lowercased()
    let transport = UnixServerServiceTransport(socketPath: socket)
    let client = ServerServiceClient(transport: transport)
    let identity = try await client.handshake(expectedServerID: installation).cursor.identity
    let boundClient = ServerServiceClient(transport: transport, boundIdentity: identity)
    let files = ServerFilesService(client: boundClient)

    var readElapsed: [Double] = []
    var readLatencies: [Double] = []
    for _ in 0..<3 {
      let first = try await files.read(
        root: "/", path: path, offset: 0, identity: identity, limit: 1)
      try #require(first.size == Self.bytes)
      var data = Data(capacity: Self.bytes)
      let started = ContinuousClock.now
      for offset in stride(from: 0, to: Self.bytes, by: Self.chunkSize) {
        let start = ContinuousClock.now
        let chunk = try await files.read(
          root: root, path: path, offset: offset, revision: first.revision, identity: identity
        )
        readLatencies.append(seconds(since: start))
        try #require(chunk.size == Self.bytes && chunk.data.count == Self.chunkSize)
        data.append(chunk.data)
      }
      readElapsed.append(seconds(since: started))
      try #require(Self.digest(data) == expectedDigest)
    }

    var copyElapsed: [Double] = []
    let copyLatencies = ReadLatencies()
    for _ in 0..<3 {
      let capture = try await HostFileCopySource.capture(
        client: boundClient, identity: identity, path: path, isCurrent: { true })
      try #require(capture.size == Int64(Self.bytes))
      let source = SSHFileCopyReader(
        basename: capture.basename, size: capture.size, validate: capture.validate,
        readChunk: { offset, count in
          let start = ContinuousClock.now
          let data = try await capture.readChunk(offset, count)
          await copyLatencies.record(seconds(since: start))
          return data
        })
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
      defer { try? FileManager.default.removeItem(at: folder) }
      let destination = try SSHLocalCopyFolder.capture(folder)
      let started = ContinuousClock.now
      let result = try await SSHFileDownloadTransfer.copy(source, to: destination)
      copyElapsed.append(seconds(since: started))
      let output = try Data(contentsOf: URL(filePath: result.path), options: .mappedIfSafe)
      try #require(output.count == Self.bytes && Self.digest(output) == expectedDigest)
    }
    Self.report("ServerFilesService.read", elapsed: readElapsed, latencies: readLatencies)
    Self.report("Local writer", elapsed: copyElapsed, latencies: await copyLatencies.samples)
  }

  private static func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  private static func report(_ label: String, elapsed: [Double], latencies: [Double]) {
    let median = percentile(0.5, in: elapsed)
    let p50 = percentile(0.5, in: latencies) * 1000
    let p95 = percentile(0.95, in: latencies) * 1000
    print(
      String(
        format: "%@ median %.3f s, %.2f MiB/s, read p50 %.2f ms, p95 %.2f ms",
        label, median, 100 / median, p50, p95
      ))
  }

  private static func percentile(_ fraction: Double, in samples: [Double]) -> Double {
    let ordered = samples.sorted()
    return ordered[Int(ceil(fraction * Double(ordered.count))) - 1]
  }
}

private func seconds(since start: ContinuousClock.Instant) -> Double {
  let duration = start.duration(to: .now).components
  return Double(duration.seconds) + Double(duration.attoseconds) / 1e18
}

private actor ReadLatencies {
  private(set) var samples: [Double] = []

  func record(_ seconds: Double) { samples.append(seconds) }
}
