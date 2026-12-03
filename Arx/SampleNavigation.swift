//
//  SampleNavigation.swift
//  Arx
//
//  Created by David Solis on 11/15/26.
//

import Foundation

internal struct SampleReminder: Identifiable, Equatable {
  internal let id: String
  internal let title: String
  internal let notes: String
}

internal struct SampleList: Identifiable, Equatable {
  private static let planAWalk: SampleReminder = SampleReminder(
    id: "walk",
    title: "Plan a walk",
    notes: "Choose a new route through the park."
  )

  internal static let examples: [Self] = [
    Self(
      id: "inbox",
      title: "Inbox",
      reminders: [
        SampleReminder(
          id: "book",
          title: "Return the library book",
          notes: "Bring it on the next walk."
        ),
        SampleReminder(id: "plants", title: "Water the plants", notes: "Check the soil first."),
      ]
    ),
    Self(
      id: "weekend",
      title: "Weekend",
      reminders: [Self.planAWalk]
    ),
    Self(id: "later", title: "Later", reminders: []),
  ]

  internal let id: String
  internal let title: String
  internal let reminders: [SampleReminder]
}

internal struct SampleNavigation {
  internal let lists: [SampleList]
  internal private(set) var listID: String?
  internal private(set) var reminderID: String?

  internal var selectedList: SampleList? {
    lists.first { $0.id == listID }
  }

  internal var selectedReminder: SampleReminder? {
    selectedList?.reminders.first { $0.id == reminderID }
  }

  internal init(lists: [SampleList] = SampleList.examples) {
    self.lists = lists
    listID = lists.first?.id
  }

  internal mutating func selectList(_ id: String?) {
    guard listID != id else { return }
    listID = lists.first { $0.id == id }?.id
    reminderID = nil
  }

  internal mutating func selectReminder(_ id: String?) {
    reminderID = selectedList?.reminders.first { $0.id == id }?.id
  }
}
