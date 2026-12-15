# Luna Wallpaper

`LunaReminders` is a standalone UIKit app for iOS 26+. It uses
`$(PRODUCT_BUNDLE_PREFIX).reminders` and the `LunaReminders` scheme.

On first launch, choose **Reminders**, **Calendar**, **Note**, or **Daily Word**.
The read-only preview starts on Reminders and shows sample content with default styling.
Tap **Continue**, add any shortcuts you want, then tap **Continue**. Users who already have
saved wallpaper settings go straight to the app. The first tab matches the
chosen type. **Customize** previews and styles the Lock Screen, while
**Settings → Wallpaper Type** switches content without clearing earlier edits.
The Customize sheet switches between **Content**, **Background** and **Appearance** in place.
Switching types updates the shortcut tiles immediately. **Change Notifications**
appears below them for types that use notification triggers.
Tap the info button in the top right for **About**.

## Reminders

Reminder lists use the system background without row separators. The overview
and editors use grouped system backgrounds. In dark mode, lists are black,
cards are neutral gray, and empty completion circles are gray. The list title,
add button and completed circles keep the green accent.

The overview shows Today, Scheduled, All, Flagged, Urgent, and Completed
as cards, followed by your lists and groups. Long press a list or reminder
for actions, or drag it to reorder. Lists start in EventKit order and can move
within My Lists or their group. Smart lists move within Smart Lists.

Reminder moves stay within the current section or grocery aisle and never
cross the completed boundary. Due Soon, Then Newest keeps today and overdue,
the next 24 hours, and later items separate. Due Date keeps the same due time
together, and Priority keeps each priority together. Title and Newest First
provide the starting order within each completion state. Luna saves moves
locally per sort mode. Wallpaper, widgets and Show Reminder List use the
same moves when using that mode. New reminders start in their usual sort
position.

Tap the floating add button or blank space to start typing in a row
placed according to the list’s sort order. The list scrolls to the draft as it
opens. Tap anywhere on a reminder row outside its completion button to expand
it and edit in place.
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
Rows distinguish Arriving from Leaving and show schedule, priority, tags and
subtask progress before notes. While editing, active controls are highlighted.
The toolbar shows the place, date or first tag when set, in that order.
The menus check the saved direction and place, date (including custom times),
and each selected tag. Tap the flag to toggle it directly.
Use Scan Text, Scan Document, Choose Photo, or Take Photo to bring in text.
Camera actions depend on device support. The info button and Custom menu items
open Reminder Details for the full editor.

Tap the circle while editing to save your changes and toggle completion. Completed
rows briefly show their checked state for four seconds before leaving views that hide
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

### Import reminders from CSV

In **Reminders → More → Import CSV**, choose a UTF-8 CSV or text file up to
1 MB. Review the reminders, edit the suggested list name if you like, and tap
**Import**. To add reminders to a writable list, open it first and choose
**Options → Import CSV**.

One title per line works without a header. You can also put several titles
on a line, separated by commas. Quote titles that contain commas or line
breaks and double any quotation marks inside them. Empty cells are skipped.
A first row containing only `Title` is an optional header.

For due dates, start with `Title,Due`. Use a date for an all-day reminder
or add a 24-hour local time for an alert. Leave the second cell empty to
skip the date.

```csv
Title,Due
Book flights,2027-03-01
Call Alex,2027-03-02 09:30
"Pack shoes, socks and a jacket",
```

A malformed date stops the import before anything is saved. Only titles and
due dates are imported.

## Calendar

Tap **Calendar** and allow full Calendar access to browse and edit events
from accounts already synced to your device. **System** is the default.
Change **Calendar Style** in **Reminders → More** or **Settings → Apps →
Luna Wallpaper**. You can also switch styles inside the calendar, from
**Calendars** in System or **Settings** in Colorful.

Both styles share events, scheduled reminders, and calendar visibility.
Changes to events and reminders go back to EventKit. Calendar visibility in
the app is independent of the calendars chosen for your wallpaper. If an
edit changes your Calendar wallpaper, the existing Change Notifications
automation picks it up.

- **System** opens in month view. Tap the year to browse months in pairs.
  The view menu offers Compact, Stacked, Details, and List. In List, tap a
  date to see its agenda, then tap it again to open the day. Pinch a month
  to change how much detail appears. Hold a date to start an all-day event.
