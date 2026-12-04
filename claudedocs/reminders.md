# Luna Reminders

`LunaReminders` is a standalone UIKit app for iOS 26+. It uses
`$(PRODUCT_BUNDLE_PREFIX).reminders` and the `LunaReminders` scheme.

Create, edit, and complete reminders in Apple Reminders. Luna uses EventKit
to read your lists. iOS requires full Reminders permission to read them.
Luna refreshes the preview when EventKit reports a database change or
the app becomes active. Each reminder wallpaper run fetches the selected
list again. EventKit does not wake a suspended app or trigger Shortcuts when
a reminder is added. To update the installed wallpaper automatically, run a
shortcut with Apple's wallpaper action on a supported trigger, such as a
time of day or when you close Apple Reminders.

## Wallpaper settings

The app opens to a live preview with sample Lock Screen elements.
**Reminders** sets the list, sort order, maximum rows, and details to show.
**Default List** follows Apple Reminders' default list, or Luna's saved
default from an older version, and shows **Reminders** as the heading.
An explicitly selected list shows its own name. The automatic sort puts
overdue reminders and items due or alerting today first, then items due or
alerting in the next 24 hours. Each group is sorted newest first.

**Appearance** sets the font, text size, heading, dividers, colors, and bullet
symbol. Dots are the default. Choose a dash, diamond, square, or no bullet.
**Background** offers a solid color, gradient, or photo. Drag or pinch the
preview to frame a photo. Edits save as you go. Share exports the wallpaper
without the sample clock, widgets, notification, and controls.

## Shortcuts

All three actions return a portrait PNG at the built-in display's native
resolution. Pass the output to Apple's wallpaper action to use it on the
Lock Screen.

- **Generate Reminder Wallpaper** reads incomplete reminders and uses Luna's
  wallpaper settings. It shows the number of additional reminders if the list
  exceeds the space or row limit. Shortcuts created before the wallpaper
  editor can use **List Name** until wallpaper settings are saved in Luna.
- **Generate Text Wallpaper** takes text and fits it to the same area as
  reminders. It wraps lines and uses the saved wallpaper font, text color,
  and background.
- **Generate Image Wallpaper** takes one image. It trims transparent borders
  or margins of an even paper color, then fits the drawing into the same
  area as reminders with its proportions intact. It uses the saved wallpaper
  background around the image.

The text and image actions work without Reminders access.

## Simulator checks

Install the Debug app on an isolated iOS 26 or newer simulator. The hosted
EventKit tests create and remove temporary lists using a separate EventKit
store. Grant Reminders permission on that simulator before running the scheme.

```sh
xcrun simctl privacy "$SIM" grant reminders com.hsanabria.luna.reminders
xcodebuild test -scheme LunaReminders -destination "platform=iOS Simulator,id=$SIM" \
  -parallel-testing-enabled NO -derivedDataPath "$DD"
```
