import ComposableArchitecture
import SwiftUI
import Testing
import UIKit
@testable import OpenCode

/// Jump to question in the transcript: which row a jump lands on, where the
/// list rests for it, and how it gets there (a glide, or a cross-fade under
/// Reduce Motion), tinting the row it lands on.
@MainActor
struct TranscriptJumpToRequestTests {
  private func tool(_ messageID: String, _ callID: String, name: String = "read", status: OpenCodeToolCall.Status = .completed) -> OpenCodeTranscriptItem {
    .tool(id: "\(messageID)-tool-\(callID)", call: OpenCodeToolCall(
      callID: callID, messageID: messageID, name: name, status: status, input: .object([:]), output: [], error: nil, metadata: [:]
    ))
  }

  private func text(_ messageID: String, _ body: String) -> OpenCodeTranscriptItem {
    .assistantMarkdown(id: "\(messageID)-text-0", blocks: OpenCodeMarkdownBlock.blocks(from: body))
  }

  private func target(_ messageID: String, _ callID: String, token: Int = 1, in sessionID: String = "ses_jump_list") -> TranscriptJumpTarget {
    TranscriptJumpTarget(token: token, sessionID: sessionID, itemID: "\(messageID)-tool-\(callID)", messageID: messageID)
  }

  // MARK: Which row

  @Test func theTargetResolvesToTheToolsOwnEntry() {
    let entries = TranscriptEntry.build(from: [
      .userText(id: "msg_u", text: "Go"),
      text("msg_a", "Working on it."),
      tool("msg_a", "call_q", name: "question", status: .error),
    ])
    let id = TranscriptListViewController.jumpEntryID(for: target("msg_a", "call_q"), in: entries)
    #expect(id != nil)
    #expect(entries.first { $0.id == id }?.itemIDs == ["msg_a-tool-call_q"])
  }

  @Test func aCallFoldedIntoUsedNResolvesToTheGroup() {
    let entries = TranscriptEntry.build(from: [
      .userText(id: "msg_u", text: "Go"),
      tool("msg_a", "call_1"),
      tool("msg_a", "call_2", name: "shell"),
    ])
    let id = try? #require(TranscriptListViewController.jumpEntryID(for: target("msg_a", "call_2"), in: entries))
    let entry = entries.first { $0.id == id }
    #expect(entry?.itemIDs == ["msg_a-tool-call_1", "msg_a-tool-call_2"])
    if case .toolGroup = entry {} else { Issue.record("Expected the Used N group, got \(String(describing: entry))") }
  }

  @Test func aWaitingQuestionWithNoRowResolvesToItsMessagesLastEntry() {
    let entries = TranscriptEntry.build(from: [
      .userText(id: "msg_u", text: "Go"),
      text("msg_a", "Here is what I found, then a question."),
      tool("msg_a", "call_q", name: "question", status: .running),
    ])
    #expect(!entries.contains { $0.contains(itemID: "msg_a-tool-call_q") }, "A waiting question is the dock's")
    let id = TranscriptListViewController.jumpEntryID(for: target("msg_a", "call_q"), in: entries)
    #expect(id == entries.last { $0.contains(itemID: "msg_a-text-0") }?.id)
  }

  /// A step that opens with its question has no row of its own while it
  /// waits: the screen aims the jump at the row before it, and the list
  /// finds that row.
  @Test func aQuestionAloneInItsMessageLandsOnTheRowBeforeIt() {
    let items: [OpenCodeTranscriptItem] = [
      .userText(id: "msg_u", text: "Go"),
      tool("msg_a", "call_q", name: "question", status: .running),
    ]
    let link = OpenCodeToolLink(messageID: "msg_a", callID: "call_q")
    let landing = SessionFeature.jumpLanding(for: link, in: items)
    #expect(landing.itemID == "msg_u")
    let entries = TranscriptEntry.build(from: items)
    let id = TranscriptListViewController.jumpEntryID(
      for: TranscriptJumpTarget(token: 1, sessionID: "ses_jump_list", itemID: landing.itemID, messageID: landing.messageID), in: entries
    )
    #expect(id != nil)
    #expect(entries.first { $0.id == id }?.contains(itemID: "msg_u") == true)
    // With a lead-in, the message's own row.
    let withLeadIn = [items[0], text("msg_a", "First, a question."), items[1]]
    #expect(SessionFeature.jumpLanding(for: link, in: withLeadIn).itemID == "msg_a-tool-call_q")
    // First in the window: the row after it.
    let first = [items[1], .userText(id: "msg_u2", text: "Later")]
    #expect(SessionFeature.jumpLanding(for: link, in: first).itemID == "msg_u2")
  }