- Tap a day and choose Single Day, Multi Day, or List. Swipe across the
  timeline to page or across the dates to move by a week. Pinch the hours
  to zoom. Hold empty time and drag to choose a start time. Hold a writable
  appointment and drag it to propose a new time, then confirm in the editor.
- **Calendars** groups calendars by account. You can add a calendar, filter
  scheduled and completed reminders, or show declined events. Open **Inbox**
  for upcoming invitations and tap an invitation to see the response options
  available for that account. EventKit provides the event editor and detail
  sheets, which vary by iOS version and account.
- **Colorful** offers Schedule, Day, 3 Day, Week, and Month in the side
  menu. Tap the month to expand the date picker. Tap **+** to add an event,
  task, birthday, or out-of-office entry. Tasks open the reminder editor.
  Birthdays use an annual repeat. Out-of-office entries mark busy or
  unavailable time. They don't send automatic replies. Schedule cards can
  show map imagery when an event has coordinates.
- Search covers 18 months on either side of the selected month. Open a
  different month to search around that date. No separate account sign-in
  is required for Colorful.

## Home Screen widgets

Add the **Reminder List** widget in small, medium, or large. On iOS 27, the
gallery also offers an extra-large portrait size in builds made with the iOS 27 SDK.
Edit the widget to choose an EventKit list or follow your default list.

The count shows the number of incomplete reminders. Tap a reminder’s circle to
check it off, or tap it again while the checked row is visible to undo. Tap
elsewhere to open the list in Luna Wallpaper. Read-only lists open the same way.

## Wallpaper settings

The **Customize** tab opens a live preview with sample Lock Screen elements.
Tap **Edit** or anywhere in the outlined content area to style the chosen
wallpaper. Tap outside the settings sheet or swipe it down to close it.
Edits save as you go.

- **Reminders** lets you choose the list, sorting, maximum rows, bullets,
  dividers, and whether to use the list name as the heading. Toggles such as
  **Show Due Date** add details below the title or on its right. Right-side
  details share the title’s line and truncate as needed. **Default List**
  follows the default list set in Luna or Apple Reminders. **Default** sort
  puts overdue and today’s reminders first, then items due or alerting in
  the next 24 hours. Each group sorts newest first. **Highlight Due Today**
  is on by default and colors the title and bullet of reminders due on the
  current day. Choose a different **Due Today Color** in the same settings.
- Write in **Note → Text**. In **Customize → Edit**, align the note left,
  center, or right and choose border and fill colors for the rounded frame.
  Use the crossed-out swatch to clear either color.
- **Note → Scribble** opens a drawing pad with ink swatches, undo, photo
  import, and clear. Strokes save automatically. In **Customize → Edit**,
  **Scribble Color** applies a separate tint. Choose the
  crossed-out swatch to keep the artwork’s original colors. Imported artwork
  keeps its layout, and a solid paper background becomes transparent, including
  along the edges of strokes. The rounded frame has its own optional border and
  fill colors.
- **Calendar** offers a **Day** timeline, a **3 Days** grid starting today, and a
  **Week** grid. Ongoing events have the strongest color, and past events have
  softer highlights, backgrounds, and text. Day lists ongoing events first and
  the rest of today's events chronologically. When today's events overflow, Day
  keeps only ongoing and upcoming events. **Tomorrow** uses the remaining space
  after today's list. With no events today or tomorrow, the calendar area is
  blank. For **3 Days** and **Week**, **Bars** puts days in compact rows, with
  full-height hourly gridlines and a color-matched event legend. The legend lists
  ongoing, upcoming, then past events, in chronological order within each group.
  The legend uses two columns when the screen width and wallpaper font size
  allow it. Overlapping events share a row. **Stacks** puts days in columns and
  gives ongoing and upcoming events first choice of lanes, followed by **Up next**
  below the chart. Choose **Start to End**, **Mini Clock**, or **None**
  under **Time Indicator** to change how timed events appear inside the tiles.
  Choose the week start in **Week**. Both orientations respect the all-day
  event and event title settings.
- **Custom Colors** is on by default. Tap a palette color to change or remove
  it, or tap **Add Color** to add one. At least one palette color is required.
  Turn off **Custom Colors** to use the colors from Apple Calendar. In
  **Bars**, Luna generates additional colors when events would share a color.
  **Color Transparency** adjusts the event bars and accents. Use
  **Appearance** and **Background** for the font and backdrop.

