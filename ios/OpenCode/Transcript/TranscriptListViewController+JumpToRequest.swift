import UIKit

/// Jump to question: the transcript goes to the message holding a waiting
/// question or approval, so what led up to it can be read. It glides there
/// (`glide(toEntry:)`), or under Reduce Motion cross-fades around the move,
/// then the row it lands on is tinted for a moment (`TranscriptJumpTint`).
extension TranscriptListViewController {
  /// How the list goes to a jump's row.
  enum JumpPlan: Equatable {
    case glide(ItemID)
    case crossFade(ItemID)
  }

  /// The entry holding the target: the tool call's own row, the "Used N"
  /// group it is folded into, or, for a waiting question (which has no row
  /// until it is answered), the last entry holding a row of its message.
  nonisolated static func jumpEntryID(for target: TranscriptJumpTarget, in entries: [TranscriptEntry]) -> String? {
    if let id = TranscriptEntry.entryID(containing: target.itemID, in: entries) { return id }
    let prefix = target.messageID + "-"
    return entries.last { entry in
      var holds = false
      entry.forEachItemID { id in if !holds, id == target.messageID || id.hasPrefix(prefix) { holds = true } }
      return holds
    }?.id
  }

  /// The plan for `target`, or nil when the list has no row for it yet.
  /// Reduce Motion, read here where the plan is made, cross-fades.
  func jumpPlan(for target: TranscriptJumpTarget) -> JumpPlan? {
    guard let entryID = Self.jumpEntryID(for: target, in: configuration.entries) else { return nil }
    let item = ItemID.message(visit.entryStableIDs[entryID] ?? entryID)
    guard dataSource.indexPath(for: item) != nil else { return nil }
    return reduceMotion || MotionReduce.isEnabled ? .crossFade(item) : .glide(item)
  }

  /// Row changes a waiting jump outlasts before it is dropped: enough for
  /// the snapshot that brings its row (a Show Earlier page, the first read)
  /// to land behind streamed rows, without a stale jump firing much later.
  static let pendingJumpEntryChangeLimit = 8

  /// Runs a jump the screen asked for. A row not drawn yet (the jump came
  /// with the read that brings it) waits for the update that draws it.
  func jump(to target: TranscriptJumpTarget) {
    guard hasLaidOutContent, let plan = jumpPlan(for: target) else {
      visit.pendingJumpTarget = target
      visit.pendingJumpEntryChanges = 0
      return
    }
    visit.pendingJumpTarget = nil
    beginJump()
    switch plan {
    case let .glide(item):
      if !glide(toEntry: item) { landJump(on: item) }
    case let .crossFade(item):
      crossFadeJump(to: item)
    }
  }

  /// A waiting jump, tried again: it runs once its row has drawn. An
  /// update that leaves the rows alone (the composer's height, an inset)
  /// keeps it waiting; after `pendingJumpEntryChangeLimit` updates that
  /// change the rows without bringing its row, it is dropped.
  func retryPendingJump(rowsChanged: Bool = false) {
    guard let target = visit.pendingJumpTarget, hasLaidOutContent else { return }
    guard let plan = jumpPlan(for: target) else {
      if rowsChanged { visit.pendingJumpEntryChanges += 1 }
      if visit.pendingJumpEntryChanges >= Self.pendingJumpEntryChangeLimit { visit.pendingJumpTarget = nil }
      return
    }
    visit.pendingJumpTarget = nil
    beginJump()
    switch plan {
    case let .glide(item):
      if !glide(toEntry: item) { landJump(on: item) }
    case let .crossFade(item):
      crossFadeJump(to: item)
    }
  }

  /// What any explicit move does first: the reader's selection, a borrowed
  /// drag and the follower let go, and the reader browses from here.
  private func beginJump() {
    cancelBorrowedDrag()
    if replySelection.hasSelection { clearReplySelection() }
    stopReveal()
    stopBottomSpring()
    visit.isUserGestureActive = false
    visit.prependLayoutAnchor = nil
    handleBehavior(.revealBegan)
  }

  /// Where the list rests to show `item`'s top just under the header,
  /// clamped to the scroll range. Read afresh each frame: rows sizing
  /// themselves on the way move it.
  func jumpOffset(for item: ItemID) -> CGFloat? {
    guard let frame = layoutFrame(for: item) else { return nil }
    let bounds = contentOffsetBounds
    return min(max(frame.minY - collectionView.adjustedContentInset.top, bounds.lowerBound), bounds.upperBound)
  }

  /// Reduce Motion: the list fades out, moves while hidden, and fades back in.
  private func crossFadeJump(to item: ItemID) {
    let generation = sessionChangeGeneration
    Motion.reduced.animate(.exit, reduceMotion: true, animations: { [weak self] in
      self?.collectionView.alpha = 0
    }, completion: { [weak self] _ in
      guard let self, self.sessionChangeGeneration == generation else {
        self?.collectionView.alpha = 1
        return
      }
      self.measuring {
        self.sizeRows(toShow: item)
        if let target = self.jumpOffset(for: item) {
          self.scrollTrace?.expectOffsetChange("reveal")
          self.setContentOffsetY(target, animated: false)
          self.collectionView.layoutIfNeeded()
        }
      }
      Motion.reduced.animate(.enter, reduceMotion: true, animations: { self.collectionView.alpha = 1 })
      self.landJump(on: item)
    })
  }

  /// The jump arrived: the reader browses from the row (or follows again,
  /// when it is at the end), and the row is tinted.
  func landJump(on item: ItemID) {
    let atEnd = TranscriptScrollBehavior.distanceFromBottom(viewport) <= TranscriptScrollBehavior.restDistance
    handleBehavior(.revealEnded(atEnd: atEnd))
    if atEnd {
      pinToBottom()
    } else {
      captureBrowsingLayoutAnchor()
    }
    if let cell = visibleCell(for: item) { TranscriptJumpTint.pulse(in: cell) }
  }
}

/// The landing highlight on the row a jump arrives at: the accent at 12%
/// behind the row's content, fading in and then out, then removed.
final class TranscriptJumpTint: UIView {
  static let inset: CGFloat = 4
  static let cornerRadius: CGFloat = 12
  static let fadeIn: TimeInterval = 0.15
  static let fadeOut: TimeInterval = 0.6

  static func pulse(in cell: UICollectionViewCell) {
    remove(from: cell)
    let tint = TranscriptJumpTint(frame: cell.bounds.insetBy(dx: inset, dy: 0))
    tint.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    tint.isUserInteractionEnabled = false
    tint.backgroundColor = ThemePalette.uiAccent.withAlphaComponent(0.12)
    tint.layer.cornerRadius = cornerRadius
    tint.layer.cornerCurve = .continuous
    tint.alpha = 0
    tint.accessibilityIdentifier = "transcript-jump-tint"
    cell.insertSubview(tint, belowSubview: cell.contentView)
    UIView.animate(withDuration: fadeIn, delay: 0, options: [.curveEaseOut, .allowUserInteraction], animations: {
      tint.alpha = 1
    }, completion: { _ in
      UIView.animate(withDuration: fadeOut, delay: 0, options: [.curveEaseOut, .allowUserInteraction], animations: {
        tint.alpha = 0
      }, completion: { _ in tint.removeFromSuperview() })
    })
  }

  /// A reused cell never carries another row's tint.
  static func remove(from cell: UICollectionViewCell) {
    for case let tint as TranscriptJumpTint in cell.subviews { tint.removeFromSuperview() }
  }
}
