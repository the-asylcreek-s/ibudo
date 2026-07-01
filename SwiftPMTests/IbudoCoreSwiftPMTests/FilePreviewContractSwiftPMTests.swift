import Foundation
import IbudoCore
import Testing

@Suite("FilePreviewContractSwiftPMTests")
struct FilePreviewContractSwiftPMTests {
  @Test
  func localFileLocationNormalizesAbsoluteAndRootedRelativePaths() throws {
    let absolute = try LocalFileLocation(path: "/tmp/project/../project/README.md")
    let relative = try LocalFileLocation(path: "Sources/App.swift", rootPath: "/tmp/project/../project")
    let relativeColon = try LocalFileLocation(path: "chapter:1.md", rootPath: "/tmp/project")
    let absoluteUnderRoot = try LocalFileLocation(
      path: "/tmp/project/Sources/App.swift",
      rootPath: "/tmp/project"
    )
    let absoluteUnderFilesystemRoot = try LocalFileLocation(
      path: "/tmp/file.txt",
      rootPath: "/"
    )
    let whitespace = try LocalFileLocation(path: "/tmp/project/ leading and trailing .md ")
    let newline = try LocalFileLocation(path: "/tmp/project/\nleading and trailing\n")
    let urlLike = try LocalFileLocation(path: "/tmp/http://notes.txt")
    let colon = try LocalFileLocation(path: "/tmp/project/chapter:1.md")

    #expect(absolute.path == "/tmp/project/README.md")
    #expect(absolute.rootPath == nil)
    #expect(relative.path == "/tmp/project/Sources/App.swift")
    #expect(relative.rootPath == "/tmp/project")
    #expect(relativeColon.path == "/tmp/project/chapter:1.md")
    #expect(relativeColon.rootPath == "/tmp/project")
    #expect(absoluteUnderRoot.path == "/tmp/project/Sources/App.swift")
    #expect(absoluteUnderRoot.rootPath == "/tmp/project")
    #expect(absoluteUnderFilesystemRoot.path == "/tmp/file.txt")
    #expect(absoluteUnderFilesystemRoot.rootPath == "/")
    #expect(absoluteUnderFilesystemRoot.isLexicallyContainedInRoot)
    #expect(absoluteUnderFilesystemRoot.requiresResolvedRootContainmentCheck)
    #expect(whitespace.path == "/tmp/project/ leading and trailing .md ")
    #expect(newline.path == "/tmp/project/\nleading and trailing\n")
    #expect(urlLike.path == "/tmp/http:/notes.txt")
    #expect(colon.path == "/tmp/project/chapter:1.md")
    #expect(!absolute.requiresResolvedRootContainmentCheck)
  }

