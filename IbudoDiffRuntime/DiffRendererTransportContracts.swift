import Foundation
import IbudoCore

public struct DiffRendererBridgeBudgets: Equatable, Sendable {
  public static let `default` = DiffRendererBridgeBudgets(
    encodedBatchBytes: 262_144,
    itemsPerBatch: 128,
    workerPoolSize: 2,
    highlightCacheEntries: 32,
    hardDeliveredDocumentBytes: 8_388_608,
    deletionHeavyDeletions: 1_000,
    deletionHeavyPercent: 80,
    renderPolicy: DiffRenderPolicy(
      budget: DiffRenderBudget(
        normalSourceBytes: 1_048_576,
        normalFileCount: 100,
        normalLineCount: 20_000,
        normalMaximumLineBytes: 16_384,
        highlightSourceBytes: 524_288,
        hardSourceBytes: 8_388_608,
        hardFileCount: 500,
        hardLineCount: 100_000,
        hardMaximumLineBytes: 65_536
      ),
      boundedFallbackBytes: 262_144
    )
  )

  public let encodedBatchBytes: Int
  public let itemsPerBatch: Int
  public let workerPoolSize: Int
  public let highlightCacheEntries: Int
  public let hardDeliveredDocumentBytes: Int
  public let deletionHeavyDeletions: Int
  public let deletionHeavyPercent: Int
  public let renderPolicy: DiffRenderPolicy

  public init(
    encodedBatchBytes: Int = Self.default.encodedBatchBytes,
    itemsPerBatch: Int = Self.default.itemsPerBatch,
    workerPoolSize: Int = Self.default.workerPoolSize,
    highlightCacheEntries: Int = Self.default.highlightCacheEntries,
    hardDeliveredDocumentBytes: Int = Self.default.hardDeliveredDocumentBytes,
    deletionHeavyDeletions: Int = Self.default.deletionHeavyDeletions,
    deletionHeavyPercent: Int = Self.default.deletionHeavyPercent,
    renderPolicy: DiffRenderPolicy = Self.default.renderPolicy
  ) {
    self.encodedBatchBytes = encodedBatchBytes
    self.itemsPerBatch = itemsPerBatch
    self.workerPoolSize = workerPoolSize
    self.highlightCacheEntries = highlightCacheEntries
    self.hardDeliveredDocumentBytes = hardDeliveredDocumentBytes
    self.deletionHeavyDeletions = deletionHeavyDeletions
    self.deletionHeavyPercent = deletionHeavyPercent
    self.renderPolicy = renderPolicy
  }
}

public enum DiffRendererBridgeError: Error, Equatable, Sendable {
  case invalidDocumentIdentity
  case unavailableDocument
  case mismatchedAcknowledgement
  case oversizedItem
  case resourceLimitExceeded
  case superseded
}

public struct DiffRendererRuntimeConfiguration: Codable, Equatable, Sendable {
  public let identity: DiffRendererIdentity
  public let workerPoolSize: Int
  public let highlightCacheEntries: Int
  public let renderPolicy: DiffRenderPolicy

  public init(
    identity: DiffRendererIdentity,
    workerPoolSize: Int,
    highlightCacheEntries: Int,
    renderPolicy: DiffRenderPolicy
  ) {
    self.identity = identity
    self.workerPoolSize = workerPoolSize
    self.highlightCacheEntries = highlightCacheEntries
    self.renderPolicy = renderPolicy
  }
}

public protocol DiffRendererTransport: Sendable {
  func configure(_ configuration: DiffRendererRuntimeConfiguration) async throws
  func beginSend(_ envelope: DiffRendererRequestEnvelope) -> any DiffRendererTransportOperation
}

extension DiffRendererTransport {
  public func configure(_: DiffRendererRuntimeConfiguration) async throws {}
}

public protocol DiffRendererIntentConsuming: Sendable {
  func consume(_ intent: DiffRendererIntent, identity: DiffRendererIdentity) async
}

public protocol DiffRendererTransportOperation: AnyObject, Sendable {
  var isComplete: Bool { get }
  func value() async throws -> DiffRendererAcknowledgement
  func cancel()
}

public final class DiffRendererTransportOperationTicket:
  DiffRendererTransportOperation, @unchecked Sendable
{
  private let lock = NSLock()
  private var result: Result<DiffRendererAcknowledgement, any Error>?
  private var waiter: CheckedContinuation<DiffRendererAcknowledgement, any Error>?
  private var cancellationHandler: (@Sendable () -> Void)?
  private var wasCancelled = false

  public init() {}

  public var isComplete: Bool {
    lock.withLock { result != nil }
  }

  public func value() async throws -> DiffRendererAcknowledgement {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let immediate: Result<DiffRendererAcknowledgement, any Error>? = lock.withLock {
          if let result { return result }
          guard waiter == nil else {
            return .failure(DiffRendererBridgeError.resourceLimitExceeded)
          }
          waiter = continuation
          return nil
        }
        if let immediate { continuation.resume(with: immediate) }
      }
    } onCancel: {
      cancel()
    }
  }

  public func cancel() {
    complete(.failure(DiffRendererBridgeError.superseded), cancelled: true)
  }

  public func succeed(_ acknowledgement: DiffRendererAcknowledgement) {
    complete(.success(acknowledgement), cancelled: false)
  }

  public func fail(_ error: any Error) {
    complete(.failure(error), cancelled: false)
  }

  public func attachCancellation(_ handler: @escaping @Sendable () -> Void) {
    let cancelImmediately = lock.withLock {
      if wasCancelled { return true }
      guard result == nil else { return false }
      cancellationHandler = handler
      return false
    }
    if cancelImmediately { handler() }
  }

  private func complete(
    _ result: Result<DiffRendererAcknowledgement, any Error>,
    cancelled: Bool
  ) {
    let completion = lock.withLock {
      guard self.result == nil else { return nil as Completion? }
      self.result = result
      wasCancelled = cancelled
      let completion = Completion(
        waiter: waiter,
        result: result,
        cancellationHandler: cancelled ? cancellationHandler : nil
      )
      waiter = nil
      cancellationHandler = nil
      return completion
    }
    if let completion {
      completion.waiter?.resume(with: completion.result)
      completion.cancellationHandler?()
    }
  }

  private struct Completion {
    let waiter: CheckedContinuation<DiffRendererAcknowledgement, any Error>?
    let result: Result<DiffRendererAcknowledgement, any Error>
    let cancellationHandler: (@Sendable () -> Void)?
  }
}

public struct DisabledDiffRendererIntentConsumer: DiffRendererIntentConsuming {
  public init() {}
  public func consume(_: DiffRendererIntent, identity _: DiffRendererIdentity) async {}
}
