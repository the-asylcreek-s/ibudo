import AppKit
import Foundation
import IbudoBrowserRuntime
import IbudoCore
import Testing

@MainActor
@Suite("BrowserRuntimeStoreSwiftPMTests")
struct BrowserRuntimeStoreSwiftPMTests {
  @Test
  func createsLazilyReusesAndReleasesDefaultProfileHandle() throws {
    let factory = FakeBrowserWebViewFactory()
    let diagnostics = RecordingBrowserRuntimeDiagnostics()
    let store = BrowserRuntimeStore(
      webViewFactory: factory,
      profileDataStoreProvider: BrowserProfileDataStoreProvider(),
      diagnostics: diagnostics.record
    )
    let paneID = PaneContentID("browser-pane")
    let request = BrowserRuntimeRequest(
      paneContentID: paneID,
      context: BrowserPaneContext(currentURL: URL(string: "https://example.com/start"))
    )

    #expect(store.handle(for: paneID) == nil)

    let firstHandle = try #require(store.prepareHandle(request).handle)
    let secondHandle = try #require(store.prepareHandle(request).handle)

    #expect(firstHandle === secondHandle)
    #expect(firstHandle.webView.hostView === factory.createdWebViews.first?.hostView)
    #expect(factory.createdWebViews.count == 1)
    #expect(
      factory.createdWebViews.first?.loadedURLs == [
        try #require(URL(string: "https://example.com/start"))
      ])

    store.releaseHandle(for: paneID)

