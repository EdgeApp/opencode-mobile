import ComposableArchitecture
import SwiftUI

/// Your own answer in a sheet, in the dock's words: a field that grows to
/// four lines over a hairline, as `RequestReviewView` and the drawer's
/// request sheet both show it.
struct RequestAnswerField: View {
  var placeholder: String
  @Binding var text: String
  var focus: FocusState<Bool>.Binding
  /// What VoiceOver calls it: "Your answer", or "Reason" for a decline.
  var label = "Your answer"

  /// The placeholder for a page's own answer: beside its choices, or alone.
  static func placeholder(hasOptions: Bool, multiple: Bool) -> String {
    hasOptions ? (multiple ? "Add your own" : "Answer in your own words") : "Your answer"
  }

  var body: some View {
    TextField(placeholder, text: $text, axis: .vertical)
      .font(.body)
      .lineLimit(1...4)
      .focused(focus)
      .padding(.vertical, 11)
      .frame(minHeight: 44)
      .overlay(alignment: .top) { Divider() }
      .accessibilityLabel(label)
  }
}

/// The drawer's request sheet's answer row, in its bottom inset: the docked
/// request's field (the session's composer text while it answers, so the
/// dock's own rules apply) with Dismiss and Send for a question, or a
/// reason with Deny for an approval. Send follows the dock's bar
/// (`requestBar`): disabled until the page is answered, Next until the last
/// page, and absent for a form only the review sheet can show (Dismiss
/// alone). Allow Once and Always stay in the dock's body. No attachment or
/// mic: the sheet's answers are typed.
struct RequestAnswerBar: View {
  @Bindable var store: StoreOf<SessionFeature>
  @FocusState private var focused: Bool

  enum Control: Equatable { case dismiss, send, deny }

  /// The dock's bar for the docked request: what Send does and whether it can.
  private var bar: RequestBar? { store.requestBar }

  private var id: String? { store.dockRequestID }
  private var isPermission: Bool { id.map { id in store.permissionRequests.contains { $0.id == id } } ?? false }
  private var responding: Bool { !store.respondingRequestIDs.isEmpty }
  private var settled: Bool { id.map { store.requestDock.requestFailures[$0]?.isSettled == true } ?? false }

  /// The buttons the row shows for the docked request.
  var controls: [Control] {
    guard id != nil, store.isAnsweringRequest else { return [] }
    if isPermission { return [.deny] }
    // A form too large for the dock answers in the review sheet only.
    if case .decline = bar { return [.dismiss] }
    return [.dismiss, .send]
  }

  /// Send pages on until the last question, as the dock's bar does.
  var sendsNext: Bool { bar.map { !$0.isLast } ?? false }

  /// The page is answered: Send (or Next) can go.
  var sendIsReady: Bool { bar?.isReady ?? false }

  /// The field's placeholder: the page's own answer, or what to do instead.
  var placeholder: String {
    guard case .answer = store.requestBar, let page = store.dockedFormPage, let field = page.field else {
      return RequestBar.decline(.deny).placeholder
    }
    return RequestAnswerField.placeholder(
      hasOptions: !RequestDockAnswer.options(for: field).isEmpty,
      multiple: field.type == .multiselect
    )
  }

  /// A press on `control`.
  func tap(_ control: Control) {
    guard let id else { return }
    focused = false
    let words = store.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : store.draft
    switch control {
    case .dismiss:
      // What the row holds goes with it, as with the panel's ×.
      store.send(.formCancelTapped(id, message: words))
    case .send:
      // The dock's own send: Next until the last page, then the answer.
      store.send(.requestBarSent(requestID: id))
    case .deny:
      store.send(.permissionReplyTapped(id, .reject, message: words))
    }
  }

  var body: some View {
    let controls = controls
    if !controls.isEmpty, let id {
      VStack(spacing: 12) {
        if let error = store.requestErrors[id] {
          let title = store.requestDock.replyFailureTitle(id, isForm: !isPermission)
          RequestErrorLine(title ?? error, detail: title == nil ? nil : error)
        }
        RequestAnswerField(
          placeholder: placeholder,
          text: $store.draft,
          focus: $focused,
          label: store.requestBar?.fieldLabel ?? "Your answer"
        )
        .disabled(responding)
        HStack(spacing: 12) {
          // The decline leads, as in the review sheet; Send trails.
          if let lead = controls.first { button(lead) }
          Spacer(minLength: 0)
          if controls.count > 1, let trail = controls.last { button(trail) }
        }
        .controlSize(.large)
        .lineLimit(1)
      }
      .font(.subheadline.weight(.medium))
      .padding(.horizontal, 20)
      .padding(.vertical, 12)
      .background(Color(.systemBackground))
    }
  }

  @ViewBuilder private func button(_ control: Control) -> some View {
    switch control {
    case .dismiss:
      Button("Dismiss") { tap(.dismiss) }
        .openCodeSecondaryButton()
        .disabled(responding)
        .accessibilityIdentifier("request-sheet-dismiss")
    case .deny:
      Button("Deny") { tap(.deny) }
        .openCodeSecondaryButton()
        .disabled(responding)
        .accessibilityIdentifier("request-deny")
    case .send:
      let next = sendsNext
      Button { tap(.send) } label: {
        if responding { ProgressView() } else { Text(next ? "Next" : "Send") }
      }
      .openCodePrimaryButton()
      .tint(Color(.label))
      .foregroundStyle(Color(.systemBackground))
      .disabled(responding || settled || !sendIsReady)
      .accessibilityLabel(next ? "Next" : "Send")
      .accessibilityHint(sendIsReady ? "" : "Choose an answer or type your own")
      .accessibilityIdentifier(next ? "request-next" : "request-send")
    }
  }
}