Luna reads calendars already synced to Apple Calendar on the device. In
**Customize → Edit**, allow full Calendar access, then open
**Calendars**, check the calendars you want, and tap **Done**. Use
**All Calendars** to include accounts added later.
For Google Calendar, add
your Google account under **Settings → Apps → Calendar → Calendar Accounts** and
turn on **Calendars**. iCloud, local calendars, CalDAV accounts, and subscribed
iCalendar feeds work through the same Calendar account settings.

Use **Aa** for font and size or the gradient circle to jump to text and accent
colors and their opacity. The color suggestions adapt to the current
background. The **Background** button opens solid, gradient, and photo
settings. Move two fingers on the preview to rotate or resize the gradient.
Drag or pinch to frame a photo.

## Word of the Day wallpaper

Open **Daily Word** and choose **Word of the Day**,
**Facts**, or **CSV File**. All three sources use the wallpaper’s appearance,
background, alignment, and frame. Find links to both online sources in
**Settings → ⓘ**.

**Fact Tags** fetches the available FactFacts categories when opened. Facts
can come from any category by default. Select one or more tags to limit the
daily fact. The page keeps pills in place while you tap them and puts selected
tags first when reopened.

A CSV is one UTF-8 text entry per row, with no header. Quote entries that contain
commas or line breaks and double any quotes inside a quoted entry. Entries run
in file order, starting with the first on the import day and cycling when the
file ends. The app keeps its own copy.

## Shortcuts

Onboarding and **Settings** show the shortcuts for the current
wallpaper type. Tap a shortcut and follow the prompts in Shortcuts. The Settings
tab is badged until you see the shortcuts for the current type.
Tap the Settings tab five times in a row to reset the current badge.

On iOS 27 and later, only the Reminders and Calendar **Auto-Update**
files include a notification trigger. Their install sheet demonstrates
the setup before enabling **Add Shortcut**. Reduce Motion and VoiceOver
show the final state immediately. After saving in Shortcuts, open the
shortcut, expand the arrow beside **Luna Wallpaper** in the top trigger
and turn on **Automation**. Use **Add Filter** to restrict the title to
`Luna.reminders.changed`. Daily Word needs a separate trigger.

Under **Set up Shortcuts**, **Add or mark done from lock screen** shows how
to assign **New Reminder** to a Lock Screen control. Hold the Lock Screen,
tap **Customize**, remove a control, tap **+**, then pick **Run Shortcut**.
Tap **Choose**, select **New Reminder**, dismiss the card and tap **Done**.

Choose **Auto-Update Reminder Wallpaper**, **Auto update Calendar**, or
**Update Daily** for Daily Word on iOS 27. If needed, iOS asks for
notification access. Granting access enables **Change Notifications** before
shortcut setup, even if you cancel the import. If access is denied, tap
**Open Notification Settings** and allow notifications, then try again. On iOS 27, use the **Notification** trigger
described below. On earlier versions, tap an update notification to open
Shortcuts, then run the Reminders or Calendar Auto-Update shortcut. For
Daily Word on iOS 26, choose a daily **Time of Day** automation at midnight.
It works without notifications.

**Make Wallpaper** returns a portrait PNG at the device’s native resolution.
Choose **Reminders**, **Note**, **Calendar**, or **Word of the Day**. Each uses
its saved settings, even when the editor is showing a different type. In
**Note**, pick **Text** or **Scribble** and optionally supply text or an image.
Leave the input blank to use the saved note or drawing. Pass the PNG to
Apple’s wallpaper action to set it on the Lock Screen.

**Create Scribble Canvas** returns the largest square PNG that fits the
wallpaper’s content area. It defaults to white and accepts a six-digit hex
color. Draw on the canvas and choose the image under **Note → Scribble**.
Note, Scribble, and the canvas action work without Reminders access. Allow
Calendar access in Luna Wallpaper before making a Calendar wallpaper. The calendar
legend and Up next list show ongoing and upcoming events; past events can still
appear on the calendar when space allows.

**Show Reminder List** opens an interactive checklist in Shortcuts with up
to 50 incomplete reminders. Pick a list or leave the picker blank to use your
default list. The checklist follows the saved sort order. Tap a white
circle to check off a reminder or tap it again to undo. Checked reminders
stay in place until the checklist closes. The next run loads the list afresh.

