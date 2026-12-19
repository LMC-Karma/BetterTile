# Saved Layouts

A Saved Layout describes where to put open windows. A pane can prefer an app
or an App Group. If the preferred app is missing, another eligible window
can fill that pane. Applying a layout never opens an app.

## Desktop Workspaces

A **Desktop Workspace** gives a macOS desktop a name, such as Writing.
Use a **Saved Layout** on any desktop, even one without a name. Each workspace
can point to one default layout. Several workspaces can share the same layout.

A **remembered arrangement** keeps a workspace's own window positions.
For example, Writing and Research can both use Two Columns. You can remember
a wider editor in Writing without changing Two Columns or Research.
Visiting Writing leaves its windows alone. **Restore Arrangement** returns
to the wider editor. Applying Two Columns starts again from the template.

### Start with one desktop

1. Open **Settings → Workspaces**. If you use several displays, choose
   the display with the desktop you want. Enter Writing, choose a default
   layout if you want one, then click **Save Workspace**. Saving leaves
   the windows in place. **Desktop Workspaces → Name This Desktop…**
   in the menu bar opens the same page.
2. In **Desktop Workspaces**, choose **Apply “Two Columns”** to arrange the
   open windows. To change the default later, open **Workspaces** or
   choose **Use as Default** in **Saved Layouts**. Review the selected
   desktop and layout, then click **Save Workspace**.
3. Move a divider. Choose **Remember Arrangement**. Use **Restore Arrangement**
   whenever you want to return to those positions.
4. On another desktop, repeat the first step for Research. To create a desktop
   instead, choose **Add a Desktop…**, pick a display and confirm. Leave the
   name blank to create an ordinary macOS desktop.

### Switch windows and desktops

Open **Settings**. Under **Switching & Dock**, choose **Window Switcher**,
**Window Previews** or **Desktop Bar**. The menu bar shortcuts in
**Desktop Workspaces → Switching & Dock** open the same pages. Changes
to these three pages take effect immediately.

- **Window Switcher**. Choose Option-Tab to keep the macOS Command-Tab
  shortcut. Choose Command-Tab to replace the macOS app switcher.
  Tap once to switch back. Each Tab selects one window, including other
  windows of the same app. Hold Command or Option to browse. A second Tab
  opens the picker immediately. Add Shift to go back. Move the pointer to highlight a
  window. Release the key to switch to the highlighted window.
  Grid is the starting view. Choose **List** for a vertical list of titles
  and small previews. The picker centers on the focused window’s display.
  If that display is unknown, it uses the pointer’s display. Both views start with a
  window selected. Type to search by app, title or workspace, even while
  holding the shortcut. Search stays open when you release the key.
  Press Return to switch or Escape to cancel. **Off** returns the shortcut to macOS.
  macOS handles Command-Tab while a workspace dialog is open or BetterTile is busy.
  You can also open **Desktop Workspaces → Window Switcher…** directly.
  **Switcher size** changes both List and Grid. The switcher always shows
  app names and icons. In Grid they sit below each picture.
- **Window Previews**. For Dock previews, turn on **Desktop Bar** and
  **Show windows on hover**. Choose **Side by Side** or **Stacked** for the
  windows of one Dock app. Use **Picture size** to adjust the previews.
  **Regular** shows the app icon, name and window title under each picture.
  **Compact** hides the label when a picture is available. Windows without
  a picture keep their icons and titles. These choices affect Dock previews only.
  Use app icons and titles, or choose **Enable Window Previews…** for
  still pictures. macOS asks for Screen Recording access. Check its status
  beside Accessibility in **Settings → General**. Click the status to open
  **Window Previews**. Permission alone does not turn on pictures.
  BetterTile keeps pictures in memory while you browse. **Turn Off Previews**
  clears them. If macOS asks you to reopen BetterTile, you can finish Setup
  first. Previews start when access takes effect. Choose **Use Icons Only** to
  cancel the request. You can manage the macOS permission in System Settings.
