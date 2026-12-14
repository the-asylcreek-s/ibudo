import IbudoCore
import IbudoServices
import IbudoStorage

/// Lets tests feed `ServerSessionEvent`s without a socket.
struct SessionEventSource {
  let events: AsyncThrowingStream<ServerSessionEvent, Error>
  let stop: @Sendable () -> Void
  /// Sends commands on the stream's connection. Nil for a source that has no socket.
  let commands: ServerSessionCommands?

  init(
    events: AsyncThrowingStream<ServerSessionEvent, Error>, stop: @escaping @Sendable () -> Void,
    commands: ServerSessionCommands? = nil
  ) {
    self.events = events
    self.stop = stop
    self.commands = commands
  }

  init(_ stream: ServerSessionStream) {
    events = stream.events
    stop = stream.stop
    commands = stream.commands
  }
}

/// What a device supplies to follow the session stream.
struct SessionStreamBinding {
  let makeSource: @MainActor () -> SessionEventSource
  /// A source whose first subscribe resumes after a read's sequence under that read's identity.
  /// Nil when the device cannot resume, so the stream starts from a snapshot.
  let makeResumedSource: (@MainActor (ServerIdentity, UInt64) -> SessionEventSource)?
  let applier: SessionBatchApplier
  /// Applies one peer batch to the device's store, with the device's runtime hooks.
  let apply: @MainActor (SessionRowBatch) -> SessionBatchOutcome
  /// Brings a pane the server opened for a tool forward, when this device's keyboard is on the
  /// pane it was opened from. Runs after the batch's rows are applied.
  let reveal: @MainActor (ServerSessionEvent.Reveal) -> Void

  init(
    makeSource: @escaping @MainActor () -> SessionEventSource,
    makeResumedSource: (@MainActor (ServerIdentity, UInt64) -> SessionEventSource)? = nil,
    applier: SessionBatchApplier,
    apply: @escaping @MainActor (SessionRowBatch) -> SessionBatchOutcome,
    reveal: @escaping @MainActor (ServerSessionEvent.Reveal) -> Void = { _ in }
  ) {
    self.makeSource = makeSource
    self.makeResumedSource = makeResumedSource
    self.applier = applier
    self.apply = apply
    self.reveal = reveal
  }
}

/// Follows the server's session stream. Persistence owns reconciliation and what a batch changes.
@MainActor
enum SessionStreamObserver {
  static func start(
    persistence: ServerSessionPersistence, coordinator: SessionPersistenceCoordinator,
    binding: SessionStreamBinding, identity initialIdentity: ServerIdentity,
    lineage initialLineage: ServerSessionService.Lineage, resumeAfter: UInt64?,
    isCurrent: @escaping @MainActor () -> Bool,
    applyMetadata: @escaping @MainActor (ServerSessionMetadata) -> Void,
    install: @escaping @MainActor (SessionRowSnapshot) throws -> Void,
    reload: (@MainActor (Error) -> Void)?
  ) -> Task<Void, Never> {
    Task { @MainActor [weak persistence, weak coordinator] in
      guard !Task.isCancelled, isCurrent() else { return }
      let firstSource =
        resumeAfter.flatMap { binding.makeResumedSource?(initialIdentity, $0) }
        ?? binding.makeSource()
      var source = firstSource {
        didSet { persistence?.sessionCommands = source.commands }
      }
      persistence?.sessionCommands = source.commands
      defer {
        source.stop()
        // A newer observation may already have published its own.
        if persistence?.sessionCommands === source.commands { persistence?.sessionCommands = nil }
      }
      var identity = initialIdentity
      var lineage = initialLineage

      // A layout that cannot be followed: the viewer reloads it, the owner stops following.
      @MainActor func end(with error: Error) {
        if let reload {
          reload(error)
        } else {
          coordinator?.failObservedLayout(error)
        }
      }

      while !Task.isCancelled, isCurrent() {
        var restart = false
        do {
          for try await event in source.events {
            guard !Task.isCancelled, isCurrent(), let persistence, let coordinator else { return }
            do {
              switch event {
              case .metadata(let metadata):
                persistence.recordMetadata(metadata)
                applyMetadata(metadata)
              case .snapshot(let snapshot):
                guard
                  SessionLayoutObserver.accepts(
                    identity: snapshot.identity, lineage: snapshot.lineage, after: identity,
                    expected: lineage,
                    allowsEpochChange: persistence.service.client.hasPinnedLocalOwner)
                else { throw ServerServiceError.staleIdentity }
                if reload != nil, !snapshot.resetTerminals.isEmpty {
                  throw ServerSessionService.ForwardedLayoutError.ownerResetPending
                }
                persistence.recordMetadata(snapshot.metadata)
                try persistence.reconcileStreamedSnapshot(
                  snapshot, binding: binding, coordinator: coordinator, isCurrent: isCurrent,
                  install: install)
                identity = snapshot.identity
                lineage = snapshot.lineage
                applyMetadata(snapshot.metadata)
              case .batch(let batch):
                let step = try persistence.reconcileStreamedBatch(
                  batch, binding: binding, coordinator: coordinator, isCurrent: isCurrent,
                  applyMetadata: applyMetadata)
                restart = step == .restart
                // The server leaves the reveal off batches it replays after a reconnect.
                if step == .proceed, isCurrent(), let reveal = batch.reveal {
                  binding.reveal(reveal)
                }
              }
            } catch is CancellationError {
              return
            } catch {
              guard !Task.isCancelled, isCurrent() else { return }
              end(with: error)
              return
            }
            if restart { break }
          }
        } catch is CancellationError {
          return
        } catch {
          guard !Task.isCancelled, isCurrent() else { return }
          end(with: error)
          return
        }
        guard restart else { return }
        source.stop()
        source = binding.makeSource()
      }
    }
  }
}
