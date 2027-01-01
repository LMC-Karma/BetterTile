# Saved Layouts

A Saved Layout describes where to put windows. A pane can prefer an app or an
App Group. When you apply a layout, BetterTile brings the windows of these apps
and opens an app that is closed. If an app cannot come, another eligible window
can fill its pane. A layout that applies by itself, for example when a display
connects, uses only the windows that are already there.

Turn off Stage Manager before you use Tabbed with a layout or a workspace.
BetterTile does not change this setting for you.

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
   floating windows and the mode on empty desktops. It shows some desktops for
   a moment to check their windows and then comes back.
2. When you want that setup back, choose **Restore Setup**. BetterTile goes
   from desktop to desktop. On each one it opens missing apps, brings back the
   windows that are minimized or on another desktop, and puts everything in
   place. Each app decides which documents to reopen.
3. To replace the saved positions, choose **Save Current Setup** again.
   If BetterTile cannot reach a desktop or end Focus mode there, it tells
   you which desktop it skipped. Your earlier save for that desktop stays
   in place.
   Moving a divider or changing a default leaves the saved positions intact.
   If the new save would leave out saved windows, BetterTile
   [asks first](#before-a-save-replaces-a-fuller-setup).

You do not have to prepare anything. If you click or type, BetterTile waits and
then goes on. If a password field is active on a desktop and you do not use it,
BetterTile takes the keyboard focus from it to go on. To stop, press Escape or
choose **Cancel**. If something could not be saved or restored, BetterTile does
the rest and shows a short note at the end.

Save and Restore have their own progress screen. It appears even if you
choose **Never** for **Result pills** in General. New installations show
result pills for problems only. Your saved choice stays in effect.

When you see the full progress screen, its blurred background is an
illustration. BetterTile takes no picture of your desktop. On macOS 26 and
27 it can keep the screen still while desktops move. If BetterTile cannot
verify the [temporary layer](SECURITY_DISCLOSURES.md#save-and-restore-progress-panel),
it shows a smaller card during desktop switches. Small displays, **Reduce
Transparency**, **Increase Contrast** and turning off Liquid Glass also use
the smaller card.

- **Press Escape to stop** Save or Restore. BetterTile uncovers your
  windows before it tries to return to your desktop. Windows already
  placed and apps already opened stay in place. If macOS blocks Escape,
  choose **Cancel** in Workspaces.
- **Click the background to keep going** with your windows visible. The
  first click only uncovers the desktop. The smaller progress card lets
  clicks through.

BetterTile also uncovers the desktop when it needs your input, after two
seconds waiting for an app to open a window, or after eight seconds without
a change on the temporary layer. These limits affect only the cover. The
command continues and the background stays out of the way.

The highlighted mark shows the current desktop. BetterTile can visit a
desktop again. The icons show its apps when BetterTile knows them. A smaller
row above can show the previous desktop on the same display. Restore highlights
the app it is working on. Save checks the windows together.

The arrows turn into a checkmark only when the whole command succeeds.
**Reduce Motion** shows the symbols without motion. An incomplete restore
lists the apps with missing windows when BetterTile can identify them.
Choose **Details** to read the full result in Workspaces.

If Save or Restore cannot finish, open **Settings → Workspaces**. Look just
below the setup buttons. BetterTile lists each reason with the desktops it
affects. Dismissing a warning keeps the rest of the result visible.

If you see **Nothing was restored**, your saved setup is still there.
When an app responds again or you reconnect a missing display, choose
**Try Again**. You can leave new windows open. If a desktop was saved
empty, Restore leaves its new windows alone and continues with the
other desktops.

If macOS stops reporting the desktop list during Restore, BetterTile
checks again for a few seconds. If the list is still missing, Restore
stops. The result shows how many desktops it already restored. Your
saved setup stays available for another try.

A range such as **Display 1 — Desktops 2–5** means desktops 2 through 5 on
the first display. BetterTile lists desktops you named separately.

### Before a save replaces a fuller setup

After a restart, some apps are often still closed. If you choose
**Save Current Setup** then, the new save can hold fewer windows than the
earlier one. BetterTile asks before it writes anything. This applies to Settings,
the menu, shortcuts and the Layout Wheel.

The question lists each affected desktop with its number of saved windows, its
number of windows now, and the apps with missing windows. It marks a hidden app.
It also names the desktops and apps that BetterTile could not read.

- **Cancel** keeps the earlier save exactly as it was. Choose **Restore Setup**
  to bring the windows back.
- **Replace Saved Setup** removes the saved positions of the missing windows.
  BetterTile keeps no older copy. If the workspaces file or the desktops changed
  while the question was open, Save stops and replaces nothing.

A window that moved to another desktop is not missing. A new window on the same
desktop takes the place of a missing one, so BetterTile does not ask. It also
does not ask about an app that is off in Per-App Rules, or about a disconnected
display or a skipped desktop, which keep their earlier save. If no desktop has a
window, BetterTile asks whether to save an empty setup instead.

### If BetterTile cannot read the saved setup

BetterTile leaves an unreadable workspaces file unchanged. Save, Restore and
Forget Setup cannot replace it. The file can be damaged, or a different version
of BetterTile can have written it.

1. Open **Settings → Workspaces** and choose **Show in Finder**. The file is
   `~/Library/Application Support/BetterTile/Workspaces.json`.
2. Put back a good copy, for example from a backup. If you have none, move the
   file to another folder to keep it.
3. If BetterTile asks about edits to a desktop, finish that choice first.
   Choose **Reload**. It keeps unsaved changes for the same desktop.
   If you moved the file, you can now save a new setup.

### Ask to Restore on Launch

After you save a setup, BetterTile asks **Restore your setup?** when it
opens if **Ask to Restore on Launch** is on. The prompt shows how many
displays, desktops and windows you saved.
You can keep typing, switch desktops or use BetterTile while you decide.

- Click **Restore** to run **Restore Setup**. BetterTile opens missing apps
  and puts your windows back. Press Escape to stop the restore.
- Click **Not Now** to leave your windows in place. Your setup stays saved.

Select **Don’t ask when BetterTile opens** before either choice to stop future
offers. You can also change **Ask to Restore on Launch** in
**Settings → Workspaces**. To see the offer at
sign-in, turn on **Launch at login** in General. Waking the Mac or reopening
Settings does not repeat the offer.

### Customize one desktop

**Workspaces** shows every desktop as a small screen. After a save, each
picture shows the apps and places that **Restore Setup** brings back. Click a
picture to change that desktop. You stay on the current desktop. Choose
**Go to Desktop** to visit another desktop. **In your saved setup** lists
the saved window mode, apps and window counts. It distinguishes a desktop
saved with no windows from a desktop that has no saved setup.

The **Saved Layout** below is a separate choice. On the current desktop,
choose **Preview…** to see the diagram, the windows that may move and the
apps that may open. Choose **Cancel** to leave the windows alone or
**Apply Here** to continue. **Apply Layout** skips this preview.

| What you want | What to choose |
| --- | --- |
| Call a desktop Writing | Enter a **Desktop name**. A desktop without a name uses its number. |
| Start Writing in Adaptive and Design in Tabbed | Set **Default window mode** on each desktop. **App default** follows Window Layout. **Use Adaptive Now** shows when the current desktop uses another mode, and switches it immediately. |
| Use Two Columns on both desktops | Link the same **Saved Layout** on each desktop. **Apply Layout** arranges open windows using its mode. |
| Return to your wider editor, mail windows and other desktops | Adjust the divider and choose **Save Current Setup**. **Restore Setup** uses the captured positions and modes. The Two Columns layout stays unchanged. |

BetterTile keeps each choice at once. Before the first setup save,
these choices last until you quit. **Save Current Setup** keeps them on
this Mac.
If a link to a desktop lasts only until you quit, the page says so.
While a setup is saved, **Remove Workspace…** is unavailable for its
desktops. **Forget Setup…** removes the whole setup.
**Link to Workspace…** in the **•••** menu of a Saved Layout opens this page
with that layout. Choose **Keep** to link it.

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
  while a modal workspace dialog is open or a password field blocks the shortcut.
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
  An empty desktop works too.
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

BetterTile switches desktops with the shortcuts that macOS has for them. It
presses them for you and never changes them. **Use desktop shortcuts** in
Desktop Bar and Window Switcher settings turns this off.

- macOS has **Move left a space** and **Move right a space** on by default. If
  they are off, the message has a button that opens Keyboard Settings, and the
  steps stay on screen. Find both under **Keyboard Shortcuts › Mission Control**.
- To go straight to a distant desktop with one display, also turn on **Switch to
  Desktop 1** and the others in the same list. Without them, macOS can show the
  desktops between.
- With several displays, macOS moves the display under the pointer. Keep the
  pointer on the display that you want to switch.
- Typing, clicking or scrolling stops the switch. You can end on a desktop
  between.
- With **Use desktop shortcuts** off, BetterTile can only activate an app that
  has a window on the desktop. An empty desktop then needs macOS.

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
before confirming. The review names the apps whose windows will move and
the apps that might open, including alternatives. It distinguishes a window
that can move here from an additional window the app needs to open. It also
names windows that may move if another app cannot supply one. If Focus mode
is on, the confirmation tells you that it will end. **Apply Here** brings
those windows to this desktop and arranges them. Dashed outlines show
positions that stay empty. If no windows match,
**Apply Here** is available only when the layout can keep panes for new windows.
The confirmation tells you when it will do that.

### What Restore Setup checks

- A setup uses the display and desktop position after you relaunch.
  BetterTile links existing desktops quietly.
  While BetterTile stays open, a saved desktop keeps its place in the setup if
  you change the order in Mission Control. BetterTile does not save an identity
  for a desktop. If you change the order and then relaunch, the setup of Desktop 2
  goes to the desktop that is second now. Restore moves the windows there.
  To keep a new order, choose **Save Current Setup** before you quit.
  macOS can also change the order by itself. To prevent this, turn off
  **Automatically rearrange Spaces based on most recent use** in
  **System Settings → Desktop & Dock**.
  Restore reports a missing desktop and continues with
  available desktops. Your next save updates the connected displays.
  It keeps the names and defaults of removed desktops for reconnection.
  It keeps the whole setup for any disconnected display. An app that is then in
  both saves gets a window for each when that display is back.
  Use **Create Desktop for…** to add a missing desktop. Only explicit
  creation opens Mission Control. If you link a saved workspace to another
  desktop on the same display, the next launch uses that desktop.
- If Restore cannot start from the launch offer, a Result pill says why.
- Some apps keep windows that you closed or never saw. A setup leaves them
  out. To find out, a save or a restore can show their desktop once.
- Saving includes the open windows of each regular desktop. Minimized and
  full-screen windows, windows of hidden or excluded apps, and windows that are
  on every desktop are not part of a setup. The same is true for dialogs and small
  windows that fit no layout. If the only windows of an app are minimized ones,
  dialogs or small ones, a note names it. A note also names an app whose bundle ID
  no layout file can hold.
- If an app does not answer, Save keeps the earlier save of a desktop where that
  app had more windows. If a desktop cannot be read, it also keeps its earlier
  save. BetterTile checks again if a window moves, opens or closes
  during Save. If a desktop keeps changing, its earlier save stays
  intact. The other desktops are saved, and a note names what is missing.
- If BetterTile can’t end Focus mode on a desktop, Save and Restore name
  that desktop and skip it. Its earlier save stays intact. Restore continues
  on the other desktops and leaves hidden apps hidden. End Focus mode on the
  skipped desktop and try again to include it.
- For each saved window, Restore takes a window of the same app. It prefers one
  that is already on that desktop. Then it takes a minimized window, an extra
  window from another desktop or display, or opens a new one. It never takes a
  window that another saved desktop needs. If you click or type,
  Restore pauses and checks again before moving the window. It asks
  for no more windows than the setup has. An app can bring back more
  windows by itself.
- To bring a window from another desktop, BetterTile holds its title bar and
  presses the macOS desktop shortcut, as you would do by hand. You see the
  desktops change, and the pointer moves for a moment. This needs **Use desktop
  shortcuts** in Desktop Bar and Window Switcher settings, and the shortcuts of
  macOS.
- Extra windows stay where they are. In Tabbed, an extra tab stays with the saved tabs
  beside it, and moves only when their pane does. If a desktop was empty
  when you saved it and now has windows, Restore leaves those windows
  and the current window mode alone. The result names that desktop.
  When you save an empty desktop, only its mode needs to come back.
  If it already has that mode, an incomplete window list alone does
  not cause a warning. If the mode needs to change, BetterTile checks
  again before it warns you. It leaves the mode alone if it still
  cannot confirm the desktop is empty. You can restore again when
  the app responds. Your save stays intact.
  After a partial Restore, **Workspaces** lists each reason below the buttons
  with the desktops it affected. If BetterTile can identify the app, the result
  names it. If all its windows are on screen, Restore can still set the
  mode on other desktops it can verify. An unverified mode shows a warning
  even when **Result pills** is set to **Only problems**.
- A saved window that needs more room than its place has now does not stop the
  others. In Tabbed it goes behind the tabs of another pane if it fits there.
  Otherwise it floats, and gets a pane later when there is room. Restore goes over the
  desktops up to three times and plans each one up to four times. A window that still
  does not fit then keeps its larger size, and all of it stays on the display if there
  is room. A note names its app and says where the window is. The save does not change.
- At login, apps can bring back their own windows one at a time.
  Restore and Apply give them a moment before asking for another
  window. Restore can arrange one desktop while the app opens
  windows for the next. If an app is still starting, Restore can work
  on other apps for the same desktop first. It checks again for
  the slow app while it restores other desktops. If the app is
  ready, Restore can fill the places it skipped. If the result says
  an app was still starting, restore again once it is ready.
  If macOS stops reporting desktops while an app opens, BetterTile
  stops the command. The app can still open. Once you can switch
  desktops again, retry Restore or Apply.
  If you closed the last window of a running app, BetterTile can ask it to reopen
  the window as soon as it confirms that the app has none left.
  For apps such as Finder, BetterTile can use the app’s **New Window**
  command. The app chooses what to show in that window. If you quit
  an app after Restore asks it for a window, Restore leaves it closed.
- Restore leaves out an app that is not installed, does not answer or is off in
  Per-App Rules, and a window that its app does not let BetterTile move. The
  other windows of that desktop still get their places, and a note at the end
  names the app.
- For a setup from another Mac, an earlier version of BetterTile or a
  file changed since you saved it, BetterTile asks **Restore these desktops?**
  before it changes anything. This also applies when every app is open.
  Only the apps named in that question can receive a request for a new window.
- Save and Restore first end Focus mode on every desktop, so its minimized windows
  come back. If you disconnect a display, BetterTile follows the large window to
  its new desktop. Apply ends Focus mode on its own desktop, and on another desktop
  only if a window for the layout comes from there. When you quit BetterTile, it
  asks macOS to restore the windows that Focus mode minimized.
- If a full-screen app is in front, Restore first goes to the desktop where you
  were before. The app stays in full screen. If macOS does not leave it on one of
  several displays, that display keeps its save, and the others are restored.
- If you press Escape, Restore stops and goes back to the desktop where you
  started, or to the one where you went last. A window that was on its way comes
  along. If it cannot, the result says on which desktop it is.
- Restore visits each saved desktop that has windows, then returns to the
  desktop where you started. It uses the macOS desktop shortcuts. With several
  displays, macOS moves the display under the pointer, so BetterTile puts the
  pointer on that display and back at the end. A desktop that did not show gets a
  second try at the end. If that fails too, it is left out, and the note says why.
- Completed placements and opened apps stay in place when you stop. Restore does
  not undo them. Desktops that it did not reach keep their current windows. The
  save stays as it was, so you can choose **Restore Setup** again to do the rest.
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

**Settings → Saved Layouts** shows each layout as a small screen with its own
**Apply** button. With more than one screen, choose the screen in **On:** first.
Click a picture to open its layout. A card counts panes, so several tabs
in one pane count once. Manual layouts and layouts with floating windows
show the number of windows instead. Choose **Edit Layout** to change it.
Use the canvas to change the shape. Select a pane to choose which apps can
fill it. Apply tries your preferences in order. Drag an app or group to
change its place in the list. Each pane can have up to 16 preferences.
At the limit, remove one before adding another. Leave the list empty to
accept any eligible window.

The preview's **When applied on** lines show the current plan. The available
windows can change before Apply. Afterward, **Last apply on** shows the result.
**Choose Window** lets you pick a specific window for a pane. When
BetterTile looks on other displays, you can choose among the eligible
windows there. Apply moves only the window you choose for that pane.
The choice lasts for one Apply. If you close, hide or minimize the
chosen window while Apply waits for another app, Apply stops. Windows
it already brought here stay here. Choose another window to try again.
If the chosen window refuses to move, Apply leaves its place empty
and arranges the other windows it can.

**Save Current Layout** captures eligible windows on the selected screen's
current desktop as a new layout. The desktop needs at least one window. Focus
mode ends first, so its minimized windows are in the layout too. An Apply
that starts while they return waits for the capture. If Adaptive has no pane
yet, the layout saves the windows where they are, as a Manual layout. A window
partly outside the display is saved inside it, with its size. A window
completely outside, without a bundle ID that a layout file can hold, or not ready
is left out, and the result names it. It records the mode, shape, relative positions,
tab order and floating windows. It does not save window titles, documents,
display or desktop identities, or window identities. **Update from Current
Desktop** updates the selected layout's shape and sizes. It matches new panes to
the nearest old panes, using each old pane once, and keeps their preferences. An
unmatched pane gets its current app as its preference. The name and display
binding stay with the layout. If Update changes an Adaptive layout to another
mode, **Add extra windows as panes** is turned off. On a Manual desktop, Update
saves the windows where they are. One Adaptive window that fills the desktop
counts as one pane. Update stops if the desktop has no windows, or if the windows
of an Adaptive or Tabbed desktop are not in panes yet.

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
`keepForNewWindows` defaults to false. Manual mode preserves this choice in
the file but uses it only if you change back to a layout with panes.
BetterTile writes its own header comments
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
Desktop Bar drawer, and a per-layout shortcut. It works on one display's current desktop.

When you choose **Apply**, BetterTile looks for a window for each pane.

- It uses a window of the app that is already on this desktop. It brings back a
  minimized window and shows a hidden app.
- Otherwise it brings a window of the app from another desktop or display.
  That window leaves its old position. If you saved that position in
  Workspaces, **Restore Setup** can put it back.
- Otherwise it opens the app, or asks a running app for one new window. Each app
  decides which documents to open.
- When a pane prefers several apps, BetterTile tries to use the windows
  you already have. It considers all panes together. If the only Notes
  window fills a Notes pane, a second pane that accepts Notes or Calendar
  can open Calendar before asking Notes for another window.
  If an app does not provide a
  window, BetterTile tries the remaining choices, including other apps in
  an App Group. If another pane needs the same app, BetterTile can ask
  for one more window. The Desktop Bar shows the expected apps and possible
  alternatives before you choose **Apply Here**. The list can include
  an open app if another pane or tab may need a new window from it.
  For example, one pane needs Mail. Your Mail window might already be
  here, in the Dock or on another display. **Brings Mail to this desktop**
  means BetterTile can move that window here. If a second pane lists
  Notes and Mail and Notes has no window, Apply can ask Mail for another
  one. The confirmation says when it may do this. If the first Mail
  window closes, this extra request cannot restart Mail or replace it.
  If an app is hidden or macOS does not say which app owns a window,
  the confirmation says when BetterTile may need to open one.
  If a window closes after you confirm, Apply can use another window
  already here. It can bring a window from elsewhere only for an app
  the confirmation named.
  A long list of apps that do not respond can take time.

You may see desktops change and the pointer move, as described for
[Restore Setup](#what-restore-setup-checks). If you click or type,
BetterTile pauses. While an app starts, the progress message names it.
Apply can work on the other apps first. If macOS does not confirm a
launch, Apply continues. The app may still open later.
If the app supplies the window on its own, Apply uses that window.
When another preferred app supplies a window during the wait, Apply
checks whether it can fill a pane before asking for a new window.
It also checks other desktops and displays. Extra windows that appear
at login do not stop Apply from waiting for the apps it still needs.
Turning the app off in Per-App Rules stops pending requests. A request
the app already received can still open a window.

BetterTile skips an app if it is missing, does not respond or is off in
Per-App Rules. It also skips full-screen windows and small fixed-size
windows such as dialogs. If none of the preferred apps can provide a
window, another window can fill that pane. A short note explains why.

If a full-screen app is in front, Apply first goes to the desktop where you were
before. With one display, Apply needs no focused window. With several displays,
the other ones show your last desktop there again at the end. If a full-screen app is in
front on another display, Apply leaves that display alone. The windows behind the
app stay there, and the result names them.

If you choose a layout during a desktop switch, BetterTile waits for
the destination desktop. You can choose the same layout again for the
next desktop while the first Apply is still running. Choosing it twice
for the same desktop runs it once.

A key press or an empty desktop can cause
a short wait. If macOS cannot confirm the desktop, BetterTile stops
before opening apps, moving windows or changing your save. If you use
both shortcuts and swipes, let the switch finish before choosing a layout.
macOS can skip an intermediate desktop.

Apply finishes on the desktop you chose. If you switch desktops during
**Save Current Layout**, BetterTile tries to return you to the desktop
you switched to.

While a save, restore or Apply runs, you can choose what happens next.
Use a menu, a shortcut or the Layout Wheel. Settings also lets you
choose **Apply** during a setup save or restore.

- You can queue **Apply**, **Undo Apply** or **Save Current Layout**.
  During Apply you can also queue **Save Current Setup** or **Restore Setup**.
  **Undo Apply** during Apply undoes the Apply in progress.
- The notice shows which command will run next. BetterTile keeps only
  your last choice. Press Escape to cancel it.
- A waiting layout command remembers the desktop you chose. If the
  layout file changes before Apply starts, BetterTile stops and tells you.
- Save Current Setup and Restore Setup wait up to ten seconds for you to
  close Window Switcher. If you close it with Escape, the command stops.

If you press Escape while **Save Current Layout** or **Update from Current
Desktop** waits for Focus mode to bring windows back, BetterTile cancels the
capture. It leaves your layout files unchanged.

If the layout finds no windows to arrange, the desktop keeps its mode and you
can still undo the previous Apply. With **Keep this layout for new windows** on,
BetterTile sets up the empty panes and says it’s waiting for new windows.
If a window is too large for its pane, Apply still sets the mode and leaves
the window floating. The result names the app. **Undo Apply** restores the
previous mode and position.

A layout that applies by itself does none of this. It never visits a desktop,
opens an app or brings back a window that you minimized. It ends Focus mode on its
own desktop, so the windows that Focus mode minimized come back. If the layout
gets only some of its windows, the result says how many are missing.

Escape stops an Apply. If it was on another desktop, it goes back to yours.
Windows that already came stay there, a window that was on its way comes along,
and the layout is not applied. If you stop Undo on the way to its desktop,
it goes back too. An Undo that changes nothing returns you to your desktop
and leaves Focus mode on there.

You can press Escape while BetterTile is placing windows. BetterTile checks
once more for Escape just before it saves the new arrangement. After that,
use **Undo Apply**. If you stop Apply in time, BetterTile puts the windows
back in their previous positions. A window already brought from another
desktop stays here. BetterTile gives an app a moment to answer even if
the app reports the size and position separately. If you move a window or change the layout yourself,
BetterTile stops so it can keep your change. This includes an Adaptive
window that already fit its pane when you chose Apply. If an app changes
its size again after BetterTile confirmed it, Apply can stop for the same
reason. Wait for the window to settle before trying again.

Apply finishes the layout even when one window cannot take its place:

- **A window that does not fit.** The other windows keep their panes. The larger
  window floats inside the display, at its pane. When several windows are too
  large together, the smallest ones keep their panes. A window with one fixed
  size also floats next to an Adaptive layout.
- **An app that keeps its own size.** Some apps show their smallest size only
  when they are resized. Apply learns that size and plans again, so the other
  panes make room. In Tabbed, this also works when the app shifts its window
  left or up to keep it on the display. An app that still keeps another size
  stays at its pane. In a Manual or Tabbed layout, it moves if it reaches
  past the edge of the display.
- **A window that does not move.** It stays where it is, and the other windows
  take their panes.
- **A window or desktop that is still moving.** Apply waits up to three seconds
  for the desktop, and tries up to three times. Each try that shows a new size
  limit of an app allows one more, up to six in total. A window drag, a newer
  window command on this display, Escape, or a change to another desktop
  ends the tries. If you snap a window on this display while Apply waits
  for an app to open, it keeps your snap. If you move a window that
  already fits its pane, a retry for another window leaves your move alone.
  An app that already received a request can still open. You can choose the
  same layout again right away.
  If you leave while Apply still brings windows, it goes back to its desktop.
- **A paused layout.** Apply replaces it and ends the pause.
- **A second Apply or Save Current Layout.** From the menu bar panel, the Layout
  Wheel, the Command Center, the Desktop Bar or a shortcut, it starts when the
  running Apply ends. The newest request wins, and Escape drops it too. Settings
  turns its buttons off until the Apply ends.

The result names each window that did not get its place and says what BetterTile
did, for example “Discord is larger than its pane, so it floats.” If no pane got a
window, the result is a warning and names the apps.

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
   pane. The tabs of the layout keep their saved order. The extras follow in the
   order that they have, and new ones come last. If an extra is in front of all windows,
   and was on this desktop before Apply brought other windows, it stays in front
   if the panes still fit. Otherwise the selected tab of the layout comes to
   the front. If that tab has to float, the pane shows its first remaining
   saved tab before any extra. Applying the same layout again keeps that order.
   The keyboard focus moves to the selected tab if it was in another tab of
   that pane, unless a connected display started the layout. In Adaptive,
   extras float at their current frames by default. **Add extra windows as
   panes** inserts them up to the six-pane limit, then floats the rest.
   In Manual, extras stay untouched.
5. **Leave empty panes.** Unfilled Adaptive slots remain vacant and unfilled
   Tabbed panes stay empty.

These steps use the windows that are here after BetterTile brought the missing
ones. A window on another visible display that is not in a pane there can also
move straight into its pane. It must match a preference, be unreserved and belong
to that display's current desktop. The source and destination are revalidated.
Automatic Apply uses only the target display. The result pill offers **Details**
and, when there is a change to undo, **Undo**. Undo restores the previous session
and frames. This includes the frames from before Tabbed and the windows that float
only until there is room for them. If another desktop shows, BetterTile first goes
back to the one of the Apply. Undo needs the same windows and desktop
sessions. If a window is replaced, BetterTile stops trying and removes
the affected Undo. A mode or preset change, Repair Layout, or a change to pane
membership expires Undo. A later Apply that leaves a window in another place or
changes a session replaces its previous checkpoint. Any other repeat keeps the
original Undo.

If you move a window that already fits its pane and Apply stops, Undo can
return the other windows without reversing your move. If Apply moved a
window directly from another display, Undo can return it to its original
desktop even after a switch. Changing
the layout mode or pane membership on that desktop expires Undo too.
On an Adaptive desktop, a window you floated stays floating when it
returns. If it was the only window, it keeps the size you gave it.
If the app returns the window late, BetterTile can recognize it while
Undo Apply is still available for that layout.

If one app ignores the move back, you can choose **Undo Apply** again.
BetterTile skips any window already back in its place on the other
display. If you rearrange that window on its original desktop before
trying again, BetterTile names the app and stops to preserve your change.

Apps that Apply opened stay open. Windows it brought here from another desktop
stay here after Undo. Undo sends a window back to another display only when
Apply moved it straight from there. When Apply also has to bring or open other
windows, it can bring that window along, and then it stays here too. The result
of Undo names the windows that stay. If the windows already fit the layout when
they arrive, there may be no change in position to undo.

The local position hints cache helps match windows on later applies. It contains
normalized frames, not window IDs, titles, or app data, and is not exported.

Apply uses the layout’s pane gap on that desktop until Repair Layout or an
explicit relayout, including a gap change in Settings. Other desktops keep their
own gap.

## Keep this layout for new windows

Adaptive and Tabbed layouts can keep panes for new windows. Turn on **Keep
this layout for new windows** before Apply. The switch appears only when the
layout has a pane to fill. Manual layouts save window positions instead.
An unsaved layout can arrange windows but cannot follow them. The result’s Details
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

A layout can bind to one display in an exact display set. Open **Automatic
Apply** below the layout in Settings. **Use Current Displays** creates the
binding; **Apply when these displays connect** enables Automatic Apply.
**Also after wake** includes wake with the same set.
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
there is nothing to place or the layout is already arranged, it moves no
window and shows no result pill. Focus mode has ended by then.
A fullscreen, unavailable, or unsettled target can prevent Apply. The binding
card records the last result in memory. Automatic Apply also stops if its binding
is disabled, its match is no longer exact, or its target changes during the run.
If windows have already moved, Undo remains available while BetterTile
can still identify those windows and their desktop sessions.
No result pill appears while the screen is locked or your user session is
inactive. If windows were left changed, the result appears once when you return.
If previous frames could not be restored, it says that some windows stayed
where the layout put them. It offers Undo only if the change can still
be undone.
