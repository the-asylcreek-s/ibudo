import IbudoCore
import IbudoServices
import IbudoStorage
import os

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
  let applier: SessionBatchApplier
  /// Applies one peer batch to the device's store, with the device's runtime hooks.
  let apply: @MainActor (SessionRowBatch) -> SessionBatchOutcome
  /// Brings a pane the server opened for a tool forward, when this device's keyboard is on the
  /// pane it was opened from. Runs after the batch's rows are applied.
  let reveal: @MainActor (ServerSessionEvent.Reveal) -> Void

  init(
    makeSource: @escaping @MainActor () -> SessionEventSource, applier: SessionBatchApplier,
    apply: @escaping @MainActor (SessionRowBatch) -> SessionBatchOutcome,
    reveal: @escaping @MainActor (ServerSessionEvent.Reveal) -> Void = { _ in }
  ) {
    self.makeSource = makeSource
    self.applier = applier
    self.apply = apply
    self.reveal = reveal
  }
}

/// Follows the server's session stream in place of polling `changes.wait` and rereading the
/// whole session. Persistence owns the settle window and what a batch changes.
@MainActor
enum SessionStreamObserver {
  static func start(
    persistence: ServerSessionPersistence, coordinator: SessionPersistenceCoordinator,
    binding: SessionStreamBinding, identity initialIdentity: ServerIdentity,
    lineage initialLineage: ServerSessionService.Lineage,
    isCurrent: @escaping @MainActor () -> Bool,
    applyMetadata: @escaping @MainActor ([String: ServerSessionService.TerminalMetadata]) -> Void,
    install: @escaping @MainActor (SessionRowSnapshot) throws -> Void,
    reload: (@MainActor (Error) -> Void)?,
    fallback: @escaping @MainActor () -> Task<Void, Never>
  ) -> Task<Void, Never> {
    Task { @MainActor [weak persistence, weak coordinator] in
      var source = binding.makeSource() {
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

      // A layout that cannot be followed ends the observation like the polling observer does.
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
                persistence.recordTerminalMetadata(metadata)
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
                persistence.recordTerminalMetadata(snapshot.terminalMetadata)
                try await persistence.reconcileStreamedSnapshot(
                  snapshot, binding: binding, coordinator: coordinator, isCurrent: isCurrent,
                  install: install)
                identity = snapshot.identity
                lineage = snapshot.lineage
                applyMetadata(snapshot.terminalMetadata)
              case .batch(let batch):
                let step = try await persistence.reconcileStreamedBatch(
                  batch, binding: binding, coordinator: coordinator, isCurrent: isCurrent,
                  applyMetadata: applyMetadata, install: install)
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
          if case ServerServiceError.staleIdentity = error {
            end(with: error)
          } else {
            // A refusal that repeats (an oversize snapshot, a version mismatch) would loop a reload.
            Logger(subsystem: "com.ibudo.app", category: "SessionStream")
              .warning("The session stream ended: \(String(describing: error), privacy: .private)")
            _ = fallback()
          }
          return
        }
        guard restart else { return }
        source.stop()
        source = binding.makeSource()
      }
    }
  }
}