    #expect(store.handle(for: paneID) == nil)
    #expect(factory.createdWebViews.first?.didStopLoading == true)
    #expect(factory.createdWebViews.first?.didDetachRuntimeObservers == true)
    #expect(diagnostics.events.map(\BrowserRuntimeTraceEvent.name).contains(.runtimeReleased))
  }

  @Test
  func emptyBrowserContextDoesNotPrepareWebViewHandle() throws {
    let factory = FakeBrowserWebViewFactory()
    let diagnostics = RecordingBrowserRuntimeDiagnostics()
    let store = BrowserRuntimeStore(
      webViewFactory: factory,
      profileDataStoreProvider: BrowserProfileDataStoreProvider(),
      diagnostics: diagnostics.record
    )
    let paneID = PaneContentID("browser-pane")

    let result = store.prepareHandle(
      BrowserRuntimeRequest(
        paneContentID: paneID,
        context: BrowserPaneContext()
      )
    )

    #expect(result.handle == nil)
    #expect(result.failure == nil)
    #expect(store.handle(for: paneID) == nil)
    #expect(factory.createdWebViews.isEmpty)
    #expect(diagnostics.events.isEmpty)
  }

  @Test
  func nonDefaultProfileFailsRecoverablyWithoutDefaultFallback() throws {
    let factory = FakeBrowserWebViewFactory()
    let diagnostics = RecordingBrowserRuntimeDiagnostics()
    let store = BrowserRuntimeStore(
      webViewFactory: factory,
      profileDataStoreProvider: BrowserProfileDataStoreProvider(),
      diagnostics: diagnostics.record
    )
    let profileID = try BrowserProfileID("work")
    let result = store.prepareHandle(
      BrowserRuntimeRequest(
        paneContentID: PaneContentID("browser-pane"),
        context: BrowserPaneContext(
          currentURL: URL(string: "https://example.com"),
          profileID: profileID
        )
      )
    )

    #expect(result.handle == nil)
    #expect(result.failure == BrowserRuntimeFailure.profileUnavailable)
    #expect(factory.createdWebViews.isEmpty)
    #expect(diagnostics.events.map(\BrowserRuntimeTraceEvent.name).contains(.profileUnavailable))
  }

  @Test
  func samePaneProfileChangeReleasesOldHandleBeforeFailingNewProfile() throws {
    let factory = FakeBrowserWebViewFactory()
    let store = BrowserRuntimeStore(
      webViewFactory: factory,
      profileDataStoreProvider: BrowserProfileDataStoreProvider()
    )
    let paneID = PaneContentID("browser-pane")
    _ = try #require(
      store.prepareHandle(
        BrowserRuntimeRequest(
          paneContentID: paneID,
          context: BrowserPaneContext(currentURL: URL(string: "https://example.com"))
        )
      ).handle
    )
    let originalWebView = try #require(factory.createdWebViews.first)

    let result = store.prepareHandle(
      BrowserRuntimeRequest(
        paneContentID: paneID,
        context: BrowserPaneContext(
          currentURL: URL(string: "https://example.com"),
          profileID: try BrowserProfileID("work")
        )
      )
    )

    #expect(result.failure == .profileUnavailable)
    #expect(store.handle(for: paneID) == nil)
    #expect(originalWebView.didStopLoading)
    #expect(originalWebView.didDetachRuntimeObservers)
    #expect(factory.createdWebViews.count == 1)
  }

  @Test
  func deniedContextAndNavigationURLsDoNotLoadWebView() throws {
    let factory = FakeBrowserWebViewFactory()
    let diagnostics = RecordingBrowserRuntimeDiagnostics()
    let store = BrowserRuntimeStore(
      webViewFactory: factory,
      profileDataStoreProvider: BrowserProfileDataStoreProvider(),
      diagnostics: diagnostics.record
    )
    let paneID = PaneContentID("browser-pane")
    let handle = try #require(
      store.prepareHandle(
        BrowserRuntimeRequest(
          paneContentID: paneID,
          context: BrowserPaneContext(currentURL: URL(string: "file:///Users/example/secret.txt"))
        )
      ).handle
    )
    let webView = try #require(factory.createdWebViews.first)

    #expect(webView.loadedURLs.isEmpty)

    handle.navigate(to: try #require(URL(string: "javascript:alert(1)")))

    #expect(webView.loadedURLs.isEmpty)
    #expect(diagnostics.events.filter { $0.name == .urlDenied }.count == 2)
  }

  @Test
  func handleMirrorsMetadataAndRejectsStaleUpdates() throws {
    let factory = FakeBrowserWebViewFactory()
    var updates: [BrowserPaneContext] = []
    let store = BrowserRuntimeStore(
      webViewFactory: factory,
      profileDataStoreProvider: BrowserProfileDataStoreProvider(),
      contextDidUpdate: { _, context in updates.append(context) }
    )
    let paneID = PaneContentID("browser-pane")
    let handle = try #require(
      store.prepareHandle(
        BrowserRuntimeRequest(
          paneContentID: paneID,
          context: BrowserPaneContext(currentURL: URL(string: "https://example.com/start"))
        )
      ).handle
    )
    let generation = handle.navigationGeneration

    let webView = try #require(factory.createdWebViews.first)
    webView.emitMetadata(
      url: URL(string: "https://example.com/loaded?token=secret#section"),
      title: String(repeating: "Title", count: 80),
      isLoading: true,
      estimatedProgress: 2,
      canGoBack: true,
      canGoForward: false,
      committed: true,
      generation: generation
    )
    webView.emitMetadata(
      url: URL(string: "https://stale.example"),
      title: "Stale",
      isLoading: false,
      estimatedProgress: 0,
      canGoBack: false,
      canGoForward: false,
      committed: true,
      generation: generation + 1
    )

    let context = try #require(updates.last)
    #expect(updates.count == 1)
    #expect(context.currentURL == URL(string: "https://example.com/loaded?token=secret#section"))
    #expect(
      context.lastCommittedURL == URL(string: "https://example.com/loaded?token=secret#section"))
    #expect(context.title?.count == BrowserPaneContext.maximumTitleLength)
    #expect(context.isLoading)
    #expect(context.estimatedProgress == 1)
    #expect(context.canGoBack)
    #expect(context.canGoForward == false)
  }

  @Test
  func urlDidCommitFiresOncePerCommittedPage() throws {
    let factory = FakeBrowserWebViewFactory()
    var committed: [URL] = []
    let store = BrowserRuntimeStore(
      webViewFactory: factory,
      profileDataStoreProvider: BrowserProfileDataStoreProvider(),
      urlDidCommit: { _, _, url in committed.append(url) }
    )
    let start = try #require(URL(string: "https://example.com/start"))
    let next = try #require(URL(string: "https://example.com/next"))
    let handle = try #require(
      store.prepareHandle(
        BrowserRuntimeRequest(
          paneContentID: PaneContentID("browser-pane"), context: BrowserPaneContext(currentURL: start))
      ).handle
    )
    let webView = try #require(factory.createdWebViews.first)
    func emit(_ url: URL, committed: Bool, loading: Bool = true, progress: Double = 0.5) {
      webView.emitMetadata(
        url: url, title: "Title", isLoading: loading, estimatedProgress: progress,
        canGoBack: false, canGoForward: false, committed: committed,
        generation: handle.navigationGeneration)
    }

    // Progress, title and loading ticks are not commits.
    emit(next, committed: false)
    emit(next, committed: false, progress: 0.9)
    emit(next, committed: false, loading: false, progress: 1)
    #expect(committed.isEmpty)

    // The page the handle loaded counts as reported.
    emit(start, committed: true)
    #expect(committed.isEmpty)

    emit(next, committed: true)
    emit(next, committed: true, loading: false, progress: 1)
    #expect(committed == [next])

    emit(start, committed: true)
    #expect(committed == [next, start])
  }

  @Test
  func theFirstPageOfAHandleThatLoadsAnUnreportedPageIsReported() throws {
    let factory = FakeBrowserWebViewFactory()
    var committed: [URL] = []
    let store = BrowserRuntimeStore(
      webViewFactory: factory,
      profileDataStoreProvider: BrowserProfileDataStoreProvider(),
      urlDidCommit: { _, _, url in committed.append(url) }
    )
    let typed = try #require(URL(string: "https://example.com/typed"))
    let handle = try #require(
      store.prepareHandle(
        BrowserRuntimeRequest(
          paneContentID: PaneContentID("browser-pane"), context: BrowserPaneContext(currentURL: typed))
      ).handle
    )
    handle.forgetReportedURL()
    let webView = try #require(factory.createdWebViews.first)

    webView.emitMetadata(
      url: typed, title: "Title", isLoading: false, estimatedProgress: 1,
      canGoBack: false, canGoForward: false, committed: true,
      generation: handle.navigationGeneration)

    #expect(committed == [typed])
  }

  @Test
  func aViewerRewrittenFirstLoadDoesNotReportAsANavigation() throws {
    let factory = FakeBrowserWebViewFactory()
    var committed: [URL] = []
    let original = try #require(URL(string: "http://[::1]:3000/app"))
    let rewritten = try #require(URL(string: "http://localhost:54321/app"))
    let store = BrowserRuntimeStore(
      webViewFactory: factory,
      profileDataStoreProvider: BrowserProfileDataStoreProvider(),
      rewriteLoadURL: { url, _ in url == original ? .relayed(rewritten) : .notNeeded },
      urlDidCommit: { _, _, url in committed.append(url) }
    )
    let handle = try #require(
      store.prepareHandle(
        BrowserRuntimeRequest(
          paneContentID: PaneContentID("browser-pane"),
          context: BrowserPaneContext(currentURL: original))
      ).handle
    )
    let webView = try #require(factory.createdWebViews.first)
    #expect(webView.loadedURLs == [rewritten])

    webView.emitMetadata(
      url: rewritten, title: "App", isLoading: false, estimatedProgress: 1,
      canGoBack: false, canGoForward: false, committed: true,
      generation: handle.navigationGeneration)

    #expect(committed.isEmpty)
  }

  @Test
  func thePortNoticeNamesOnlyTakenPortsThatTheLoopbackPageCalls() throws {
    let factory = FakeBrowserWebViewFactory()
    var published: [BrowserPaneContext] = []
    let store = BrowserRuntimeStore(
      webViewFactory: factory,
      profileDataStoreProvider: BrowserProfileDataStoreProvider(),
      contextDidUpdate: { published.append($1) })
    let url = try #require(URL(string: "http://localhost:3000/"))
    let handle = try #require(
      store.prepareHandle(
        BrowserRuntimeRequest(
          paneContentID: PaneContentID("browser-pane"),
          context: BrowserPaneContext(currentURL: url, sshPaneID: "ssh"))
      ).handle)
    let webView = try #require(factory.createdWebViews.first)
    func emit(_ url: URL, committed: Bool = true) {
      webView.emitMetadata(
        url: url, title: "App", isLoading: false, estimatedProgress: 1,
        canGoBack: false, canGoForward: false, committed: committed,
        generation: handle.navigationGeneration)
    }
    func one(_ port: UInt16) -> String {
      "Port \(port) is in use on this Mac, so this page's calls to it don't reach its own host."
    }
    let both =
      "Ports 8103, 8110 are in use on this Mac, so this page's calls to them don't reach its own host."
    emit(url)

    // Taken but not called, and called but not taken.
    store.setTakenPorts([8103], sshPaneID: "ssh")
    webView.portCallHandler?(8110)
    #expect(published.last?.portNotice == nil)

    // Taken, then called.
    webView.portCallHandler?(8103)
    #expect(published.last?.portNotice == one(8103))

    // Called, then taken. Another route's ports are not this page's.
    store.setTakenPorts([8110, 8103], sshPaneID: "ssh")
    store.setTakenPorts([], sshPaneID: nil)
    #expect(published.last?.portNotice == both)

    // The page changes its own address, which is no new document.
    emit(url.appending(path: "same"), committed: false)
    #expect(published.last?.portNotice == both)
    let saved = try JSONEncoder().encode(try #require(published.last))
    #expect(!String(decoding: saved, as: UTF8.self).contains("in use"))

    emit(url.appending(path: "next"))
    #expect(published.last?.portNotice == nil)
    webView.portCallHandler?(8110)
    #expect(published.last?.portNotice == one(8110))

    emit(try #require(URL(string: "https://example.com/")))
    webView.portCallHandler?(8103)
    #expect(published.last?.portNotice == nil)
    #expect(store.openLoopbackRoutes.isEmpty)
  }

  @Test
  func aPageThatCannotBeRelayedIsNotLoaded() throws {
    let factory = FakeBrowserWebViewFactory()
    var published: [BrowserPaneContext] = []
    let store = BrowserRuntimeStore(
      webViewFactory: factory,
      profileDataStoreProvider: BrowserProfileDataStoreProvider(),
      rewriteLoadURL: { _, _ in .failed },
      contextDidUpdate: { _, context in published.append(context) }
    )
    let url = try #require(URL(string: "http://localhost:3000/"))
    let handle = try #require(
      store.prepareHandle(
        BrowserRuntimeRequest(
          paneContentID: PaneContentID("browser-pane"),
          context: BrowserPaneContext(currentURL: url))
      ).handle
    )
    let webView = try #require(factory.createdWebViews.first)

    #expect(webView.loadedURLs.isEmpty)
    #expect(webView.didStopLoading)
    #expect(handle.lastError?.code == "relay_unavailable")
    #expect(published.last?.currentURL == url)
    #expect(published.last?.lastError == handle.lastError)
  }

  @Test
  func navigationSnapshotAdvancesCoherentlyAndRejectsStaleMetadata() throws {
    let factory = FakeBrowserWebViewFactory()
    let store = BrowserRuntimeStore(
      webViewFactory: factory,
      profileDataStoreProvider: BrowserProfileDataStoreProvider())
    let paneID = PaneContentID("browser-pane")
    let startURL = try #require(URL(string: "https://example.com/start"))
    let nextURL = try #require(URL(string: "https://example.com/next"))
    let staleURL = try #require(URL(string: "https://stale.example"))
    let committedURL = try #require(URL(string: "https://example.com/committed"))
    let handle = try #require(store.prepareHandle(BrowserRuntimeRequest(
      paneContentID: paneID,
      context: BrowserPaneContext(currentURL: startURL))).handle)
    let initialSnapshot = handle.navigationSnapshot

    handle.navigate(to: nextURL)
    let navigatedSnapshot = handle.navigationSnapshot

    #expect(navigatedSnapshot.navigationGeneration == initialSnapshot.navigationGeneration + 1)
    #expect(navigatedSnapshot.currentURL == nextURL)

    let webView = try #require(factory.createdWebViews.first)
    webView.emitMetadata(
      url: staleURL,
      title: nil,
      isLoading: false,
      estimatedProgress: 1,
      canGoBack: false,
      canGoForward: false,
      committed: true,
      generation: initialSnapshot.navigationGeneration)
    #expect(handle.navigationSnapshot == navigatedSnapshot)

    webView.emitMetadata(
      url: committedURL,
      title: nil,
      isLoading: false,
      estimatedProgress: 1,
      canGoBack: true,
      canGoForward: false,
      committed: true,
      generation: navigatedSnapshot.navigationGeneration)
    #expect(handle.navigationSnapshot == BrowserRuntimeNavigationSnapshot(
      navigationGeneration: navigatedSnapshot.navigationGeneration,
      currentURL: committedURL))
  }

  @Test
  func partialMetadataPreservesCurrentURLAndTitle() throws {
    let factory = FakeBrowserWebViewFactory()
    var updates: [BrowserPaneContext] = []
    let store = BrowserRuntimeStore(
      webViewFactory: factory,
      profileDataStoreProvider: BrowserProfileDataStoreProvider(),
      contextDidUpdate: { _, context in updates.append(context) }
    )
    let paneID = PaneContentID("browser-pane")
    let url = try #require(URL(string: "https://example.com/start"))
    let handle = try #require(
      store.prepareHandle(
        BrowserRuntimeRequest(
          paneContentID: paneID,
          context: BrowserPaneContext(currentURL: url, title: "Existing title")
        )
      ).handle
    )
    let webView = try #require(factory.createdWebViews.first)

    webView.emitMetadata(
      url: nil,
      title: nil,
      isLoading: true,
      estimatedProgress: 0.5,
      canGoBack: false,
      canGoForward: false,
      committed: false,
      generation: handle.navigationGeneration,
      updatesURL: false,
      updatesTitle: false
    )

    let context = try #require(updates.last)
    #expect(context.currentURL == url)
    #expect(context.title == "Existing title")
    #expect(context.isLoading)
    #expect(context.estimatedProgress == 0.5)
  }

  @Test
  func failedFirstLoadKeepsAttemptedURL() throws {
    let factory = FakeBrowserWebViewFactory()
    var updates: [BrowserPaneContext] = []
    let store = BrowserRuntimeStore(
      webViewFactory: factory,
      profileDataStoreProvider: BrowserProfileDataStoreProvider(),
      contextDidUpdate: { _, context in updates.append(context) }
    )
    let url = try #require(URL(string: "https://example.com/start"))
    let handle = try #require(
      store.prepareHandle(
        BrowserRuntimeRequest(
          paneContentID: PaneContentID("browser-pane"),
          context: BrowserPaneContext(currentURL: url)
        )
      ).handle
    )
    let webView = try #require(factory.createdWebViews.first)
    let paneError = BrowserPaneError(code: "load_failed", message: "bad URL")

    webView.emitMetadata(
      url: nil,
      title: nil,
      isLoading: false,
      estimatedProgress: 0,
      canGoBack: false,
      canGoForward: false,
      committed: false,
      generation: handle.navigationGeneration,
      updatesURL: true,
      updatesTitle: false,
      updatesError: true,
      error: paneError
    )

    #expect(updates.last?.currentURL == url)
    #expect(updates.last?.lastError == paneError)
  }

  @Test
  func failureErrorSurvivesPartialMetadataUntilSuccessfulLoad() throws {
    let factory = FakeBrowserWebViewFactory()
    var updates: [BrowserPaneContext] = []
    let store = BrowserRuntimeStore(
      webViewFactory: factory,
      profileDataStoreProvider: BrowserProfileDataStoreProvider(),
      contextDidUpdate: { _, context in updates.append(context) }
    )
    let paneID = PaneContentID("browser-pane")
    let url = try #require(URL(string: "https://example.com/start"))
    let handle = try #require(
      store.prepareHandle(
        BrowserRuntimeRequest(
          paneContentID: paneID,
          context: BrowserPaneContext(currentURL: url)
        )
      ).handle
    )
    let webView = try #require(factory.createdWebViews.first)
    let paneError = BrowserPaneError(code: "load_failed", message: "Failed")

    webView.emitMetadata(
      url: url,
      title: nil,
      isLoading: false,
      estimatedProgress: 0,
      canGoBack: false,
      canGoForward: false,
      committed: false,
      generation: handle.navigationGeneration,
      updatesURL: true,
      updatesTitle: false,
      updatesError: true,
      error: paneError
    )
    webView.emitMetadata(
      url: nil,
      title: nil,
      isLoading: true,
      estimatedProgress: 0.4,
      canGoBack: false,
      canGoForward: false,
      committed: false,
      generation: handle.navigationGeneration,
      updatesURL: false,
      updatesTitle: false
    )

    #expect(updates.last?.lastError == paneError)

    webView.emitMetadata(
      url: url,
      title: nil,
      isLoading: false,
      estimatedProgress: 1,
      canGoBack: false,
      canGoForward: false,
      committed: false,
      generation: handle.navigationGeneration,
      updatesURL: true,
      updatesTitle: false,
      updatesError: true,
      error: nil
    )

    #expect(updates.last?.lastError == nil)
  }

  @Test
  func aboutBlankNavigationPublishesEmptyContextWithoutLoadingWebView() throws {
    let factory = FakeBrowserWebViewFactory()
    let diagnostics = RecordingBrowserRuntimeDiagnostics()
    var updates: [BrowserPaneContext] = []
    let store = BrowserRuntimeStore(
      webViewFactory: factory,
      profileDataStoreProvider: BrowserProfileDataStoreProvider(),
      diagnostics: diagnostics.record,
      contextDidUpdate: { _, context in updates.append(context) }
    )
    let paneID = PaneContentID("browser-pane")
    let handle = try #require(
      store.prepareHandle(
        BrowserRuntimeRequest(
          paneContentID: paneID,
          context: BrowserPaneContext(
            currentURL: URL(string: "https://example.com/start"),
            title: "Existing title",
            lastCommittedURL: URL(string: "https://example.com/start"),
            isLoading: true,
            estimatedProgress: 0.5,
            canGoBack: true,
            canGoForward: true,
            lastError: BrowserPaneError(code: "load_failed", message: "Failed")
          )
        )
      ).handle
    )
    let webView = try #require(factory.createdWebViews.first)
    let initialLoadCount = webView.loadedURLs.count

    handle.navigate(to: try #require(URL(string: "about:blank")))

    let context = try #require(updates.last)
    #expect(webView.loadedURLs.count == initialLoadCount)
    #expect(context.currentURL == URL(string: "about:blank"))
    #expect(context.title == nil)
    #expect(context.lastCommittedURL == nil)
    #expect(context.isLoading == false)
    #expect(context.estimatedProgress == 0)
    #expect(context.canGoBack == false)
    #expect(context.canGoForward == false)
    #expect(context.lastError == nil)
    #expect(
      diagnostics.events.contains {
        $0.name == .navigate && $0.classification == .emptyNewPane
      }
    )
  }

  @Test
  func committedMetadataUpdatesLastCommittedURLForRedirect() throws {
    let factory = FakeBrowserWebViewFactory()
    var updates: [BrowserPaneContext] = []
    let store = BrowserRuntimeStore(
      webViewFactory: factory,
      profileDataStoreProvider: BrowserProfileDataStoreProvider(),
      contextDidUpdate: { _, context in updates.append(context) }
    )
    let paneID = PaneContentID("browser-pane")
    let handle = try #require(
      store.prepareHandle(
        BrowserRuntimeRequest(
          paneContentID: paneID,
          context: BrowserPaneContext(currentURL: URL(string: "https://example.com/start"))
        )
      ).handle
    )
    let webView = try #require(factory.createdWebViews.first)
    let redirectedURL = try #require(URL(string: "https://example.com/redirected"))

    webView.emitMetadata(
      url: redirectedURL,
      title: nil,
      isLoading: true,
      estimatedProgress: 0.5,
      canGoBack: false,
      canGoForward: false,
      committed: true,
      generation: handle.navigationGeneration,
      updatesURL: true,
      updatesTitle: false
    )

    #expect(updates.last?.currentURL == redirectedURL)
    #expect(updates.last?.lastCommittedURL == redirectedURL)
  }

  @Test
  func stalePaneOrProfileUpdateDoesNotMutateContext() throws {
    let factory = FakeBrowserWebViewFactory()
    var updates: [BrowserPaneContext] = []
    let store = BrowserRuntimeStore(
      webViewFactory: factory,
      profileDataStoreProvider: BrowserProfileDataStoreProvider(),
      contextDidUpdate: { _, context in updates.append(context) }
    )
    let paneID = PaneContentID("browser-pane")
    let handle = try #require(
      store.prepareHandle(
        BrowserRuntimeRequest(
          paneContentID: paneID,
          context: BrowserPaneContext(currentURL: URL(string: "https://example.com"))
        )
      ).handle
    )

    handle.receiveMetadata(
      BrowserRuntimeMetadata(
        paneContentID: PaneContentID("other-pane"),
        profileID: .default,
        navigationGeneration: handle.navigationGeneration,
        url: URL(string: "https://wrong.example"),
        title: "Wrong",
        isLoading: false,
        estimatedProgress: 1,
        canGoBack: false,
        canGoForward: false,
        committed: true
      )
    )
    handle.receiveMetadata(
      BrowserRuntimeMetadata(
        paneContentID: paneID,
        profileID: try BrowserProfileID("other"),
        navigationGeneration: handle.navigationGeneration,
        url: URL(string: "https://wrong.example"),
        title: "Wrong",
        isLoading: false,
        estimatedProgress: 1,
        canGoBack: false,
        canGoForward: false,
        committed: true
      )
    )

    #expect(updates.isEmpty)
  }

  @Test
  func popupExternalSchemesAndPermissionsAreDefaultDeniedOrTypedHandoffOnly() throws {
    let opened = RecordingBrowserExternalOpener()
    let policy = BrowserExternalNavigationPolicy(externalOpener: opened.open)
    let newWindowURL = try #require(URL(string: "https://example.com/new"))
    let mailURL = try #require(URL(string: "mailto:person@example.com"))
    let source = BrowserExternalOpenSource.browserPane("browser-pane")

    for rawURL in [
      "file:///tmp/secret.txt", "javascript:alert(1)", "data:text/html,blocked",
      "blob:https://example.com/id", "ibudo://internal", "about:config",
    ] {
      let deniedURL = try #require(URL(string: rawURL))
      for opensNewWindow in [true, false] {
        #expect(policy.decideNavigation(
          url: deniedURL, opensNewWindow: opensNewWindow,
          isMainFrame: true, isUserActivated: true, source: source) == .deny)
      }
    }
    #expect(
      policy.decideNavigation(
        url: newWindowURL, opensNewWindow: true, isMainFrame: true, source: source)
        == .deny
    )
    #expect(opened.requests.isEmpty)
    #expect(policy.decideScriptedPopup(url: newWindowURL) == .deny)
    #expect(
      policy.decideNavigation(
        url: newWindowURL, opensNewWindow: false, isMainFrame: true, source: source)
        == .allow
    )
    #expect(
      policy.decideNavigation(
        url: mailURL, opensNewWindow: false, isMainFrame: true,
        isUserActivated: true, source: source)
        == .externalHandoffAccepted
    )
    let appURL = try #require(URL(string: "zoommtg://join?id=123"))
    for opensNewWindow in [false, true] {
      #expect(policy.decideNavigation(
        url: appURL, opensNewWindow: opensNewWindow, isMainFrame: true, source: source)
        == .externalHandoffAccepted)
    }
    #expect(opened.requests.suffix(2).map(\.url) == [appURL, appURL])
    #expect(policy.decideNewWindow(url: newWindowURL, source: source) == .externalHandoffAccepted)
    #expect(policy.decideExternalScheme(url: mailURL, source: source) == .externalHandoffAccepted)
    #expect(
      policy.decideNewWindow(url: URL(string: "file:///tmp/secret.txt")!, source: source)
        == .deny)
    #expect(
      policy.decideNewWindow(url: URL(string: "javascript:alert(1)")!, source: source)
        == .deny)
    #expect(opened.requests.map(\.disposition) == [
      .externalScheme, .externalScheme, .newWindow, .newWindow, .externalScheme,
    ])
    #expect(BrowserPermissionPolicy.decision(for: .camera) == .deny)
    #expect(BrowserPermissionPolicy.decision(for: .microphone) == .deny)
    #expect(BrowserPermissionPolicy.decision(for: .geolocation) == .deny)
    #expect(BrowserPermissionPolicy.decision(for: .notification) == .deny)
    #expect(BrowserPermissionPolicy.decision(for: .filePicker) == .deny)
    #expect(BrowserPermissionPolicy.decision(for: .other("mediaCapture")) == .deny)
  }

  @Test
  func subframeNavigationsWithoutNewWindowDeferToWebKitPolicy() throws {
    let opened = RecordingBrowserExternalOpener()
    let policy = BrowserExternalNavigationPolicy(externalOpener: opened.open)
    let embeddedURL = try #require(URL(string: "https://example.com/frame"))
    let mailURL = try #require(URL(string: "mailto:person@example.com"))
    let source = BrowserExternalOpenSource.browserPane("browser-pane")

    #expect(
      policy.decideNavigation(
        url: embeddedURL, opensNewWindow: false, isMainFrame: false, source: source)
        == .allow
    )
    #expect(
      policy.decideNavigation(
        url: URL(string: "about:blank"),
        opensNewWindow: false,
        isMainFrame: false,
        source: source
      ) == .allow
    )
    #expect(
      policy.decideNavigation(
        url: URL(string: "javascript:alert(1)"),
        opensNewWindow: false,
        isMainFrame: false,
        source: source
      ) == .allow
    )
    #expect(
      policy.decideNavigation(
        url: URL(string: "file:///tmp/secret.txt"),
        opensNewWindow: false,
        isMainFrame: false,
        source: source
      ) == .allow
    )
    #expect(
      policy.decideNavigation(
        url: mailURL, opensNewWindow: false, isMainFrame: false, source: source)
        == .externalHandoffAccepted
    )
    #expect(
      policy.decideNavigation(
        url: mailURL, opensNewWindow: true, isMainFrame: false, source: source)
        == .externalHandoffAccepted
    )
    #expect(opened.requests.map(\.disposition) == [.externalScheme, .newWindow])
  }
}

