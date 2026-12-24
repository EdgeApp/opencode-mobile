import ComposableArchitecture
import SwiftUI

/// A waiting session's request, answered from the drawer without opening
/// the session: the request dock's own form on the sheet's background,
/// styled as `RequestReviewView` is, with its answer row in the bottom
/// inset. Close and Jump to question are in the toolbar.
struct RequestSheetView: View {
  @Bindable var store: StoreOf<SessionFeature>
  var onClose: () -> Void
  @State private var detent: PresentationDetent = .medium
  @State private var appeared = false
  @Environment(\.accessibilityReduceMotion) private var reducedMotion

  /// What the sheet's body shows.
  enum Phase: Hashable {
    /// The first read of the session's requests is in flight.
    case loading
    /// That read failed, with its message.
    case failed(String)
    /// The docked request's form.
    case form(String)
  }

  static func phase(answering: Bool, dockRequestID: String?, loadError: String?) -> Phase {
    if answering, let id = dockRequestID { return .form(id) }
    if let loadError { return .failed(loadError) }
    return .loading
  }

  /// The docked request knows where it was asked: the toolbar offers Jump.
  static func jumpLabel(_ sheet: SessionFeature.State) -> String? {
    guard let id = sheet.dockRequestID, sheet.routedJumpLink(for: id, throughParents: true) != nil else { return nil }
    return sheet.formRequests.contains { $0.id == id && $0.isQuestion } ? "Jump to question" : "Jump to request"
  }

  /// The review sheet the dock's Review asks for (`activePicker == .requests`).
  var reviewIsPresented: Binding<Bool> {
    Binding(
      get: { store.activePicker == .requests },
      set: { shown in if !shown, store.activePicker == .requests { store.activePicker = nil } }
    )
  }

  private var phase: Phase {
    Self.phase(answering: store.isAnsweringRequest, dockRequestID: store.dockRequestID, loadError: store.requestLoadError)
  }

  /// A reply is on its way: it runs in this sheet's session, which leaving
  /// would cancel, so Close, Jump and the swipe down wait for it.
  static func holdsOpen(respondingRequestIDs: Set<String>) -> Bool {
    !respondingRequestIDs.isEmpty
  }

  var body: some View {
    let phase = phase
    let holdsOpen = Self.holdsOpen(respondingRequestIDs: store.respondingRequestIDs)
    NavigationStack {
      ScrollView {
        content(phase)
          .id(phase)
          .transition(swap)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.vertical, 12)
      }
      .defaultScrollAnchor(.top, for: .alignment)
      .scrollDismissesKeyboard(.interactively)
      .animation(Motion.swap.animation(reduceMotion: reducedMotion), value: phase)
      .background(Color(.systemBackground))
      .safeAreaInset(edge: .bottom, spacing: 0) { RequestAnswerBar(store: store) }
      .navigationTitle(store.session?.title ?? "")
      .screenName("Request Sheet")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button(action: onClose) {
            Image(systemName: "xmark")
          }
          .disabled(holdsOpen)
          .accessibilityLabel("Close")
          .accessibilityIdentifier("request-sheet-close")
        }
        if let label = Self.jumpLabel(store.state), let id = store.dockRequestID {
          ToolbarItem(placement: .topBarTrailing) {
            Button { store.send(.requestSheetJumpTapped(requestID: id)) } label: {
              Image(systemName: "arrow.up.to.line")
            }
            .disabled(holdsOpen)
            .accessibilityLabel(label)
            .accessibilityIdentifier("request-sheet-jump")
          }
        }
      }
    }
    .font(.body)
    // Review on a form too large for the dock: its fields in the review
    // sheet, as the session screen shows them, over this one.
    .sheet(isPresented: reviewIsPresented) { RequestReviewView(store: store) }
    .presentationDetents([.medium, .large], selection: $detent)
    .presentationBackground(Color(.systemBackground))
    .presentationContentInteraction(.scrolls)
    .presentationDragIndicator(.visible)
    .interactiveDismissDisabled(holdsOpen)
    .onAppear {
      // Once per presentation: the family and its requests, read once.
      guard !appeared else { return }
      appeared = true
      store.send(.requestSheetAppeared)
    }
  }

  @ViewBuilder private func content(_ phase: Phase) -> some View {
    switch phase {
    case .loading:
      ProgressView()
        .accessibilityLabel("Loading")
        .frame(maxWidth: .infinity, minHeight: 120)
        .accessibilityIdentifier("request-sheet-loading")
    case let .failed(error):
      VStack(alignment: .leading, spacing: 12) {
        RequestErrorLine(error)
        Button("Retry") { store.send(.refreshRequestsTapped) }
          .openCodeSecondaryButton()
          .accessibilityIdentifier("request-sheet-retry")
      }
      .padding(.horizontal, 20)
    case .form:
      // Unbounded room, as the dock is proposed without a cap: its
      // question and choices show whole, and the sheet scrolls them.
      RequestPanelCap(cap: nil) {
        RequestDockView(store: store, isKeyboardUp: false, presentation: .sheet)
      }
    }
  }

  /// The loading line or error gives way to the form, and one request's
  /// form to the next, on `Motion.swap`: Reduce Motion only cross-fades.
  private var swap: AnyTransition {
    .scale(scale: MotionReduce.scale(Motion.swapScale.value, reduceMotion: reducedMotion)).combined(with: .opacity)
  }
}
