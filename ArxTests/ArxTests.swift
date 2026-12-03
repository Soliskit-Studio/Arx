//
//  ArxTests.swift
//  ArxTests
//
//  Created by David Solis on 11/15/26.
//

import BridgeCore
import Foundation
import Testing

@testable import Arx

@MainActor
internal struct ArxTests {
  @Test
  internal func startsWithFirstListAndNoReminder() {
    let navigation: SampleNavigation = SampleNavigation()
    #expect(navigation.selectedList?.id == "inbox")
    #expect(navigation.selectedReminder == nil)
  }

  @Test
  internal func selectsReminderWithinItsList() {
    var navigation: SampleNavigation = SampleNavigation()
    navigation.selectReminder("book")
    #expect(navigation.selectedReminder?.title == "Return the library book")
    #expect(navigation.selectedReminder?.notes == "Bring it on the next walk.")
  }

  @Test
  internal func switchingListsClearsReminderSelection() {
    var navigation: SampleNavigation = SampleNavigation()
    navigation.selectReminder("book")
    navigation.selectList("weekend")
    #expect(navigation.selectedList?.id == "weekend")
    #expect(navigation.selectedReminder == nil)
    navigation.selectReminder("walk")
    #expect(navigation.selectedReminder?.id == "walk")
  }

  @Test
  internal func cannotSelectReminderFromAnotherList() {
    var navigation: SampleNavigation = SampleNavigation()
    navigation.selectReminder("walk")
    #expect(navigation.selectedReminder == nil)
  }

  @Test
  internal func emptyListHasNoSelectedReminder() {
    var navigation: SampleNavigation = SampleNavigation()
    navigation.selectReminder("book")
    navigation.selectList("later")
    #expect(navigation.selectedList?.reminders.isEmpty == true)
    #expect(navigation.selectedReminder == nil)
  }

  @Test
  internal func invalidOrClearedSelectionsAreSafe() {
    var navigation: SampleNavigation = SampleNavigation()
    navigation.selectReminder("book")
    navigation.selectList("missing")
    #expect(navigation.selectedList == nil)
    #expect(navigation.selectedReminder == nil)
    navigation.selectList("inbox")
    navigation.selectReminder("missing")
    #expect(navigation.selectedReminder == nil)
    navigation.selectList(nil)
    #expect(navigation.selectedList == nil)
  }

  @Test
  internal func reselectingCurrentListKeepsReminderSelection() {
    var navigation: SampleNavigation = SampleNavigation()
    navigation.selectReminder("book")
    navigation.selectList("inbox")
    #expect(navigation.selectedReminder?.id == "book")
    navigation.selectReminder(nil)
    #expect(navigation.selectedReminder == nil)
  }

  @Test
  internal func emptyCollectionHasSafeEmptySelections() {
    var navigation: SampleNavigation = SampleNavigation(lists: [])
    #expect(navigation.lists.isEmpty)
    #expect(navigation.selectedList == nil)
    navigation.selectList("inbox")
    navigation.selectReminder("book")
    #expect(navigation.selectedList == nil)
    #expect(navigation.selectedReminder == nil)
  }
}