@MainActor
private final class FakeBrowserWebViewFactory: BrowserWebViewFactory {
  private(set) var createdWebViews: [FakeBrowserWebView] = []

  func makeWebView(configuration: BrowserWebViewConfiguration) -> any BrowserWebView {
    let webView = FakeBrowserWebView(configuration: configuration)
    createdWebViews.append(webView)
    return webView
  }
}

@MainActor
private final class FakeBrowserWebView: BrowserWebView {
  let configuration: BrowserWebViewConfiguration
  let hostView = NSView()
  var metadataHandler: BrowserRuntimeMetadataHandler?
  var lifecycleHandler: BrowserRuntimeLifecycleHandler?
  var portCallHandler: BrowserPortCallHandler?
  var navigationGeneration = 0
  var liveNavigationState = BrowserWebViewNavigationState()
  private(set) var loadedURLs: [URL] = []
  private(set) var didStopLoading = false
  private(set) var didDetachRuntimeObservers = false

  init(configuration: BrowserWebViewConfiguration) {
    self.configuration = configuration
  }

  func load(_ url: URL) {
    loadedURLs.append(url)
    liveNavigationState.currentURL = url
  }

  func focus() -> BrowserWebViewFocusOutcome {
    .focused
  }

  func goBack() {}

  func goForward() {}

