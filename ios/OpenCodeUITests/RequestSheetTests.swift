// test-tier: drawer
import XCTest

/// The drawer's waiting dot answers without opening the session: another
/// session's question or approval in a sheet over the drawer, and the open
/// session's in its own dock. Against `scripts/session-lab.py`, whose
/// `/lab/other-session` puts "Upload tests" in the drawer with its requests.
@MainActor
final class RequestSheetTests: SessionLabUITestCase {
  private let upload = "ses_lab_other_upload"
  private var uploadRow: XCUIElement { drawerRow(upload) }
  private var sheetClose: XCUIElement { app.buttons["request-sheet-close"] }

  /// The lab's session is open; "Upload tests" waits on `request` in the
  /// drawer, its dot showing.
  private func startWaiting(_ request: String, count: Int = 1) async throws {
    try await start(mode: "intro")
    _ = try await fixture(path: "/lab/other-session", body: ["action": "add"])
    for _ in 0..<count {
      _ = try await fixture(path: "/lab/other-session", body: ["action": request])
    }
    try await openDrawer()
    XCTAssertTrue(uploadRow.waitForExistence(timeout: 8))
    try await waitUntil(timeout: 8) { self.status(self.upload).contains("Needs your input") }
    try await waitUntilStill([uploadRow])
  }

  private func status(_ id: String) -> String { drawerRow(id).value as? String ?? "" }

  /// The waiting dot: 18 pt, inset 12 pt from the row's trailing edge, on
  /// its middle line.
  private func tapDot(_ row: XCUIElement) {
    row.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
      .withOffset(CGVector(dx: row.frame.width - 21, dy: 0))
      .tap()
  }

  private func replies() async throws -> [[String: Any]] {
    try await fetchLabState()["otherReplies"] as? [[String: Any]] ?? []
  }

  private func waitForReplies(_ count: Int) async throws -> [[String: Any]] {
    try await waitForLab("\(count) replies on Upload tests", timeout: 10) {
      ($0["otherReplies"] as? [[String: Any]])?.count == count
    }
    return try await replies()
  }

  func testAnswerQuestionFromTheDrawer() async throws {
    try await startWaiting("question", count: 2)
    tapDot(uploadRow)
    XCTAssertTrue(sheetClose.waitForExistence(timeout: 5), "The dot opens the sheet, not the session")
    XCTAssertTrue(text(containing: "Which upload suite should I run first?").waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["request-sheet-jump"].exists, "The question knows where it was asked")
    XCTAssertTrue(uploadRow.exists, "The drawer stays under the sheet")
    capture("sheet-question")

    // Two wait: the first answer swaps the sheet to the second.
    tap(button("Unit"))
    tap(button("request-send"))
    let first = try await waitForReplies(1)
    XCTAssertEqual((first[0]["body"] as? [String: Any])?["answer"] as? [String: String], ["q0": "Unit"])
    try await Task.sleep(for: .milliseconds(600))
    XCTAssertTrue(sheetClose.exists, "A second question keeps the sheet")
    capture("sheet-second-question")

    // Words in the answer row answer it.
    let field = answerField(named: "Your answer")
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("Both, unit first")
    tap(button("request-send"))
    let both = try await waitForReplies(2)
    XCTAssertEqual((both[1]["body"] as? [String: Any])?["answer"] as? [String: String], ["q0": "Both, unit first"])
    try await waitUntil(timeout: 5) { !self.sheetClose.exists }
    try await waitUntil(timeout: 8) { !self.status(self.upload).contains("Needs your input") }
    XCTAssertTrue(uploadRow.isHittable, "The drawer is where it was")
    // Opened, the session has nothing left to answer.
    tap(uploadRow)
    try await waitUntil(timeout: 8) { !self.firstDrawerRow.isHittable }
    XCTAssertTrue(text(containing: "The progress callback races the completion handler").waitForExistence(timeout: 8))
    XCTAssertFalse(requestDock.exists)
  }

