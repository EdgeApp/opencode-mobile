import Foundation
import Testing
@testable import OpenCode

/// Jump to question: a waiting question or approval names the assistant
/// message and tool call that asked, as the server attaches them.
struct OpenCodeToolLinkTests {
  /// Jump to question: a form names the tool call that asked in `metadata.tool`.
  @Test(arguments: [
    (#""tool":{"messageID":"msg_ask","id":"call_ask"}"#, OpenCodeToolLink(messageID: "msg_ask", callID: "call_ask")),
    (#""tool":{"messageID":"msg_ask","callID":"call_ask"}"#, OpenCodeToolLink(messageID: "msg_ask", callID: "call_ask")),
    (#""tool":{"messageID":"msg_ask"}"#, nil),
    (#""tool":"msg_ask""#, nil),
    (#""tool":{"messageID":"","id":"call_ask"}"#, nil),
    (#""other":1"#, nil),
  ] as [(String, OpenCodeToolLink?)])
  func formsDecodeTheirToolLink(tool: String, link: OpenCodeToolLink?) throws {
    let json = #"{"id":"frm_q","sessionID":"ses_q","title":"Questions","metadata":{"kind":"question",\#(tool)},"fields":[{"key":"q0","type":"string","title":"Which?"}]}"#
    let form = try JSONDecoder().decode(OpenCodeFormRequest.self, from: Data(json.utf8))
    #expect(form.tool == link)
    #expect(form.isQuestion)
    #expect(form.id == "frm_q" && form.sessionID == "ses_q" && form.fields.map(\.key) == ["q0"])
  }

  @Test
  func aPermissionsSourceIsItsLink() throws {
    let source = OpenCodePermissionRequest.Source(messageID: "msg_1", id: "call_1")
    #expect(source.link == OpenCodeToolLink(messageID: "msg_1", callID: "call_1"))
    #expect(source.link.itemID == "msg_1-tool-call_1")
  }
}
