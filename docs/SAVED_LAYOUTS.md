# Saved Layouts

A Saved Layout describes where to put open windows. A pane can prefer an app
or an App Group. If the preferred app is missing, another eligible window
can fill that pane. Applying a layout never opens an app.

## Turn Saved Layouts on or off

Saved Layouts is on by default. To turn it off, open **Settings → Features**.
BetterTile then stops watching the library, stops display bindings, and stops
layout shortcuts. It stops a layout that is being applied and stops keeping a
layout for new windows. Open windows stay where they are.

Your layouts, App Groups, display bindings, shortcuts and wheel slots stay
saved. They all work again when you turn Saved Layouts on. Until then, commands
that need it are dimmed and say "Saved Layouts is off." The Saved Layouts
section of the menu bar panel is hidden. Turning it on does not apply a layout
to displays that are already connected. The last result in each binding card is
held in memory, so it clears.

Desktop Workspaces is a separate feature. **Save Current Setup** and
**Restore Setup** still work, and a workspace keeps its link to a layout.

## Desktop Workspaces

**Save Current Setup** and **Restore Setup** cover all displays.
Open **Settings → Workspaces** or the **Desktop Workspaces** menu.
You can save without naming a desktop, choosing a mode or making a layout.

1. Arrange your windows. Choose **Save Current Setup** once. BetterTile
   saves the apps, positions and mode on each regular desktop, including
   the mode on empty desktops. It can briefly visit a desktop to verify
   windows there. A failed save keeps the previous setup.
2. When you want that setup back, choose **Restore Setup**. One click
   starts all available desktops. BetterTile reopens missing apps and
   waits for their windows. You choose between similar windows. Each app
   decides which documents to reopen.
3. To replace the saved positions, choose **Save Current Setup** again.
   Moving a divider or changing a default leaves the saved positions intact.

### Restore on Launch

In **Settings → Workspaces**, choose **Restore on Launch** after you
save a setup. BetterTile keeps one setup on this Mac. Quitting leaves
that save intact. You can still choose **Restore Setup** at any time.

- **Off** leaves your windows in place. This is the default.
- **Ask to Restore** shows the counts of saved displays, desktops and
  windows. Choose **Restore** or **Not Now**.
- **Restore Last** starts restoring the last **Save Current Setup** when
  you open BetterTile. Choose **Turn On Restore Last** to confirm. It can
  visit desktops and arrange open windows without an initial prompt.
  Saving again replaces the setup it uses. If another action changes
  the saved positions or modes, Workspaces tells you why Restore Last
  turned off. Check the new setup before turning it on again.

Both choices work at sign-in if you turn on **Launch at login** in General.
BetterTile waits up to six seconds for windows and desktops to settle.
If the wait expires, check the status and use **Restore Setup** when
you are ready. Starting work during that wait skips the restore.
Waking this Mac or reopening Settings does not repeat it. Both choices
ask before opening missing apps or reopening a window.
If a restore stops partway through, BetterTile asks before starting
again. Choosing **Not Now** keeps that safeguard. A completed restore
or a new **Save Current Setup** clears it.

### Customize one desktop

Select a display and a desktop card in **Workspaces**. Selecting a card
keeps you on the current desktop. A saved card shows a diagram of the saved
positions. Choose **Go to Desktop** to visit another desktop.

| What you want | What to choose |
| --- | --- |
| Call a desktop Writing | Enter a **Workspace name**. Unnamed desktops can use their number. |
| Start Writing in Adaptive and Design in Tabbed | Set **Default window mode** on each desktop. **App default** follows Window Layout. **Use Adaptive Now** switches the current desktop immediately. |
| Use Two Columns on both desktops | Link the same **Saved Layout** on each desktop. **Apply Layout** arranges open windows using its mode. |
| Return to your wider editor, mail windows and other desktops | Adjust the divider and choose **Save Current Setup**. **Restore Setup** uses the captured positions and modes. The Two Columns layout stays unchanged. |

**Done** updates the selected workspace. Before the first setup save,
these changes last until you quit. **Save Current Setup** includes pending
edits and keeps them on this Mac. **Revert** discards unsaved edits.
If a link to a desktop lasts only until you quit, the page says so.
While a setup is saved, **Remove Workspace…** is unavailable for its
desktops. **Forget Setup…** removes the whole setup.
**Link to Workspace…** in Saved Layouts opens the same editor.

### Switch windows and desktops

Each of these has a switch in **Settings → Features** too. It is the same
switch as on the feature's own page.

Open **Settings**. Under **Switching & Dock**, choose **Window Previews**,
**Window Switcher** or **Desktop Bar**. The menu bar shortcuts in
**Desktop Workspaces → Switching & Dock** open the same pages. Changes
to these three pages take effect immediately. **Reset to Default** at the
end of a page restores that page. It keeps your shortcut, window picture
choices and workspaces.

