import Foundation
import IbudoCore

extension NativeChangesPaneState {
  func refreshStatistics() {
    guard document?.files.isEmpty == false else {
      suspendStatistics()
      fileStatistics.removeAll()
      statisticsFailed = false
      return
    }
    guard canRead else {
      suspendStatistics()
      return
    }
    guard let support, let identity, statisticsIdentity != identity else { return }
    suspendStatistics()
    statisticsIdentity = identity
    statisticsFailed = false
    let epoch = statisticsEpoch
    let mode = mode
    statisticsTask = Task { [weak self] in
      do {
        let statistics = try await support.provider.statistics(support.context, mode)
        guard let self, !Task.isCancelled, self.identity == identity, self.statisticsEpoch == epoch else { return }
        let paths = Set(self.document?.files.map(\.displayPath) ?? [])
        self.fileStatistics = statistics.filter { paths.contains($0.key) }
      } catch {
        guard let self, !Task.isCancelled, self.identity == identity, self.statisticsEpoch == epoch else { return }
        if error is CancellationError {
          self.statisticsIdentity = nil
        } else {
          self.statisticsFailed = true
        }
      }
    }
  }

  var hasMissingStatistics: Bool {
    statisticsFailed && (document?.files.contains { statistics[$0.displayPath] == nil } ?? false)
  }

  func retryStatistics() {
    suspendStatistics()
    refreshStatistics()
  }

  func suspendStatistics() {
    statisticsEpoch = UUID()
    statisticsTask?.cancel()
    statisticsTask = nil
    statisticsIdentity = nil
  }
}
