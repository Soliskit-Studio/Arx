//
//  SharingControllerReads.swift
//  Arx
//
//  Created by David Solis on 12/2/26.
//

import Foundation

#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif

extension SharingController {
  internal func require(_ id: UUID, list: String, action: Mutation.Action?) throws -> UInt64 {
    guard running, store.authorized, let client = clients[id],
      client.info.rights.lists.contains(list),
      try store.lists().contains(where: { $0.id == list })
    else { throw BridgeFailure.denied }
    if let action {
      guard action == .delete ? client.info.rights.delete : client.info.rights.manage,
        try store.lists().contains(where: { $0.id == list && $0.writable })
      else { throw BridgeFailure.denied }
    } else if !client.info.rights.read {
      throw BridgeFailure.denied
    }
    return client.revision
  }

  private func openCursor(_ value: String?, client: UUID, list: String) throws -> PageEntry? {
    guard let value else {
      return nil
    }
    guard value.utf8.count <= maxCursorBytes, let data = Data(base64Encoded: value) else {
      throw BridgeFailure.invalid
    }
    do {
      let bytes: Data = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: cursorKey)
      let cursor: SharingController.Cursor = try JSONDecoder().decode(Cursor.self, from: bytes)
      guard cursor.client == client, cursor.list == list else { throw BridgeFailure.invalid }
      return cursor.boundary
    } catch { throw BridgeFailure.invalid }
  }
  private func sealCursor(_ boundary: PageEntry?, client: UUID, list: String) throws -> String? {
    guard let boundary else {
      return nil
    }
    let bytes: Data = try JSONEncoder().encode(
      Cursor(client: client, list: list, boundary: boundary)
    )
    guard let sealed = try AES.GCM.seal(bytes, using: cursorKey).combined else {
      throw BridgeFailure.unavailable
    }
    return sealed.base64EncodedString()
  }
  /// Reads a page of reminders from a shared list, optionally paged by sealed cursors.
  public func read(
    _ token: String, list: String, after: String? = nil, before: String? = nil
  ) async throws -> ReminderPage {
    let id: UUID = try session(token, csrf: nil)
    let revision: UInt64 = try require(id, list: list, action: nil)
    guard after == nil || before == nil else { throw BridgeFailure.invalid }
    let afterKey: PageEntry? = try openCursor(after, client: id, list: list)
    let beforeKey: PageEntry? = try openCursor(before, client: id, list: list)
    guard activeReads.count < maxReadsPerClient, !activeReads.contains(id) else {
      throw BridgeFailure.rateLimited
    }
    activeReads.insert(id)
    defer { activeReads.remove(id) }
    let entries: [PageEntry] = try await store.readOrder(in: list)
    _ = try session(token, csrf: nil)
    guard try require(id, list: list, action: nil) == revision else { throw BridgeFailure.denied }
    // EventKit has no paged fetch API. Only identifiers survive its fetch; at
    // most one page is converted to wire snapshots. Cursors are not grants.
    // The store's order is stable and meaningful; deduplicate without reordering.
    var seen: Set<String> = []
    let ordered: [PageEntry] = entries.filter { seen.insert($0.id).inserted }
    let page: [PageEntry] = pageWindow(
      ordered: ordered,
      after: afterKey,
      before: beforeKey,
      reverse: before != nil
    )
    // Current store membership, not the asynchronous snapshot, is authoritative.
    let items: [SharedReminder] = currentPageItems(page: page.map(\.id), list: list, store: store)
    // Labels are read after the items so that they describe the same page. Re-check the
    // client's access afterwards, as for the identifier fetch above.
    let labels: [String: SectionLabel] = await pageLabels(
      items: items, ordered: ordered, list: list
    )
    _ = try session(token, csrf: nil)
    guard try require(id, list: list, action: nil) == revision else { throw BridgeFailure.denied }
    var sections: [String: SectionLabel] = [:]
    for item in items { sections[item.id] = labels[item.id] ?? .unavailable }
    return ReminderPage(
      items: items,
      sections: sections,
      next: try sealCursor(
        page.last.flatMap { last in ordered.last == last ? nil : last },
        client: id,
        list: list
      ),
      previous: try sealCursor(
        page.first.flatMap { first in ordered.first == first ? nil : first },
        client: id,
        list: list
      )
    )
  }

  /// A list over the helper's bound reads as Unknown without starting a read.
  /// Completed reminders do not count toward the bound, and the helper reads
  /// incomplete reminders only, so the two counts cannot diverge. The count
  /// comes from this same fetch, so a list that shrinks is read again.
  private func pageLabels(
    items: [SharedReminder],
    ordered: [PageEntry],
    list: String
  ) async -> [String: SectionLabel] {
    let incompleteCount: Int = ordered.reduce(0) { count, entry in
      count + (entry.completed ? 0 : 1)
    }
    guard incompleteCount <= ReminderPage.sectionReadLimit else {
      return Dictionary(
        items.map { item in
          (item.id, SectionLabel.unknown("list over \(ReminderPage.sectionReadLimit) reminders"))
        }
      ) { first, _ in first }
    }
    return await store.sectionLabels(in: list, ids: items.map(\.id))
  }
}

// The window after or before the boundary key. The sealed key, not the
// boundary's identity, locates the window, so a boundary that was completed
// or deleted since still yields the page that follows it. Only when nothing
// beyond the boundary remains at all, recover the nearest remaining page
// rather than claiming the whole list is empty.
private func pageWindow(
  ordered: [PageEntry], after: PageEntry?, before: PageEntry?, reverse: Bool
) -> [PageEntry] {
  let candidates: [PageEntry]
  if let after {
    candidates = ordered.filter { entry in entry > after }
  } else if let before {
    candidates = ordered.filter { entry in entry < before }
  } else {
    candidates = ordered
  }
  if candidates.isEmpty, after != nil || before != nil {
    return reverse ? Array(ordered.prefix(100)) : Array(ordered.suffix(100))
  }
  return reverse ? Array(candidates.suffix(100)) : Array(candidates.prefix(100))
}

@MainActor
private func currentPageItems(
  page: [String], list: String, store: any ReminderStore
) -> [SharedReminder] {
  page.compactMap { key -> SharedReminder? in
    guard let item = try? store.current(key), item.listID == list else {
      return nil
    }
    return item
  }
}
