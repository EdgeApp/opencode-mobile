import ComposableArchitecture
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import OpenCode

/// Jump to question on the session screen: the message in the window is
/// shown at once, an earlier one is paged back to, and a jump asked before
/// the visit's first read waits for it.
@MainActor
struct SessionJumpTests {
  private let server = OpenCodeServer(url: "http://localhost:9", username: "", password: "")
  private let session = OpenCodeSession(id: "ses_jump", title: "Jump", projectID: "p", directory: "/p", updatedAt: .distantPast)
  private let asking = OpenCodeToolLink(messageID: "msg_ask", callID: "call_ask")

  nonisolated private func reply(_ messageID: String) -> OpenCodeTranscriptItem {
    .assistantMarkdown(id: "\(messageID)-text-0", blocks: OpenCodeMarkdownBlock.blocks(from: "Reply in \(messageID)."))
  }

  nonisolated private func replies(_ prefix: String, _ count: Int) -> [OpenCodeTranscriptItem] {
    (0..<count).map { reply("\(prefix)\($0)") }
  }

  /// A screen whose newest page is read (`fresh`), or one showing only what
  /// it opened with.
  private func state(_ items: [OpenCodeTranscriptItem], fresh: Bool = true, exhausted: Bool = false) -> SessionFeature.State {
    var state = SessionFeature.State(server: server, session: session, cachedItems: items)
    state.isLoading = false
    state.initialTranscriptIsFresh = fresh
    state.hasRenderedFirstContentFrame = true
    state.earlierHistory = exhausted ? .exhausted : .paging(cursor: "c0")
    return state
  }

  private func target(_ token: Int, itemID: String, messageID: String) -> TranscriptJumpTarget {
    TranscriptJumpTarget(token: token, sessionID: session.id, itemID: itemID, messageID: messageID)
  }

  @Test func aMessageInTheWindowIsShownOnce() async {
    let store = TestStore(initialState: state(replies("msg_", 6) + [reply("msg_ask")])) { SessionFeature() }
    await store.send(.jumpToRequest(asking)) {
      $0.transcriptJumpTarget = self.target(1, itemID: "msg_ask-tool-call_ask", messageID: "msg_ask")
    }
    // Each ask is its own jump, though the row is the same.
    await store.send(.jumpToRequest(asking)) {
      $0.transcriptJumpTarget = self.target(2, itemID: "msg_ask-tool-call_ask", messageID: "msg_ask")
    }
  }