**Show add new** defaults to on. The reminder list scrolls independently, with
**Add new** kept below it so it stays visible. It returns **Add New** so the
shortcut can branch to a creation step. **Done** returns **Done**. Neither
creates a reminder.

**Create Reminder** puts the title, list, and alert in one line. Choose a
time, an all-day date, an arrival or departure, or **Custom** for combined
alerts. Expand the action for priority, flag, link, images, section, tags,
and notes. **Edit Reminder** shows the input for the selected detail.
Existing shortcuts can still use their saved alert fields and edit several
details in one step.

**Import Reminders** creates a list from **Text** or a **List** of titles.
Text splits at each comma by default. Change **Separator** to any nonempty
string, or choose **List** to keep each item intact. Blank titles are skipped.
**New List Name** defaults to “Imported Reminders”. Choosing **Add to Existing
List** takes precedence over the name and leaves the list’s name unchanged.
The result is the destination list, ready for the next action.

**Create Reminder List** puts the list name and type inline. It can also add
the new list to a Luna group and open the list when the shortcut runs.
**Find Reminders** searches by text, list, due date, completion, flag, and tag.
**Get Reminder** returns reminder details. **Mark Reminder Completed** checks
off a reminder. Set **Completed** to false to reopen it. Shortcuts can also
edit or delete lists, create or delete groups and sections, and get upcoming
reminders. **Create Reminder Section** returns a section to use in
**Create Reminder** or **Edit Reminder**. **Open Reminder View** opens an
overview such as Today or Scheduled.

## Change notifications

Open **Automations** from More on the overview or the options menu inside a
list. Turn on **Change Notifications** to use one quiet trigger for adding,
editing, moving, completing, reopening, or deleting reminders, including
changes made through Shortcuts. Changes to lists, groups, sections, Smart
Lists, and Luna’s default list also send it. Reminder, Note, and Calendar wallpaper edits send it when
you finish editing. The notification reads “Update wallpaper.” Tapping it
opens Luna Wallpaper, which immediately opens Shortcuts. Notifications carry
no reminder title or notes.

Shortcuts actions that change reminders, lists, groups, or sections have a
**Notify** switch, on by default. Turn it off to make that change without
sending a wallpaper update trigger. **Show Reminder List** uses the switch
when you check off a reminder or undo a completion.

Luna checks for changes made in Apple Reminders, widgets, or sync while the
app runs and when it becomes active. iOS does not wake Luna for EventKit
changes while the app is suspended or closed.

In Calendar mode, Change Notifications checks selected calendars when EventKit
reports changes and when the app becomes active. It queues quiet local
notifications for distinct event end times over the next 24 hours, up to 32
times. Calendar and Word of the Day each schedule a repeating notification at
local midnight while selected and Change Notifications is enabled. Calendar
events ending at midnight share the daily update. iOS delivers queued
notifications while the app is suspended and grants background time to refill
the calendar queue at its discretion.

On iOS 27, choose the **Notification** trigger in Shortcuts and select
**Luna Wallpaper**. Filter for `Luna.reminders.changed` for Reminders
and Calendar, or `Word of the Day Wallpaper Update` for Word of the Day.
**Auto-Update Word of the Day** fetches the current source and sets the
Lock Screen. You can also run it daily with a **Time of Day** automation.
Run **Make Wallpaper** with the type you want, then pass the PNG to Apple’s
wallpaper action. Add **Clear Trigger Notifications** as the final action to
clear Luna Wallpaper triggers from Notification Center. Reminder alerts stay
visible.

Existing completion-only automations should switch their notification title
filter from `Luna.reminders.reminder.completed` to `Luna.reminders.changed`.
The new filter includes all reminder and wallpaper changes.

## Simulator checks

Install the Debug app on an isolated iOS 26 or newer simulator. The hosted
EventKit tests create and remove temporary lists using a separate EventKit
store. Grant Reminders and Calendar access before running the scheme. For
notification scheduling tests, tap **Auto-Update** in Reminders wallpaper settings
and allow notifications on the simulator.

```sh
xcrun simctl privacy "$SIM" grant reminders com.hsanabria.luna.reminders
xcrun simctl privacy "$SIM" grant calendar com.hsanabria.luna.reminders
xcodebuild test -scheme LunaReminders -destination "platform=iOS Simulator,id=$SIM" \
  -parallel-testing-enabled NO -derivedDataPath "$DD"
```