- **Window Previews**. Turn on **Show windows on hover**. It works
  even when Desktop Bar is off. Choose **Side by Side** or **Stacked** for the
  windows of one Dock app. Use **Picture size** to adjust the previews.
  The header names the app. **Regular** shows a title and desktop below
  each picture. **Compact** keeps the desktop on the picture. Windows without
  a picture keep their icons and titles. These choices affect Dock previews only.
  Use app icons and titles, or choose **Enable Window Previews…** for
  still pictures. macOS asks for Screen Recording access. Check its status
  beside Accessibility in **Settings → General**. Click the status to open
  **Window Previews**. Permission alone does not turn on pictures.
  BetterTile keeps pictures in memory only while you switch or browse.
  **Turn Off Previews** clears them. If macOS asks you to reopen BetterTile, you can finish Setup
  first. Previews start when access takes effect. Choose **Use Icons Only** to
  cancel the request. You can manage the macOS permission in System Settings.
- **Window Switcher**. Choose Option-Tab to keep the macOS Command-Tab
  shortcut. Choose Command-Tab to replace the macOS app switcher.
  Minimized, hidden and full-screen windows are under **•••**, not in the
  Tab order. If another BetterTile shortcut uses the same keys, the page
  shows **Shortcut paused** and the reason. The switcher returns when you
  change that shortcut. Option-Tab does nothing while Secure Input is on,
  for example in a password field.
  Tap once to switch back. Each Tab selects one window, including other
  windows of the same app. Hold Command or Option to browse. A second Tab
  opens the picker immediately. Add Shift to go back. Move the pointer to highlight a
  window. Release the key to switch to the highlighted window.
  Grid is the starting view. Choose **List** for a vertical list of titles
  and small previews. The switcher opens on the display under the pointer.
  Use **Show on** to choose the active window's display or the main display.
  Both views start with a
  window selected. Type or click the magnifier to open a search field above
  the results. Search by app, title or workspace, even while holding the
  shortcut. Search stays open when you release the key.
  Press Return to switch or Escape to cancel. **Off** returns the shortcut to macOS.
  If the desktop is changing when you press Command-Tab, the switcher opens
  when it settles. If that takes more than 2 seconds, BetterTile shows a
  message and macOS handles Command-Tab until then. macOS also handles it
  while you hold a window by its title bar, and
  while a workspace dialog is open or a password field blocks the shortcut.
  You can also open **Desktop Workspaces → Window Switcher…** directly. After
  you turn Window Switcher off, this item is dimmed and says "Window Switcher is off."
  **Switcher size** changes both Grid and List. The switcher always shows
  app names and icons. In Grid they sit below each picture.
- **Desktop Bar**. Turn on **Show Desktop Bar**. You can start without
  workspaces or Saved Layouts. Choose Numbers, Miniatures or Buttons.
  **Left of Dock** and **Right of Dock** follow the Dock. The bar uses the
  other end when only that one has room. Turn off **Match Dock size** to choose
  Small, Medium or Large. For **Left Edge** and **Right Edge**, choose the
  main display or the display under the pointer. Point at the middle of
  that edge to reveal the bar, or turn on **Stay visible**.
  Turn on **Show chevron** to fold the bar. The handle shows the current
  desktop number when available. Click the chevron again to expand it.
  BetterTile remembers the fold. When a second row fills up, choose
  **Pages** to move a page at a time or **Scroll** to move gradually.
  Use the arrows or scroll over the desktops. If only one drawer button
  fits, click it for List or Control-click for Grid.
  Choose Clear or Regular for glass, or Solid for an opaque background.
  This choice also applies to Dock previews. Your accessibility settings
  take priority. Hover over a desktop to see its windows. Click to visit it.
  BetterTile can visit only a desktop with an open window. It cannot
  switch to an empty desktop.
  Miniatures show the desktop number and window positions. They work
  without Screen Recording. Full-screen apps do not get a desktop number.
  Hover over a Dock app to see its windows. Click one to focus it. A
  minimized window has a **Restore & Focus** card. BetterTile waits for
  the window to finish opening before bringing it forward. Scroll
  or use the arrows for more windows. **List** and **Grid** open the same
  drawer. Use **Windows** to focus a window, **Desktops** to visit or
  manage a desktop, **Layouts** to apply a Saved Layout to the current
  desktop and **Modes** to change its window mode. Switch views to keep your place. Each section keeps its own
  query until you close search. Click **+** in the Desktops grid to
  review a new desktop before creating it.

Choose **Preview Size** to try a sample at its actual size. **Try Desktop
Bar** shows an interactive sample. Try 3, 7 or 18 sample desktops.
These examples use invented windows. They never switch desktops or
change another app.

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
A failed switch leaves a status message. BetterTile never opens the Mission
Control overview to switch windows.

BetterTile reaches another desktop by activating an app that has a window
there. This has two limits:

- An empty desktop has no app to activate. Use the macOS desktop shortcut or
  a trackpad gesture.
- An app with windows on several desktops can fail to bring the one you
  chose. BetterTile then says that it could not verify the switch. Go to that
  desktop with macOS.