  @Test func anEarlierMessageIsPagedBackTo() async {
    let pages = LockIsolated(0)
    let store = TestStore(initialState: state(replies("new_", 10))) { SessionFeature() } withDependencies: {
      $0.openCodeClient.historyPage = { _, _, cursor in
        let page = pages.withValue { $0 += 1; return $0 }
        // Pages as large as the window grows by, so only the jump asks for more.
        let items = page == 3 ? [self.reply("msg_ask")] + self.replies("p3_", 49) : self.replies("p\(page)_", 50)
        return OpenCodeTranscriptPage(items: items, next: "c\(page)")
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.jumpToRequest(asking))
    await store.skipReceivedActions(strict: false)
    await store.finish()
    // The message is three pages back; the window may take one more to show it.
    #expect((3...4).contains(pages.value))
    #expect(store.state.transcriptJumpTarget?.itemID == "msg_ask-tool-call_ask")
    #expect(store.state.requestJump == nil)
    #expect(store.state.visibleItems.contains { $0.id == "msg_ask-text-0" })
  }

  @Test func pagingStopsAfterTenPagesOnTheEarliestRowWithTheErrorLine() async {
    let pages = LockIsolated(0)
    let store = TestStore(initialState: state(replies("new_", 10))) { SessionFeature() } withDependencies: {
      $0.openCodeClient.historyPage = { _, _, _ in
        let page = pages.withValue { $0 += 1; return $0 }
        return OpenCodeTranscriptPage(items: self.replies("p\(page)_", 50), next: "c\(page)")
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.jumpToRequest(asking))
    await store.skipReceivedActions(strict: false)
    await store.finish()
    // Ten Show Earlier steps at most: some only widen the window over rows already read.
    #expect((1...SessionFeature.requestJumpPageLimit).contains(pages.value))
    #expect(store.state.transcriptJumpTarget?.itemID == store.state.visibleItems.first?.id)
    #expect(store.state.requestJumpNotice == SessionFeature.requestJumpNotFound)
    // Not a load failure: scrolling to the top still pages on its own.
    #expect(store.state.earlierHistoryError == nil)
    #expect(store.state.requestJump == nil)
  }

  @Test func withNothingEarlierAndNoMatchItLandsOnTheNewestRow() async {
    let store = TestStore(initialState: state(replies("msg_", 4), exhausted: true)) { SessionFeature() }
    await store.send(.jumpToRequest(asking)) {
      $0.transcriptJumpTarget = self.target(1, itemID: "msg_3-text-0", messageID: "msg_3")
    }
  }

  @Test func aFailedPageStopsOnTheEarliestRow() async {
    let store = TestStore(initialState: state(replies("new_", 3))) { SessionFeature() } withDependencies: {
      $0.openCodeClient.historyPage = { _, _, _ throws(OpenCodeClientError) in
        throw OpenCodeClientError(message: "gone", statusCode: 500)
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.jumpToRequest(asking))
    await store.skipReceivedActions(strict: false)
    await store.finish()
    #expect(store.state.transcriptJumpTarget?.itemID == "new_0-text-0")
    #expect(store.state.earlierHistoryError != nil)
  }

  /// Uncached open: Home's read is forwarded as `.transcriptResponse`.
  @Test func aJumpBeforeTheFirstReadWaitsForTheTranscript() async {
    let pages = LockIsolated(0)
    var initial = state([], fresh: false)
    initial.initialTranscriptRequestIsExternal = true
    let store = TestStore(initialState: initial) { SessionFeature() } withDependencies: {
      $0.openCodeClient.historyPage = { _, _, _ in pages.withValue { $0 += 1 }; return .init(items: [], next: nil) }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.jumpToRequest(asking)) {
      $0.pendingJump = self.asking
    }
    #expect(store.state.transcriptJumpTarget == nil)
    await store.send(.transcriptResponse(sessionID: session.id, .success(replies("msg_", 3) + [reply("msg_ask")]), pageCursor: nil))
    #expect(store.state.pendingJump == nil)
    #expect(store.state.transcriptJumpTarget?.itemID == "msg_ask-tool-call_ask")
    #expect(pages.value == 0, "No paging of what the screen opened with")
  }

  /// Cached open and a pushed subagent: the screen's own page read releases it.
  @Test func aJumpOnCachedRowsWaitsForThePageRead() async {
    var initial = state(replies("old_", 3), fresh: false)
    initial.refresh = .init(id: 1, reason: .open)
    let store = TestStore(initialState: initial) { SessionFeature() }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.jumpToRequest(asking))
    #expect(store.state.pendingJump == asking)
    #expect(store.state.transcriptJumpTarget == nil)
    await store.send(.refreshResponse(sessionID: session.id, requestID: 1, .success(.init(
      observed: session, items: replies("old_", 3) + [reply("msg_ask")], scope: .page
    ))))
    #expect(store.state.pendingJump == nil)
    #expect(store.state.transcriptJumpTarget?.itemID == "msg_ask-tool-call_ask")
  }

  /// A message read (a settlement) doesn't release it.
  @Test func aMessageReadDoesntReleaseAHeldJump() async {
    var initial = state(replies("old_", 3), fresh: false)
    initial.refresh = .init(id: 1, reason: .open)
    let store = TestStore(initialState: initial) { SessionFeature() }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.jumpToRequest(asking))
    await store.send(.refreshResponse(sessionID: session.id, requestID: 1, .success(.init(
      observed: session, items: [reply("msg_ask")], scope: .message("msg_ask")
    ))))
    #expect(store.state.pendingJump == asking)
    #expect(store.state.transcriptJumpTarget == nil)
  }

  @Test func aFailedReadResolvesAgainstTheLoadedRows() async {
    // The message is there: it lands.
    var initial = state(replies("old_", 2) + [reply("msg_ask")], fresh: false)
    initial.initialTranscriptRequestIsExternal = true
    var store = TestStore(initialState: initial) { SessionFeature() }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.jumpToRequest(asking))
    await store.send(.transcriptResponse(sessionID: session.id, .failure(OpenCodeClientError(message: "offline")), pageCursor: nil))
    #expect(store.state.transcriptJumpTarget?.itemID == "msg_ask-tool-call_ask")
    #expect(store.state.earlierHistoryError == nil)

    // It isn't: nothing was searched, so no "not found"; the jump waits
    // for the next read that lands.
    var missing = state(replies("old_", 2), fresh: false)
    missing.refresh = .init(id: 1, reason: .open)
    store = TestStore(initialState: missing) { SessionFeature() }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.jumpToRequest(asking))
    await store.send(.refreshResponse(sessionID: session.id, requestID: 1, .failure(OpenCodeClientError(message: "offline"))))
    #expect(store.state.pendingJump == asking)
    #expect(store.state.transcriptJumpTarget == nil)
    #expect(store.state.requestJump == nil)
    #expect(store.state.earlierHistoryError == nil, "top-edge paging and its Retry stay as they were")
  }

  /// The first read already failed (offline, the rows last known): a later
  /// tap lands on rows that show the message at once, and waits otherwise.
  @Test func aJumpAfterTheFirstReadFailedLandsOnTheRowsShown() async {
    var shown = state(replies("old_", 2) + [reply("msg_ask")], fresh: false)
    shown.refreshFailed = true
    var store = TestStore(initialState: shown) { SessionFeature() }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.jumpToRequest(asking))
    #expect(store.state.pendingJump == nil)
    #expect(store.state.transcriptJumpTarget?.itemID == "msg_ask-tool-call_ask")

    var missing = state(replies("old_", 2), fresh: false)
    missing.refreshFailed = true
    store = TestStore(initialState: missing) { SessionFeature() }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.jumpToRequest(asking))
    #expect(store.state.pendingJump == asking)
    #expect(store.state.transcriptJumpTarget == nil)
    #expect(store.state.requestJumpNotice == nil, "nothing was searched")
  }

  @Test func anOfflinePageHoldsTheSearchForTheReconnect() async {
    let store = TestStore(initialState: state(replies("new_", 3))) { SessionFeature() } withDependencies: {
      $0.openCodeClient.historyPage = { _, _, _ throws(OpenCodeClientError) in
        throw OpenCodeClientError(message: "unreachable")
      }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.jumpToRequest(asking))
    await store.skipReceivedActions(strict: false)
    await store.finish()
    #expect(store.state.earlierHistoryRetriesOnReconnect)
    #expect(store.state.requestJump?.link == asking, "kept for the reconnect, not ten failing reads")
    #expect(store.state.requestJump?.pages == 1)
    #expect(store.state.earlierHistoryError == nil, "offline is not \"not found\"")
    #expect(store.state.transcriptJumpTarget == nil)
  }

  @Test func aSubagentsDockedRequestJumpsInTheSubagent() async throws {
    let child = OpenCodeSession(id: "ses_child", title: "Child", projectID: "p", directory: "/p", updatedAt: .distantPast, parentID: session.id)
    var initial = state([reply("msg_other")])
    initial.familySessions = [session, child]
    initial.permissionRequests = [{
      var request = OpenCodePermissionRequest(id: "per_child", sessionID: child.id, action: "shell", resources: ["ls"], save: [])
      request.source = .init(messageID: "msg_ask", id: "call_ask")
      return request
    }()]
    initial.beginAnswering()
    let store = TestStore(initialState: initial) { SessionFeature() }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.requestDock(.jumpTapped("per_child")))
    await store.receive(\.delegate.jumpToSubagentRequest)
    #expect(store.state.transcriptJumpTarget == nil, "this screen's history is never paged for it")
    #expect(store.state.requestJump == nil)
  }

  /// Home with `session` open and its child pushed over it.
  private func homeWithChildPushed() -> HomeFeature.State {
    var home = HomeFeature.State(server: server, snapshot: .init(projects: [], sessions: [session], activeSessionIDs: []))
    home.sessionDetail = home.makeDetail(for: session, cachedItems: [])
    home.pushSubagent(OpenCodeSession(id: "ses_child", title: "Child", projectID: "p", directory: "/p", updatedAt: .distantPast, parentID: session.id))
    return home
  }

  private func homeStore(_ home: HomeFeature.State) -> TestStoreOf<HomeFeature> {
    let store = TestStore(initialState: home) { HomeFeature() } withDependencies: { [session] in
      $0.continuousClock = ImmediateClock()
      $0.date.now = Date(timeIntervalSince1970: 100)
      $0.openCodeClient.runningShells = { _, _ in [] }
      $0.openCodeClient.runningJobs = { _, _ in [] }
      $0.openCodeClient.modelCatalog = { _, _ in .init(models: [], defaultModel: nil) }
      $0.openCodeClient.sessionFamily = { _, root in .init(sessions: [root], activeSessionIDs: []) }
      $0.openCodeClient.familyPendingRequests = { _, _, _ in .init(permissions: [], forms: []) }
      $0.openCodeClient.pendingInputs = { _, _ in [] }
      $0.openCodeClient.homeAttention = { _, _, _ in [] }
      $0.openCodeClient.transcript = { _, _, _ in [] }
      $0.openCodeClient.viewSession = { _, _, _ in }
      $0.openCodeClient.getSession = { _, _ in session }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    return store
  }

  /// On a pushed subagent the dock lists its family's requests: Jump on the
  /// root's goes back to the root's screen rather than pushing it again.
  @Test func jumpToTheRootsRequestFromAPushedSubagentGoesBackToTheRoot() async throws {
    let home = homeWithChildPushed()
    let top = try #require(home.subagentStack.ids.last)
    let store = homeStore(home)
    await store.send(.subagentStack(.element(id: top, action: .delegate(.jumpToSubagentRequest([session], asking)))))
    await store.skipReceivedActions(strict: false)
    #expect(store.state.subagentStack.isEmpty, "back to the root, not root → child → root")
    #expect(store.state.topDetail?.session?.id == session.id)
    #expect(store.state.sessionDetail?.pendingJump == asking, "the root's screen holds the jump for its first read")
    await store.skipInFlightEffects(strict: false)
  }

  /// A sibling's request: pushed over the parent they share, in the child's place.
  @Test func jumpToASiblingsRequestPushesItOverTheirParent() async throws {
    let home = homeWithChildPushed()
    let top = try #require(home.subagentStack.ids.last)
    let sibling = OpenCodeSession(id: "ses_sibling", title: "Sibling", projectID: "p", directory: "/p", updatedAt: .distantPast, parentID: session.id)
    let store = homeStore(home)
    await store.send(.subagentStack(.element(id: top, action: .delegate(.jumpToSubagentRequest([session, sibling], asking)))))
    await store.skipReceivedActions(strict: false)
    #expect(store.state.subagentStack.map(\.session?.id) == [sibling.id])
    #expect(store.state.subagentStack.last?.pendingJump == asking)
    await store.skipInFlightEffects(strict: false)
  }

  /// A grandchild's request opens its whole line: its parent goes in under
  /// it, so Back walks up to the root, from the root's screen or a sibling's.
  @Test func jumpToAGrandchildsRequestPushesItsParentUnderIt() async throws {
    let child = OpenCodeSession(id: "ses_child", title: "Child", projectID: "p", directory: "/p", updatedAt: .distantPast, parentID: session.id)
    let grandchild = OpenCodeSession(id: "ses_grandchild", title: "Grandchild", projectID: "p", directory: "/p", updatedAt: .distantPast, parentID: child.id)
    let line = [session, child, grandchild]

    var root = HomeFeature.State(server: server, snapshot: .init(projects: [], sessions: [session], activeSessionIDs: []))
    root.sessionDetail = root.makeDetail(for: session, cachedItems: [])
    var store = homeStore(root)
    await store.send(.sessionDetail(.presented(.delegate(.jumpToSubagentRequest(line, asking)))))
    await store.skipReceivedActions(strict: false)
    #expect(store.state.subagentStack.map(\.session?.id) == [child.id, grandchild.id])
    #expect(store.state.subagentStack.last?.pendingJump == asking)
    await store.skipInFlightEffects(strict: false)

    var sibling = HomeFeature.State(server: server, snapshot: .init(projects: [], sessions: [session], activeSessionIDs: []))
    sibling.sessionDetail = sibling.makeDetail(for: session, cachedItems: [])
    sibling.pushSubagent(OpenCodeSession(id: "ses_sibling", title: "Sibling", projectID: "p", directory: "/p", updatedAt: .distantPast, parentID: session.id))
    let top = try #require(sibling.subagentStack.ids.last)
    store = homeStore(sibling)
    await store.send(.subagentStack(.element(id: top, action: .delegate(.jumpToSubagentRequest(line, asking)))))
    await store.skipReceivedActions(strict: false)
    #expect(store.state.subagentStack.map(\.session?.id) == [child.id, grandchild.id], "the sibling leaves; the parent goes in")
    await store.skipInFlightEffects(strict: false)
  }

  /// The dock hands Home the grandchild's line once the family read holds it.
  @Test func aGrandchildsDockedRequestJumpsThroughItsParent() async throws {
    let child = OpenCodeSession(id: "ses_child", title: "Child", projectID: "p", directory: "/p", updatedAt: .distantPast, parentID: session.id)
    let grandchild = OpenCodeSession(id: "ses_grandchild", title: "Grandchild", projectID: "p", directory: "/p", updatedAt: .distantPast, parentID: child.id)
    var initial = state([reply("msg_other")])
    initial.familySessions = [session, grandchild]
    initial.permissionRequests = [{
      var request = OpenCodePermissionRequest(id: "per_grandchild", sessionID: grandchild.id, action: "shell", resources: ["ls"], save: [])
      request.source = .init(messageID: "msg_ask", id: "call_ask")
      return request
    }()]
    initial.beginAnswering()
    #expect(initial.routedJumpLink(for: "per_grandchild") == nil, "its parent isn't read yet")
    initial.familySessions = [session, child, grandchild]
    #expect(initial.familyLine(to: grandchild.id)?.map(\.id) == [session.id, child.id, grandchild.id])
    let store = TestStore(initialState: initial) { SessionFeature() }
    store.exhaustivity = .off(showSkippedAssertions: false)
    await store.send(.requestDock(.jumpTapped("per_grandchild")))
    await store.receive(\.delegate.jumpToSubagentRequest)
  }

  @Test func pickingAnotherFamilyMemberDropsAHeldJump() async {
    let child = OpenCodeSession(id: "ses_child", title: "Child", projectID: "p", directory: "/p", updatedAt: .distantPast, parentID: session.id)
    var initial = state(replies("old_", 3), fresh: false)
    initial.familySessions = [session, child]
    initial.pendingJump = asking
    initial.requestJump = RequestJumpSearch(link: asking, pages: 2)
    initial.transcriptJumpTarget = target(3, itemID: "old_0-text-0", messageID: "old_0")
    // The reduce alone: the reads it starts aren't what this is about.
    var picked = initial
    _ = SessionFeature().reduce(into: &picked, action: .familyPicked(child.id))
    #expect(picked.session?.id == child.id)
    #expect(picked.pendingJump == nil)
    #expect(picked.requestJump == nil)
    #expect(picked.transcriptJumpTarget == nil)
  }

  @Test func anOpenScreenJumpsAtOnce() async {
    let store = TestStore(initialState: state([reply("msg_ask")])) { SessionFeature() }
    await store.send(.jumpToRequest(asking)) {
      $0.transcriptJumpTarget = self.target(1, itemID: "msg_ask-tool-call_ask", messageID: "msg_ask")
    }
  }

  /// The screen draws the dock's Jump for a linked question, and a jump the
  /// reducer asks for reaches the transcript and moves it.
  @Test func theScreenDrawsJumpAndHandsTheTargetToTheTranscript() async throws {
    let linked = try JSONDecoder().decode(OpenCodeFormRequest.self, from: Data(#"{"id":"frm_ask","sessionID":"ses_jump","title":"Questions","metadata":{"kind":"question","tool":{"messageID":"msg_ask","id":"call_ask"}},"fields":[{"key":"q0","type":"string","title":"Which build?","options":[{"value":"This week","label":"This week"}],"custom":true}]}"#.utf8))
    let lead = (1...30).map { "Paragraph \($0) of the lead-in, long enough to wrap onto a few lines." }.joined(separator: "\n\n")
    let rows = replies("msg_", 6) + [OpenCodeTranscriptItem.assistantMarkdown(id: "msg_ask-text-0", blocks: OpenCodeMarkdownBlock.blocks(from: lead))]
    var initial = state(rows)
    initial.formRequests = [linked]
    initial.formAnswers[linked.id] = linked.defaultAnswers
    initial.beginAnswering()
    let store = Store(initialState: initial) { SessionFeature() } withDependencies: { [session] in
      $0.date = .constant(.now)
      $0.openCodeClient.transcript = { _, _, _ in rows }
      $0.openCodeClient.getSession = { _, _ in session }
      $0.openCodeClient.contextUsage = { _, _ in .inconclusive }
      $0.openCodeClient.sessionFamily = { _, root in .init(sessions: [root], activeSessionIDs: []) }
      $0.openCodeClient.runningShells = { _, _ in [] }
      $0.openCodeClient.pendingInputs = { _, _ in [] }
      $0.openCodeClient.modelCatalog = { _, _ in .init(models: []) }
      $0.openCodeClient.familyPendingRequests = { _, _, _ in .init(permissions: [], forms: [linked]) }
    }
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
    let host = UIHostingController(rootView: SessionView(store: store))
    window.rootViewController = host
    window.makeKeyAndVisible()
    defer { window.isHidden = true }
    host.view.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(300))
    #expect(store.requestDock.canJump)

    func list(in root: UIView) -> UICollectionView? {
      if let list = root as? UICollectionView, list.delegate is TranscriptListViewController { return list }
      for child in root.subviews { if let found = list(in: child) { return found } }
      return nil
    }
    let transcript = try #require(list(in: host.view))
    let start = transcript.contentOffset.y
    store.send(.requestDock(.jumpTapped(linked.id)))
    #expect(store.transcriptJumpTarget?.itemID == "msg_ask-tool-call_ask")
    try await Task.sleep(for: .seconds(1.2))
    host.view.layoutIfNeeded()
    #expect(transcript.contentOffset.y < start - 50, "The transcript went up to the lead-in: \(start) → \(transcript.contentOffset.y)")
  }
}
