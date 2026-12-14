import Foundation
import IbudoCore

public enum LocalFileWatchItem: Sendable, Equatable {
  case event(LocalFileWatchEvent)
  case failure(LocalFileWatchFailure)
}

public enum LocalFileWatchSourceItem: Sendable {
  case rawEvent(
    scope: LocalFileWatchScope,
    kind: LocalFileWatchEventKind,
    changedPaths: [String],
    invalidatedDirectories: [String] = []
  )
  case failure(LocalFileWatchFailure)
}

public protocol LocalFileWatchSource: Sendable {
  func stream(for scope: LocalFileWatchScope) async -> AsyncStream<LocalFileWatchSourceItem>
}

public protocol LocalFileWatchSubscription: Sendable {
  var items: AsyncStream<LocalFileWatchItem> { get }
  func stop()
}

public struct LocalFileWatchService: Sendable {
  private let source: any LocalFileWatchSource

  public init(source: any LocalFileWatchSource) {
    self.source = source
  }

  public func startWatching(_ scope: LocalFileWatchScope) async -> any LocalFileWatchSubscription {
    let sourceStream = await source.stream(for: scope)
    let stopBox = LocalFileWatchStopBox()
    let stream = AsyncStream<LocalFileWatchItem> { continuation in
      let task = Task {
        var generation = LocalFileWatchGeneration.initial
        for await item in sourceStream {
          switch item {
          case .rawEvent(let scope, let kind, let changedPaths, let invalidatedDirectories):
            do {
              generation = generation.next()
              let event = try LocalFileWatchEvent(
                scope: scope,
                kind: kind,
                changedPaths: changedPaths,
                invalidatedDirectories: invalidatedDirectories,
                generation: generation,
                emittedAt: Date()
              )
              continuation.yield(.event(event))
            } catch {
              continuation.yield(.failure(LocalFileWatchFailure(
                scope: scope,
                reason: .streamFailed,
                diagnosticCode: "file_watch.event_invalid_path",
                message: "\(error)"
              )))
            }
          case .failure(let failure):
            continuation.yield(.failure(failure))
          }
        }
        continuation.finish()
      }

      stopBox.install {
        task.cancel()
        continuation.finish()
      }
      continuation.onTermination = { _ in
        stopBox.stop()
      }
    }

    return DefaultLocalFileWatchSubscription(items: stream, stopBox: stopBox)
  }
}

private final class DefaultLocalFileWatchSubscription: LocalFileWatchSubscription, @unchecked Sendable {
  let items: AsyncStream<LocalFileWatchItem>
  private let stopBox: LocalFileWatchStopBox

  init(items: AsyncStream<LocalFileWatchItem>, stopBox: LocalFileWatchStopBox) {
    self.items = items
    self.stopBox = stopBox
  }

  func stop() {
    stopBox.stop()
  }
}

private final class LocalFileWatchStopBox: @unchecked Sendable {
  private let lock = NSLock()
  private var stopHandler: (@Sendable () -> Void)?
  private var stopped = false

  func install(_ stopHandler: @escaping @Sendable () -> Void) {
    lock.lock()
    if stopped {
      lock.unlock()
      stopHandler()
      return
    }
    self.stopHandler = stopHandler
    lock.unlock()
  }

  func stop() {
    lock.lock()
    guard stopped == false else {
      lock.unlock()
      return
    }
    stopped = true
    let handler = stopHandler
    stopHandler = nil
    lock.unlock()
    handler?()
  }
}