- Turn on **Show Desktop Bar** to switch desktops by number. You can start
  with no workspaces or Saved Layouts. Choose Numbers, Miniatures or Buttons.
  **Match Dock size** follows the Dock as you resize it.
  Turn it off to choose Small, Medium or Large. Choose Clear or Regular
  for glass, or Solid for an opaque background. This choice also applies
  to Dock previews. Your accessibility settings take priority. Hover over a desktop to see its windows. Click to visit it.
  Miniatures show the desktop number and window positions. They work
  without Screen Recording. Full-screen apps do not get a desktop number.
  Hover over a Dock app to see its windows. Click one to focus it. A
  minimized window has a **Restore & Focus** card. BetterTile waits for
  the window to finish opening before bringing it forward. Scroll
  or use the arrows for more windows. The list and grid buttons beside the
  Dock open all windows, desktops and Saved Layouts. A name replaces its
  desktop number in the list. The grid keeps the number above the name.
  Click **+** in the grid to review a new desktop before creating it.

Window Switcher and Desktop Bar share a window list. A ↗ marks a window
on another desktop. Turn off **Include windows on other desktops** in
Window Switcher to show only windows on the current desktops.

To see pictures of windows on other desktops, allow Screen Recording and
turn on **Pictures from other desktops** in **Window Previews**. If you
enabled previews before this option was added, it starts off. Leave it
off to keep seeing icons and labels for those windows. Local pictures
stay visible. macOS can omit the title until you visit a desktop. In
that case, BetterTile can show a numbered window and its destination.
Selecting it visits the desktop and checks the exact window again. If a
desktop or window changes, reopen the picker to see the latest choices.

In the switcher and Dock previews, hover over a window to see **×** (close)
and **−** (minimize). These buttons act on that one window, even on another
desktop when BetterTile can verify it. Close leaves any save prompt to the app.
In the switcher, release Option to finish the action. In a Dock preview,
release Option before clicking. The buttons are unavailable for hidden tabs,
full-screen windows and windows BetterTile cannot verify.

Open **•••** in the switcher or a Dock preview for window actions and
Settings. **Restore** in this menu brings back the named window without
requesting focus. If the window is on another desktop, BetterTile visits it and checks
the window again before restoring it. **Show** unhides the whole app.
Choose **Open Mission Control** for a full-screen window. These actions
stay out of quick switching. Hovering never restores a window.

Choose the list or grid button beside the Dock for windows, workspaces and
Saved Layouts. Long lists have shortcuts to each section. When space is tight,
the bar can wrap or move inward from the Dock. If BetterTile cannot
verify the desktop order, Settings explains why the numbers are missing.
The style returns when the order is available. Control-click a single button
for the icon view. The bar and hover previews hide with the Dock. A list or grid
you clicked stays open until you choose an item or click outside.

If the layout is already in use, you can resume work without moving anything.
Choose **Keep Windows** on this desktop, **Focus Window** on another visible
display or **Go to Desktop** to visit another Space. If several desktops use
the layout, choose a destination. **Apply Here…** or **Reapply Here…** shows
the proposed positions and any transfers from other displays. Review them
before confirming. Dashed outlines show empty positions. If an app is
missing, **Open Apps…** lists the installed first choices that have quit.
Confirm which apps will open. Each app decides which windows to reopen.
Choose the layout again to review those windows. Apply Here never opens
an app.

### Workspace Continuity

Open **Settings → Workspaces** or **Desktop Workspaces → Workspace
Continuity…** on a named desktop. Choose **Save Workspace** to keep your
changes. **Revert** reloads the current desktop.
**Keep workspaces on this Mac** saves names, defaults and remembered positions
for all workspaces. Otherwise they last until you quit. Window titles and
pictures are never saved.

Choose what happens **At sign-in**. Turn on **Launch at login** in General
for reminders or reconnection.

| Choice | When BetterTile starts at sign-in |
| --- | --- |
| Do Nothing | You link the workspace to a desktop when you need it. |
| Remind Me | You see a reminder to choose a desktop. |
| Reconnect to Desktop 2 | BetterTile links the workspace to the second desktop on the saved display, even if you changed the desktop order. |

Reconnecting uses the display identifier and desktop number. If a desktop is
missing, BetterTile can add one per missing workspace in Mission Control.
It saves the actual position if there was a gap. **Reconnect Desktops Now**
runs the same check on request. If creation stops, check Mission Control
before retrying. Reconnecting leaves apps and windows in place.

After a normal restart, go to the desktop you want and choose **Use This
Desktop for “Writing”**. To add a new desktop, choose **Create Desktop for
“Writing”…**. Shared or full-screen Spaces can require manual selection.

### Resume work

- **Keep arrangement updated** remembers the current windows and updates
  their positions after you move or resize them. You can switch to another
  display right away. Each workspace remembers its own changes.
  Closing or replacing a window preserves the last remembered positions.
  Choose **Remember Arrangement** to accept a different set of windows.
  After a restart, choose **Remember Arrangement** or **Restore Arrangement**
  to resume updates.
