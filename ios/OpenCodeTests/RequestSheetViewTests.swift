import ComposableArchitecture
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import OpenCode

/// The waiting row's Answer (its dot and its custom action), and the
/// request sheet's body and answer row.
@MainActor
struct RequestSheetViewTests {
  private let session = OpenCodeSession(id: "ses_upload", title: "Upload tests", projectID: "p", directory: "/work", updatedAt: .now)
  private let server = OpenCodeServer(url: "http://127.0.0.1:9", username: "", password: "")

  private var suite: OpenCodeFormRequest {
    try! JSONDecoder().decode(OpenCodeFormRequest.self, from: Data(#"""
    {"id":"frm_suite","sessionID":"ses_upload","title":"Questions","metadata":{"kind":"question","tool":{"messageID":"msg_ask","id":"call_ask"}},
     "fields":[{"key":"q0","type":"string","title":"Suite","description":"Which suite?","options":[{"value":"Unit","label":"Unit"},{"value":"Integration","label":"Integration"}],"custom":true}]}
    """#.utf8))
  }

  private var open: OpenCodeFormRequest {
    try! JSONDecoder().decode(OpenCodeFormRequest.self, from: Data(#"""
    {"id":"frm_open","sessionID":"ses_upload","title":"Questions","metadata":{"kind":"question"},
     "fields":[{"key":"q0","type":"string","title":"Name","description":"What name?"}]}
    """#.utf8))
  }

  private func shell(sourced: Bool = false) -> OpenCodePermissionRequest {
    var request = OpenCodePermissionRequest(id: "per_shell", sessionID: "ses_upload", action: "shell", resources: ["npm test"], save: [])
    if sourced { request.source = .init(messageID: "msg_run", id: "call_run") }
    return request
  }

  private func sheet(forms: [OpenCodeFormRequest] = [], permissions: [OpenCodePermissionRequest] = [], draft: String = "") -> SessionFeature.State {
    var state = SessionFeature.State(server: server, session: session, cachedItems: [])
    state.formRequests = forms
    state.permissionRequests = permissions
    for form in forms { state.formAnswers[form.id] = form.defaultAnswers }
    if !forms.isEmpty || !permissions.isEmpty { state.beginAnswering() }
    state.draft = draft
    return state
  }

  /// A store that only records what the view sends.
  private func recording(_ state: SessionFeature.State, into sent: LockIsolated<[SessionFeature.Action]>) -> StoreOf<SessionFeature> {
    Store(initialState: state) {
      Reduce<SessionFeature.State, SessionFeature.Action> { _, action in
        sent.withValue { $0.append(action) }
        return .none
      }
    }
  }

  private func render(_ view: some View, height: CGFloat = 874) {
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: height))
    let host = UIHostingController(rootView: view)
    window.rootViewController = host
    window.makeKeyAndVisible()
    host.view.setNeedsLayout()
    host.view.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    window.isHidden = true
    window.rootViewController = nil
  }

  // MARK: The row's Answer

  private struct Calls { var select = 0, answer = 0, pressed = 0 }

  private func actions(_ calls: LockIsolated<Calls>, answers: Bool = true) -> DrawerListRowActions {
    DrawerListRowActions(
      select: { calls.withValue { $0.select += 1 } }, pressed: { calls.withValue { $0.pressed += 1 } },
      menu: { UIMenu(children: []) }, beginDrag: { _, _ in }, lifted: { _ in },
      togglePin: {}, rename: {}, toggleRead: {}, archive: {}, delete: {}, movePinUp: {}, movePinDown: {},
      answer: answers ? { calls.withValue { $0.answer += 1 } } : nil
    )
  }

  private func row(_ indicator: HomeFeature.State.Indicator) -> DrawerListRow {
    DrawerListRow(
      session: session, isPinnedSection: false, selected: false, indicator: indicator, muted: false, unread: false,
      isLifted: false, time: "Now", project: nil, server: server,
      reducedMotion: false, increasedContrast: false, style: DrawerListStyle()
    )
  }

  private func cell(_ indicator: HomeFeature.State.Indicator, _ actions: DrawerListRowActions) -> DrawerListSessionCell {
    let style = DrawerListStyle()
    let cell = DrawerListSessionCell(frame: CGRect(x: 0, y: 0, width: 360, height: style.rowHeight + style.row.rowGap))
    cell.configure(row(indicator), actions: actions, pinDrag: nil, iconClient: ProjectIconClient())
    cell.setNeedsLayout()
    cell.layoutIfNeeded()
    return cell
  }

  @Test func aWaitingRowsDotAnswersAndTheRestOfTheRowOpens() throws {
    let calls = LockIsolated(Calls())
    let cell = cell(.attention, actions(calls))
    let region = try #require(cell.answerRegion)
    #expect(region.width == DrawerListSessionCell.answerTarget || region.width < DrawerListSessionCell.answerTarget)
    #expect(cell.touchSurface.bounds.contains(CGPoint(x: region.midX, y: region.midY)))
    #expect(region.midX > cell.touchSurface.bounds.midX, "the dot sits on the trailing side")

    let coordinator = try #require(cell.interactionCoordinator)
    coordinator.select(at: CGPoint(x: region.midX, y: region.midY))
    #expect(calls.value.answer == 1)
    #expect(calls.value.select == 0)
    coordinator.select(at: CGPoint(x: 20, y: region.midY))
    #expect(calls.value.select == 1, "the title opens the session")
    #expect(calls.value.answer == 1)
  }

  @Test func aWaitingRowOffersAnswerFirstToVoiceOver() throws {
    let calls = LockIsolated(Calls())
    let cell = cell(.attention, actions(calls))
    let custom = try #require(cell.accessibilityRow.accessibilityCustomActions)
    #expect(custom.first?.name == "Answer")
    _ = custom.first?.actionHandler?(custom[0])
    #expect(calls.value.answer == 1)
  }

  @Test func aRowThatIsNotWaitingHasNoAnswer() throws {
    let calls = LockIsolated(Calls())
    for indicator in [HomeFeature.State.Indicator.none, .running, .unread] {
      let cell = cell(indicator, actions(calls))
      #expect(cell.answerRegion == nil)
      #expect(cell.accessibilityRow.accessibilityCustomActions?.contains { $0.name == "Answer" } == false)
      let coordinator = try #require(cell.interactionCoordinator)
      coordinator.select(at: CGPoint(x: cell.touchSurface.bounds.maxX - 20, y: cell.touchSurface.bounds.midY))
    }
    #expect(calls.value.answer == 0)
    #expect(calls.value.select == 3, "a tap on its status opens the session")
    // Waiting, but no Answer wired (a list without the sheet): no region.
    let unwired = cell(.attention, actions(calls, answers: false))
    #expect(unwired.answerRegion == nil)
  }

  @Test func aFingerOnTheDotDimsItAndNeverPrewarmsTheSession() async throws {
    let calls = LockIsolated(Calls())
    let cell = cell(.attention, actions(calls))
    let region = try #require(cell.answerRegion)
    let coordinator = try #require(cell.interactionCoordinator)
    coordinator.touchBegan(in: cell.touchSurface, first: true, at: CGPoint(x: region.midX, y: region.midY))
    #expect(coordinator.isAnswerPressed)
    try await Task.sleep(for: .milliseconds(250))
    #expect(calls.value.pressed == 0, "the session doesn't open, so its transcript isn't read early")
    coordinator.touchEnded()
    #expect(!coordinator.isAnswerPressed)
    // Elsewhere on the row, a touch is the row's own press.
    coordinator.touchBegan(in: cell.touchSurface, first: true, at: CGPoint(x: 20, y: region.midY))
    #expect(!coordinator.isAnswerPressed)
    coordinator.touchEnded()
  }

  // MARK: The answer row

  @Test func aQuestionsRowDismissesOrSendsWithItsWords() {
    let sent = LockIsolated<[SessionFeature.Action]>([])
    var state = sheet(forms: [suite], draft: "Run both")
    // As typing in the field does (`binding(\.draft)`).
    state.applyBarEdit()
    let store = recording(state, into: sent)
    let bar = RequestAnswerBar(store: store)
    #expect(bar.controls == [.dismiss, .send])
    #expect(bar.placeholder == "Answer in your own words")
    #expect(bar.sendIsReady, "its words answer it")
    #expect(!bar.sendsNext)
    bar.tap(.send)
    bar.tap(.dismiss)
    #expect(sent.value.contains(.requestBarSent(requestID: "frm_suite")), "the dock's own send, which checks and pages")
    #expect(sent.value.contains(.formCancelTapped("frm_suite", message: "Run both")))
    render(bar)
  }

  private var twoQuestions: OpenCodeFormRequest {
    try! JSONDecoder().decode(OpenCodeFormRequest.self, from: Data(#"""
    {"id":"frm_two","sessionID":"ses_upload","title":"Questions","metadata":{"kind":"question"},
     "fields":[{"key":"q0","type":"string","title":"Suite","description":"Which suite?","options":[{"value":"Unit","label":"Unit"},{"value":"Integration","label":"Integration"}]},
               {"key":"q1","type":"string","title":"Device","description":"Which device?","options":[{"value":"Phone","label":"Phone"},{"value":"Tablet","label":"Tablet"}]}]}
    """#.utf8))
  }

  @Test func aMultiQuestionFormsSendWaitsForAnAnswerThenPagesOn() {
    var state = sheet(forms: [twoQuestions])
    var bar = RequestAnswerBar(store: recording(state, into: .init([])))
    #expect(bar.controls == [.dismiss, .send])
    #expect(!bar.sendIsReady, "nothing chosen yet")
    #expect(bar.sendsNext, "page 1 of 2 goes on to the next")
    render(bar)
    state.formAnswers["frm_two"]?["q0"] = .string("Unit")
    bar = RequestAnswerBar(store: recording(state, into: .init([])))
    #expect(bar.sendIsReady)
    #expect(bar.sendsNext)
    render(bar)
  }

  @Test func anOpenQuestionsFieldAsksForTheAnswerItself() {
    let store = recording(sheet(forms: [open]), into: .init([]))
    #expect(RequestAnswerBar(store: store).placeholder == "Your answer")
    #expect(RequestAnswerField.placeholder(hasOptions: true, multiple: true) == "Add your own")
  }

  @Test func anApprovalsRowDeniesWithItsReason() {
    let sent = LockIsolated<[SessionFeature.Action]>([])
    let store = recording(sheet(permissions: [shell()], draft: "  "), into: sent)
    let bar = RequestAnswerBar(store: store)
    #expect(bar.controls == [.deny])
    #expect(bar.placeholder == RequestBar.decline(.deny).placeholder)
    bar.tap(.deny)
    #expect(sent.value == [.permissionReplyTapped("per_shell", .reject, message: nil)])
    render(bar)
  }

  @Test func withNothingDockedTheRowIsEmpty() {
    let sent = LockIsolated<[SessionFeature.Action]>([])
    let store = recording(sheet(), into: sent)
    let bar = RequestAnswerBar(store: store)
    #expect(bar.controls.isEmpty)
    bar.tap(.send)
    #expect(sent.value.isEmpty)
    render(bar)
  }

  @Test func aFailedSendShowsItsErrorOverTheField() {
    var state = sheet(forms: [suite])
    state.requestErrors["frm_suite"] = "The server didn't answer"
    render(RequestAnswerBar(store: recording(state, into: .init([]))))
    state.respondingRequestIDs = ["frm_suite"]
    render(RequestAnswerBar(store: recording(state, into: .init([]))))
  }

  // MARK: The sheet

  @Test func theSheetsBodyFollowsItsFirstRead() {
    #expect(RequestSheetView.phase(answering: false, dockRequestID: nil, loadError: nil) == .loading)
    #expect(RequestSheetView.phase(answering: false, dockRequestID: nil, loadError: "Offline") == .failed("Offline"))
    #expect(RequestSheetView.phase(answering: true, dockRequestID: "frm_suite", loadError: "Offline") == .form("frm_suite"))
    #expect(RequestSheetView.phase(answering: true, dockRequestID: nil, loadError: nil) == .loading)
  }

  @Test func aReplyOnItsWayHoldsTheSheetOpen() {
    #expect(!RequestSheetView.holdsOpen(respondingRequestIDs: []))
    #expect(RequestSheetView.holdsOpen(respondingRequestIDs: ["frm_suite"]), "leaving would cancel the reply")
  }

  @Test func jumpIsOfferedOnlyWhereTheRequestWasAsked() {
    #expect(RequestSheetView.jumpLabel(sheet(forms: [suite])) == "Jump to question")
    #expect(RequestSheetView.jumpLabel(sheet(permissions: [shell(sourced: true)])) == "Jump to request")
    #expect(RequestSheetView.jumpLabel(sheet(permissions: [shell()])) == nil)
    #expect(RequestSheetView.jumpLabel(sheet()) == nil)
  }

  /// A subagent's request offers Jump only once the family read holds its
  /// way back to the sheet's session, which the jump pushes it over.
  @Test func aSubagentsJumpWaitsForItsWayBack() {
    var request = shell(sourced: true)
    request.sessionID = "ses_grandchild"
    let child = OpenCodeSession(id: "ses_child", title: "Child", projectID: "p", directory: "/work", updatedAt: .now, parentID: session.id)
    let grandchild = OpenCodeSession(id: "ses_grandchild", title: "Grandchild", projectID: "p", directory: "/work", updatedAt: .now, parentID: child.id)
    var state = sheet(permissions: [request])
    #expect(RequestSheetView.jumpLabel(state) == nil, "before the family read")
    #expect(state.routedJumpLink(for: request.id) == nil)
    state.familySessions = [session, grandchild]
    #expect(RequestSheetView.jumpLabel(state) == nil, "its parent isn't read yet")
    #expect(state.routedJumpLink(for: request.id) == nil, "nor for the dock, which opens its parent under it")
    state.familySessions = [session, child, grandchild]
    #expect(RequestSheetView.jumpLabel(state) == "Jump to request")
    #expect(state.routedJumpLink(for: request.id) != nil)
  }

  @Test func theSheetRendersEachPhase() {
    let sent = LockIsolated<[SessionFeature.Action]>([])
    render(RequestSheetView(store: recording(sheet(), into: sent)) {})
    #expect(sent.value.contains(.requestSheetAppeared))
    var failed = sheet()
    failed.requestLoadError = "Offline"
    render(RequestSheetView(store: recording(failed, into: .init([]))) {})
    render(RequestSheetView(store: recording(sheet(forms: [suite, open]), into: .init([]))) {})
    render(RequestSheetView(store: recording(sheet(permissions: [shell(sourced: true)]), into: .init([]))) {})
  }

  @Test func reviewOnATooLargeFormPresentsTheReviewSheetOverTheSheet() {
    var state = sheet(forms: [suite])
    #expect(!RequestSheetView(store: recording(state, into: .init([]))) {}.reviewIsPresented.wrappedValue)
    state.activePicker = .requests
    let view = RequestSheetView(store: recording(state, into: .init([]))) {}
    #expect(view.reviewIsPresented.wrappedValue, "the dock's Review shows the form's fields")
    render(view)
  }

  @Test func theDockUnfoldsAFoldedQuestionWhenAsked() {
    var state = sheet(forms: [suite])
    state.requestDock.collapsedRequestIDs = ["frm_suite"]
    let store = Store(initialState: state) { SessionFeature() }
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
    let host = UIHostingController(rootView: RequestDockView(store: store, isKeyboardUp: false))
    window.rootViewController = host
    window.makeKeyAndVisible()
    host.view.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    store.send(.requestDock(.unfoldRequested))
    #expect(store.requestDock.unfoldRequests == 1)
    RunLoop.main.run(until: Date().addingTimeInterval(0.6))
    host.view.layoutIfNeeded()
    #expect(!store.requestDock.collapsedRequestIDs.contains("frm_suite"), "the folded question opens")
    window.isHidden = true
    window.rootViewController = nil
  }
}
