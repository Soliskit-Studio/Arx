import Foundation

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