  func testAllowApprovalFromTheDrawer() async throws {
    try await startWaiting("input")
    tapDot(uploadRow)
    let allow = app.buttons["request-allow-once"]
    XCTAssertTrue(allow.waitForExistence(timeout: 5))
    XCTAssertTrue(text(containing: "bun run upload-tests").exists)
    XCTAssertTrue(app.buttons["request-deny"].exists, "Deny is the answer row's")
    capture("sheet-approval")
    tap(allow)
    let replies = try await waitForReplies(1)
    XCTAssertEqual(replies[0]["kind"] as? String, "permission")
    XCTAssertEqual((replies[0]["body"] as? [String: Any])?["decision"] as? String, "once")
    try await waitUntil(timeout: 5) { !self.sheetClose.exists }
    try await waitUntil(timeout: 8) { !self.status(self.upload).contains("Needs your input") }
  }

  func testCloseLeavesTheRequestWaiting() async throws {
    try await startWaiting("input")
    tapDot(uploadRow)
    XCTAssertTrue(sheetClose.waitForExistence(timeout: 5))
    tap(sheetClose)
    try await waitUntil(timeout: 5) { !self.sheetClose.exists }
    let replies = try await replies()
    XCTAssertTrue(replies.isEmpty)
    XCTAssertTrue(status(upload).contains("Needs your input"))
  }

  func testJumpFromTheSheetOpensTheChatAtTheQuestion() async throws {
    try await startWaiting("question")
    tapDot(uploadRow)
    let jump = app.buttons["request-sheet-jump"]
    XCTAssertTrue(jump.waitForExistence(timeout: 5))
    XCTAssertEqual(jump.label, "Jump to question")
    tap(jump)
    try await waitUntil(timeout: 5) { !self.sheetClose.exists }
    // The chat comes forward from under the drawer, with its question docked
    // and the message that asked it on screen.
    try await waitUntil(timeout: 8) { !self.firstDrawerRow.isHittable }
    try await waitForRequestDock()
    XCTAssertTrue(text(containing: "Which upload suite should I run first?").waitForExistence(timeout: 5))
    let asked = text(containing: "The progress callback races the completion handler")
    XCTAssertTrue(asked.waitForExistence(timeout: 8))
    try await waitUntil(timeout: 5) { asked.isHittable }
    capture("jumped-to-question")
  }

  func testRowTapStillOpensTheSession() async throws {
    try await startWaiting("question")
    // The title, away from the dot.
    uploadRow.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).tap()
    try await waitUntil(timeout: 8) { !self.firstDrawerRow.isHittable }
    XCTAssertFalse(sheetClose.exists)
    try await waitForRequestDock()
    XCTAssertTrue(text(containing: "Which upload suite should I run first?").waitForExistence(timeout: 5))
  }

  func testTheOpenSessionsDotUnfoldsItsFoldedQuestion() async throws {
    try await startWaiting("question")
    tap(uploadRow)
    try await waitUntil(timeout: 8) { !self.firstDrawerRow.isHittable }
    try await waitForRequestDock()
    try await waitUntilStill([requestDock])
    // Folded to its bar.
    let choice = button("Unit")
    XCTAssertTrue(choice.waitForExistence(timeout: 5))
    let caption = requestDock.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.04))
    caption.press(forDuration: 0.05, thenDragTo: caption.withOffset(CGVector(dx: 0, dy: 240)), withVelocity: 500, thenHoldForDuration: 0.05)
    XCTAssertTrue(app.buttons["request-expand"].waitForExistence(timeout: 3))
    try await waitUntilStill([requestDock])
    XCTAssertFalse(choice.isHittable)

    // Its own row's dot: no sheet; the drawer closes and the question opens.
    try await openDrawer()
    try await waitUntilStill([uploadRow])
    tapDot(uploadRow)
    try await waitUntil(timeout: 8) { !self.firstDrawerRow.isHittable }
    XCTAssertFalse(sheetClose.exists)
    try await waitUntil(timeout: 5) { choice.isHittable }
    capture("open-session-unfolded")
  }
}
