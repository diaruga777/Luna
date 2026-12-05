# Luna Reminders

`LunaReminders` is a standalone UIKit app for iOS 26+. It uses
`$(PRODUCT_BUNDLE_PREFIX).reminders` and the `LunaReminders` scheme.

The overview shows Today, Scheduled, All, Wallpaper, Urgent, and Completed
as cards, followed by your lists and groups. Lists follow the order EventKit
returns. Flagged is available in the Lists menu within the workspace. Tap the
floating add button or blank space to start typing in a row placed according to
the list’s sort order. The list scrolls to the draft as it opens. Tap anywhere
on a reminder row outside its completion button to expand it and edit in place.
Tap another reminder while editing to save the current title and move the editor
to the tapped row. A blank draft is discarded, and an existing reminder with a
cleared title is deleted.
Press Return to save the edit. On a new reminder, Return also clears the open
draft and resets its controls so you can keep typing.
Dismissing the keyboard, leaving the list, or putting the app in the background
saves a title you’ve entered, discards a blank draft, or deletes an existing
reminder whose title you cleared.

The inline row has quick date and time presets, location alerts for arriving
at or leaving your current or saved location, tags, a flag, and text import.
Use Scan Text, Scan Document, Choose Photo, or Take Photo to bring in text.
Camera actions depend on device support. The info button and Custom menu items
open Reminder Details for the full editor.

Completed rows briefly show their checked state for four seconds before leaving views that hide
completed items. Tap the circle again during that window to reopen the reminder.
Select multiple tasks to complete, reopen, move, or delete them together.
Set dates, early alerts, repeats, location alerts, priority, notes, and links
in a reminder’s editor. Tags, subtasks, and photos are also available there.
Set up sections from the list’s options menu and choose a section in the
reminder editor. Luna stores
groups, sections, flags, tags, subtasks, and photos locally. Create Smart Lists
from filters, preview a list’s color and icon or emoji during setup, and use
Groceries for automatic grouping of common English grocery items. The list options menu can share active
reminders as text or save a reusable checklist template. Templates save titles,
notes, links, priorities, and sections. They start fresh without dates or alarms.

Use **Urgent Alarm** with a future date and time to schedule the next occurrence
through AlarmKit. Alarm permission is separate from Reminders access. Regular
repeats use EventKit.

EventKit manages the reminders and list data that it exposes. iOS requires full
Reminders permission to access them. List colors come from EventKit. Apple
Reminders’ list symbols and emoji are unavailable through EventKit. To match
a list’s icon, choose its symbol or emoji in **Edit List**. Luna saves that
choice locally and shows it in the overview, list menus, and saved templates.

## Home Screen widgets

Add the **Reminder List** widget in small, medium, or large. On iOS 27, the
gallery also offers an extra-large portrait size in builds made with the iOS 27 SDK.
Edit the widget to choose an EventKit list or follow your default list.

The badge shows the number of incomplete reminders. Tap a reminder’s circle to
check it off, or tap it again while the checked row is visible to undo. Tap
elsewhere to open the list in Luna Reminders. Read-only lists open the same way.

## Wallpaper settings

The **Wallpaper** card opens a live preview with sample Lock Screen elements.
Tap **Edit** or anywhere in the outlined content area to switch between
**Reminders**, **Note**, **Scribble**, and **Calendar**. Tap the preview above a
sheet or its checkmark to close it. Edits save as you go.

- **Reminders** lets you choose the list, sorting, maximum rows, bullets,
  dividers, and whether to use the list name as the heading. Toggles such as
  **Show Due Date** add details below the title or on its right. Right-side
  details share the title’s line and truncate as needed. **Default List**
  follows the default list set in Luna or Apple Reminders. **Default** sort
  puts overdue and today’s reminders first, then items due or alerting in
  the next 24 hours. Each group sorts newest first.
- **Note** lets you edit multiline text, align it left, center, or right,
  and add a border, fill, or rounded corners.
- **Scribble** lets you draw with **Make New** or choose an image from Photos.
  The thumbnail beside **Make New** shows your current artwork. Use the ink
  swatches while drawing, then tap the close button or outside the canvas to
  save. **Scribble Color** applies a separate tint. Choose the
  crossed-out swatch to keep the artwork’s original colors. Imported artwork
  keeps its layout, and a solid paper background becomes transparent.
- **Calendar** shows event bars on a daily timeline or a seven-day grid. The
  agenda below makes room for longer labels by showing two or three current or
  upcoming events. **Extend Bar Labels** lets titles use nearby open space.
  Choose the calendars, week start, all-day events, and whether titles appear.
  **Calendar Colors** uses each calendar’s color when on and the wallpaper
  accent when off. **Color Transparency** adjusts the event bars and accents.
  Use **Appearance** and **Background** for the font and backdrop.

Luna reads calendars already synced to the device. For Google Calendar, add
your Google account under **Settings → Apps → Calendar → Calendar Accounts** and
turn on **Calendars**. iCloud, local calendars, CalDAV accounts, and subscribed
iCalendar feeds work through the same Calendar account settings.

Use **Aa** for font and size or the gradient circle to jump to text and accent
colors and their opacity. The color suggestions adapt to the current
background. The **Background** button opens solid, gradient, and photo
settings. Move two fingers on the preview to rotate or resize the gradient.
Drag or pinch to frame a photo.

## Shortcuts

Wallpaper actions return a portrait PNG at the built-in display's native
resolution. Pass the output to Apple's wallpaper action to use it on the
Lock Screen.

- **Generate Configured Wallpaper** follows the selected content and settings
  in Luna Reminders. Use it in an automation that should follow changes
  between Reminders, Note, Scribble, and Calendar.