In the switcher and Dock previews, hover over a window to see **×** (close)
and **−** (minimize). Small pictures show them in the top left. Larger
ones keep them at the trailing edge. The buttons act on one window, even on another
desktop when BetterTile can verify it. Close leaves any save prompt to the app.
In the switcher, release Option to finish the action. In a Dock preview,
release Option before clicking. The buttons are unavailable for hidden tabs,
full-screen windows and windows BetterTile cannot verify.

Right-click a window, or hover over it and click its **•••**, for more actions.
You can switch to the window, move or resize it, minimize it, close it, and hide
or quit its app. Finder has no Quit. **Move & Resize** needs a window that is on
screen now, and an app that BetterTile does not ignore. Escape closes the menu
and leaves the switcher or preview open. While you hold Option in the switcher,
Escape closes both.

Open **•••** at the top of the switcher or a Dock preview for windows that are
minimized, hidden or in full screen, and for view options such as grid, list and
size. **Restore & Focus** brings back the named window and brings it forward. If
the window is on another desktop, BetterTile visits it and checks
the window again before restoring it. **Show** unhides the whole app.
Selecting a verified full-screen window can focus it on its own Space.
These actions stay out of quick switching. Hovering never restores a window.

Choose the list or grid button beside the Dock for windows, workspaces and
Saved Layouts. Click the magnifying glass to search those sections.
Use the arrow keys and Return to focus a window. Click a desktop or
layout to select it. Escape closes search. Long lists have shortcuts
to each section. When space is tight,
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

### What Restore Setup checks

- A setup uses the display and desktop position after you relaunch.
  BetterTile links existing desktops quietly.
  Restore reports a missing desktop and continues with
  available desktops. Your next save updates the connected displays.
  It keeps the names and defaults of removed desktops for reconnection.
  It keeps the whole setup for any disconnected display.
  Use **Create Desktop for…** to add a missing desktop. Only explicit
  creation opens Mission Control. If you link a saved workspace to another
  desktop on the same display, the next launch uses that desktop.
- If **Restore Last** cannot start, a Result pill says why.
- Saving includes eligible windows that BetterTile can identify on one
  regular desktop. Hidden, minimized, full-screen and excluded windows
  can be unavailable. If a window is shared or unverified, the save can
  stop. A new window on a saved empty desktop stays in place. If BetterTile
  names an app with an open dialog, finish or cancel the dialog in that
  app and try again. If a save must visit other desktops, start from a
  desktop with a window. A failed save leaves the previous setup intact.
- Restore opens a missing app once. If the app is still running with no
  windows, BetterTile can ask that same copy to reopen in the background.
  The app chooses what to open. If several windows of one app are missing
  across connected displays, open them on their saved desktops first. A hidden or
  minimized window can prevent reopening. Earlier or changed saves
  require review.
- If BetterTile finds a conflict such as an extra window before starting
  a display, it reports that display and continues with the others.
  Cancelling or losing track of a move stops the whole restore.
- Restore visits each saved desktop that has windows, then returns to the
  desktop where you started. Each of these desktops needs an open window
  that BetterTile can reach. Restore cannot switch to an empty desktop, not
  even to open a missing app there. It stops and asks you to switch
  yourself. Go to that desktop and choose **Restore Setup** again, or open
  the missing app there first. If you start on an empty desktop, Restore
  stays on the last desktop it restored, tells you, and continues with the
  other displays. Restore never moves the pointer.
- Before opening an app on an already visible desktop, Restore checks
  which display has focus. If it asks, click a window on the indicated
  display or open the missing app there, then choose **Restore Setup**.
- Restore cannot move a window to another desktop. If a saved window is now
  on a different desktop, Restore names the app and asks you to open the
  window on its saved desktop. Move it there with macOS, then restore again.
- Click **Cancel** to stop. A new click, scroll or keystroke can stop the
  next step. Completed placements and reopened apps stay in place.
  BetterTile reports partial progress and keeps the save.
- **Forget Setup…** removes the setup, names, defaults and links from this
  Mac after confirmation. Your apps, windows, macOS desktops and Saved
  Layout files stay in place. The save contains no window titles or pictures.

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
   Choose **Use This Desktop for…** or **Create Desktop for…**. Arrange
   the windows, then choose **Save Current Setup** to keep them on this Mac.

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
guide, so these stay valid. CI skips these tests when a pull request changes only
documentation. After you change an example, run
`swift test --filter 'documentedExamplesPassSharedValidator|theDocumentedTriggerExampleDecodes'`.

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

Apply is available in Settings, the menu bar panel, the Layout Wheel, the
Desktop Bar drawer, and a per-layout shortcut. It works on one display's current desktop. Ignore rules,
minimized or fullscreen windows and other ineligible windows remain excluded.
It never touches a window on a desktop that is not on screen. An Apply that you
start can use a matching window from another visible display. Escape cancels through the final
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