- **Reopen Missing Apps…** lists installed apps that have quit. **Reopen
  Apps** leaves placement to each app. **Reopen & Restore** waits for
  matching windows on this desktop. Typing, clicking, scrolling or switching
  desktops cancels the pending restore. Apps decide which documents reopen.
  BetterTile skips running apps, including those on other Spaces.
- **Restore Arrangement** lets you match ambiguous windows in one review.
  Each diagram highlights the position you are choosing. A changed desktop
  or missing match stops the restore. To return to the shared layout instead,
  choose its **Apply** command.
- **Forget Arrangement…** clears the remembered positions for one workspace.
  **Forget All Workspaces…** leaves Saved Layout files and macOS desktops intact.

### Write a setup file

Start with [WorkspaceSetup.json](examples/WorkspaceSetup.json). Give it to
an agent or edit it yourself. It creates two Saved Layouts and two workspace
names. Study uses Safari and Notes side by side. Library uses tabs.

1. Give each layout a distinct name. Use either `columns` with 2–6 app bundle
   IDs or `tabs` with 1–12. Optional column `widths` are positive whole
   percentages that total 100. Without widths, columns share the space equally.
   Use `follow` to keep the layout for new windows after you apply it.
2. Under `desktops`, set each optional `defaultLayout` to a layout name in
   the file. Several desktops can use the same name. The optional
   `remindAtSignIn` flag enables **Remind Me**. Older files can use
   `prepareAtLogin` for the same reminder. Supply only one spelling.
   Choose a desktop number separately on each Mac.
3. Choose **Desktop Workspaces → Import Workspace Setup…** and review the
   list before importing. Resolve any name conflicts in the file first.
   Choose **Use This Desktop for…** or **Create Desktop for…**. Enable
   **Keep Workspaces on This Mac** to retain the names after quitting.

