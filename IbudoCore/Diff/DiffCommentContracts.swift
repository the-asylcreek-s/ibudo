import Foundation

public struct DiffCommentProjection: Sendable, Codable, Equatable {
  public let commentID: String
  public let fileID: String
  public let side: DiffLineSide
  public let startLine: Int
  public let endLine: Int
  public let commentText: String

  public init(
    commentID: String, fileID: String, side: DiffLineSide,
    startLine: Int, endLine: Int, commentText: String
  ) {
    self.commentID = commentID
    self.fileID = fileID
    self.side = side
    self.startLine = startLine
    self.endLine = endLine
    self.commentText = commentText
  }
}

public struct DiffCommentMutationResult: Sendable, Codable, Equatable {
  public let mutationID: String
  public let succeeded: Bool

  public init(mutationID: String, succeeded: Bool) {
    self.mutationID = mutationID
    self.succeeded = succeeded
  }
}

public struct DiffCommentUpdateIntent: Sendable, Codable, Equatable {
  public let mutationID: String
  public let commentID: String
  public let commentText: String

  public init(mutationID: String, commentID: String, commentText: String) {
    self.mutationID = mutationID
    self.commentID = commentID
    self.commentText = commentText
  }
}

public struct DiffCommentRemoveIntent: Sendable, Codable, Equatable {
  public let mutationID: String
  public let commentID: String

  public init(mutationID: String, commentID: String) {
    self.mutationID = mutationID
    self.commentID = commentID
  }
}