  func reload() {}

  func stopLoading() {
    didStopLoading = true
  }

  func detachRuntimeObservers() {
    didDetachRuntimeObservers = true
    metadataHandler = nil
    lifecycleHandler = nil
  }

  func emitMetadata(
    url: URL?,
    title: String?,
    isLoading: Bool,
    estimatedProgress: Double,
    canGoBack: Bool,
    canGoForward: Bool,
    committed: Bool,
    generation: Int,
    updatesURL: Bool = true,
    updatesTitle: Bool = true,
    updatesError: Bool = false,
    error: BrowserPaneError? = nil
  ) {
    metadataHandler?(
      BrowserRuntimeMetadata(
        paneContentID: configuration.paneContentID,
        profileID: configuration.profileID,
        navigationGeneration: generation,
        url: url,
        title: title,
        isLoading: isLoading,
        estimatedProgress: estimatedProgress,
        canGoBack: canGoBack,
        canGoForward: canGoForward,
        committed: committed,
        updatesURL: updatesURL,
        updatesTitle: updatesTitle,
        updatesError: updatesError,
        error: error
      )
    )
  }

  func emitLifecycle(
    url: URL?,
    phase: BrowserRuntimeLifecyclePhase,
    generation: Int
  ) {
    lifecycleHandler?(
      BrowserRuntimeLifecycleEvent(
        paneContentID: configuration.paneContentID,
        profileID: configuration.profileID,
        navigationGeneration: generation,
        url: url,
        phase: phase
      )
    )
  }
}

@MainActor
private final class RecordingBrowserExternalOpener {
  private(set) var requests: [BrowserExternalOpenRequest] = []

  func open(_ request: BrowserExternalOpenRequest) -> BrowserExternalOpenResult {
    requests.append(request)
    return .accepted
  }
}

@MainActor
private final class RecordingBrowserRuntimeDiagnostics {
  private(set) var events: [BrowserRuntimeTraceEvent] = []

  func record(_ event: BrowserRuntimeTraceEvent) {
    events.append(event)
  }
}
