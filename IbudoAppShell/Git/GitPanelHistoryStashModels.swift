import Foundation
import IbudoCommands
import IbudoCore

extension GitPanelModel {
  var latestCommitRequest: ActionRequest? {
    guard latestCommit != nil, !isRetargeting, let latestCommitTargetID else { return nil }
    return ActionRequest(
      id: "git.open_commit_diff", payload: ["target_id": .string(latestCommitTargetID)])
  }

  var recentHistory: [GitPanelHistoryRow] { historyRows }

  var stashInlineFailure: GitPanelInlineFailure? {
    stashInlineNotification
  }

  var generalInlineFailure: GitPanelInlineFailure? {
    inlineFailure
  }

  var stashPendingMessage: String? {
    isStashOperationPending ? "Stash operation in progress…" : nil
  }

  func request(for row: GitPanelHistoryRow) -> ActionRequest {
    ActionRequest(
      id: "git.open_commit_diff",
      payload: ["target_id": .string(row.id)]
    )
  }

  func request(for row: GitPanelStashRow, actionID: ActionID) -> ActionRequest? {
    switch actionID {
    case "git.open_stash_diff":
      return ActionRequest(
        id: actionID,
        payload: ["target_id": .string(row.id)]
      )
    case "git.apply_stash", "git.pop_stash", "git.drop_stash":
      guard row.mutationsEnabled, !isStashOperationPending else { return nil }
      return ActionRequest(
        id: actionID,
        payload: ["target_id": .string(row.id)]
      )
    default:
      return nil
    }
  }

  func createStashRequest(
    target: GitStashCreateTarget,
    message: String?
  ) -> ActionRequest? {
    guard !isStashOperationPending,
      createStashOptions.first(where: { $0.target == target })?.isAvailable != false
    else {
      return nil
    }
    var payload: [String: ActionPayload] = ["target": .string(target.rawValue)]
    let trimmedMessage = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if !trimmedMessage.isEmpty {
      payload["message"] = .string(trimmedMessage)
    }
    return ActionRequest(id: "git.create_stash", payload: payload)
  }

  static func historyRows(
    for entries: [GitHistoryEntry],
    targetIDs: [String],
    now: Date
  ) -> [GitPanelHistoryRow] {
    zip(entries, targetIDs).map { entry, targetID in
      let time = timePresentation(entry.authoredAt, relativeTo: now)
      return GitPanelHistoryRow(
        id: targetID,
        hash: entry.shortHash ?? String(entry.hash.prefix(7)),
        subject: entry.subject,
        author: entry.authorName,
        commitID: entry.hash,
        authorEmail: entry.authorEmail,
        relativeTime: time.relative,
        absoluteTime: time.absolute
      )
    }
  }

  static func stashRows(
    for entries: [GitStashEntry],
    targetIDs: [String],
    mutationsEnabled: Bool,
    now: Date
  ) -> [GitPanelStashRow] {
    zip(entries, targetIDs).map { entry, targetID in
      let time = timePresentation(entry.createdAt, relativeTo: now)
      return GitPanelStashRow(
        id: targetID,
        selector: entry.ref,
        subject: entry.subject,
        branch: entry.branchName,
        relativeTime: time.relative,
        absoluteTime: time.absolute,
        mutationsEnabled: mutationsEnabled
      )
    }
  }

  static func createStashOptions(
    availability: [GitStashCreateTarget: GitStashCreateTargetAvailability]
  ) -> [GitPanelStashCreateOption] {
    GitStashCreateTarget.allCases.map {
      GitPanelStashCreateOption(
        target: $0,
        title: stashCreateTitle($0),
        availability: availability[$0] ?? .available
      )
    }
  }

  private static func stashCreateTitle(_ target: GitStashCreateTarget) -> String {
    switch target {
    case .tracked: "Tracked changes"
    case .trackedKeepingIndex: "Tracked changes, keep index"
    case .includeUntracked: "Include untracked files"
    case .staged: "Staged changes"
    case .validatedUnstaged: "Unstaged changes"
    }
  }

  private static func timePresentation(
    _ date: Date?,
    relativeTo now: Date
  ) -> (relative: String?, absolute: String?) {
    guard let date else { return (nil, nil) }
    let relativeFormatter = RelativeDateTimeFormatter()
    relativeFormatter.unitsStyle = .full
    // The formatter calls this very second "in 0 seconds".
    let isRecent = abs(now.timeIntervalSince(date)) < 60
    return (
      isRecent ? "just now" : relativeFormatter.localizedString(for: date, relativeTo: now),
      date.formatted(
        .dateTime
          .year()
          .month(.abbreviated)
          .day()
          .hour()
          .minute()
          .locale(.current)
      )
    )
  }
}