  @Test func anUnknownMessageResolvesToNothing() {
    let entries = TranscriptEntry.build(from: [.userText(id: "msg_u", text: "Go"), text("msg_a", "Done.")])
    #expect(TranscriptListViewController.jumpEntryID(for: target("msg_gone", "call_x"), in: entries) == nil)
  }

  // MARK: The list

  private struct Harness {
    let controller: TranscriptListViewController
    let configuration: TranscriptListViewController.Configuration
    let list: UICollectionView
    let window: UIWindow
  }

  /// Earlier turns, the asking message's lead-in, then rows below it, so the
  /// lead-in starts off screen above the reader at the end.
  private func items() -> [OpenCodeTranscriptItem] {
    var items: [OpenCodeTranscriptItem] = [.userText(id: "msg_u0", text: "First"), text("msg_r0", "Short.")]
    for index in 1..<8 {
      items.append(.userText(id: "msg_u\(index)", text: "Question \(index)"))
      items.append(text("msg_r\(index)", "Answer \(index): the sync moved to push, so edits land within a second or two on every device."))
    }
    items.append(.userText(id: "msg_ask_user", text: "Draft the notes"))
    items.append(text("msg_ask", (1...24).map { "Paragraph \($0) of the lead-in, long enough to wrap onto a few lines." }.joined(separator: "\n\n")))
    items.append(tool("msg_ask", "call_q", name: "question", status: .running))
    return items
  }