- **Generate Reminder Wallpaper** reads incomplete reminders and uses Luna's
  wallpaper settings. It shows the number of additional reminders if the list
  exceeds the space or row limit. Shortcuts created before the wallpaper
  editor can use **List Name** until wallpaper settings are saved in Luna.
- **Generate Calendar Wallpaper** reads the selected calendars and uses the
  saved Day or Week layout even when the editor is set to another content type.
  Allow Calendar access in Luna Reminders before running this action.
- **Generate Text Wallpaper** takes text and fits it to the same area as
  reminders, using the saved Note style and wallpaper appearance.
- **Generate Image Wallpaper** takes one image. It trims transparent borders
  or margins of an even paper color around non-square images. Square
  canvases keep the original placement of the artwork. Turn on **Use Text
  Color** in Scribble to recolor the strokes.
- **Create Scribble Canvas** returns the largest square PNG that fits the
  wallpaper's content area on the current device. The canvas defaults to
  white and accepts any six-digit hex color. Draw on the canvas, save it as
  an image, and choose it under **Content → Scribble**.

The Note, Scribble, text, image, and canvas actions work without Reminders access.

**Show Last Wallpaper Reminders** opens an interactive list in Shortcuts with
up to 50 reminders from the last successful reminder wallpaper generation.
It follows the wallpaper order and includes reminders beyond the image's space
and row limits. Tap a circle to complete a reminder. Tap it again within four
seconds to undo before the row disappears. Both taps skip Luna's notification
triggers.

For shortcuts that use the reminders as data, add **Get Last Wallpaper
Reminders**. Feed its output into **Choose from List** with
**Select Multiple** turned on, then pass the chosen reminders to **Complete
Wallpaper Reminders**. Each choice has a title and an identifier. You can
also pass identifiers to the action's **Reminder Identifiers** input. The list
contains the rows that fit in the last successful **Generate Reminder
Wallpaper** run, in the order they appeared. Generating a new reminder
wallpaper replaces the saved list.

**Create Reminder** puts the title, list, and alert in one line. Choose a
time, an all-day date, an arrival or departure, or **Custom** for combined
alerts. Expand the action for priority, flag, link, images, section, tags,
and notes. **Edit Reminder** shows the input for the selected detail.
Existing shortcuts can still use their saved alert fields and edit several
details in one step.

**Create Reminder List** puts the list name and type inline. It can also add
the new list to a Luna group and open the list when the shortcut runs.
**Find Reminders** searches by text, list, due date, completion, flag, and tag.
A shortcut can also open, edit, or delete lists, create or delete groups and
sections, read reminder details, and get upcoming reminders. **Create Reminder
Section** returns a section to use in **Create Reminder** or **Edit Reminder**.

**Show Quick Reminder** opens a compact composer in Luna with the title
field focused. It can start with a title or list from the shortcut. Pick a
list, add notes, or tap Schedule, Location, or Flag before adding the reminder.
**Open Reminder View** and **Search in Reminders** go straight to the workspace.
The settings actions read or change Luna’s default list, sort order, and
notification switches.

## Change notifications

Open **Automations** from More on the overview or the options menu inside a list.
Switch on **Change Notifications** to send a quiet notification after Luna
creates, edits, moves, completes, reopens, or deletes a reminder. Changes to
lists, groups, sections, Smart Lists, and Luna’s default list also send it.
Wallpaper edits also send it when you finish editing. Luna groups rapid edits
into one notification. Notifications carry no title or notes from the reminder
itself. Creations and updates made through Shortcuts skip the change trigger.
Reminders completed through Shortcuts also skip the completion trigger.

Luna checks for changes from Apple Reminders or sync that affect the
wallpaper’s selected or default list when it opens and while it runs. Newly
discovered reminders are tracked silently. Later changes to those reminders
can trigger a notification if they affect the wallpaper. iOS does not wake
Luna for EventKit changes while Luna is suspended or closed.

In Calendar mode, Change Notifications checks selected calendars when EventKit
reports changes and when Luna becomes active. Luna also requests a short
background refresh at the next event start, event end, or midnight, whichever
comes first. iOS chooses when to grant background time. When the refresh runs,
Luna catches up on changes, sends the same quiet notification for Shortcuts,
and schedules the next refresh.

On iOS 27, choose the **Notification** trigger in Shortcuts, select **Luna
Reminders**, and filter the notification title for `Luna.reminders.changed`.
Run **Generate Configured Wallpaper** and pass the PNG to Apple’s wallpaper
action. Add **Clear Reminder Change Notifications** as the last action to
remove delivered change and completion notifications from Notification Center.
Reminder alerts stay visible. In Reminders mode, each wallpaper run reads the
selected list again.

**Completion Notifications** remains available for automations that filter
for `Luna.reminders.reminder.completed`. Luna checks for these completions on
EventKit changes while it runs and when it becomes active. iOS does not wake
Luna for changes made in another app while Luna is suspended or closed. Open
Luna Reminders to catch up on reminders that are still completed. The check
revisits up to 24 hours before the latest detected completion to handle
out-of-order sync changes without repeating notifications.

## Simulator checks

Install the Debug app on an isolated iOS 26 or newer simulator. The hosted
EventKit tests create and remove temporary lists using a separate EventKit
store. Grant Reminders and Calendar permission on that simulator before running the scheme.

```sh
xcrun simctl privacy "$SIM" grant reminders com.hsanabria.luna.reminders
xcrun simctl privacy "$SIM" grant calendar com.hsanabria.luna.reminders
xcodebuild test -scheme LunaReminders -destination "platform=iOS Simulator,id=$SIM" \
  -parallel-testing-enabled NO -derivedDataPath "$DD"
```