  @Test
  func localFileLocationRejectsRemoteEmptyMalformedAndUnrootedRelativePaths() {
    #expect(throws: LocalFileLocationValidationError.emptyPath) {
      try LocalFileLocation(path: " ")
    }
    #expect(throws: LocalFileLocationValidationError.remotePath) {
      try LocalFileLocation(path: "ssh://prod/srv/app.log")
    }
    #expect(throws: LocalFileLocationValidationError.remotePath) {
      try LocalFileLocation(path: "ssh://prod/srv/app.log", rootPath: "/tmp/project")
    }
    #expect(throws: LocalFileLocationValidationError.remotePath) {
      try LocalFileLocation(path: "sftp://prod/srv/app.log", rootPath: "/tmp/project")
    }
    #expect(throws: LocalFileLocationValidationError.remotePath) {
      try LocalFileLocation(path: "http://notes.txt")
    }
    #expect(throws: LocalFileLocationValidationError.remotePath) {
      try LocalFileLocation(path: "http://notes.txt", rootPath: "/tmp/project")
    }
    #expect(throws: LocalFileLocationValidationError.remotePath) {
      try LocalFileLocation(path: "user@prod:/srv/app.log")
    }
    #expect(throws: LocalFileLocationValidationError.remotePath) {
      try LocalFileLocation(path: "user@prod:srv/app.log", rootPath: "/tmp/project")
    }
    #expect(throws: LocalFileLocationValidationError.remotePath) {
      try LocalFileLocation(path: "prod:/srv/app.log", rootPath: "/tmp/project")
    }
    #expect(throws: LocalFileLocationValidationError.remotePath) {
      try LocalFileLocation(path: "prod:srv/app.log", rootPath: "/tmp/project")
    }
    #expect(throws: LocalFileLocationValidationError.remotePath) {
      try LocalFileLocation(path: "prod:app.log", rootPath: "/tmp/project")
    }
    #expect(throws: LocalFileLocationValidationError.remotePath) {
      try LocalFileLocation(path: "host:path", rootPath: "/tmp/project")
    }
    #expect(throws: LocalFileLocationValidationError.remotePath) {
      try LocalFileLocation(path: "server:README.md", rootPath: "/tmp/project")
    }
    #expect(throws: LocalFileLocationValidationError.relativePathWithoutRoot) {
      try LocalFileLocation(path: "README.md")
    }
    #expect(throws: LocalFileLocationValidationError.nulByte) {
      try LocalFileLocation(path: "/tmp/a\u{0}b")
    }
    #expect(throws: LocalFileLocationValidationError.malformedPath) {
      try LocalFileLocation(path: "file:///tmp/app.log")
    }
    #expect(throws: LocalFileLocationValidationError.malformedPath) {
      try LocalFileLocation(path: "file:///tmp/app.log", rootPath: "/tmp/project")
    }
    #expect(throws: LocalFileLocationValidationError.nonNormalizablePath) {
      try LocalFileLocation(path: "../README.md", rootPath: "workspace")
    }
    #expect(throws: LocalFileLocationValidationError.nonNormalizablePath) {
      try LocalFileLocation(path: "/etc/passwd", rootPath: "/tmp/project")
    }
    #expect(throws: LocalFileLocationValidationError.nonNormalizablePath) {
      try LocalFileLocation(path: "/tmp/root://../secret.txt", rootPath: "/tmp/root:")
    }
  }

  @Test
  func filePreviewPaneContextCodableRoundTripsPersistedFieldsOnly() throws {
    let context = try FilePreviewPaneContext(
      location: LocalFileLocation(path: "/tmp/project/README.md", rootPath: "/tmp/project"),
      mode: .text,
      scroll: FilePreviewScrollPosition(line: 12, column: 4, verticalOffset: 32),
      selection: FilePreviewSelection(range: 3..<9),
      metadata: FilePreviewPersistedMetadata(
        displayName: "README.md",
        detectedType: .text,
        byteCount: 128,
        contentTypeIdentifier: "public.plain-text"
      )
    )

    let data = try JSONEncoder().encode(context)
    let json = String(decoding: data, as: UTF8.self)
    let decoded = try JSONDecoder().decode(FilePreviewPaneContext.self, from: data)

    #expect(decoded == context)
    #expect(json.contains("README.md"))
    #expect(!json.contains("loadState"))
    #expect(!json.contains("contents"))
    #expect(!json.contains("selectedText"))
  }

  @Test
  func filePreviewPaneContextDecodingRejectsInvalidLocalLocations() {
    let invalidLocations = [
      #"{"location":{"path":"ssh://prod/srv/app.log"},"mode":"automatic","scroll":{"line":0,"column":0,"verticalOffset":0}}"#,
      #"{"location":{"path":"README.md"},"mode":"automatic","scroll":{"line":0,"column":0,"verticalOffset":0}}"#,
      "{\"location\":{\"path\":\"/tmp/a\\u0000b\"},\"mode\":\"automatic\",\"scroll\":{\"line\":0,\"column\":0,\"verticalOffset\":0}}",
      #"{"location":{"path":"file:///tmp/app.log"},"mode":"automatic","scroll":{"line":0,"column":0,"verticalOffset":0}}"#,
    ]

    for json in invalidLocations {
      #expect(throws: (any Error).self) {
        try JSONDecoder().decode(FilePreviewPaneContext.self, from: Data(json.utf8))
      }
    }
  }

  @Test
  func filePreviewPaneContextDecodingNormalizesLocalLocations() throws {
    let data = """
      {
        "location": {
          "path": "/tmp/project/../project/README.md",
          "rootPath": "/tmp/project/../project"
        },
        "mode": "automatic",
        "scroll": {
          "line": 0,
          "column": 0,
          "verticalOffset": 0
        }
      }
      """.data(using: .utf8)!

    let context = try JSONDecoder().decode(FilePreviewPaneContext.self, from: data)

    #expect(context.location.path == "/tmp/project/README.md")
    #expect(context.location.rootPath == "/tmp/project")
  }

  @Test
  func persistedNumericStateClampsInvalidValues() throws {
    let context = FilePreviewPaneContext(
      location: try LocalFileLocation(path: "/tmp/project/README.md"),
      scroll: FilePreviewScrollPosition(line: -1, column: -2, verticalOffset: -3),
      selection: FilePreviewSelection(start: 9, end: -4),
      metadata: FilePreviewPersistedMetadata(
        displayName: "README.md",
        detectedType: .text,
        byteCount: -128
      )
    )

    #expect(context.scroll.line == 0)
    #expect(context.scroll.column == 0)
    #expect(context.scroll.verticalOffset == 0)
    #expect(context.selection?.start == 0)
    #expect(context.selection?.end == 9)
    #expect(context.metadata?.byteCount == 0)

    #expect(FilePreviewScrollPosition(verticalOffset: .nan).verticalOffset == 0)
    #expect(FilePreviewScrollPosition(verticalOffset: .infinity).verticalOffset == 0)
    #expect(FilePreviewScrollPosition(verticalOffset: -.infinity).verticalOffset == 0)
  }

  @Test
  func filePreviewPaneContextDecodingClampsInvalidPersistedNumericState() throws {
    let data = """
      {
        "location": {
          "path": "/tmp/project/README.md"
        },
        "mode": "automatic",
        "scroll": {
          "line": -1,
          "column": -2,
          "verticalOffset": -3
        },
        "selection": {
          "start": 9,
          "end": -4
        },
        "metadata": {
          "displayName": "README.md",
          "detectedType": "text",
          "byteCount": -128
        }
      }
      """.data(using: .utf8)!

    let context = try JSONDecoder().decode(FilePreviewPaneContext.self, from: data)

    #expect(context.scroll.line == 0)
    #expect(context.scroll.column == 0)
    #expect(context.scroll.verticalOffset == 0)
    #expect(context.selection?.start == 0)
    #expect(context.selection?.end == 9)
    #expect(context.metadata?.byteCount == 0)
  }

  @Test
  func scrollPositionDecodingClampsNonFiniteOffsets() throws {
    let decoder = JSONDecoder()
    decoder.nonConformingFloatDecodingStrategy = .convertFromString(
      positiveInfinity: "Infinity",
      negativeInfinity: "-Infinity",
      nan: "NaN"
    )

    let nan = try decoder.decode(
      FilePreviewScrollPosition.self,
      from: Data(#"{"line":1,"column":2,"verticalOffset":"NaN"}"#.utf8)
    )
    let infinity = try decoder.decode(
      FilePreviewScrollPosition.self,
      from: Data(#"{"line":1,"column":2,"verticalOffset":"Infinity"}"#.utf8)
    )
    let negativeInfinity = try decoder.decode(
      FilePreviewScrollPosition.self,
      from: Data(#"{"line":1,"column":2,"verticalOffset":"-Infinity"}"#.utf8)
    )

    #expect(nan.verticalOffset == 0)
    #expect(infinity.verticalOffset == 0)
    #expect(negativeInfinity.verticalOffset == 0)
  }

  @Test
  func filePreviewRequestIdentityAcceptsOnlyMatchingGenerationAndLocation() throws {
    let location = try LocalFileLocation(path: "/tmp/project/README.md")
    let sameLocationWithRoot = try LocalFileLocation(
      path: "/tmp/project/README.md",
      rootPath: "/tmp/project"
    )
    let differentLocation = try LocalFileLocation(path: "/tmp/project/CHANGELOG.md")
    let request = FilePreviewRequestIdentity(
      workspaceID: "workspace-1",
      tabID: "tab-1",
      paneID: "pane-1",
      location: location,
      generation: .initial.next()
    )

    #expect(request.accepts(resultFor: request))
    #expect(request.accepts(resultFor: request.withLocation(sameLocationWithRoot)))
    #expect(!request.accepts(resultFor: request.withWorkspaceID("workspace-2")))
    #expect(!request.accepts(resultFor: request.withTabID("tab-2")))
    #expect(!request.accepts(resultFor: request.withGeneration(.initial)))
    #expect(!request.accepts(resultFor: request.withPaneID("pane-2")))
    #expect(!request.accepts(resultFor: request.withLocation(differentLocation)))
  }

  @Test
  func paneKindFilePreviewRemainsNonTerminalLike() {
    #expect(!PaneKind.filePreview.isTerminalLike)
  }
}
