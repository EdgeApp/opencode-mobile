import ComposableArchitecture
import Foundation
import Testing
import UIKit
@testable import OpenCode

/// The drawer's waiting dot answers: another session's request in a sheet
/// over the drawer, the open session's in its own dock.
@MainActor
struct RequestSheetFeatureTests {
  private let server = OpenCodeServer(url: "http://127.0.0.1:9", username: "", password: "")
  private let open = OpenCodeSession(id: "ses_open", title: "Open", projectID: "p", directory: "/work", updatedAt: Date(timeIntervalSince1970: 30))
  private let upload = OpenCodeSession(id: "ses_upload", title: "Upload tests", projectID: "p", directory: "/work", updatedAt: Date(timeIntervalSince1970: 20))
  private var child: OpenCodeSession {
    OpenCodeSession(id: "ses_child", title: "Child", projectID: "p", directory: "/work", updatedAt: Date(timeIntervalSince1970: 25), parentID: upload.id)
  }

  private let link = OpenCodeToolLink(messageID: "msg_ask", callID: "call_ask")

  private func question(_ id: String = "frm_suite", session: String = "ses_upload") -> OpenCodeFormRequest {
    try! JSONDecoder().decode(OpenCodeFormRequest.self, from: Data(#"""
    {"id":"\#(id)","sessionID":"\#(session)","title":"Questions","metadata":{"kind":"question","tool":{"messageID":"msg_ask","id":"call_ask"}},
     "fields":[{"key":"q0","type":"string","title":"Suite","description":"Which suite?","options":[{"value":"Unit","label":"Unit"},{"value":"Integration","label":"Integration"}],"custom":true}]}
    """#.utf8))
  }

  private func approval(_ id: String = "per_shell", session: String = "ses_upload", sourced: Bool = true) -> OpenCodePermissionRequest {
    var request = OpenCodePermissionRequest(id: id, sessionID: session, action: "shell", resources: ["npm test"], save: [])
    if sourced { request.source = .init(messageID: "msg_ask", id: "call_ask") }
    return request
  }

  /// Home with `open` on screen and `upload` (and its waiting requests, as
  /// its snapshot left them) in the drawer.
  private func home(
    forms: [OpenCodeFormRequest] = [],
    permissions: [OpenCodePermissionRequest] = [],
    drawerOpen: Bool = true
  ) -> HomeFeature.State {
    var state = HomeFeature.State(server: server, snapshot: .init(projects: [], sessions: [open, upload], activeSessionIDs: []))
    state.sessionDetail = state.makeDetail(for: open, cachedItems: [])
    state.isDrawerOpen = drawerOpen
    var waiting = SessionFeature.State(server: server, session: upload, cachedItems: [])
    waiting.familySessions = [upload, child]
    waiting.formRequests = forms
    waiting.permissionRequests = permissions
    for form in forms { waiting.formAnswers[form.id] = form.defaultAnswers }
    waiting.hasLoadedPendingRequests = true
    state.sessionSnapshots[upload.id] = .init(waiting)
    return state
  }

  private func makeStore(
    _ state: HomeFeature.State,
    requests: @escaping @Sendable () -> OpenCodePendingRequests = { .init(permissions: [], forms: []) },
    reads: LockIsolated<[String]> = .init([]),
    clock: some Clock<Duration> = ImmediateClock(),
    jumps: LockIsolated<[String]> = .init([])
  ) -> TestStoreOf<HomeFeature> {
    let store = TestStore(initialState: state) {
      CombineReducers {
      Reduce<HomeFeature.State, HomeFeature.Action> { _, action in
        switch action {
        case .sessionDetail(.presented(.jumpToRequest)): jumps.withValue { $0.append("detail") }
        case let .subagentStack(.element(id: _, action: .jumpToRequest)): jumps.withValue { $0.append("subagent") }
        case .requestSheet(.presented(.jumpToRequest)): jumps.withValue { $0.append("sheet") }
        default: break
        }
        return .none
      }
      HomeFeature()
      }
    } withDependencies: { [child] in
      $0.continuousClock = clock
      $0.date.now = Date(timeIntervalSince1970: 100)
      $0.openCodeClient.runningShells = { _, _ in [] }
      $0.openCodeClient.runningJobs = { _, _ in [] }
      $0.openCodeClient.modelCatalog = { _, _ in .init(models: [], defaultModel: nil) }
      $0.openCodeClient.sessionFamily = { _, root in
        reads.withValue { $0.append("family:\(root.id)") }
        return .init(sessions: [root, child], activeSessionIDs: [])
      }
      $0.openCodeClient.familyPendingRequests = { _, family, _ in
        reads.withValue { $0.append("requests:\(family.sorted().joined(separator: ","))") }
        return requests()
      }
      $0.openCodeClient.pendingInputs = { _, _ in [] }
      $0.openCodeClient.replyForm = { _, _, _, _ in }
      $0.openCodeClient.cancelForm = { _, _, _, _ in }
      $0.openCodeClient.replyPermission = { _, _, _, _, _ in }
      $0.openCodeClient.homeAttention = { _, _, _ in [] }
      $0.openCodeClient.transcript = { _, _, _ in [] }
      $0.openCodeClient.viewSession = { _, _, _ in }
      $0.openCodeClient.getSession = { [open, upload] _, id in id == open.id ? open : upload }
    }
    store.exhaustivity = .off(showSkippedAssertions: false)
    return store
  }

  // MARK: The sheet

  @Test func theDotOnAnotherRowOpensTheSheetWithItsWaitingRequest() async {
    let store = makeStore(home(forms: [question()]))
    await store.send(.answerTapped(upload.id))
    let sheet = try! #require(store.state.requestSheet)
    #expect(sheet.session?.id == upload.id)
    #expect(sheet.formRequests.map(\.id) == ["frm_suite"])
    #expect(sheet.isAnsweringRequest, "the snapshot's request is docked from the first frame")
    #expect(sheet.isPollingPaused, "the sheet reads once and never polls")
    #expect(store.state.sessionDetail?.session?.id == open.id, "the open session stays")
    #expect(store.state.drawerCloseRequests == 0, "the drawer stays under the sheet")
    await store.skipInFlightEffects(strict: false)
  }

  @Test func aRowNoLongerListedOpensNothing() async {
    let store = makeStore(home())
    await store.send(.answerTapped("ses_gone"))
    #expect(store.state.requestSheet == nil)
  }

  @Test func theSheetReadsTheFamilyAndItsRequestsOnceAndNeverPolls() async {
    let reads = LockIsolated<[String]>([])
    let clock = TestClock()
    let question = question()
    let store = makeStore(home(forms: [question]), requests: { .init(permissions: [], forms: [question]) }, reads: reads, clock: clock)
    await store.send(.answerTapped(upload.id))
    await store.send(.requestSheet(.presented(.requestSheetAppeared)))
    await store.receive(\.requestSheet.presented.familyResponse)
    await store.receive(\.requestSheet.presented.pendingRequestsResponse)
    #expect(reads.value.contains("family:ses_upload"))
    #expect(reads.value.contains { $0.hasPrefix("requests:") && $0.contains("ses_upload") })
    let afterAppear = reads.value.count
    await clock.advance(by: .seconds(120))
    #expect(reads.value.count == afterAppear, "no polling under the sheet")
    #expect(store.state.requestSheet?.formRequests.map(\.id) == ["frm_suite"])
    await store.send(.requestSheet(.dismiss))
    #expect(store.state.requestSheet == nil)
    await store.skipInFlightEffects(strict: false)
  }

  @Test func withNoSnapshotTheSheetReadsRequestsOnlyForTheFamilyItFound() async {
    let reads = LockIsolated<[String]>([])
    let asked = question(session: "ses_child")
    // Only a read that names the subagent finds its request.
    var state = home()
    state.sessionSnapshots.removeAll()
    let store = makeStore(state, reads: reads)
    store.dependencies.openCodeClient.familyPendingRequests = { _, family, _ in
      reads.withValue { $0.append("requests:\(family.sorted().joined(separator: ","))") }
      return family.contains("ses_child") ? .init(permissions: [], forms: [asked]) : .init(permissions: [], forms: [])
    }
    await store.send(.answerTapped(upload.id))
    #expect(store.state.requestSheet?.familySessions.map(\.id) == [upload.id])
    await store.send(.requestSheet(.presented(.requestSheetAppeared)))
    await store.receive(\.requestSheet.presented.familyResponse)
    await store.receive(\.requestSheet.presented.pendingRequestsResponse)
    #expect(reads.value.filter { $0.hasPrefix("requests:") } == ["requests:ses_child,ses_upload"], "no root-only read")
    #expect(store.state.requestSheet?.formRequests.map(\.id) == ["frm_suite"], "the subagent's request shows; the sheet stays")
    await store.skipInFlightEffects(strict: false)
  }

  @Test func answeringTheOnlyRequestDismissesTheSheet() async {
    let store = makeStore(home(forms: [question()]))
    await store.send(.answerTapped(upload.id))
    await store.send(.requestSheet(.presented(.formValueChanged(formID: "frm_suite", key: "q0", value: .string("Unit")))))
    await store.send(.requestSheet(.presented(.formSubmitTapped("frm_suite"))))
    await store.receive(\.requestSheet.presented.requestResponseFinished)
    #expect(store.state.requestSheet == nil)
    await store.skipInFlightEffects(strict: false)
  }

  @Test func whatTheSheetAnsweredStaysAnsweredWhenTheSessionOpens() async {
    let store = makeStore(home(forms: [question()]))
    await store.send(.answerTapped(upload.id))
    await store.send(.requestSheet(.presented(.formValueChanged(formID: "frm_suite", key: "q0", value: .string("Unit")))))
    await store.send(.requestSheet(.presented(.formSubmitTapped("frm_suite"))))
    await store.receive(\.requestSheet.presented.requestResponseFinished)
    #expect(store.state.requestSheet == nil)
    #expect(store.state.sessionSnapshots[upload.id]?.forms.isEmpty == true, "the snapshot no longer holds it")
    await store.send(.sessionTapped(upload.id))
    #expect(store.state.sessionDetail?.session?.id == upload.id)
    #expect(store.state.sessionDetail?.formRequests.isEmpty == true, "the answered question never docks again")
    #expect(store.state.sessionDetail?.isAnsweringRequest == false)
    await store.skipInFlightEffects(strict: false)
  }

  @Test func closingTheSheetKeepsItsPicksForTheSession() async {
    let store = makeStore(home(forms: [question()]))
    await store.send(.answerTapped(upload.id))
    await store.send(.requestSheet(.presented(.formValueChanged(formID: "frm_suite", key: "q0", value: .string("Integration")))))
    await store.send(.requestSheet(.dismiss))
    #expect(store.state.requestSheet == nil)
    #expect(store.state.sessionSnapshots[upload.id]?.formAnswers["frm_suite"]?["q0"] == .string("Integration"))
    await store.skipInFlightEffects(strict: false)
  }

  /// A session not opened this run has no snapshot: the sheet starts one,
  /// so its picks reach the screen that opens it.
  @Test func withNoSnapshotClosingTheSheetStillKeepsItsPicks() async {
    var state = home()
    state.sessionSnapshots.removeAll()
    state.sessionSnapshotOrder.removeAll()
    let asked = question()
    let store = makeStore(state, requests: { .init(permissions: [], forms: [asked]) })
    await store.send(.answerTapped(upload.id))
    await store.send(.requestSheet(.presented(.requestSheetAppeared)))
    await store.receive(\.requestSheet.presented.familyResponse)
    await store.receive(\.requestSheet.presented.pendingRequestsResponse)
    await store.send(.requestSheet(.presented(.formValueChanged(formID: "frm_suite", key: "q0", value: .string("Integration")))))
    await store.send(.requestSheet(.dismiss))
    #expect(store.state.sessionSnapshots[upload.id]?.formAnswers["frm_suite"]?["q0"] == .string("Integration"))
    #expect(store.state.sessionSnapshots[upload.id]?.seenItemIDs.isEmpty == true)
    #expect(store.state.sessionSnapshotOrder.last == upload.id)
    await store.send(.sessionTapped(upload.id))
    #expect(store.state.sessionDetail?.formAnswers["frm_suite"]?["q0"] == .string("Integration"), "the screen opens with the sheet's pick")
    await store.skipInFlightEffects(strict: false)
  }

  @Test func allowingAnApprovalDismissesTheSheet() async {
    let store = makeStore(home(permissions: [approval()]))
    await store.send(.answerTapped(upload.id))
    await store.send(.requestSheet(.presented(.permissionReplyTapped("per_shell", .once, message: nil))))
    await store.receive(\.requestSheet.presented.requestResponseFinished)
    #expect(store.state.requestSheet == nil)
    await store.skipInFlightEffects(strict: false)
  }

  @Test func withASecondRequestWaitingTheSheetStaysAndShowsIt() async {
    let store = makeStore(home(forms: [question(), question("frm_second")]))
    await store.send(.answerTapped(upload.id))
    await store.send(.requestSheet(.presented(.formValueChanged(formID: "frm_suite", key: "q0", value: .string("Unit")))))
    await store.send(.requestSheet(.presented(.formSubmitTapped("frm_suite"))))
    await store.receive(\.requestSheet.presented.requestResponseFinished)
    let sheet = try! #require(store.state.requestSheet)
    #expect(sheet.dockRequestID == "frm_second")
    await store.skipInFlightEffects(strict: false)
  }

  @Test func denyingASettledApprovalClearsItAndDismissesTheSheet() async {
    var state = home(permissions: [approval()])
    state.requestSheet = state.makeRequestSheet(for: upload)
    state.requestSheet?.requestDock.requestFailures["per_shell"] = .settled
    state.requestSheetShowedRequest = true
    let store = makeStore(state)
    await store.send(.requestSheet(.presented(.permissionReplyTapped("per_shell", .reject, message: nil))))
    #expect(store.state.requestSheet == nil, "nothing left: the sheet goes rather than show Loading")
  }

  @Test func theDotRemembersTheSheetShowedARequest() async {
    let store = makeStore(home(forms: [question()]))
    await store.send(.answerTapped(upload.id))
    #expect(store.state.requestSheetShowedRequest)
    await store.skipInFlightEffects(strict: false)
  }

  @Test func aReadThatFindsNothingLeftDismissesTheSheet() async {
    let store = makeStore(home(forms: [question()]))
    await store.send(.answerTapped(upload.id))
    // Answered on another device: the next read is empty.
    await store.send(.requestSheet(.presented(.pendingRequestsResponse(sessionID: upload.id, .success(.init(permissions: [], forms: []))))))
    #expect(store.state.requestSheet == nil)
  }

  @Test func theServersRequestEventsReachTheSheet() async {
    let reads = LockIsolated<[String]>([])
    let store = makeStore(home(forms: [question()]), reads: reads)
    await store.send(.answerTapped(upload.id))
    reads.setValue([])
    // The server says a request changed: Home passes it to every screen,
    // the sheet among them.
    await store.send(.serverEvent(.attentionChanged(askedSessionID: upload.id)))
    await store.receive(\.requestSheet.presented.requestsChanged)
    await store.skipReceivedActions(strict: false)
    #expect(reads.value.contains { $0.hasPrefix("requests:") }, "a change re-reads the sheet's requests")
    await store.skipInFlightEffects(strict: false)
  }

  @Test func lateActionsOfADismissedSheetAreDropped() async {
    let store = makeStore(home(forms: [question()]))
    await store.send(.answerTapped(upload.id))
    await store.send(.requestSheet(.dismiss))
    await store.send(.requestSheet(.presented(.pendingRequestsResponse(sessionID: upload.id, .success(.init(permissions: [], forms: []))))))
    #expect(store.state.requestSheet == nil)
  }

  // MARK: The open session's row

  @Test func theOpenSessionsDotClosesTheDrawerThenUnfoldsItsQuestion() async {
    var state = home()
    state.sessionDetail?.formRequests = [question(session: open.id)]
    state.sessionDetail?.beginAnswering()
    let store = makeStore(state)
    await store.send(.answerTapped(open.id))
    #expect(store.state.requestSheet == nil, "its own dock already shows the question")
    #expect(store.state.drawerCloseRequests == 1)
    #expect(store.state.unfoldsDockOnDrawerClose == open.id)
    await store.send(.sessionDrawerArrived(isOpen: false))
    await store.receive(\.sessionDetail.presented.requestDock.unfoldRequested)
    #expect(store.state.unfoldsDockOnDrawerClose == nil)
    #expect(store.state.sessionDetail?.requestDock.unfoldRequests == 1)
    // The drawer closing on its own unfolds nothing more.
    await store.send(.sessionDrawerArrived(isOpen: false))
    #expect(store.state.sessionDetail?.requestDock.unfoldRequests == 1)
  }

  @Test func theOpenSessionsDotUnderAPushedSubagentGoesBackToIt() async {
    var state = home()
    state.sessionDetail?.formRequests = [question(session: open.id)]
    state.sessionDetail?.beginAnswering()
    state.pushSubagent(OpenCodeSession(id: "ses_open_child", title: "Child", projectID: "p", directory: "/work", updatedAt: .distantPast, parentID: open.id))
    #expect(state.topDetail?.session?.id == "ses_open_child")
    let store = makeStore(state)
    await store.send(.answerTapped(open.id))
    #expect(store.state.subagentStack.isEmpty, "the session's own screen is on top")
    #expect(store.state.topDetail?.session?.id == open.id)
    #expect(store.state.unfoldsDockOnDrawerClose == open.id)
    await store.send(.sessionDrawerArrived(isOpen: false))
    await store.receive(\.sessionDetail.presented.requestDock.unfoldRequested)
    #expect(store.state.sessionDetail?.requestDock.unfoldRequests == 1)
  }

  /// Another session picked before the drawer shut: the unfold was for the
  /// session whose dot was tapped, so the one now open stays as it was.
  @Test func theUnfoldIsOnlyForTheSessionWhoseDotWasTapped() async {
    var state = home()
    state.sessionDetail?.formRequests = [question(session: open.id)]
    state.sessionDetail?.beginAnswering()
    let store = makeStore(state)
    await store.send(.answerTapped(open.id))
    await store.send(.sessionTapped(upload.id))
    #expect(store.state.sessionDetail?.session?.id == upload.id)
    await store.send(.sessionDrawerArrived(isOpen: false))
    await store.skipReceivedActions(strict: false)
    #expect(store.state.unfoldsDockOnDrawerClose == nil)
    #expect(store.state.sessionDetail?.requestDock.unfoldRequests == 0)
    await store.skipInFlightEffects(strict: false)
  }

  @Test func withTheDrawerClosedTheOpenSessionsAnswerUnfoldsAtOnce() async {
    let store = makeStore(home(drawerOpen: false))
    await store.send(.answerTapped(open.id))
    await store.receive(\.sessionDetail.presented.requestDock.unfoldRequested)
    #expect(store.state.drawerCloseRequests == 0)
    #expect(store.state.sessionDetail?.requestDock.unfoldRequests == 1)
  }

  // MARK: Jump to question

  @Test func jumpOpensTheRequestsSessionAndHandsItTheLink() async {
    let jumps = LockIsolated<[String]>([])
    let store = makeStore(home(forms: [question()]), jumps: jumps)
    await store.send(.answerTapped(upload.id))
    await store.send(.requestSheet(.presented(.requestSheetJumpTapped(requestID: "frm_suite"))))
    await store.skipReceivedActions(strict: false)
    #expect(store.state.requestSheet == nil)
    #expect(store.state.sessionDetail?.session?.id == upload.id)
    #expect(store.state.drawerCloseRequests == 1, "the chat comes forward from under the drawer")
    #expect(store.state.pendingRequestJump == nil)
    #expect(jumps.value == ["detail"])
    await store.skipInFlightEffects(strict: false)
  }

  /// A subagent's request whose chain the sheet's family read doesn't hold:
  /// the sheet stays up, rather than closing on nothing.
  @Test func aJumpThatCantBeMadeLeavesTheSheetUp() async {
    let jumps = LockIsolated<[String]>([])
    let store = makeStore(home(forms: [question(session: "ses_unlisted_child")]), jumps: jumps)
    await store.send(.answerTapped(upload.id))
    await store.send(.requestSheet(.presented(.requestSheetJumpTapped(requestID: "frm_suite"))))
    await store.skipReceivedActions(strict: false)
    #expect(store.state.requestSheet != nil)
    #expect(store.state.pendingRequestJump == nil)
    #expect(store.state.drawerCloseRequests == 0)
    #expect(store.state.sessionDetail?.session?.id == open.id)
    #expect(jumps.value.isEmpty)
    await store.skipInFlightEffects(strict: false)
  }

  @Test func jumpWithTheDrawerClosedLeavesItClosed() async {
    let store = makeStore(home(permissions: [approval()], drawerOpen: false))
    await store.send(.answerTapped(upload.id))
    await store.send(.requestSheet(.presented(.requestSheetJumpTapped(requestID: "per_shell"))))
    await store.skipReceivedActions(strict: false)
    #expect(store.state.drawerCloseRequests == 0)
    #expect(store.state.sessionDetail?.session?.id == upload.id)
    await store.skipInFlightEffects(strict: false)
  }

  @Test func jumpFromACachedSessionUsesItsTranscript() async {
    let jumps = LockIsolated<[String]>([])
    var state = home(permissions: [approval()])
    state.transcriptCache[upload.id] = [.userText(id: "m1", text: "Run the uploads")]
    let store = makeStore(state, jumps: jumps)
    await store.send(.answerTapped(upload.id))
    await store.send(.requestSheet(.presented(.requestSheetJumpTapped(requestID: "per_shell"))))
    await store.skipReceivedActions(strict: false)
    #expect(store.state.sessionDetail?.session?.id == upload.id)
    #expect(jumps.value == ["detail"])
    await store.skipInFlightEffects(strict: false)
  }

  @Test func aGlobalQuestionJumpsToTheSheetsOwnSession() async {
    let jumps = LockIsolated<[String]>([])
    let store = makeStore(home(forms: [question(session: "global")]), jumps: jumps)
    await store.send(.answerTapped(upload.id))
    await store.send(.requestSheet(.presented(.requestSheetJumpTapped(requestID: "frm_suite"))))
    await store.skipReceivedActions(strict: false)
    #expect(store.state.sessionDetail?.session?.id == upload.id)
    #expect(jumps.value == ["detail"])
    await store.skipInFlightEffects(strict: false)
  }

  @Test func aSubagentsQuestionOpensOverItsParent() async {
    let jumps = LockIsolated<[String]>([])
    let store = makeStore(home(forms: [question(session: "ses_child")]), jumps: jumps)
    await store.send(.answerTapped(upload.id))
    await store.send(.requestSheet(.presented(.requestSheetJumpTapped(requestID: "frm_suite"))))
    await store.skipReceivedActions(strict: false)
    #expect(store.state.sessionDetail?.session?.id == upload.id, "the parent opens under it")
    #expect(store.state.topDetail?.session?.id == "ses_child")
    #expect(!store.state.sessions.contains { $0.id == "ses_child" }, "a subagent never joins Home's roots, so its root keeps its dot")
    #expect(store.state.pendingRequestJump == nil)
    #expect(jumps.value == ["subagent"])
    await store.skipInFlightEffects(strict: false)
  }

  @Test func aSubagentsQuestionWithItsParentOpenPushesAtOnce() async {
    let jumps = LockIsolated<[String]>([])
    var state = home(forms: [question(session: "ses_child")])
    // The parent is on screen; its sheet was opened before it was.
    state.sessionDetail = state.makeDetail(for: upload, cachedItems: [])
    state.requestSheet = state.makeRequestSheet(for: upload)
    let store = makeStore(state, jumps: jumps)
    await store.send(.requestSheet(.presented(.requestSheetJumpTapped(requestID: "frm_suite"))))
    await store.skipReceivedActions(strict: false)
    #expect(store.state.topDetail?.session?.id == "ses_child")
    #expect(store.state.pendingRequestJump == nil)
    #expect(jumps.value == ["subagent"])
    await store.skipInFlightEffects(strict: false)
  }

  @Test func theDocksJumpOnASubagentsRequestPushesItAndJumpsThere() async {
    let jumps = LockIsolated<[String]>([])
    var state = home()
    state.sessionDetail = state.makeDetail(for: upload, cachedItems: [])
    state.sessionDetail?.familySessions = [upload, child]
    state.sessionDetail?.formRequests = [question(session: "ses_child")]
    state.sessionDetail?.beginAnswering()
    let store = makeStore(state, jumps: jumps)
    await store.send(.sessionDetail(.presented(.requestDock(.jumpTapped("frm_suite")))))
    await store.skipReceivedActions(strict: false)
    #expect(store.state.topDetail?.session?.id == "ses_child")
    #expect(jumps.value == ["subagent"])
    await store.skipInFlightEffects(strict: false)
  }

  @Test func aRequestWithoutALinkOrNoLongerWaitingJumpsNowhere() async {
    let store = makeStore(home(permissions: [approval(sourced: false)]))
    await store.send(.answerTapped(upload.id))
    await store.send(.requestSheet(.presented(.requestSheetJumpTapped(requestID: "per_shell"))))
    #expect(store.state.requestSheet != nil)
    await store.send(.requestSheet(.presented(.requestSheetJumpTapped(requestID: "per_gone"))))
    #expect(store.state.requestSheet != nil)
    #expect(store.state.sessionDetail?.session?.id == open.id)
    await store.skipInFlightEffects(strict: false)
  }

  @Test func anotherSessionOpeningFirstDropsTheWaitingJump() async {
    let jumps = LockIsolated<[String]>([])
    var state = home()
    state.pendingRequestJump = PendingRequestJump(sessionID: "ses_child", link: link)
    let store = makeStore(state, jumps: jumps)
    await store.send(.sessionTapped(upload.id))
    #expect(store.state.pendingRequestJump == nil)
    #expect(jumps.value.isEmpty)
    await store.skipInFlightEffects(strict: false)
  }

  @Test func aSheetOpenedWhileReconnectingReadsOnceTheServerIsBack() async {
    let reads = LockIsolated<[String]>([])
    var state = home(forms: [question()])
    state.connection.connectionStatus = .reconnecting
    let store = makeStore(state, reads: reads)
    await store.send(.answerTapped(upload.id))
    #expect(store.state.requestSheet?.requestsConnectionIsAvailable == false)
    reads.setValue([])
    await store.send(.snapshotRefreshed(.init(projects: [], sessions: [open, upload], activeSessionIDs: [])))
    await store.receive(\.requestSheet.presented.requestsConnectionChanged)
    #expect(store.state.requestSheet?.requestsConnectionIsAvailable == true, "Home tells the sheet the server is back")
    await store.skipReceivedActions(strict: false)
    #expect(reads.value.contains { $0.hasPrefix("requests:") }, "and it reads its requests then")
    await store.skipInFlightEffects(strict: false)
  }

  @Test func theSheetsStateIsBuiltFromHomesConnection() {
    var state = home(forms: [question()])
    state.connection.connectionStatus = .reconnecting
    let sheet = state.makeRequestSheet(for: upload)
    #expect(!sheet.requestsConnectionIsAvailable)
    #expect(sheet.isPollingPaused)
    #expect(sheet.familySessions.map(\.id) == [upload.id, "ses_child"])
  }
}