For more complex shapes, use the [Saved Layout format](#files-and-migration).
BetterTile manages the local workspace file and never saves Space IDs.

## Create and edit a layout

In Settings → Saved Layouts, choose a screen in **On:** and select a layout.
Use the canvas to edit its shape and pane preferences. Select a pane to add,
remove, or reorder its preferences. An empty preference list means any window.
The preview's **Now on** lines explain the current plan; windows can change
before Apply. **Choose Window** lists eligible windows of an app for a pane.
Its selection applies to the next Apply only. BetterTile checks that the window
is still eligible before applying.

**Save Current Layout** captures eligible windows on the selected screen's
current desktop as a new layout. It records the mode, shape, relative positions,
tab order and floating windows. It does not save window titles, documents,
display or desktop identities, or window identities. **Update from Current
Desktop** updates the selected layout's shape and sizes. It matches new panes
to the nearest old panes, using each old pane once, and keeps their preferences.
An unmatched pane gets its current app as its preference. The name and display
binding stay with the layout. If Update changes an Adaptive layout to another
mode, **Add extra windows as panes** is turned off.

Use **Edit in Text Editor**, **Reveal in Finder**, or **Reload** to work with
files outside Settings. An external change blocks a conflicting save; Reload
reads the file again. Invalid files are reported and preserved. They do not
block saving a new capture.
If capture or saving an Update fails, the open draft and its edit history stay
unchanged.

## Files and migration

The library is `~/Library/Application Support/BetterTile/Saved Layouts/`;
Debug builds use `BetterTile Debug` instead. Each layout is a JSON file. Version
2 stores the mode and shape, plus an ordered `prefer` list for each slot:

```
"slots": [
  { "id": "left", "prefer": [
    { "app": "com.apple.Preview" }, { "group": "Browser" }
  ] },
  { "id": "right", "prefer": [] }
],
"extraWindows": "float",
"keepForNewWindows": false
```

Each app entry uses a bundle ID; a group entry refers to a group by name.
Adaptive layouts use `extraWindows`: `float` is the default, and `addAsPanes`
adds extra windows as panes. Tabbed and Manual layouts do not write this field.
`keepForNewWindows` defaults to false. BetterTile writes its own header comments
on save. It reads `//` comments anywhere in the file. On save, only its own
header comments remain; removing the header is safe.

Version 2 is the only supported layout format. Unsupported files remain in the
library as unreadable entries with a reason. Reading, Import and Apply never
rewrite, rename or delete those files.

Three complete version 2 files. The tests decode every `json` example in this
guide, so these stay valid.

An Adaptive layout: the left pane prefers Xcode, then any app of the Coding
group; the right pane prefers Safari; Notes floats at a set place.

```json
{
  "version": 2,
  "name": "Writing",
  "mode": "bento",
  "paneGap": 6,
  "layout": {
    "split": "vertical",
    "ratios": [0.65, 0.35],
    "children": [{ "slot": "editor" }, { "slot": "browser" }]
  },
  "slots": [
    { "id": "editor", "prefer": [{ "app": "com.apple.dt.Xcode" }, { "group": "Coding" }] },
    { "id": "browser", "prefer": [{ "app": "com.apple.Safari" }] },
    { "id": "notes", "prefer": [{ "app": "com.apple.Notes" }] }
  ],
  "floats": [
    { "slot": "notes", "rect": { "x": 0.6, "y": 0.1, "width": 0.3, "height": 0.5 } }
  ],
  "extraWindows": "float",
  "keepForNewWindows": false
}
```

A Manual layout with one rectangle that prefers any app of the Browser group:

```json
{
  "version": 2,
  "name": "Reference",
  "mode": "manual",
  "slots": [{ "id": "browser", "prefer": [{ "group": "Browser" }] }],
  "windows": [
    { "slot": "browser", "rect": { "x": 0.1, "y": 0.1, "width": 0.8, "height": 0.8 } }
  ]
}
```

A Tabbed layout with one pane that holds Safari and Notes as tabs:

```json
{
  "version": 2,
  "name": "Reading",
  "mode": "tabbed-v1",
  "paneGap": 6,
  "layout": { "group": "main" },
  "slots": [
    { "id": "browser", "prefer": [{ "app": "com.apple.Safari" }] },
    { "id": "notes", "prefer": [{ "app": "com.apple.Notes" }] }
  ],
  "groups": [{ "id": "main", "slots": ["browser", "notes"], "selected": "browser" }],
  "keepForNewWindows": true
}
```

## App Groups

An App Group is a named, ordered list of apps shared by layouts. Groups are
flat: a group cannot contain another group. BetterTile stores them in
`App Groups.json` beside the Saved Layouts folder. Entries can contain an app
display name, bundle ID, or both. Editing a group affects the next Apply of
every layout that refers to it.

A name-only entry resolves against installed apps: exact name first, then a
single substring match, then the text as a bundle ID. An ambiguous name needs a
choice; an unresolved or uninstalled app is shown in Settings and does not
supply a preferred match. Resolution is held in memory on load and Reload;
**Save Resolved Apps** or a user save writes it. An unknown group also produces
a warning. Apply and Details report unknown groups and unresolved group members
while allowing eligible fallback windows to fill panes. Invalid group files
leave the last valid groups in use.

When the file is missing, BetterTile suggests Browser and Coding groups using
installed apps. The suggestions are active immediately; **Keep** retains one
and **Remove** removes it without bringing the suggestion back. Rename a group
in Settings to update layout references. A rename made directly in the file
does not update those references.

Export can embed copies of the App Groups a layout uses in an export-only
`appGroups` member. Import can add a missing
group or map it to an existing group; adding is selected by default when the
export contains the group. The library layout itself keeps references rather than group copies.

## Apply

Apply is available in Settings, the menu bar panel, the Layout Wheel, and a
per-layout shortcut. It works on one display's current desktop. Ignore rules,
minimized or fullscreen windows and other ineligible windows remain excluded.
It never touches windows on another desktop. Escape cancels through the final
input checkpoint before session commit, including input queued while frames
are being written. Once final validation and session commit begin, a later
Escape does not cancel that Apply. BetterTile restores the pre-Apply frames
while the same desktop still owns the transaction. Restoration stops if
ownership or a window changes, so it does not overwrite the newer state.

The plan uses these steps:

1. **Preferred windows.** Expand each group in member order, keeping the first
   occurrence of each app. Assign windows across all panes together to maximize
   preferred matches, then first choices, second choices, and so on. A previous
   assignment can break a tie only when it preserves those match and rank counts
   and fills the same panes as the fresh plan. Otherwise, distance and a stable
   window identity break remaining ties.
2. **Choose free panes.** Choose up to as many free panes as there are remaining
   windows, largest first. At an equal-area boundary, choose panes nearest the
   remaining windows, then left to right and top to bottom. Deliberately empty
   areas are not fill targets.
3. **Assign remaining windows.** The frontmost remaining window takes the
   largest chosen pane, or the nearest of equally large panes. Match the other
   windows to the remaining chosen panes by nearest position.
4. **Place extras.** In Tabbed, extras become tabs in a pane with the same app,
   then a preference for that app, then its current tab-mates, or the nearest
   pane. Tabs follow front-to-back order; the frontmost extra is selected in its
   pane. In Adaptive, extras float at their current frames by default. **Add
   extra windows as panes** inserts them up to the six-pane limit, then floats
   the rest. In Manual, extras stay untouched.
5. **Leave empty panes.** Unfilled Adaptive slots remain vacant and unfilled
   Tabbed panes stay empty.

A user-started Apply first uses windows on the target display. A window on
another visible display can be reused only when it matches a preference, is
unreserved, belongs to that display's current desktop, and is not in an
Adaptive or Tabbed pane there. The source and destination are revalidated.
Automatic Apply uses only the target display. The result pill offers **Details**
and, when there is a change to undo, **Undo**. Undo restores the previous session
and frames while the touched desktops remain visible and their sessions have
not changed. A mode or preset change, Repair Layout, or a change to pane
membership expires Undo. A later Apply that writes frames or changes a session
replaces its previous checkpoint. A repeat that reports “already arranged” and
changes nothing keeps the original Undo. A transferred window can return only
while its original desktop is visible; a session change there also expires Undo.

The local position hints cache helps match windows on later applies. It contains
normalized frames, not window IDs, titles, or app data, and is not exported.

Apply uses the layout’s pane gap on that desktop until Repair Layout or an
explicit relayout, including a gap change in Settings. Other desktops keep their
own gap.

## Keep this layout for new windows

Turn on **Keep this layout for new windows** before Apply to follow the layout.
An unsaved layout can arrange windows but cannot follow them; the result’s Details
then say “Save this layout to keep following new windows.”
When a followed pane becomes empty, a new window whose app is preferred can fill
it. The best preference wins, with pane order breaking ties. Each matching empty
pane can receive a later window, including another window of the same app.
Other arrivals follow the mode's normal rules. Following does not move an
existing window to make room.

Closing a window, quitting its app, rule exclusion, automatic float, or moving it
to another desktop can leave its followed pane empty. Divider resize and swaps
keep following. A mode or shape change, Repair Layout, applying another layout
or preset, splitting or merging, dragging a window out to float, Undo, edge
transfer, or minimizing a window ends it. The menu bar panel shows **Following
<layout>** and **Stop**. Following is held in memory and does not persist across
relaunch.

## Display bindings and Automatic Apply

A layout can bind to one display in an exact display set. **Use Current
Displays** creates the binding; **Apply when these displays connect**
enables Automatic Apply. **Also after wake** includes wake with the same set.
Bindings are local in `Display Triggers.json` and are not exported with layouts.
Deleting a layout keeps its binding unless **Also remove this layout’s display
binding** is selected. A missing layout is skipped silently on connect and shown
as **Layout missing** with **Remove** in Settings. Restoring the file lets the
binding apply on a later connection. An existing but unreadable file still
reports a failure.
A disabled binding looks like this:

```jsonc
{
  "version": 1,
  "triggers": [{
    "layoutFile": "6F1C…-UUID.json",
    "enabled": false,
    "alsoAfterWake": false,
    "displays": [
      { "uuid": "37D8…", "vendor": 1552, "model": 41010, "serial": 0,
        "builtIn": false, "name": "Studio Display",
        "frame": { "x": 0, "y": 0, "width": 2560, "height": 1440 } }
    ],
    "target": 0
  }]
}
```

A missing or extra display is a different set. If identical displays cannot be
told apart with confidence, BetterTile offers Apply instead of applying itself.

Automatic Apply waits for the display and windows to settle. A drag or held
mouse button postpones it; user input can stop it. It runs once per connection,
and does not run merely because BetterTile starts. It uses the same preferences
and window assignment, restricted to the target display's current desktop. If
there is nothing to place or the layout is already arranged, it leaves the
display alone and shows no result pill.
A fullscreen, unavailable, or unsettled target can prevent Apply. The binding
card records the last result in memory. Automatic Apply also stops if its binding
is disabled, its match is no longer exact, or its target changes during the run.
If windows have already moved, Undo remains available.
No result pill appears while the screen is locked or your user session is
inactive. If windows were left changed, the result appears once when you return.
If previous frames could not be restored, it explains Undo or Repair Layout.
