# Luna Reminders

`LunaReminders` is a standalone UIKit app for iOS 26+. It uses
`$(PRODUCT_BUNDLE_PREFIX).reminders` and the `LunaReminders` scheme.

Luna uses EventKit for lists, reminders, due dates, recurrence, and arrival and
departure alerts. It requests full Reminders access. The accounts configured
in iOS handle sync, and Apple's Reminders service delivers the alerts. Location
alerts need Location Services enabled in iOS. With a date and time selected,
Early Alert adds an extra alert before the due time. Repeat includes weekday,
weekend, and biweekly presets. Custom Repeat lets you set an interval, weekly
days or monthly dates, and an optional end date or occurrence count. Luna keeps
other EventKit recurrence patterns when you edit reminder details. Use the
editor’s map to search for a place, drop a pin, or pick your current location.
Luna requests foreground location access when you choose Current Location.
It stores flags, tags, subtasks, photo attachments, and the default-list
preference on the device. Without a Luna default, both actions use the system
default list.

The default sort puts overdue reminders and reminders due or alerting today
first, followed by those due or alerting within the next 24 hours. Within each
group, and for everything else, the newest-created reminders come first.
The list updates as reminders enter that 24-hour window. Location alerts do
not have a scheduled time. Choose another order in Sort By.

## Shortcuts

- **Create Reminder** requires **Text**. Leave **List** blank to use the default,
  or pick a writable list. **Alert Time** is optional. **Repeat** and
  **Early Alert in Minutes** require an alert time. **Repeat** includes
  weekday, weekend, and biweekly presets. **Location** accepts a Shortcuts
  location. It defaults to **Arriving** and a 200 m radius. Date and
  location can be used together.
- **Generate Reminder Wallpaper** accepts an optional **List Name**. It returns
  an opaque portrait PNG at the built-in display's native pixel dimensions.
  It shows incomplete reminders in Luna’s selected sort order, with an
  overflow count if the list does not fit. The wallpaper leaves room for the
  default clock, widgets, and a compact notification area. In Shortcuts, pass
  the image to Apple's wallpaper action. In Luna, use **Make Wallpaper** from
  the list's options to preview or share it. Run the action again to refresh
  the snapshot.

## Simulator checks

Install the Debug app on an iOS 26 or newer simulator. The hosted tests create
and remove temporary lists using EventKit. Grant the app permission on that
simulator before running the tests:

```sh
xcrun simctl privacy "$SIM" grant reminders com.hsanabria.luna.reminders
xcodebuild test -scheme LunaReminders -destination "platform=iOS Simulator,id=$SIM" \
  -parallel-testing-enabled NO -derivedDataPath "$DD"
```

Check physical alert delivery and wallpaper framing in the actual Lock Screen
configuration on an iPhone.
