//
//  SampleNavigation.swift
//  Arx
//
//  Created by David Solis on 11/15/26.
//

import Foundation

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

  internal init() {
    self.init(lists: SampleList.examples)
  }

  internal init(lists: [SampleList]) {
    self.lists = lists
    listID = lists.first?.id
  }

  internal mutating func selectList(_ id: String?) {
    guard listID != id else {
      return
    }
    listID = lists.first { $0.id == id }?.id
    reminderID = nil
  }

  internal mutating func selectReminder(_ id: String?) {
    reminderID = selectedList?.reminders.first { $0.id == id }?.id
  }
}