  private func harness(_ items: [OpenCodeTranscriptItem], reduceMotion: Bool) throws -> Harness {
    let server = OpenCodeServer(url: "http://localhost:4096", username: "", password: "")
    let session = OpenCodeSession(id: "ses_jump_list", title: "Jump", projectID: "p", directory: "/p", updatedAt: .distantPast)
    let store = Store(initialState: SessionFeature.State(server: server, session: session, cachedItems: items)) {
      Reduce<SessionFeature.State, SessionFeature.Action> { _, _ in .none }
    }
    let configuration = TranscriptListViewController.Configuration(
      sessionID: session.id, historyGeneration: 0, entries: TranscriptEntry.build(from: items),
      hasEarlierItems: false, isLoadingEarlier: false, earlierHistoryError: nil, isLoading: false,
      isRunning: false, hasPendingRequests: true, isDraft: false, queuedInputs: [], sentItemID: nil, sendGeneration: 0
    )
    let controller = TranscriptListViewController(
      store: store, configuration: configuration, composerHeight: 80,
      scrollEdgeBridge: SessionScrollEdgeBridge(), top: .init(), reduceMotion: reduceMotion,
      setShowsJumpButton: { _ in }, dismissKeyboard: {}, onPreviewImage: { _ in }
    )
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = controller
    window.makeKeyAndVisible()
    controller.view.layoutIfNeeded()
    _ = controller.view.snapshotView(afterScreenUpdates: true)
    return Harness(controller: controller, configuration: configuration, list: try #require(controller.view as? UICollectionView), window: window)
  }

  private func settle() async {
    await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
  }

  private func leadIn(_ h: Harness) throws -> TranscriptListViewController.ItemID {
    let id = try #require(h.configuration.entries.last { $0.contains(itemID: "msg_ask-text-0") }?.id)
    return .message(h.controller.visit.entryStableIDs[id] ?? id)
  }

  @Test func reduceMotionPlansACrossFadeAndOtherwiseAGlide() throws {
    let h = try harness(items(), reduceMotion: false)
    defer { h.window.isHidden = true }
    let jump = target("msg_ask", "call_q")
    let item = try leadIn(h)
    #expect(h.controller.jumpPlan(for: jump) == .glide(item))
    h.controller.update(configuration: h.configuration, composerHeight: 80, top: .init(), reduceMotion: true, jumpRequest: 0)
    #expect(h.controller.jumpPlan(for: jump) == .crossFade(item))
    #expect(h.controller.jumpPlan(for: target("msg_gone", "call_x")) == nil)
  }

  @Test func theGlidesTargetReResolvesWhenRowsAboveChange() async throws {
    let h = try harness(items(), reduceMotion: false)
    defer { h.window.isHidden = true }
    let item = try leadIn(h)
    h.controller.sizeRows(toShow: item)
    let before = try #require(h.controller.jumpOffset(for: item))
    var next = h.configuration
    // Rows come in above (a page of earlier history): everything below moves down.
    let earlier: [OpenCodeTranscriptItem] = (0..<6).flatMap { index in
      [.userText(id: "msg_e\(index)", text: "Earlier \(index)"), text("msg_er\(index)", "Earlier answer \(index).")]
    }
    next.entries = TranscriptEntry.build(from: earlier + items())
    h.controller.update(configuration: next, composerHeight: 80, top: .init(), reduceMotion: false, jumpRequest: 0)
    h.controller.sizeRows(toShow: try leadIn(h))
    let after = try #require(h.controller.jumpOffset(for: try leadIn(h)))
    #expect(after > before + 100, "The row moved down with the rows above it: \(before) → \(after)")
  }

  /// Both ways land with the lead-in's top under the header, browsing, and tint it.
  @Test(arguments: [false, true])
  func aJumpLandsOnTheRowAndTintsIt(reduceMotion: Bool) async throws {
    let h = try harness(items(), reduceMotion: reduceMotion)
    defer { h.window.isHidden = true }
    let start = h.list.contentOffset.y
    h.controller.update(
      configuration: h.configuration, composerHeight: 80, top: .init(), reduceMotion: reduceMotion, jumpRequest: 0,
      jumpTarget: target("msg_ask", "call_q")
    )
    var sawGlide = false
    let deadline = CACurrentMediaTime() + 2
    while CACurrentMediaTime() < deadline {
      if h.controller.isRevealingForTesting { sawGlide = true }
      try await Task.sleep(for: .milliseconds(8))
    }
    #expect(sawGlide == !reduceMotion, "A glide, unless Reduce Motion cross-fades")
    let item = try leadIn(h)
    let landed = try #require(h.controller.jumpOffset(for: item))
    #expect(abs(h.list.contentOffset.y - landed) < 1, "On the lead-in: \(h.list.contentOffset.y) vs \(landed)")
    #expect(h.list.contentOffset.y < start - 50, "Up from the end")
    #expect(h.list.alpha == 1)
    #expect(!h.controller.isFollowingForTesting, "The reader browses from the row")
    // The same target again does nothing; a new token jumps again.
    h.controller.update(
      configuration: h.configuration, composerHeight: 80, top: .init(), reduceMotion: reduceMotion, jumpRequest: 0,
      jumpTarget: target("msg_ask", "call_q")
    )
    #expect(!h.controller.isRevealingForTesting)
  }

  /// A row many screens up: the reader is cut to a lead short of it, then
  /// glides the rest, landing exactly on it.
  @Test func aFarRowIsCutToThenGlidedTo() async throws {
    var rows: [OpenCodeTranscriptItem] = [.userText(id: "msg_u", text: "Run the checks"), tool("msg_run", "call_1"), tool("msg_run", "call_2", name: "shell")]
    for index in 0..<40 {
      rows.append(.userText(id: "msg_later_u\(index)", text: "Later \(index)"))
      rows.append(text("msg_later_r\(index)", "Later answer \(index), long enough to take a couple of lines on a phone."))
    }
    let h = try harness(rows, reduceMotion: false)
    defer { h.window.isHidden = true }
    let start = h.list.contentOffset.y
    h.controller.update(
      configuration: h.configuration, composerHeight: 80, top: .init(), reduceMotion: false, jumpRequest: 0,
      jumpTarget: target("msg_run", "call_2")
    )
    #expect(h.controller.isRevealingForTesting)
    let cut = h.list.contentOffset.y
    #expect(cut < start - h.list.bounds.height, "Cut well up from the end")
    let deadline = CACurrentMediaTime() + 2
    while CACurrentMediaTime() < deadline, h.controller.isRevealingForTesting {
      try await Task.sleep(for: .milliseconds(8))
    }
    let id = try #require(TranscriptListViewController.jumpEntryID(for: target("msg_run", "call_2"), in: h.configuration.entries))
    let landed = try #require(h.controller.jumpOffset(for: .message(h.controller.visit.entryStableIDs[id] ?? id)))
    #expect(abs(h.list.contentOffset.y - landed) < 1)
    #expect(landed < cut)
  }

  /// The screen leaving mid-glide (background, Settings, a pushed
  /// subagent) lands the jump on its row, not on the New divider or the end.
  @Test func aGlideCutShortByLeavingTheScreenLandsOnTheRow() async throws {
    var rows: [OpenCodeTranscriptItem] = [.userText(id: "msg_u", text: "Run the checks"), tool("msg_run", "call_1"), tool("msg_run", "call_2", name: "shell")]
    for index in 0..<40 {
      rows.append(.userText(id: "msg_later_u\(index)", text: "Later \(index)"))
      rows.append(text("msg_later_r\(index)", "Later answer \(index), long enough to take a couple of lines on a phone."))
    }
    let h = try harness(rows, reduceMotion: false)
    defer { h.window.isHidden = true }
    h.controller.update(
      configuration: h.configuration, composerHeight: 80, top: .init(), reduceMotion: false, jumpRequest: 0,
      jumpTarget: target("msg_run", "call_2")
    )
    #expect(h.controller.isRevealingForTesting)
    let id = try #require(TranscriptListViewController.jumpEntryID(for: target("msg_run", "call_2"), in: h.configuration.entries))
    let row = TranscriptListViewController.ItemID.message(h.controller.visit.entryStableIDs[id] ?? id)
    let landed = try #require(h.controller.jumpOffset(for: row))
    h.controller.landOffscreenMotion()
    #expect(!h.controller.isRevealingForTesting)
    #expect(abs(h.list.contentOffset.y - landed) < 1, "On the row: \(h.list.contentOffset.y) vs \(landed)")
  }

  @Test func theTintFadesInThenOutAndIsRemoved() async throws {
    let cell = UICollectionViewCell(frame: CGRect(x: 0, y: 0, width: 300, height: 80))
    TranscriptJumpTint.pulse(in: cell)
    let tint = try #require(cell.subviews.compactMap { $0 as? TranscriptJumpTint }.first)
    #expect(tint.frame == cell.bounds.insetBy(dx: TranscriptJumpTint.inset, dy: 0))
    #expect(tint.layer.cornerRadius == TranscriptJumpTint.cornerRadius)
    #expect(cell.subviews.firstIndex(of: tint)! < cell.subviews.firstIndex(of: cell.contentView)!, "Behind the row's content")
    // A second pulse replaces the first.
    TranscriptJumpTint.pulse(in: cell)
    #expect(cell.subviews.filter { $0 is TranscriptJumpTint }.count == 1)
    TranscriptJumpTint.remove(from: cell)
    #expect(!cell.subviews.contains { $0 is TranscriptJumpTint })
  }

  /// A jump that comes before its row has drawn waits for the update that brings it.
  @Test func aJumpWaitsForItsRow() async throws {
    let base = Array(items().prefix(4))
    let h = try harness(base, reduceMotion: true)
    defer { h.window.isHidden = true }
    h.controller.update(
      configuration: h.configuration, composerHeight: 80, top: .init(), reduceMotion: true, jumpRequest: 0,
      jumpTarget: target("msg_ask", "call_q")
    )
    #expect(h.controller.visit.pendingJumpTarget != nil)
    var next = h.configuration
    next.entries = TranscriptEntry.build(from: items())
    h.controller.update(configuration: next, composerHeight: 80, top: .init(), reduceMotion: true, jumpRequest: 0, jumpTarget: target("msg_ask", "call_q"))
    h.controller.view.layoutIfNeeded()
    await settle()
    #expect(h.controller.visit.pendingJumpTarget == nil)
  }

  /// A waiting jump outlasts updates that leave the rows alone, and runs
  /// when its row arrives a few row changes later.
  @Test func aWaitingJumpOutlastsUnrelatedUpdates() async throws {
    let all = items()
    let base = Array(all.prefix(4))
    let h = try harness(base, reduceMotion: true)
    defer { h.window.isHidden = true }
    let jump = target("msg_ask", "call_q")
    h.controller.update(configuration: h.configuration, composerHeight: 80, top: .init(), reduceMotion: true, jumpRequest: 0, jumpTarget: jump)
    #expect(h.controller.visit.pendingJumpTarget != nil)
    // The composer grows; a streamed row lands: neither brings the row.
    h.controller.update(configuration: h.configuration, composerHeight: 120, top: .init(), reduceMotion: true, jumpRequest: 0, jumpTarget: jump)
    var next = h.configuration
    next.entries = TranscriptEntry.build(from: Array(all.prefix(6)))
    h.controller.update(configuration: next, composerHeight: 120, top: .init(), reduceMotion: true, jumpRequest: 0, jumpTarget: jump)
    #expect(h.controller.visit.pendingJumpTarget != nil, "still waiting for its row")
    next.entries = TranscriptEntry.build(from: all)
    h.controller.update(configuration: next, composerHeight: 120, top: .init(), reduceMotion: true, jumpRequest: 0, jumpTarget: jump)
    h.controller.view.layoutIfNeeded()
    await settle()
    #expect(h.controller.visit.pendingJumpTarget == nil)
  }

  /// A jump that never finds its row is dropped after a bounded number of
  /// row changes, never firing long after.
  @Test func aWaitingJumpIsDroppedAfterItsRowChangeLimit() throws {
    let all = items()
    let h = try harness(Array(all.prefix(2)), reduceMotion: true)
    defer { h.window.isHidden = true }
    let jump = target("msg_gone", "call_x")
    h.controller.update(configuration: h.configuration, composerHeight: 80, top: .init(), reduceMotion: true, jumpRequest: 0, jumpTarget: jump)
    var next = h.configuration
    for count in 0..<TranscriptListViewController.pendingJumpEntryChangeLimit {
      #expect(h.controller.visit.pendingJumpTarget != nil)
      next.entries = TranscriptEntry.build(from: Array(all.prefix(3 + count)))
      h.controller.update(configuration: next, composerHeight: 80, top: .init(), reduceMotion: true, jumpRequest: 0, jumpTarget: jump)
    }
    #expect(h.controller.visit.pendingJumpTarget == nil)
  }

  /// Jump in a session, swap to another of its family and back (each swap
  /// numbers the screen's jumps from 1 again): the next jump still runs.
  @Test func aJumpAfterSwappingAwayAndBackRuns() async throws {
    let base = Array(items().prefix(4))
    let h = try harness(base, reduceMotion: true)
    defer { h.window.isHidden = true }
    let jump = target("msg_ask", "call_q")
    func show(_ sessionID: String?, generation: Int, _ target: TranscriptJumpTarget?) {
      var next = h.configuration
      next.sessionID = sessionID
      next.historyGeneration = generation
      h.controller.update(configuration: next, composerHeight: 80, top: .init(), reduceMotion: true, jumpRequest: 0, jumpTarget: target)
    }
    show(h.configuration.sessionID, generation: 0, jump)
    #expect(h.controller.visit.pendingJumpTarget != nil)
    show("ses_jump_child", generation: 1, nil)
    show(h.configuration.sessionID, generation: 2, nil)
    #expect(h.controller.visit.pendingJumpTarget == nil)
    show(h.configuration.sessionID, generation: 2, jump)
    #expect(h.controller.visit.pendingJumpTarget != nil, "token 1 again in the same session, after a swap: it jumps")
  }

  /// Jump to question's not-found line sits in the history row, which a
  /// load error alone used to hold; Retry stays the load error's.
  @Test func theNotFoundNoticeShowsInTheHistoryRow() throws {
    let h = try harness(items(), reduceMotion: true)
    defer { h.window.isHidden = true }
    #expect(!h.controller.dataSource.snapshot().itemIdentifiers.contains(.history))
    var next = h.configuration
    next.historyNotice = SessionFeature.requestJumpNotFound
    h.controller.update(configuration: next, composerHeight: 80, top: .init(), reduceMotion: true, jumpRequest: 0)
    h.list.setContentOffset(.zero, animated: false)
    h.list.layoutIfNeeded()
    #expect(h.controller.dataSource.snapshot().itemIdentifiers.first == .history)
    let host = UIHostingController(rootView: TranscriptHistoryStatusView(isLoading: false, notice: SessionFeature.requestJumpNotFound, retry: {}))
    #expect(host.sizeThatFits(in: CGSize(width: 402, height: 400)).height > 1, "the line takes its place")
  }

  /// Each session's screen numbers its jumps from 1, and the list outlives
  /// a swapped-in session: the next session's first jump still runs.
  @Test func theFirstJumpAfterASessionChangeRuns() async throws {
    let base = Array(items().prefix(4))
    let h = try harness(base, reduceMotion: true)
    defer { h.window.isHidden = true }
    h.controller.update(
      configuration: h.configuration, composerHeight: 80, top: .init(), reduceMotion: true, jumpRequest: 0,
      jumpTarget: target("msg_ask", "call_q")
    )
    #expect(h.controller.visit.pendingJumpTarget != nil)
    var next = h.configuration
    next.sessionID = "ses_next"
    h.controller.update(configuration: next, composerHeight: 80, top: .init(), reduceMotion: true, jumpRequest: 0, jumpTarget: target("msg_ask", "call_q", in: "ses_next"))
    #expect(h.controller.visit.pendingJumpTarget != nil, "token 1 again, but in another session: it jumps")
    #expect(h.controller.lastJumpTargetSessionID == "ses_next")
  }

  /// The bridge still holds the last session's target when the next one
  /// swaps in: that target never runs there, and the new session's own
  /// first jump (token 1 too) still does.
  @Test func theLastSessionsTargetNeverRunsInTheNext() async throws {
    let base = Array(items().prefix(4))
    let h = try harness(base, reduceMotion: true)
    defer { h.window.isHidden = true }
    let stale = target("msg_ask", "call_q")
    h.controller.update(configuration: h.configuration, composerHeight: 80, top: .init(), reduceMotion: true, jumpRequest: 0, jumpTarget: stale)
    #expect(h.controller.visit.pendingJumpTarget != nil)
    var next = h.configuration
    next.sessionID = "ses_next"
    h.controller.update(configuration: next, composerHeight: 80, top: .init(), reduceMotion: true, jumpRequest: 0, jumpTarget: stale)
    #expect(h.controller.visit.pendingJumpTarget == nil, "the last session's target is not run against this one")
    #expect(h.controller.lastJumpTargetSessionID == nil)
    h.controller.update(configuration: next, composerHeight: 80, top: .init(), reduceMotion: true, jumpRequest: 0, jumpTarget: target("msg_ask", "call_q", in: "ses_next"))
    #expect(h.controller.visit.pendingJumpTarget != nil, "this session's own token 1 runs")
    #expect(h.controller.lastJumpTargetSessionID == "ses_next")
  }
}
