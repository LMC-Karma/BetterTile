# Security and privacy disclosures

This document records how BetterTile handles permissions, private data,
network requests, dependencies, and distribution, feature by feature. The
project rules and the reporting process are in [SECURITY.md](../SECURITY.md).
A change that affects one of these areas updates the matching section here
before release. The [API reference](API_REFERENCE.md) maps these features
to the public and private interfaces they use.

## Contents

- [Configuration load failure](#configuration-load-failure)
- [Command settings on this Mac](#command-settings-on-this-mac)
- [Desktop Workspaces](#desktop-workspaces)
- [Window motion and focus](#window-motion-and-focus)
- [Debug arrival diagnostics](#debug-arrival-diagnostics)
- [Save and Restore progress panel](#save-and-restore-progress-panel)
- [Private window observations](#private-window-observations)
- [Undocumented inputs to public calls](#undocumented-inputs-to-public-calls)
- [Network disclosure](#network-disclosure)
- [Permissions and dependencies](#permissions-and-dependencies)
- [Build-time Metal Toolchain](#build-time-metal-toolchain)
- [CI build cache](#ci-build-cache)
- [CI runner recovery](#ci-runner-recovery)
- [Saved Layout files](#saved-layout-files)
- [App icon customization](#app-icon-customization)
- [Distribution](#distribution)

## Configuration load failure

If an existing configuration cannot be read, decoded, or validated, BetterTile
preserves the file and blocks all configuration saves for that session. Settings
explains the failure. Changes still apply for the session. To resume saving,
restore a valid configuration file, then quit and reopen BetterTile. Only a
confirmed missing file permits defaults with normal saving. The Layout Wheel and
the menu bar panel then come back from `Command Settings.json`, if that file can
be read. BetterTile creates no recovery copy and does not automatically retry a
failed load.

## Command settings on this Mac

`Command Settings.json` sits beside `configuration.json`. BetterTile creates it
at the first save. It holds the Layout Wheel presets (names and slots),
the active preset, command shortcuts (virtual key code, modifiers and key label),
the commands of the menu bar panel, and a copy of the wheel and panel parts of
`configuration.json`. A slot can hold the file name of a Saved Layout, a desktop
number or the random ID of a workspace. The file holds no window titles, apps,
frames or display identity. Nothing is uploaded.

The benefit is commands and presets that an older BetterTile cannot remove when
it rewrites `configuration.json`. Older versions ignore the file.

Reads reject links, nonregular files, files over 256 KiB, unsupported versions
and invalid contents. BetterTile then keeps the file, explains the problem in
Settings and writes nothing to it in that session. Every save of the settings
compares the last-read bytes, and coordinated writes replace the file atomically.
If the file changed outside BetterTile or cannot be written, BetterTile keeps it,
explains the problem in Settings and saves the other settings. `configuration.json`
then keeps the wheel and panel that it already holds, so that the next launch
mixes no presets and loses no edit of an older version. BetterTile tries again at
the next save and when it quits. If the file was deleted while BetterTile runs, the next
save writes it again.

A desktop command from the Layout Wheel or a shortcut waits until no key is down,
also after its visit was interrupted. It reads only the current key and mouse
button state through public AppKit and Quartz calls, for at most two seconds. It
records no input and needs no new permission. Command shortcuts use the existing
Carbon hot keys.

## Desktop Workspaces

Settings remembers the selected window, display, Space and bounds in
memory to avoid covering that window during automatic work. A temporary
AppKit global mouse-down monitor cancels the choice on a click in another
app on the same desktop. It reads no event fields. Closing, minimizing,
hiding or deselecting Settings removes the monitor. Shutdown also removes
it. A click while Settings is still key or an app activation just before
a desktop change can suspend the choice for up to 350 milliseconds.
During the change and for one second after a return, macOS can activate
a regular app without a user choice. To distinguish a keyboard selection,
Settings checks whether Command or Option is held and the age of the last
key down since the switch. It uses public AppKit and Quartz calls. It
yields when Secure Input is active. It reads no key codes, typed text or
event contents for this check. The switch time and choice stay in memory.
BetterTile saves no app identity or input history for this check.

After a placement, BetterTile compares the front window number at the
overlap with the Settings window number. A desktop can finish ordering
windows after the list of windows has settled. On return, BetterTile
can recheck the same window, display and desktop after 150 and 450
milliseconds. It uses AppKit to check the front window number at the
center of Settings and inside its four corners. This catches tiled windows
with a gap at the center. It reads no titles or pixels for these checks.
No additional permission, saved history or network access is required.

Debug timing events for placement and switching use fixed names and
elapsed times. Command-Tab uses the event timestamp. Option-Tab estimates
release using the age of the most recent modifier change. These timings
contain no typed text, app names, window IDs or images.

The Save and Restore notice can show the desktop number, workspace name,
queued layout, app names and icons. Anyone looking at the display can see
them. Save uses the apps in the current observation or draft. Restore uses
the saved app identifiers for the desktop and can highlight the app it is
working on. The panel can also show one smaller row from the preceding
desktop on the same display. It requests the app icons from macOS through
`NSWorkspace`. A missing icon gets a placeholder. This lookup does not
launch an app. BetterTile discards the rows when the notice closes.

The setup screen appears under every **Result pills** setting. Like
result pills, it can appear in screen recordings. A blurred
illustration can cover the display. BetterTile draws
the shapes once in memory. It never samples the desktop, Dock, wallpaper
or open windows to make this image. It leaves the macOS animation and
accessibility settings unchanged. The first click reveals the windows
without clicking a hidden control. The smaller progress notice passes
clicks through. BetterTile uses it during a desktop switch unless the
[temporary layer](#save-and-restore-progress-panel) can hold the cover
in place. A wait for user input, two seconds waiting for an app to open a
window or eight seconds of unchanged progress on that layer uncovers the
desktop for the rest of the command. BetterTile hides progress for its
own questions.

An incomplete result can show missed app names and icons from the last
restore attempt. **Details** opens Workspaces. The overlay adds no stored
history. The artwork and result use no screen capture, window titles,
new permission or network request.

Workspaces shows the saved desktop's mode, app names and window counts.
It resolves names locally from saved bundle identifiers. **Preview…** on
the linked Saved Layout uses the same local window plan and confirmation
as the Desktop Bar. It can show window names in that plan. Opening this
preview does not launch an app or move a window. **Apply Here** checks
the desktop, layout and plan again. The separate **Apply Layout** action
still applies the linked layout directly. These displays add no stored data.
The setup notice, Result pill and Workspaces page tests use fake windows to
check app selection, waiting, cancellation and a changed desktop.

Window Switcher and Desktop Bar use Accessibility to identify eligible
windows. Both lists include verified windows on other desktops by default.
Turn off **Include windows on other desktops** in Window Switcher to limit
both lists. The Desktop Bar and **Show windows on hover** work independently.
Turn off both to stop watching the Dock. An upgrade preserves the previous
effective hover choice. A preview can show titles and window content to
people nearby. The bar can sit beside the Dock or on one screen edge.
The edge bar uses the public display bounds and clears a revealed Dock.
It adds no Dock plug-in.

BetterTile reads the Dock list bounds and the frame of a magnified tile.
It reads a tile URL only to identify a hovered app. Geometry-only samples
need no URL. The numbered controls and miniature diagrams use the existing
desktop order, window positions and app icons. They need no capture access.
Desktop hover cards discard window identities when dismissed. When the
pointer stops, a temporary listener wakes geometry sampling on movement or
dragging. It reads no event fields. A short display-link burst follows
the Dock's position. The bar needs no new permission or window images
for this motion. It removes both local and global listeners
on wake, dismissal or shutdown. A clicked drawer observes mouse-downs to
dismiss on an outside click. The clicked drawer and Window Switcher listen
for pointer movement while open. They check the current pointer position
against their visible shapes so another app can receive a click in a
transparent corner or below the search field. The listeners read no keys,
record no pointer history and stop when the panel closes. The open drawer
keeps a separate query for each section in memory. Closing search or the
drawer discards them. A click on an overflow arrow can give the bar
keyboard focus for navigation. Only the visible bar receives these
keys, drags and wheel events. Hover alone never takes keyboard focus.

Window Switcher and Dock previews offer Close and Minimize for one verified
window. Moving the pointer changes the switcher highlight. Only an explicit
button action can close or minimize a window. Close uses the same Accessibility
close button as Tabbed. Minimize sets the window's minimized attribute.
Neither action sends a keyboard shortcut, activates an app or requests a
desktop change. The app can still bring a save prompt forward. BetterTile
dismisses its panel and never answers the prompt or retries a late press.
The switcher defers Option-click until release and cancels it on dismissal
or another action. A passive Dock preview ignores Option-click.

Applications can omit windows on other desktops from their window list.
BetterTile keeps an Accessibility reference with each exact in-memory
window identity for as long as that identity is known. It discards the
reference on window removal, process replacement or cache reset. If a
window number or reference changes after a card appears, BetterTile
rejects Close and Minimize for that card. The action uses the original
reference only for that request. A read of an omitted window cannot
teach the layout engine a new size or supply a layout target.
To act on a different desktop, the same running application, window number,
Accessibility identity, offscreen status and single desktop must still
match. Missing or changed evidence cancels the action. The original
foreground application must still be active. Hidden tabs, hidden apps,
minimized windows and full-screen windows are excluded. A remote window
can use its app icon and title without capturing the desktop.

Before the first visit, the picker can supplement a successful Accessibility
window-list read with the same app's focused and main windows. It checks the
launch and exact window number before reading a title or geometry. Supplemental
reads share a 50 ms budget. These references stay out of the layout inventory.
No other process's Accessibility token is constructed or scanned.

When Accessibility omits a window, the picker checks its normal-layer
WindowServer number, owner, visibility, opacity and bounds. It requires a
known process instance and one verified inactive desktop. It reads no
WindowServer titles. The temporary identity permits a visit and an opted-in
picture. It cannot authorize Close, Minimize or a move. After arrival the
same launch and number must resolve to an Accessibility window. A stale,
ambiguous or missing identity cancels the action. Neither the title nor the
window number is saved.

### Optional window previews

A still picture helps distinguish windows with similar titles. Setup and
**Settings → Window Previews** explain
Screen Recording before the **Enable Window Previews…** button can
request it. Opening the settings window or changing pages never requests
access. General shows the result of a nonprompting permission check
beside Accessibility, even when previews are off. Setup and the Settings
examples use sample data.
Skipping, denying or revoking access leaves icons and titles available.
The local preference is separate from the system grant. **Turn Off
Previews** clears the preference and displayed pictures. Revoke the
system grant in System Settings. If macOS needs a relaunch, finishing Setup
keeps the explicit request. **Use Icons Only** cancels it. The overlay
visibility preference does not grant capture access.

After opt-in, BetterTile checks authorization before using ScreenCaptureKit.
While browsing, permission checks run off the main actor. They cannot prompt
or authorize another request with an earlier result. A check directly before
the window list also covers that list. Each capture still has its own check. Revocation and opt-out
discard pending results. BetterTile checks again after each capture.
It requests still images only for visible rows, tiles and desktop hover
cards with verified window numbers, processes and bundle IDs. For a Dock
item or a desktop, the request starts when the pointer has been still on it
for 50 ms, before the card opens at 230 ms. Movement within 4 pt counts
as still. A pointer that keeps moving starts no request. It covers only the cards that will be
in view. If the pointer leaves first, BetterTile discards the pictures and
no card shows them. For Window Switcher, the request starts with the first
press of the shortcut, 95 ms before the panel opens. A quick tap that switches
without the panel can therefore take pictures too. BetterTile discards them on
release. Windows that do not overlap can share one capture of their display. It
includes only the requested windows, never the desktop or another app. BetterTile
leaves out its own process, nonshareable windows, hidden tabs, hidden apps, minimized
windows and full-screen windows. If an identity
cannot be verified, the row keeps its icon. Each batch requests at most
12 windows, with up to three captures at a time. A picture has up to 360 by 220
pixels. A shared capture can hold all 12 windows at up to 2560 by 1600 pixels.
BetterTile drops it as soon as the pictures are cut out. BetterTile starts
no video or audio stream. A visible remote row can retry a missing
picture once, behind fresh requests. A result from an earlier request
cannot replace a newer one. BetterTile drops images when a row leaves the list,
the panel closes or a permission check fails. Images stay in memory.
They never enter files, diagnostics, traces or network requests.

**Pictures from other desktops** can expose content that is not currently
on screen. Earlier opt-ins keep their current-desktop scope. When
previews are turned off, BetterTile keeps that limit in the local picture
preference. It still applies after a restart and a new request to enable
previews. New opt-ins explain the wider scope before permission is
requested. Both this option and **Include windows on other desktops**
must be on. Disabling either clears outstanding pictures. Both
preferences are local to this Mac.

Only batches with a verified target on another desktop ask ScreenCaptureKit
to include offscreen windows. Results outside the requested window numbers
are discarded. BetterTile uses the existing read-only Space membership
query to check the exact inactive desktop. It also checks the launch,
process, sharing state and offscreen status before capture and again before
delivery. Unverified windows keep an icon. This adds no private symbols,
new system permission or desktop-wide image capture. Turning off pictures
from other desktops discards their pending and displayed images. Local
pictures remain available while permission and opt-in still apply.

A Dock preview can omit a standard title bar. During the capture, BetterTile
checks for a title element and reads the position and size of that window's
Accessibility close button. It does not read the title text for this check.
If the title element is absent or the bounds do not match a standard title
bar, it keeps the whole image.
This read runs off the main actor. Permission and identity checks still
guard image delivery. Size and appearance choices stay in local preferences.
They do not start a capture or change permission.

### Shortcuts, storage and desktop navigation

- **Option-Tab** and **Command-Tab** are opt-in choices. Option-Tab uses
  registered Carbon hotkeys. It compares hotkey times in memory to group
  queued presses within a gesture. Command-Tab uses a session event tap
  to handle the shortcut, release and cancellation. The switcher keeps
  only a time in memory to check for newer input while opening or closing
  the picker. Command uses the release timestamp. Option uses its last
  positive modifier observation or the time of the shortcut press.
  Option samples the clock before checking the modifier and reads uptime
  before converting Carbon time. A stall can make the boundary earlier
  and cancel the pick. It cannot move the boundary past later typing.
  During the gesture, Option checks the age of the last modifier change.
  If two polls could have missed a release, it checks keyboard, mouse
  button and scroll idle times before accepting the later sample. It
  does not collect event contents or install an additional listener.
  If the time is unavailable, releasing the modifier cancels the pick.
  A local hidden-tab choice can correct focus once within one second
  if the same app focuses a sibling in the same pane. This requires the
  original tab selection, window binding and quiet input. New input, a
  replacement picker or Secure Input blocks the correction and any late
  focus highlight. Waiting for native confirmation after a correction
  grants no further raise and does not extend the deadline.
  A missing focused-element role cannot authorize a raise.
  It can suppress the native switcher. It records no keystrokes. Choose
  **Off** to release it. **Off** and quitting return the shortcut at once.
  The tap takes a new Command-Tab without waiting for the app. If the app
  is busy, the press opens the switcher when the app is free. If the app
  does not receive a press for 2 seconds, the next one goes to macOS. If
  the desktop does not settle in 2 seconds, a message says so and macOS
  handles the shortcut until it settles. Workspace dialogs, a held window,
  permission loss and Secure Input leave Command-Tab with macOS.
  The tap thread checks Accessibility trust on each new sequence and every
  5 seconds. It closes the tap when trust is gone. A failed tap returns
  control to macOS, and BetterTile tries to start a new one until you
  choose **Off**. The tap passes navigation and text
  events to the visible switcher. It identifies arrow keys during the
  gesture but reads no characters. Only the key panel handles typing.
  While the shortcut is held, the panel ignores its modifier for search
  text. No text is posted to another app. Search text remains in memory
  for that session. A drawer search filters the existing in-memory rows.
  Return can focus only a matching window. A layout or workspace needs a
  separate click. Closing the drawer discards the query and matches.
  Shortcut, display choice, List or Grid, desktop inclusion, bar style,
  Dock hover, placement, main or pointer display, stay-visible choice,
  overflow mode, chevron visibility and fold state, preview labels, sizes
  and orientation use local defaults. The bar saves no physical display ID.
  The bar and passive previews share the current pointer sample to let
  clicks pass through transparent corners. The app discards the sample
  when it dismisses the Dock panels and keeps no movement history.
- **Save Current Setup** opts in to local storage. It saves eligible windows
  on regular desktops across connected displays and can briefly visit a
  desktop to verify incomplete window data. Another desktop can therefore
  become visible on a shared screen. It does not take pictures for the save.
  Disconnected displays retain their last records. The next save replaces
  positions on connected displays. If no window is open on any desktop, Save asks
  before it replaces an earlier save that has windows. A full read compares the
  app’s list with visible normal-layer windows even when the app reports
  success. It checks the process and exact window number. An unnumbered window
  must have its own matching frame. An in-memory bundle ID lets Application Rules
  exclude the app. If an app does not answer and has fewer windows on a desktop
  than before, that desktop keeps its earlier save. A note names the app. An
  incomplete remote read cannot supply a preview or a position.
- **Restore Setup** can restore the mode of an empty desktop while an app
  on another desktop is not responding. It reuses the same public list of
  window numbers, owner processes, layers, bounds and visibility. Only a
  complete list with no duplicate numbers can show that all normal windows
  of an app are on screen. The existing minimum window size of 80 by 48
  points excludes offscreen menu bar strips. Restore can recognize a mode
  that already matches from the session or the starting mode of an unvisited
  desktop. This changes no session. For desktops that still need a check,
  Restore repeats the existing workspace read once for the group. It leaves
  the mode unchanged if it cannot verify that the desktop is empty. The
  result can name an app whose windows BetterTile could not read. The set
  of bundle IDs that met the check lasts until the next sweep or cache
  reset. The recheck adds no new API, type of data, permission, file or
  network request.
- BetterTile stores a versioned, owner-only (0600) `Workspaces.json` beside
  the Saved Layouts folder in Application Support. Records hold workspace
  UUIDs, names, a flag for numbered desktops, default modes, optional
  layout filenames, display UUIDs,
  desktop positions and saved modes, including modes on empty desktops.
  Window records use app bundle identifiers, generated roles, layout
  structure and positions, and tell which windows had no room in a pane.
  This can reveal which apps you use. Records
  contain no window titles, document paths, pictures, process IDs, window
  IDs, transient display IDs or Space IDs. Older records can carry reminder
  and update preferences. The first full save ends automatic updates.
  Invalid data or a changed file blocks replacement. Reload revalidates
  the file before replacing in-memory records.
- Local defaults hold the launch switch, the time of the last save and a
  list of SHA-256 digests of explicitly saved snapshots. Each digest covers a checkpoint, workspace
  UUID, display UUID and desktop position. This separates a local choice
  to reopen apps from imported or changed records. It does not authenticate
  a user or protect against software that can also change local defaults.
  **Forget Setup…** clears records, app approvals, the time and the launch switch after confirmation.
  Saved Layout files, macOS desktops and open windows remain intact.
- **Import Workspace Setup…** reads one selected regular JSON file up to
  1 MiB. Review names, app preferences and defaults before importing. It
  creates new Saved Layout files. Imported workspace names last until quit
  unless storage is enabled. A login request in this file enables a reminder
  only. Import cannot reserve a desktop, run commands, grant permissions,
  start an app or replace a layout.
- A full save can link workspace names and defaults to existing desktops
  by verified display and position after relaunch. A desktop number can
  refer to a different desktop after reordering. A missing desktop stays
  reserved until the next explicit save for its display.
- **Ask to Restore on Launch** is on by default after an explicit save.
  It works on manual and login launches. It does not enable login.
  The offer shows counts without window titles. It takes no keyboard focus,
  presses no shortcuts and moves no pointer. A restore starts only when
  the user clicks **Restore**. **Not Now**
  leaves the save and windows alone. Either answer can turn off future
  offers. An unreadable file prevents the offer and does not prevent the
  user from turning it off.
  Restore uses the same app approvals and checks as
  **Restore Setup** in Settings. It checks the saved file and displays before each
  step. A changed file stops the restore.
  Earlier reminders can list names. Neither a reminder nor automatic
  reconnection can visit, create, open apps or move windows. After a lock,
  sleep or loss of Accessibility access, BetterTile pauses in-memory links.
  It links a desktop again only after display and desktop evidence show that
  the desktop is unchanged. Loss of access also stops automatic arrangement
  updates until the user resumes them.
- An explicit visit can activate an app whose windows have a single known
  destination. An app spanning desktops must
  already report the selected window as focused before activation. A missing
  sibling or unknown desktop blocks activation of the whole app. The
  comparison uses in-memory process and window numbers from the same
  picker read. Before each activation request, BetterTile checks the launch,
  window numbers, desktop memberships, foreground app and intervening input
  again. It discards the result after the request.
  A successful request alone does not establish arrival. An
  ambiguous choice or an unverified result stops the
  action. A visit from Desktop Bar, Window Switcher or a Dock preview does not
  move the pointer.
  Switching never opens the Mission Control overview. Another
  desktop's contents can become visible on a shared screen.
  Desktop Bar offers a separate review before applying a layout here.
  It identifies transfers from other displays. A changed target, layout
  or placement plan cancels the operation.
- **Desktop shortcuts.** To switch desktops, BetterTile presses a shortcut that
  macOS already has for its desktops. App activation alone cannot reach an
  empty desktop, a desktop with only minimized windows, or one window of an app
  that is open on several desktops.
  - *When.* Only for a visit that the user starts: a click in Desktop Bar, a
    choice in Window Switcher or a Dock preview, also of a minimized window, a
    desktop command, **Save Current Setup**, **Restore Setup** or a Saved Layout
    that the user applies. At launch the user must click **Restore** first.
    BetterTile presses nothing in the background.
  - *What.* One key pair per step: Control with an arrow, Control with a
    digit for Desktops 1 to 10, or Control-Option with a digit for Desktops 11
    to 16. No other keys exist in this code. BetterTile sends them with public
    Quartz events and needs no permission beyond Accessibility.
  - *Checks before each step.* The keyboard preferences and the public list of
    system shortcuts must both say that the shortcut is on with its standard
    keys. Accessibility must be allowed and Secure Input off, so no password
    field is active. No mouse button may be down. The hardware state must show no
    modifier key. A modifier that only the login session reports, because another
    app posted it and never released it, stops counting one second after the last
    modifier change. The user must not have typed, clicked or scrolled since the visit
    began. The desktops must be the ones that the trip was planned for.
  - *Saving without a visit.* If a hardware modifier is the only obstacle
    and its state has been stable for over a second, **Save Current Setup**
    can read windows whose desktops are already known. This permits no
    shortcut, pointer movement or confirmation. A required visit waits for
    the key to be released. If it stays down, BetterTile reports the blocked
    visit and keeps any earlier save for that desktop.
  - *Checks after each step.* macOS must have received exactly one key pair, and
    the expected desktop must be on screen. BetterTile never repeats a press.
    The event counts and times stay in memory. They contain no keystrokes.
  - *Risk.* If a shortcut is turned off in the moment between the check and the
    press, the front app receives a Control-arrow or Control-digit combination.
    The same happens when the front app has turned the system shortcuts off for
    itself. Remote-desktop and virtual-machine apps can do that, and the keys
    then act on the other computer. macOS has no public way to see this.
    An interrupted trip can end on a desktop between. No window is moved or
    changed, and no desktop is added or removed.
  - *Control.* **Use desktop shortcuts** in Desktop Bar and Window Switcher
    settings is on by default. Turning it off stops the key presses. BetterTile never changes a
    macOS shortcut. A button in Settings and in the message opens Keyboard
    Settings with a public address. The user makes the change there.
  - *Private functions.* Finding and pressing the shortcuts uses none. The
    action numbers and preference names are undocumented. See the
    [API reference](API_REFERENCE.md#undocumented-names-behind-public-calls).
    To know the desktops, their order and the arrival, BetterTile uses the
    approved [read-only Space observation](#where-the-space-observation-is-used).
- The window menu or Dock preview can restore a minimized window after
  an explicit selection. A Dock preview can show **Restore & Focus** beside open
  windows. Minimized windows use a separate desktop membership check
  and remain outside automatic layout. Restore can visit a verified desktop. BetterTile
  checks the window, owner and current desktop again before the request.
  A direct Dock selection also requests focus once the same window is
  visible and stable. A new click, scroll or keystroke cancels that
  focus request. The menu of the panel works the same way.
  **Show** checks the original running app and launch date before
  unhiding it. This action can reveal all of that app’s windows. The picker
  reads no hidden window titles. A full-screen choice can request focus
  once, then check the exact window and its original full-screen Space.
  It cannot take a window out of full screen. None of these choices starts an app or
  requests Screen Recording.
- The menu of one window in the switcher or a Dock preview can focus, move,
  resize, minimize or close that window, and hide or quit its app. Each action
  needs an explicit choice. BetterTile checks the window and its owner
  again first. Quit is an ordinary request that the app can refuse or answer
  with a save prompt. BetterTile never forces an app to quit.
- While the switcher is open, BetterTile reads the pointer position from macOS
  when the pointer moves, so that windows in the switcher react to it. It keeps
  no record. This stops when the switcher closes.
- **Apply brings its windows.** When the user applies a Saved Layout,
  BetterTile gets the windows that its panes miss: a minimized window, a window
  of a hidden app, a window from another desktop or display, and otherwise a new
  window. An app that is closed starts through the same local launcher as
  **Reopen Apps**. Each app controls which documents it opens.
  - *When.* Only after the user chooses a layout: in Settings, the menu bar
    panel, the Layout Wheel, the Command Center, the Desktop Bar or with its
    shortcut. The Desktop Bar names the expected apps and possible alternatives
    before **Apply Here**. This includes an app already on the desktop
    when its window changes panes or tabs and Apply may request another.
    The confirmation distinguishes a transfer from a request for a new
    window. It identifies possible transfers when a preferred app fails.
    Identifying a window that can move or come back from the Dock gives
    no permission to open its app. If that app is also a fallback for
    another pane, the confirmation can allow a request for an additional
    window. Apply first counts the windows the plan needs from that app.
    The count includes windows already here, ones in the Dock and ones
    on other desktops or displays. A window that changes panes or tabs
    counts once. Before pressing New Window, Apply checks that the
    required number are now open here. This permission
    cannot start or reopen the app. Tests cover closing a window or
    quitting the app after confirmation, including transfers between
    two displays.
    When a hidden app or an unidentified window leaves the count
    uncertain, the confirmation explains that BetterTile may open
    a window if it cannot find one.
    Ending Focus mode can change the plan even when every pane has a
    window. BetterTile checks the layout and Focus mode again after
    confirmation. If either has changed, the command stops. When the
    confirmation shows an exact plan, a placement retry can use only
    those windows and the transfers from the displays it named.
    When the plan can change, Apply keeps a separate list of the apps
    named for opening or moving. An app missing from that list can
    supply an open window on the target desktop. Apply cannot fetch
    one of its windows from another desktop or display, unhide the
    app or take a window from the Dock. Tests cover windows arriving
    both before Apply starts and while another app opens.
    Even if a window closes after confirmation, Apply can launch an app,
    reopen it or request a new window only if the confirmation said it
    could ask that app for a window. BetterTile checks the bundle IDs in
    memory for this command.
    Apply and Restore check for windows as soon as a launch returns.
    A launch or reopen that macOS does not confirm within ten seconds
    gets no second request. The result warns that the app may still
    open. A timeout grants no permission to open or move a window.
    Apps starting together can share the wait on one desktop. BetterTile
    uses the existing running app check and keeps the instance and the
    time of the check in memory for the current command. After the first
    accepted launch, reopen or New Window request, only that running app
    can receive a follow-up request. If it quits, the command cannot
    restart it or pass that permission to a process that reuses the PID.
    An app that finishes starting during Restore
    gets the same checks for each missed desktop. If macOS never
    confirmed the request, Restore does not send it again.
    When an app has only a panel, BetterTile can
    recognize a second panel by comparing the two sets of window IDs
    in memory. It does not read panel contents for this check. No new
    identifier goes into the saved setup. Tests cover delayed and
    missing replies, simultaneous starts, startup panels, an app that
    quits while another opens, PID reuse during that wait and apps
    that never finish starting.
    A background start can receive an inactive reopen once the same
    process has finished launching and the Accessibility and WindowServer
    checks repeatedly find no window. A window that arrives during
    these checks takes precedence. An unreadable list or a start screen
    interrupts the check. The response deadline alone cannot authorize
    a reopen. For a recent launch, BetterTile
    can skip the wait for a first window if it already saw a regular
    window of that launch. The existing launch record holds one flag
    in memory. It uses the window inventory already read for tiling.
    It stores no window identifier, title or content for this check.
    It adds no Accessibility read, permission or network request.
    For this history check the process ID, launch date and running app
    must match. A missing date or a replaced record gives no evidence.
    This check changes only the wait. All normal reopen checks still apply.
    If macOS omits the launch date, as it can for Finder, Restore and
    Apply cannot send an inactive reopen. They can use the running
    app's New Window menu command. BetterTile keeps the live
    `NSRunningApplication` in memory and checks the process ID,
    bundle ID, installed URL and AppKit equality before pressing the
    command. A terminated or different instance fails this check.
    A first window still needs matching running app lists. Accessibility
    and WindowServer must both show that the app has no ordinary window.
    BetterTile checks again after locating the menu item. The app
    decides what the new window contains.
    Finder can list the desktop itself as its only Accessibility window.
    For the verified Finder process only, Restore and Apply accept a
    single entry owned by that process with the role `AXScrollArea`.
    BetterTile checks the count again. Another entry, a different owner,
    an unreadable role, a change in the count or a window on another
    desktop blocks this exception. The public Accessibility reads share
    the existing timeout. This check reads no window title or contents,
    saves nothing and adds no permission, private API or network request.
    Restore and Apply recheck desktop information and launch identity
    before asking for a new window. If macOS gives no window a desktop,
    they skip New Window. A verified windowless app can still reopen.
    An app can retain a closed window. Two settled checks on its desktop
    can establish closure for the same launch. This uses the existing
    in-memory closure records. It cannot trigger a second request during
    startup. A different launch cannot inherit the evidence.
    The [startup tests](../Tests/BetterTileAppTests/WorkspaceRoundTripTests.swift)
    cover closed windows, late first windows, start screens, processes
    with no launch date, replacement processes and several windows
    returning at login. The [inventory tests](../Tests/BetterTileMacOSTests/AccessibilityWindowSystemTests.swift)
    cover relaunches, process ID reuse, Finder's desktop, other apps
    reporting the same role, changing lists and missing answers.
    The [closure tests](../Tests/BetterTileMacOSTests/WindowObservationSupportTests.swift)
    check repeated observations, reopened windows and launch changes.
    A layout that applies by itself when a display connects never does it. It
    only ends Focus mode on its own desktop, which brings back the windows that
    BetterTile minimized there.
  - *Limits.* Only apps in the layout’s preferences, including members of its
    App Groups. If an app supplies no window, BetterTile can try the remaining
    choices for that pane. It requests no more windows from an app than the
    layout has places for it. An app that opens no window after its start or a
    reopen gets one more request: a reopen if it only started, otherwise its New
    Window command. After that it is not asked again. Restore and Apply
    recheck Per-App Rules before delayed requests and before pressing
    New Window. A window that arrives during the menu lookup can fill
    the place without a request. If macOS does not report the desktop or
    its windows, the check blocks the press. Apply and Restore can repeat
    the lookup once after that check fails. They verify the destination,
    app, chosen windows and need again. They never repeat a press because
    the app failed to answer. Tests cover lost observations, late arrivals,
    a changed rule or desktop, a lost choice, cancellation and a failed press.
  - *Focus.* In Tabbed, the keyboard focus moves to the saved front tab if it was
    in another tab of that pane.
  - *Control.* Escape or **Cancel** stops it. To avoid a new window or a visit,
    remove the app from the pane or its App Group.
  - *Window selection.* **Choose Window** can show eligible windows on
    other displays. It uses the existing window inventory. The choice
    applies to one command. If a chosen window closes while Apply waits,
    Apply stops before bringing other windows. Apply checks the choices
    again between apps and before a delayed request to open a window.
    Windows already brought over can stay.
  - *Tests.* `SavedLayoutGatheringTests` covers the fourth preference, all
    members of a group, excluded apps, a window arriving from another
    preferred app and the apps shown before a launch.
    The [shared app tests](../Tests/BetterTileAppTests/SavedLayoutSharedAppTests.swift)
    cover a fallback for a second pane and a window that closes before
    the request.
    `SavedLayoutChosenWindowTests` covers lost choices and transfers
    from other displays. The [retry tests](../Tests/BetterTileAppTests/SavedLayoutRetryTests.swift)
    cover refused moves, windows that open during a retry and unknown
    window owners.
- **Add a Desktop…** and **Create Desktop for…** require a display choice
  and confirmation. They open Mission Control and use Accessibility to
  press Add at most once. Only explicit creation uses the overview.
  BetterTile checks the display, control roles, button count and desktop
  order in the system Dock and WindowManager before pressing a button.
  It finds the controls by the Accessibility identifiers `mc`,
  `mc.display`, `mc.spaces`, `mc.spaces.list` and `mc.spaces.add`. Apple does
  not document them, so a macOS update can change them. A changed or missing
  control cancels the operation.
  It cannot remove a desktop. A timeout may still have created one.
  Full-screen Spaces or uncertain control ownership prevent creation.
- **Restore Setup** starts all available saved desktops with one click.
  For an unchanged local save the click authorizes reopening missing apps,
  bringing windows back to their desktops and restoring positions and modes.
  Earlier or modified snapshots need one review before anything changes: before
  BetterTile ends Focus mode, visits a desktop or opens an app. Only the apps that
  the review names can then receive a launch, reopen or New Window request,
  even if an app restarts while Restore prepares the desktops.
  - *Opening.* BetterTile rechecks the installed app and its running instances
    before a launch. For a running app with no windows, both running app lists
    must identify the same visible process, launch and installed URL. The public
    Accessibility window count must be zero except for the verified Finder
    desktop described above. WindowServer must independently show no
    ordinary window of the process. Records that are too small for a window, such as
    menu bar strips, and windows that nobody can reach do not count.
    With a launch date, the app can receive one inactive NSWorkspace
    reopen request. Without a date, only the verified New Window
    command described above can open a window.
    If the app has other windows, BetterTile presses its New Window command once
    for each window that the desktop misses. It also presses it once if the app
    ignored the reopen request or shows only a dialog. BetterTile never opens more windows
    than the setup has, supplies no document path or title, and does not ask an
    app again that opened none. The app chooses its documents.
  - *Minimized and hidden.* Restore can bring back a minimized window and show a
    hidden app if the setup needs a window of it. Showing an app reveals all of
    its windows. If Focus mode stays on after repeated attempts, Restore skips
    that desktop and leaves hidden apps hidden. It reserves the skipped
    windows and suppresses replacement requests for their apps. Restore
    continues on other desktops and names the skipped one.
  - *Focus.* In Tabbed, the keyboard focus moves to the saved front tab if it was
    in another tab of that pane.
  - *Limits.* Restore takes only windows of the saved apps. It never closes a
    window, hides an app or takes a window that another saved desktop needs.
    Extra windows stay where they are. Each write goes through the exact binding,
    display and desktop checks of a Saved Layout, and a failed desktop is rolled
    back. An excluded app and a window on every desktop stay untouched.
- **Moving a window to another desktop.** macOS has no public call for this.
  Restore Setup and Apply do it the way a person does.
  - *When.* During **Restore Setup** and after the user applies a Saved Layout.
    Only for a window of an app that the setup or the layout names, on
    another desktop of the same display. Save, a
    layout that applies by itself, Desktop Bar visits and Window Switcher never
    do it. Nothing happens in the background.
  - *What.* BetterTile brings the window to the front, presses the left mouse
    button between its title bar buttons and moves the pointer down until the
    window follows, by 60 points at most. Then it presses the macOS desktop
    shortcut, puts the window back in its place and releases the button. The
    pointer then goes back. These are public Quartz events (`CGEvent`) and need no permission
    beyond Accessibility. BetterTile reads the desktop of the window with the read-only
    functions under [Where the Space observation is used](#where-the-space-observation-is-used).
    No private function moves another app's window or switches a user desktop.
    The [progress panel](#save-and-restore-progress-panel) has its own layer.
  - *Checks.* The window must be in front at the exact point, in an ordinary read
    of the window under it. Before it presses the button,
    BetterTile makes the checks before each step that are listed above. It reads the
    shortcut and Secure Input again before every press. If
    the user clicks or types, BetterTile releases the button and waits. Scrolling
    and modifier keys stop a move only before BetterTile holds the window. While it
    holds the window, it compares the counts of clicks and keys with its own, and
    checks after each press that the expected desktop shows. It tries a
    window up to three times, then leaves it where it is and names the app.
  - *Clicks during the move.* macOS leaves a window stuck when a second mouse
    press starts while another press holds it. An event tap therefore holds back
    the user's mouse presses from the first try to hold a window until its last
    release. That usually takes about a second for each desktop on the way. If
    macOS does not take the first two tries, it takes about three seconds more,
    including the waits between them. These clicks are lost. BetterTile then lets
    go, waits, and tries again. The tap sees only mouse buttons, keeps nothing,
    and ends with each move. Without it, BetterTile does not hold a window at all.
    When a setup cover is visible, BetterTile checks for title bar controls
    first. Only after this tap starts does the cover pass the drag through.
    The front-window check can then take up to 400 ms before the first try.
    BetterTile checks the target again before pressing. The cover catches
    clicks again before the tap stops. This adds no event type or permission.
  - *Risk.* The press can reach another window if one opens at that point in the
    moment between the check and the press. BetterTile presses between the title
    bar buttons, or above them, so a press alone does nothing in the window. It
    reads the buttons again right before each press.
  - *Control.* Escape or **Cancel** stops it. BetterTile releases the button when
    it quits. Turning off **Use desktop shortcuts** also turns this off.
- **Pointer, full-screen apps, password fields and Escape.** These apply only
  while **Save Current Setup** or **Restore Setup** runs, while Apply prepares
  its desktop or brings windows, or while BetterTile goes back to the desktop of an
  **Undo Apply**, or of a **Save Current Layout** or an **Update from Current
  Desktop** that had to wait for another command. Only the watch for Escape
  starts earlier, while such a command waits.
  - A desktop can show a password field that has the keyboard, for example a
    sign-in page or a terminal with Secure Keyboard Entry. BetterTile presses no
    shortcut while Secure Input is on. If nobody has typed, clicked or scrolled
    for two seconds, BetterTile makes itself the active app, so that the field
    lets go of the keyboard. It waits ten seconds if somebody used the Mac while
    the field had the keyboard. It leaves password prompts of macOS and of
    menu bar apps alone. It reads the
    time of the last input, no keys and nothing in the field. If the field shows
    when the command ends, its app becomes active again. If Secure Input stays
    on, the command stops and says so.
  - With several displays, macOS switches the desktops of the display under the
    pointer. BetterTile puts the pointer on that display with
    `CGWarpMouseCursorPosition` and back at the end.
  - If a full-screen app is in front, BetterTile presses the shortcut for the
    previous desktop until an ordinary desktop shows, eight times at most in each of up
    to three tries, and then
    goes to the desktop that showed before the app. The app stays in full screen.
    Each press needs the checks before each step that are listed above. Turning off
    **Use desktop shortcuts** also turns this off.
  - BetterTile watches key presses to notice Escape. macOS sends no keys to an
    ordinary monitor while it switches desktops, so this is an event tap. Every
    key goes on to its app unchanged. BetterTile compares the key code with
    Escape and keeps nothing. The tap also runs while a chosen command waits: for
    a desktop switch of the user to end, or for the Window Switcher or a question
    to close. Escape then drops that command. The tap ends with the wait or the
    command. A password field can block Escape. If macOS refuses the tap,
    Save and Restore leave the desktop visible and direct the user to
    **Cancel** in Workspaces. The fallback adds no input listener.
  - If Focus mode is on, BetterTile ends it first, because it minimizes windows.
    **Save Current Layout**, **Update from Current Desktop** and an automatic
    Apply do this too, on their own desktop. They do it without the steps above,
    unless a save or an update had to wait and its desktop does not show any more.
    While Focus mode ends, the local and global key monitors for Save and Update
    check for Escape. They keep no key history. Escape stops the pending file
    write even when a window takes time to come back.

## Window motion and focus

**Glide.** Screen Recording lets BetterTile show a moving picture of
each window while Accessibility sets its real frame once. New configurations
and older files with no Window motion field use Instant. It needs no
picture or Screen Recording check. An explicit choice still round-trips.
Window Previews and Glide have independent controls. The previous
Glide setting alone does not grant access to the motion area. In Window
Layout select Glide, review the picture scope, then click Use Glide.
BetterTile keeps the approval on this Mac, separately from configuration
files. An approval of the earlier, smaller scope does not count: Glide
asks again before it takes the later pictures. Selecting Instant revokes it and ends any running flight. The
existing macOS grant is still required. Settings explains each use
before offering a permission request. Choose
Instant to turn off motion pictures. BetterTile checks permission without
prompting before preparation, after enumeration in each capture task
and before returning the picture. BetterTile uses Instant if Reduce Motion is on, private APIs
are off, access is missing or a picture is unavailable.

To start a snap sooner, Glide looks up the displays with ScreenCaptureKit
ahead of time. This uses the existing grant and reads no pixels. The
answer from macOS also describes windows and applications, on every
desktop. BetterTile keeps only the number and size of each display and the
entry for BetterTile itself. It drops the rest at once. A changed display
requires a fresh lookup.

Glide uses visible SDR stills from ScreenCaptureKit. Every still stays
inside the motion area. That area encloses the moving windows' start and
end frames, the space between them and up to 48 points of shadow margin
on each side. A wide snap can include the entire display. It can contain
wallpaper and visible content from other apps, including messages. The
requests set no output file and omit the pointer and audio. There is no
stream. One motion can take these stills:

- **Before the windows move, one still of the visible area.** It supplies
  the moving pictures and hides the real destinations.
- **After a window changes size, a still of the windows at their new
  frames.** Glide fades it in, so the new layout shows while the window
  travels. It covers only the smallest rectangle around those frames.
  BetterTile's own motion panel lies above the windows and is left out. If
  an app has not drawn yet, Glide drops the still and tries again, at most
  five times for each target and never after landing.
- **When windows trade places, one still of the area without the moving
  windows and the motion panel.** It shows what the windows leave behind,
  at half resolution, only where one moving window's old place meets a
  destination. This can include wallpaper or another app's window that the
  moving windows covered. The same place becomes visible on screen
  when a window leaves it.

Each later still repeats the grant check and the sharing check below. A
revoked grant ends the motion. A new target or landing cancels stills that
have not arrived.

The coordinator checks current Accessibility elements, process launches,
window numbers, frames and desktop membership. The worker checks display
bounds, sharing and stacking. It checks every visible non-desktop window
in the crop for sharing. Only BetterTile's own overlays are exempt, such as
the motion panel, a result pill or the focus halo. The capture filter
leaves out BetterTile as an application, so no overlay appears in a
picture, even one that opens during the capture. An ordinary BetterTile
window, such as Settings, is not exempt. If one is in the crop, the filter
instead leaves out each overlay by window number, and an overlay that opens
during the capture discards that picture. The
pointer is also exempt: macOS lists it as a window while something records
the screen, and the stills never include it. An obscured source, a missing
or denied sharing state, or an unreadable visible window frame rejects a
still. Without the first still there is no animation. Without a later one
the old content stays until landing, so no other window's pixels travel
along. A transparent
surface as large as the display is exempt from the obstruction check
only for the system Dock at its own window level. It stays above the
animation. The screen can change between a check and the capture.

The pictures use temporary BGRA surfaces in memory. Glide never scales a
picture. It clips the picture or repeats one row and column near the far
edges. To choose them, and to see whether an app has drawn its new layout,
it compares pixels inside the window crops. It keeps no result of that
comparison. Where a window starts and another or the same window ends, a
stationary crop covers the overlap until landing or cancellation. If a
corrected destination leaves the motion area, Glide ends and placement
finishes without another picture. Parts of the background can look frozen
until the action ends.

After landing, the pictures fade to the real windows in a tenth of a
second. BetterTile then releases every surface and crop. Failure or
cancellation releases them at once. A late result is discarded. No picture
goes into a saved file, log or network request. Tests check approval,
revocation before each still, sharing, the exempt panels, source crops,
memory limits, bounded retries, retargeting and cleanup.
The motion panel always requests nonsharing, even when Show overlays
in screen recordings is on. A recording tool can still capture visible
screen content. Use Instant before sharing sensitive windows.

If an app enforces a minimum size, BetterTile can correct the placement
within the same action. The coordinator keeps the original window and
desktop identities in memory for that action, even if capture times out.
It rechecks them before each correction and rollback. For an attempted
display transfer, rollback accepts the same window on the original display
or its approved destination. Both require the desktop recorded for that
display before placement. Missing or changed evidence stops further
writes. A correction never waits for a capture.

**Focus effects and Resize Preview.** These draw shapes from geometry.
They require no Screen Recording access. BetterTile does not read the real
corner radius of a window. It draws every window outline with a radius of
16 points, so an outline can differ from a window with other corners.
While a halo plays or the window with a focus border
moves, public Core Graphics metadata for that one window keeps the shape
on it. The dimming is a black layer behind the focused window. It reads
no screen content. When the focus moves, or the focused window can have been
raised, during a Glide, the same metadata lists the windows above the picture. BetterTile uses only the number,
bounds, on-screen state and order, and saves nothing.
These reads never authorize a window mutation.

## Debug arrival diagnostics

Debug builds can record local window-arrival timing when the maintainer enables
`BetterTileArrivalTrace` in the app's UserDefaults before launch. The default is
off. Release builds contain no arrival trace. The trace helps separate app
startup, unreadable windows, scheduling, minimum-size probes, and placement.
It adds no Accessibility reads, permissions, dependencies, or networking.

The JSONL file is `~/Library/Logs/BetterTile/arrival-trace.jsonl`. Records contain
monotonic timestamps, a random trace-run ID, process-local window IDs, PIDs,
opaque AX element hashes, logical-point frames, layout modes, and phase outcomes.
They contain no window titles, document paths, or app names. New files use owner
read/write permissions. Encoding and writes run on a serial utility queue.
At most 4,096 records wait for the disk. If the disk stalls, later records are
dropped and a `trace_overflow` record states how many were lost. Per-window
trace state is released when the window closes.
The file is appended across runs and remains until the tester removes it.
There is no upload, rotation, or automatic purge. Enable it only for bounded
local trials; inspect the file before sharing it. Fake-system tests cover the
disabled path and phase ordering. Live capture and timing remain manual checks.

Debug builds also emit `SavedLayoutTiming` debug messages to the local unified
log. They contain an operation counter, ordinal slot number, fixed phase name,
and elapsed milliseconds. They contain no app, layout, document, window, process,
or desktop identity. They add no reads or uploads. Release builds do not emit
these messages. Timing phases are total, inventory, plan and commit. Fixed
failure phase codes identify request validity, coordinator final ownership,
model post-placement and final validation, session commit, and settlement.
Settlement codes distinguish interruption, supersession, read failure,
ownership, overlap, unsettled frames, and retry failure or degradation.
Failure messages contain no system error text and use zero elapsed milliseconds.
Regression tests use the same callback with a fake clock.

## Save and Restore progress panel

**Decision.** The maintainer approved a local Debug test on 2026-12-28.
On 2026-12-29 the maintainer separately approved the
[design for standard builds](https://github.com/LMC-Karma/BetterTile/issues/375)
for **Save Current Setup** and **Restore Setup**. The limit is one new
BetterTile panel on macOS 26 or 27. This includes the directly distributed
Release build. The Dock plug-in has no part in it. The read-only desktop
checks have a [separate approval](#private-window-observations).

**Benefit and alternative.** On macOS 27.0.1 the panel slid with the
desktop in all 24 public AppKit configurations tested. A temporary
WindowServer layer keeps the illustration, arrows and icons in place while
macOS switches desktops. BetterTile leaves system animations alone.

**Scope.** [WindowCoordinator](../Sources/BetterTileMacOS/SetupPanelSession.swift)
resolves all [nine SkyLight functions](API_REFERENCE.md#save-and-restore-progress-panel),
including cleanup, before it creates a layer. Three calls read the connection,
managed Spaces and panel membership. The other six create a non-user Space,
set its level, show it, attach the panel, hide it and destroy it. These calls
do not switch a user desktop or move another app's window.

- Check the desktop map, including each display's current Space. Reject
  invalid layer IDs and any ID already in the map. Never hide or destroy
  a rejected ID.
- Start with a transparent, nonactivating panel that passes clicks through.
  Check its window number, AppKit object, process ID and the connection
  before creating the layer and again before attaching the panel. Require
  exactly one membership, on the new layer, before showing the cover.
- Check membership on progress updates, after a move and before the result.
  On failure, discard the panel and use a smaller AppKit card. Never retry
  the layer on each step. A missing symbol, an unsupported macOS version
  or either off switch also selects the card during desktop travel.
  Save and Restore require the Escape listener to start before requesting
  the cover. Secure input also prevents a new cover.
- Order the panel out before cleanup. Hide and destroy the layer once,
  only on the connection that created it. Dismiss on Escape, replacement,
  sleep, session interruption, shutdown or the end of the result.

**Data.** The layer uses Space IDs, the connection ID, the panel's window
number and the owning process ID in memory. The background is an
illustration. The layer reads no window titles or contents, takes no screen
image and saves or sends nothing. It adds no permission, dependency,
privileged process or change to signing.

**Recovery.** A click uncovers the desktop without clicking through to a
hidden window. Escape cancels the command and removes the cover before the
return trip. A password field can block Escape. Use **Cancel** in Workspaces
in that case. A wait for input, two seconds waiting for an app window or
eight seconds of unchanged progress on the layer also reveals the desktop
without cancelling the command. An incomplete result uses a smaller card
with Details. The [panel switch](../SECURITY.md#private-apis)
`disableSetupPanelLayer` keeps desktop lookup available. The broader
`disablePrivateAPIs` switch also disables that lookup.

**Remaining risk.** Apple can change a private function without notice.
A changed calling convention can crash BetterTile even when the symbol is
present. A changed reply could misidentify a window or Space. The cover
could move or remain visible. The timers and Escape need a responsive app.
If the cover stays up, quit BetterTile, use Force Quit if necessary and
disable the layer before relaunching. Recheck attachment, travel and cleanup
after macOS updates. A new macOS major version needs a separate decision.

**Checks.** Tests use fake panels for invalid IDs, loss of ownership,
failed and lost attachments, timeouts, Escape, a missing Escape listener,
replacement and cleanup. Signed probes on macOS 26.6.2 and 27.0.1 verified
attachment, progress, completion and cleanup without taking focus. Each
off switch prevented layer creation. On macOS 27.0.1 the Save and Restore
panels stayed in place across six desktop switches. No movement or
disappearance occurred in 205 Save samples or 391 Restore samples.
A test lookup with a missing cleanup symbol selected the smaller card
through both checkmarks.
After forced termination of a test process, its transparent window disappeared
and a new panel attached and closed normally. These probes do not run a
complete Save or Restore. The macOS 26.6.2 probe did not switch desktops.

## Private window observations

[Design issue #32](https://github.com/LMC-Karma/BetterTile/issues/32) approves
the following read-only observations for macOS 26. Standard builds also
attempt these reads on later systems, including macOS 27. This describes
the existing runtime behavior. It adds no private call or approval.
BetterTile resolves private symbols at runtime. A missing symbol or rejected value uses the public fallback
and never prevents launch.

| API or attribute | Purpose | Validation and fallback |
| --- | --- | --- |
| `_AXUIElementGetWindow` | Join an Accessibility window to its exact WindowServer ID. | Accept a nonzero ID only. Validate it against the same PID, layer zero, and on-screen WindowServer record. Fall back to PID and frame correlation. |
| `AXMinSize`, `AXMinimumSize` | Read an application's stated minimum window size. | Accept only finite, positive values no larger than the containing display. Merge accepted values with BetterTile's default and learned minimums by greatest dimension. Ignore malformed or unavailable values. |
| `SLSMainConnectionID`, `SLSCopyManagedDisplaySpaces`, `SLSCopySpacesForWindows` | Observe display Spaces and window membership for runtime Bento sessions and the features under [Where the Space observation is used](#where-the-space-observation-is-used). | Require complete current-Space coverage and valid typed IDs and containers. Empty membership stays unknown to the layouts, multi-Space windows float, and fullscreen Spaces suppress automatic writes and dividers. Fall back to inferred session matching when any symbol or topology is unavailable. |
| `AXWindowIDs` | Resolve a Stage Manager thumbnail to one real member window. | Follow only the bounded WindowManager group/list/button hierarchy. Validate IDs with targeted WindowServer records, reject WindowManager-owned, nonzero-layer, stale, and unknown-owner records, then select the frontmost valid member. Fall back to ordinary hit-testing when the hierarchy or value is unavailable. |

### Where the Space observation is used

macOS has no public way to ask which desktops a display has, which one is
current or which desktop holds a window. BetterTile asks WindowServer with
three private functions in
[NativeDesktopObservationProvider.swift](../Sources/BetterTileMacOS/NativeDesktopObservationProvider.swift).
The [progress panel](#save-and-restore-progress-panel) also uses these
functions to check its own connection, layer and window.

| Function | What it returns |
| --- | --- |
| `SLSMainConnectionID` | The number of BetterTile's own WindowServer connection. The two reads below need it. |
| `SLSCopyManagedDisplaySpaces` | The desktops of each display, their order and the current one. |
| `SLSCopySpacesForWindows` | The desktops that hold one window number. |

| Feature | When it reads | Why |
| --- | --- | --- |
| Adaptive and Tabbed layouts | Windows, displays or the current desktop change, or a command needs the layout | Keep a separate layout for each desktop |
| Apply, Undo Apply, Save Current Layout, Update from Current Desktop, Save Current Setup and Restore Setup | When you choose the command and while it waits for a desktop switch to finish | Check which desktop you chose, even if you start the command while the desktops still move |
| Window Switcher and Dock previews | A list opens, or an action checks its window again | List windows on other desktops, find the right one, and leave out windows that nobody can reach |
| Window previews | A picture is requested, only after the user turned previews on | Confirm that the window is still on the expected desktop |
| Desktop Bar | The bar is on and its content needs an update | Show the desktop numbers and mark the current one |
| Desktop Workspaces | A workspace is named, saved, remembered, restored or visited, or a known window looks closed on a desktop that shows | Link a name to a desktop, verify the arrival, and leave out windows that nobody can reach |
| Glide | A move starts, only after the user chose Glide, and again before BetterTile places the windows | Confirm that each window is on the current desktop and not in full screen. If not, the windows move instantly or the action stops |

These functions only read. BetterTile does not use them to move a window,
switch, add or remove a desktop, or change a macOS setting. A
[desktop visit](#shortcuts-storage-and-desktop-navigation) uses public calls. They return
no window titles, window contents or keystrokes. The results stay in memory.
BetterTile does not log or send them. Desktop Workspaces can store the display
and the desktop number, never the private ID.

During a switch, the public window list can show the incoming windows before
macOS reports a new current desktop. The list alone cannot say which desktop
owns a window. [The switch check](../Sources/BetterTileMacOS/AccessibilityWindowSystem.swift)
compares the desktop of each on-screen, normal-level window with the current
desktop. It can check window numbers from any app. It skips BetterTile's
overlays and ignores unknown memberships. If no normal window identifies
the current desktop, a missing window can indicate a switch to an empty
desktop. BetterTile excludes windows that it knows are closed, hidden or
minimized. It checks the same public list for windows still on screen at
another level, such as an always-on-top player. This check reads no names
or pictures and needs no new permission. A command queued behind another
can repeat the check when it can start. It does not run continuously.

A recently closed window can stay on a desktop after its app stops
listing it. If that is the only sign of a switch, BetterTile can check
the app's public Accessibility window list twice before the wait ends.
It compares window references already known for that running app and
checks the window numbers against the public window list. It reads no
titles or window contents. An unknown reference or a failed read cannot
clear the switch check. The result stays in memory for this command.

When you choose a command in the table above for Saved Layouts or a setup,
BetterTile checks how long ago a key went down. This includes commands
chosen while the desktop looks stationary. It skips the check during Secure
Input. A key in the last 400 ms can mean a desktop switch is about to
show. A command shortcut can hide a desktop shortcut just before it, so
BetterTile allows 200 ms for motion to appear. A sequence of keys can
still be taking effect for 1.5 seconds. When a command is already moving
between desktops, BetterTile can compare the age of the last key with
the time it sent its own shortcut. This helps the next command follow
the desktop you chose. The comparison lasts only for that choice.

While a layout command waits for a switch, it checks whether you pressed
a key, clicked or scrolled after choosing the command. These public elapsed
times help distinguish a later switch from one in progress. This check
reads no key codes or event contents, adds no listener and keeps no input
history. A swipe can go undetected.

The [`disablePrivateAPIs` setting](#private-window-observations) turns these reads off.
Adaptive and Tabbed then infer sessions from public data. The switcher lists
no windows on other desktops, the bar shows no numbers and Glide uses Instant.
If a macOS update breaks the lookup or the setting disables it, BetterTile
cannot verify the desktop. Save Current Setup, Restore Setup and Saved Layout
commands that need that desktop stop. A command waiting for a switch can
retry a missing read. A desktop number alone cannot confirm a switch
when the public list of on-screen windows is unavailable.
If the switch remains unconfirmed, the command stops
before opening apps, moving windows or writing files. The
[desktop switch tests](../Tests/BetterTileAppTests/LayoutArrivalTargetTests.swift)
cover choices before motion appears, Secure Input, a missing read,
a late or missing notice, a switch that never ends and a replaced request.
[Capture and Apply tests](../Tests/BetterTileAppTests/SavedLayoutWaitingTests.swift)
also cover Escape during Focus mode, missing window lists, and stationary
desktops with only minimized, always-on-top or recently closed windows.
[Window observation tests](../Tests/BetterTileMacOSTests/WindowObservationSupportTests.swift)
cover missing references, an unreadable app, a window that returns and
an incoming desktop during the check.
The [API reference](API_REFERENCE.md#private-symbols-in-release-builds) describes
the checks and fallback tests.

**Approval.** The maintainer approved these read-only functions for Bento
sessions in issue #32. On 2026-12-24 the maintainer approved the same
reads for Window Switcher, window previews, Desktop Bar and Desktop
Workspaces, and on 2026-12-25 for Glide. The Desktop Workspaces approval
covers Save Current Setup and Restore Setup. On 2026-12-27 the maintainer
gave written approval to extend the same read-only lookup to Saved Layouts.
During a desktop switch, BetterTile checks window numbers to identify
the desktop for Save Current Layout, Update from Current Desktop, Apply
and Undo Apply. The lookup uses the existing macOS 26 or later runtime
checks in Debug and Release. This approval adds no private function and
permits no private write. A new use needs separate approval.

Exact identity and native Space identity stay process-local. BetterTile includes the owning PID and an
application launch generation in each identity record. It retains AX hashes
only to correlate observer callbacks. Logs contain capability availability and
one-time fallback reasons, never titles, AX identifiers, raw desktop topology,
or Stage Manager contents.

Tabbed reuses the approved exact window identity, with public APIs
only. AppKit orders BetterTile's own shared Tabbed curtains, tab strips, and empty
panes relative to selected windows. `CGWindowListCopyWindowInfo` supplies the
front-to-back order of on-screen normal-level windows, with their numbers,
owning PIDs, and bounds; BetterTile reads no window titles from it. When a
inactive tab is in front of any selected tab, the Accessibility raise
action restores the order without activating an application. The adapter
checks the owning PID, layer zero, and on-screen record before using a window
number. The shared curtain needs validated identities for every tab and
a verified order. If those checks fail, the display has no curtain; chrome
without an identity floats as before. Unsafe order repairs do not run.
This adds no private
symbols, permissions, screen capture, or stored window identifiers.

Divider coverage also reads the public on-screen window list. It uses only
window number, owner PID, layer, alpha, and bounds. These values determine
which foreign windows at or below the handle's floating level cover a layout
seam. It never reads window titles or captures pixels. Exact identities are
labelled only when the known owner PID matches. Coverage is transient, adds
no permission, and falls back to the existing obscuring frames if the read
fails or any requested layout member lacks a validated exact identity. This
also keeps dividers usable when private APIs are disabled. It does not guess
an identity from PID and frame. Known exact identities that are absent from
the on-screen list do not force this fallback. Hover caches the result for at
most 150 ms; an active drag retains its starting coverage until release.

To measure the work area, BetterTile reads the Dock's `orientation` and
`autohide` preferences. When Leave space for Dock is on or the Dock never
hides, this measurement also reads the position and size of the Dock's
Accessibility list through public APIs, at most once a second. It reads
no Dock item names. BetterTile keeps the last measured thickness for
each Dock edge in its own user defaults so a Dock not yet shown after
login still gets its space. With the setting off (the default) and the
Dock hiding automatically, work-area measurement skips the Dock list.
Desktop Bar and Dock hover previews read the list separately as described
above.

The `defaults` commands below use the public app's domain. For BetterTile Debug,
replace `com.lmckarma.BetterTile` with
`com.lmckarma.BetterTile.debug`; its preferences are intentionally separate.

The following switch disables the private observations.
The Debug defaults domain is `com.lmckarma.BetterTile.debug`.
For the standard app, run this command before launch.

```sh
defaults write com.lmckarma.BetterTile disablePrivateAPIs -bool true
```

Quit and reopen BetterTile after changing the default. Restore automatic use
of validated private capabilities with:

```sh
defaults delete com.lmckarma.BetterTile disablePrivateAPIs
```

## Undocumented inputs to public calls

Some existing integrations pass undocumented names to public APIs. The
private observation switch does not disable them. The
[API reference](API_REFERENCE.md#undocumented-names-behind-public-calls)
lists the names, effects and failure paths.

- **Enhanced accessibility.** Some apps place windows imprecisely while
  `AXEnhancedUserInterface` is enabled. With Accessibility access, BetterTile
  reads this application attribute before a frame write. If it is on,
  BetterTile tries to turn it off once per application in that batch.
  Failure leaves the app alone and the frame write proceeds.
  **Restore After Moving** is the default. After a successful switch-off,
  BetterTile tries to restore the attribute when the batch ends. If the
  application cannot respond, it can retry restoration at the next batch
  or observer refresh and at quit. **Leave Disabled** can impair other
  assistive software until the affected application relaunches. This
  setting is in General under Enhanced accessibility.
- **Full screen.** BetterTile reads `AXFullScreen` to avoid managing a
  full-screen window. A missing attribute supplies no positive indication.
  A verified full-screen Space is a separate signal. This path never
  writes the attribute.
- **System conventions.** BetterTile reads Dock preferences, title bar
  preferences, appearance defaults and theme notifications. It uses system
  pane identifiers to open System Settings. Mission Control navigation
  relies on the system app path and Accessibility identifiers for its
  confirmed desktop actions. These calls add no dependency or new grant.

## Network disclosure

BetterTile contacts `github.com` over HTTPS to fetch the public Sparkle appcast
from `LMC-Karma/BetterTile/releases/latest/download/appcast.xml` and when the
user chooses to download a release archive. GitHub may redirect release assets
through its delivery infrastructure. These requests necessarily expose ordinary
connection metadata such as the requesting IP address to GitHub. Automatic
checks default to every four hours while BetterTile is running and can be
disabled in Settings. Sparkle system profiling is disabled.

BetterTile stores only the public display version and build number of a known
available update in local user defaults so its reminder survives a relaunch.
It clears that state after the update is installed, skipped, or no longer
available.

Update archives are authenticated by an EdDSA signature that Sparkle verifies
against the public key built into the application. That verification is
independent of the application's macOS code signature.

The Xcode Debug configuration builds **BetterTile Debug** with bundle identifier
`com.lmckarma.BetterTile.debug`. Sparkle remains embedded because Debug and
Release share one target, but Debug supplies no feed URL and does not create an
updater controller or show update controls. It therefore performs no update
network requests. Release keeps the public feed and updater behavior described
above.

### Send Feedback

The **Send Feedback…** menu item opens
`https://github.com/LMC-Karma/BetterTile/issues/new` in the user's default
browser. The URL carries exactly two query parameters:

- `template=bug.yml`, which selects the public bug report form
- `title`, a proposed issue title containing the BetterTile marketing version
  and build number, for example `[Bug] BetterTile 0.1.0 (2): `

Opening the page is itself a request to GitHub: it sends those two query
parameters, so GitHub receives the BetterTile version and build, along with the
ordinary connection metadata any web request carries, such as the requesting IP
address. No issue is created and no form body is submitted until the user fills
the form in and submits it themselves, and the user can edit or delete every
field first.

Beyond the version and build in the title, BetterTile places no window
information, layout or Bento state, configuration, shortcuts, diagnostics,
analytics, telemetry, crash reports, system profile, or any other user or
machine data in the URL. This is covered by an automated test.

### Copy Diagnostics

The **Copy Diagnostics** menu item, next to **Send Feedback…**, puts a
plain-text report on the general pasteboard. The user can paste it into a bug
report. BetterTile does not send, save, or log the report. It makes no network
request, writes no file, and adds no permission, private API, or dependency.
A Result pill confirms the copy when the **Result pills** setting allows it.

The report helps a maintainer reproduce a bug without asking for each fact.
It contains:

- the BetterTile version and build, the macOS version and build, and the CPU
  architecture
- whether Accessibility permission is granted, and whether the
  `disablePrivateAPIs` default is set
- for each display: a 1-based index, size in points, scale, its arrangement
  origin, and whether it is the primary display or has keyboard focus
- for each display's current desktop: the layout mode (Manual, Adaptive, or
  Tabbed), the number of windows and automatic floats, whether a Saved Layout
  is followed, and whether automatic placement is paused because a failed
  change could not be fully undone
- a short list of behavior settings, such as snapping, resize feedback, the
  Adaptive gap, Tabbed preset, Layout Wheel style and triggers, the **Result
  pills** setting, and whether update checks are automatic; app rules appear
  only as a count
- the kind of the last five Result pills, with the title only when it is one
  of BetterTile's fixed titles; this includes outcomes whose pill the
  **Result pills** setting did not show

The report never contains window titles, document names or paths, app names or
bundle identifiers, Saved Layout or App Group names, shortcut bindings, the
user or computer name, serial numbers, hardware UUIDs, or display UUIDs or
serial numbers. A Result pill title that can name a window, an app, or a Saved
Layout is replaced by a fixed "withheld" note. Pill details are never kept.

This meets the rule for optional diagnostics below. The user starts each copy,
so it is opt-in every time. Retention: the last five pill kinds and fixed titles
are kept in memory only and are discarded when BetterTile quits; the report
itself exists only on the pasteboard. Off switch: if the user never chooses the
menu item, no report is built. Nothing leaves the Mac unless the user pastes
and submits it, and the user can read and edit the text first.

Automated tests cover the main report lines, the exclusion of titles, app
identities, paths, Saved Layout names, the user and host name, and display
UUIDs that are fed through the report's inputs, the withheld pill titles, and
the copy to an injected pasteboard. A live check on a Mac confirmed the menu
placement, the Result pill, the display labels, and that a window title, the
app name, the user name, and the host name stayed out of the copied text.

Any future network feature must serve a documented user-facing purpose,
minimize transmitted data, use secure transport, and document its endpoints
and payload purpose here before release. Optional diagnostics require a
separate design decision, informed opt-in, documented retention, and a clear
off switch.

## Permissions and dependencies

### Access to selected apps

On macOS 27.3 or later, a general Accessibility grant can cover only selected
apps. BetterTile uses the public Application Services trust check to describe
the scope in Settings. When the SDK provides the target option, BetterTile
also checks the candidate app's bundle identifier before looking up its
focused window. Without an identifier the actual read decides. Neither
query asks for more access. BetterTile does not read or save an allowlist.
The OS can change access between requests. Leaving System Settings or
choosing **Check Again** retries missing window notifications for allowed
apps, even if the grant still covers only selected apps.

A denied lookup ends a command that targets the focused window. A Tabbed
preset or repair already has a target desktop and uses its own windows.
BetterTile reports a refusal for a focused-window command instead of
moving a recently used app's window. The on-screen message uses the app's
display name when available. Copy Diagnostics includes the scope of the
grant and omits the name and the message detail. Builds without the target
option still handle an actual denial. If the scope is unknown, Settings
reports the grant without claiming the user selected specific apps. The user can return to Setup or choose
**Check Again** after a delay. The guide reads no System Settings contents.
This change adds no permission, private API, persistent data or network call.
The manual check needs a clean system that offers per-app control. Allow one
app, refuse the other and repeat after granting and revoking it. Neither
window should move on a refusal. After a grant, check that the app’s new
windows join the layout without a relaunch.

### Existing permission use

Live divider and linked resize can issue the existing Accessibility writes
up to 120 times per second on faster displays. BetterTile measures the elapsed
time of each active resize sample in memory to limit work for slow applications.
Existing per-tick reads and writes can run twice as often. Linked resizing
refreshes the full inventory at release. No new query types, permissions,
stored measurements or data transfers are required.
Each gesture resets the limit. Existing settings need no migration.

Setup explains Accessibility before opening System Settings. A temporary
BetterTile panel offers the running app’s file URL for a user-initiated drag.
The drop destination receives that URL. The guide checks whether System
Settings is frontmost without reading its windows or permission list. Only
macOS can grant access. BetterTile uses its existing trust check before
starting, even when the user skips the tour. The guide adds no permission,
private API, stored data, or network request. Users can dismiss it and use
the system list or the existing permission prompt instead.

The Debug-only `--preview-setup` launch option simulates permission states
without starting window management or requesting access. Its local drop
target compares the supplied URL with the running app URL. It does not
open dropped files, record their paths or change system permissions.

The application picker reads names and bundle identifiers from running apps and
from application bundles in `/Applications`, `/System/Applications`, and
`~/Applications`, including Utilities. The installed list leaves out
background-only and agent apps and apps inside another app or a helper folder.
The installed-app catalog is cached in memory for five minutes. Browse uses the
system application-file picker and can still choose any app. These operations
request no new permission and send no data. Per-App Rules shows window titles
from the model's existing observations; it makes no additional Accessibility
reads and does not persist those titles or the app catalog.

The picker's **Recent** section stores the bundle identifiers of the last eight
apps chosen in any BetterTile app picker, newest first. It stores no app name,
path, window title, or time. The list is kept in BetterTile's own `UserDefaults`
under `recentApplicationBundleIdentifiers` (Debug and Release are separate), is
never uploaded, exported, or logged, and stays until a later choice pushes an
entry out. To clear it, quit BetterTile and run
`defaults delete com.lmckarma.BetterTile recentApplicationBundleIdentifiers`
(`com.lmckarma.BetterTile.debug` for Debug).

The Tabbed pane **Add App** picker uses that same catalog. Choosing an app
requests a new window first. A stopped app opens through public
`NSWorkspace.openApplication(at:configuration:)`, without activation, a new
process-instance flag, custom arguments, documents, URLs, or Apple events.
Launching an app does not guarantee a window. For a running app, the
coordinator first looks for an enabled **New Window** Accessibility menu item
with the public `AXPress` action. Otherwise it looks for Command-N using
`AXMenuItemCmdChar` (`N` or `n`) and `AXMenuItemCmdModifiers` equal to 0
(Command alone). Shift, Option, Control, missing modifier values, and the
NoCommand bit do not qualify. File is the first top-level menu after the
application menu, identified by position rather than the File title. The app's
localized name identifies its application menu even when Apple precedes it.
Bare Command-N qualifies only in this positional File menu. If that anchor is
unavailable, bare Command-N never qualifies. Complete window-title commands
retain their unique-match fallback across top-level menus. Without a safe
command, BetterTile uses reopen.
Discovery reads at most 32 menu-bar entries and 128 direct items per menu,
on a background task with a 0.5-second deadline. Before each read it sets the
public AX messaging timeout to at most 50 ms, bounded by the remaining budget;
it retains the existing hung-app gate. It opens no menu or submenu to discover lazy items. Disabled, ambiguous, missing,
or failed commands use the reopen or existing-window fallback. The selected command is
read and validated again before `AXPress`. No keyboard events are injected.

Choosing an app automatically requests a window without a consent question.
Exact **New Window** takes priority, then a recognized complete window title
(English **New Finder Window** / **New Viewer Window**, and the existing small
French, German, Spanish, Italian and Japanese **New Window** table), then a
allow-listed command-only ⌘N. Its title must be exactly **New**, **New Document**,
**New File**, or a recognized window title. The small generic-document table
also accepts French **Nouveau / Nouveau document / Nouveau fichier**, German
**Neu / Neues Dokument / Neue Datei**, Spanish **Nuevo / Nuevo documento /
Nuevo archivo**, Italian **Nuovo / Nuovo documento / Nuovo file**, and Japanese
**新規 / 新規書類 / 新規ファイル** in that system language. Every other title,
including **New Recording**, **New Event**, **New Card**, **New Note**, and
**New Message**, uses reopen, then **Use a window from this desktop** if no
eligible new window arrives. TextEdit's New Document can show an Open panel,
which is never auto-placed.

BetterTile stores no command answer. If no safe
menu command exists, BetterTile validates the selected process and bundle URL,
asks macOS to reopen the existing app through `NSWorkspace.openApplication`
at the running process's validated bundle URL, not a different installed or
browsed copy. The pane request disables activation and makes no preliminary
activation call. The request sends no custom arguments, documents, URLs or
Apple events, and does not request a new process instance. One request
dispatches at most one successful open operation: a dispatched command is never
followed by reopen. Reopening can restore a window or switch desktops; placement
cancels if the destination changes. A running app has 10 seconds to open a new eligible window; a cold launch has
30 seconds. Without an arrival, it offers **Use a window**.

Several instances use the active instance, then the frontmost instance in the
public on-screen window list. Without either, BetterTile offers explicit window
choices and reports **Several copies are running**. This reads process IDs and layers, never titles
or pixels. The pane publishes **Opening…** before asynchronous window inventory
or menu discovery. Automatic placement raises the new window only while the
user's request focus intent remains current. One MainActor-owned in-memory
record coordinates intent across all pending pane requests.
It knows their targets and expected launch, menu and reopen activations. Those
activations cannot become another request's user choice. Failed operations
clear their expectation; completion and cancellation unregister the request.
A genuine activation of another app suppresses raising, including if the user
later returns to the source app. The coordinator checks this after frame writes.

A fresh hit-tested mouse-down on any window, including a target, records the
latest user choice even when that app is already frontmost. The shared
listen-only event tap and its existing AppKit left-mouse-down fallback both
forward these choices. Observation remains enabled while any request is pending,
even with snapping and linked resizing off. The hit-tested window must contain
the point. The event must be within the request lifetime and no more than one
second old. Pointer
points and event timestamps remain transient.

After successful automatic pane placement, the shared record can restore the latest user app. The
coordinator sets the public Accessibility frontmost attribute on the chosen
process: the clicked window's process, or the process that activated. BetterTile
is inactive at that moment, and since macOS 14 a public
`NSRunningApplication.activate` request from an inactive app can be declined.
That request is only the fallback when Accessibility refuses. Without a known
process, only a single running copy of the app qualifies. A qualifying completed request keeps
its in-memory helper for at most two seconds after placement or the terminal
state, whichever is later. One expiry task releases it. A later target
activation can trigger the same one-shot restore during that window.
Restoration requires a requested target frontmost and a different latest user
choice. Explicit target clicks and newer app choices take precedence across
requests. Each genuine choice permits at most one restoration attempt across
all requests. The attempt is consumed before activation, and its activation is
expected rather than a new choice. A later target activation alone cannot
authorize another attempt.

The public keyboard-event counter (`CGEventSource.counterForEventType` with
`.combinedSessionState` and `.keyDown`) distinguishes newer keyboard switches to
a target and suppresses restoration after other newer keyboard input. Mouse
clicks, activation notifications and modifier-only events do not increment it.
Each recorded user choice takes a new baseline. BetterTile
reads only the aggregate count, not key codes, characters, event payloads or
text. Typing in Source can therefore conservatively leave a later self-activating
target frontmost. No keyboard event tap or repeated activation is added.
`request-focus` debug and info logs include the aggregate count, bundle IDs,
process IDs, request phase, choice source, restore reason and activation
result. They contain no window title, pointer point, key code, character or app
content. No intent or input history is persisted by
BetterTile. No permission, dependency, private API or network request is added.

The pane picker and Layout Gallery use BetterTile-owned nonactivating panels.
Showing or dismissing either panel does not activate BetterTile or restore a
previous app. The pane picker takes keyboard focus when the user opens it, so that
typing searches apps at once. Only keys pressed while it is open reach it, and
closing returns the focus to the window that had it. While the picker is open,
BetterTile reads the pointer position when the pointer moves, so that rows react
to it. It keeps no record of keys or positions. The Layout Gallery takes keyboard
focus only after a click inside it. The panels stay on their opening Space and close when
their pane, display, Space or Tabbed mode ends. For outside-click dismissal,
`SharedGestureEventMonitor` forwards the existing listen-only left mouse-down
point. If that tap is unavailable, `DragSnapController` forwards its existing
global NSEvent left-mouse-down monitor for other apps instead. Global AppKit
monitors do not receive BetterTile's own events. While either chooser is open,
its presenter also installs a local NSEvent left/right mouse-down monitor for
BetterTile windows and a global right-mouse-down monitor for other apps. The
local monitor observes synchronously before control dispatch and returns the
event unchanged. Dismissal removes both temporary monitors. The existing left
observation paths remain enabled even if snapping is off. Each path compares
only the transient screen point and timestamp with the panel frame and opening
time; inside clicks and delayed opener samples do not dismiss it. This adds no
permission, private API, saved pointer history or networking. Escape closes a
panel that has keyboard focus.

One in-memory request holds the chosen app's name, bundle identifier and bundle
URL; PID and launch date; destination display, pane, session, current Space and
generation; existing and arriving window identities and their request-local
arrival order; and a 10-second running-app or 30-second cold-launch deadline.
The public launch and menu APIs return no causal window identity. The user-approved
automatic policy accepts the first eligible new window ID in creation order
(or first-observed order without creation evidence) from the requested
process within the request deadline. Pane requests exclude every baseline
identity, other displays and desktops, multi-Space windows, dialogs, sheets and
fixed-size windows. For a running process, an exact creation callback or a resolved
creation-element token must identify the new ID after the request starts. A
restored pre-existing window cannot authorize automatic placement. After a new
process launch, its first eligible window can be placed without a callback.
Placement uses the existing coordinator transaction and brings the placed window
forward. This correlation is bounded policy, not proof that AXPress caused the
window; a concurrent new document of that same process can qualify.

Choosing an app closes the picker and shows progress in its pane. Existing or
unconfirmed windows retain explicit **Use here** / **Place window** choices.
The existing listen-only gesture stream can also confirm an unverified arrival
with hit-tested mouse-down, mouse-up within 4 points, and a focused-window read
250 ms later. Focus alone does not authorize that fallback choice. Points and
times stay only in memory. There is no new permission. With the shared tap off
or unavailable, the AppKit fallback also adds listen-only left-mouse drag and
mouse-up monitors while a request is pending, so that click can complete. The
picker
can expand current-desktop windows inline. Titles come from current observations
and are never saved. **Show App** activates the validated process. While choices
are offered, further arrivals remain reserved outside the layout.
Choices revalidate eligibility, app, current display and current-desktop membership through preflight and delayed placement. Picker
choices receive no cross-display drag exemption.

Cancel, owner loss, timeout and failed requests discard the destination. A
30-second in-memory guard retains the app identifier, PID/launch date when
known, and baseline window identities. On Tabbed desktops, newly observed windows of that request
stay floating, without measurement or frame writes, and another creation for
the same app waits for that guard to expire. The pane's explicit **Try Again**
action can repeat the request while retaining the earlier guard. Offering choices leaves this guard because the dispatched request may still
create another window. Successful automatic or explicit placement retains the
guard for further arrivals. After expiry, ordinary arrival
policy resumes; already observed floats remain floating. These records, titles and choices are never saved or logged.
Shutdown clears them. Cancelling does not quit the app or close its windows.
Placement and frame/layout Undo use the existing coordinator transactions;
Undo cannot reverse application launch or window creation.

**Launch at login** in General registers the BetterTile app itself as a login
item with the public `SMAppService.mainApp` API, only when the user turns the
switch on, and unregisters it when the switch is turned off. It adds no helper,
daemon, agent, privileged component or permission. macOS stores the state and
may ask the user to allow it in System Settings › General › Login Items; the
switch then offers that pane. BetterTile's configuration does not store it.

Accessibility is required to manage windows. Screen Recording is optional
for [Window Previews](#optional-window-previews) and
[Glide motion](#window-motion-and-focus). A new
permission or privileged component requires an explicit design review,
least-privilege justification, repository documentation, and an in-product
explanation before the system prompt appears.

BetterTile attempts one public, listen-only session `CGEventTap` for global
left-button gesture ordering only after Accessibility access is present. It
never calls the API that requests Input Monitoring. If the existing grant is
insufficient, tap creation fails, or a disabled tap cannot be re-enabled, both
gesture consumers return to their public `NSEvent` monitors automatically.
The tap copies only scalar position, button, modifier, timestamp, and event-kind
values to the main actor. It neither changes nor retains system events.
The optional Focus border uses the same tap, so that it can hide during a drag
and stay in sight after a click. The tap then also runs with drag snapping and
linked resizing off. Turning the border off stops it again.

The main actor uses public `NSWindow.windowNumber(at:belowWindowWithWindowNumber:)`
hit testing at mouse-down to keep BetterTile's AppKit controls out of native
window dragging and linked resizing. It compares the returned number only with
BetterTile's own windows and skips its click-through drawing. No foreign title,
geometry, or content is read. The number is discarded immediately; one Boolean
retains input ownership through release. Chooser and application-request
observations still receive those events. This adds no permission, private API,
dependency, log, persisted identity, or network use.

The tap can be turned off before launch, which returns both gesture consumers to
their `NSEvent` monitors:

```sh
defaults write com.lmckarma.BetterTile disableSharedGestureEvents -bool true
```

Quit and reopen BetterTile after changing the default. Restore the tap with
`defaults delete com.lmckarma.BetterTile disableSharedGestureEvents`.

When Layout Wheel's keyboard trigger is enabled, BetterTile uses matching local
and global AppKit monitors for modifier changes. The pair keeps the trigger
available whether BetterTile or another app receives the event. Matching key
monitors exist only from the start of the activation hold through the end of
that gesture. When only a mouse button opens the wheel, the modifier monitors
exist only while a wheel with more than one Wheel preset is open. They let one
modifier swap presets, and the wheel works without them. While that modifier is
down, BetterTile compares two readings of the public key-press count described
above, so a shortcut it cannot see does not swap presets. It reads no key code
for this. Matching pointer monitors exist only while the keyboard-triggered
wheel is open. A Right Control hold also installs local and global left/right
mouse-down monitors while pending or open. They use only the event kind and
cancel the hold so Control-click cannot apply a wheel command. They pass clicks
through and retain no events. Global monitors and the local modifier and pointer
monitors are observation-only. While the wheel is open, the local key monitor consumes only
Escape, Return, Tab, and arrow keys after the wheel handles them, so they do not
also activate BetterTile's own focused Settings controls. Other local keys pass
through, and no event delivered to another application is changed. The monitors
retain no system events and forward only the modifier set, key code, or pointer
position needed by the gesture state machine.

Layout Wheel activation diagnostics use the local unified log's `LayoutWheel`
category at debug level. Each hold records a process-local counter, scheduling
and deadline milestones, elapsed milliseconds, and one open, cancellation, or
skip outcome with a fixed reason. An open adds the wheel style, its size scale,
and whether a focused window was captured. An ignored trigger adds whether the
trigger is enabled, armed and idle. A release adds the number of pointer samples
received. These values distinguish delayed notifications and monitor failures
from a missed deadline. They contain no key codes, modifier values, pointer
positions or distances, selected commands, app or window identities, titles, or
event content. They add no
input monitoring, permission, file, upload, or persisted configuration.

Settings › Layout Wheel's Live preview installs one local AppKit key monitor
while the pointer is over the preview. It takes only Escape pressed in the
Settings window, and only while the rehearsal has something to cancel; every
other key passes through. It is removed when the pointer leaves the preview,
the preview disappears or leaves its window, or the window closes. It keeps no
events, logs nothing, and needs no permission, because a local monitor sees
only BetterTile's own events.

Tabbed mode installs local and global AppKit key monitors while a tab drag or
pane divider resize is in progress. They are removed when the gesture ends,
is cancelled, or the pane overlay hides. Auto-hide tab bars also install a
local and global key-monitor pair while any bar is revealed, so Escape can
dismiss the bars while the selected app keeps focus. That pair is removed
when all bars collapse, the presentation changes, or the overlay hides.
Both pairs forward only the key code. Escape cancels the gesture or dismisses
the bars; global monitors only observe it, and local monitors consume Escape
and pass other keys through. No other keys are acted on or retained.
The Auto-hide local monitor passes Escape through while a Tabbed chooser is
key, so its field editor can cancel composition or clear search before closing.

While a Tabbed desktop uses Auto-hide, its overlay also installs a local and a
global AppKit pointer monitor for mouse-moved and left and right mouse-dragged
events. The pair exists the whole time Auto-hide is active, not only while a bar
is revealed, so it receives every pointer move in every app. Each display with an
Auto-hide desktop has its own pair. For each event, the overlay reads only the
current pointer location and compares it with the strip areas. It reads no other
event content, and it does not change or consume the event. It retains no event
and no pointer location; only the strip's revealed or hidden state remains. The
pair is removed when the presentation leaves Auto-hide, when the desktop's Space
becomes inactive, and when the overlay hides. The monitors add no permission and
no prompt.

Layout Wheel also has an independent, disabled-by-default Middle Click trigger.
The user benefit is one-handed wheel activation. While the option is enabled,
BetterTile creates a dedicated public session `CGEventTap` for
`otherMouseDown`, `otherMouseDragged`, and `otherMouseUp`. It suppresses only
physical button 2 with the selected modifier predicate: no ordinary modifiers
for Middle click, or Option alone for Option + Middle click. The latter keeps
plain middle-click available to other apps. Every other button and modifier
combination passes through. The choice is opt-in and mutually exclusive. The
tap captures ownership at button-down and reserves drag/up even if Option is
released during the gesture. Keyboard activation blocks new mouse reservations;
a reserved mouse gesture blocks keyboard activation through its button-up. The tap forwards only scalar position, button,
modifier, timestamp, and event-kind values. It does not retain the system
event.

A disabled middle-click tap is re-enabled when no mouse gesture is reserved.
If recovery fails, the tap cannot start, or input continuity is lost during a
reserved gesture, BetterTile tears it down,
cancels any gesture it owns, and reports the failure in Layout Wheel Settings.
Keyboard activation remains available. The saved Middle Click preference is
preserved so BetterTile can retry after a later lifecycle or configuration
refresh. The separate recovery switch below prevents the suppressing tap from
starting without changing the saved preference:

```sh
defaults write com.lmckarma.BetterTile disableLayoutWheelMiddleClick -bool true
```

Quit and reopen BetterTile after changing the default. Restore automatic use
with
`defaults delete com.lmckarma.BetterTile disableLayoutWheelMiddleClick`.

BetterTile does not call the API that requests Input Monitoring for either tap.
Both taps have the signed-build validation recorded below.

The maintainer approved the expanded trigger scope: Option + Middle click changes the middle-click tap's suppression predicate, and
Right Control retains the virtual key code and raw side-specific flags.
It uses the public
`IOKit/hidsystem/IOLLEvent.h` masks and AppKit flags-changed events. Ambiguous
side identity cancels; it never falls back to either Control key. Right Control
remains hidden behind a validation flag until the actual keyboard and Jump
Desktop client have been checked. No additional event tap, permission, raw HID
access, network operation, or dependency is introduced.

The Option + Middle click extension has fake-system tests for the down-time
predicate, ownership through modifier changes, competing triggers, and failure
cancellation. On macOS 27.0.1, a signed Debug build applied Top Half in five
Option + Middle click trials and five Control + Option + Command trials with
a foreground fixture on the test display. Plain middle-click reached the fixture.
Mouse-first and keyboard-first ownership checks also passed. These trials used
synthetic system events; they do not validate physical Right Control identity or
Jump Desktop delivery. The approved scope covers Option + Middle click and
Right Control; physical keyboard and Jump Desktop validation remain required
before exposing Right Control without its validation flag.

Each tap has its own maintainer design and least-privilege review. The
left-button gesture tap is recorded in
[pull request #36](https://github.com/LMC-Karma/BetterTile/pull/36). The
suppressing middle-click tap is recorded in
[pull request #56](https://github.com/LMC-Karma/BetterTile/pull/56); pull
request #36 predates that tap and does not cover it.

Validation on macOS 26.5.2 confirmed that a personally signed build with
Accessibility granted created the left-button tap without an Input Monitoring
prompt and did not appear in the Input Monitoring application list. Validation
on macOS 26.6.2 confirmed the same behavior for the suppressing middle-click
tap. Middle-button events reached a browser canvas before enablement, were
reserved while enabled, and reached the canvas again immediately after
disablement. The Setup Assistant and Settings explain the observed event scope
before the Accessibility request.

Runtime dependencies are allowed after reviewing necessity, maintenance,
security history, license compatibility, update strategy, and removal cost.
Approved dependencies are pinned and recorded in
[THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md). Adapted code must have clear
provenance, compatible licensing, and attribution.

Sparkle is the sole current runtime dependency. It verifies BetterTile update
archives with an EdDSA signature. Its private signing key remains outside the
repository and GitHub Actions.

Dependabot proposes weekly update pull requests for Sparkle and for the
SHA-pinned GitHub Actions on `main` and `gh-pages`. It only opens pull
requests. Each one gets the same review as any other dependency change, and
nothing merges automatically. The repository allows only GitHub-owned actions
plus the reviewed Claude review action and its setup dependency, and requires
every action to be pinned to a full commit SHA.

## Build-time Metal Toolchain

The Layout Wheel compiles its shader with Apple's Metal Toolchain, an Xcode
component. CI checks the selected Xcode first and installs it (download or
cached import) only when it is missing. It uses
`xcodebuild -downloadComponent MetalToolchain` and a SHA-pinned `actions/cache`
dependency. Exported components are keyed by Xcode version, runner OS and
architecture. Cache entries are branch-scoped. Only Apple's developer
tool downloads and GitHub Actions cache storage are used. No user data or
release signing credentials are involved. This is a build dependency under
Xcode's license, not an additional runtime package or app permission.

The setup fails if download or import fails. Shell regression tests cover cache
misses, reuse, invalid exports and command failures; Debug and Release builds
check shader compilation. Removing the CI cache only causes a fresh download.

## CI build cache

CI reuses SwiftPM's `.build` directory to reduce repeated dependency downloads
and compilation in `unit-tests` (Debug). A fresh checkout gives every file a new
time, which would make the compiler rebuild everything. `Tools/ci/stamp-sources.sh`
gives each tracked file a time that depends only on its content. On the same
runner type, one build took 632 s without a cache. The next one, with two changed
files, took 71 s and compiled only those two files. A change that many files
depend on compiles more.
`app` does not cache its SwiftPM Release build: a warm cache saved only
6 s there, which does not justify the storage and the save step. Xcode
application builds do not cache DerivedData; its benefit has not been measured.
The existing Metal Toolchain cache remains available to all macOS jobs.

The cache uses GitHub's MIT-licensed `actions/cache/restore` and
`actions/cache/save`, pinned to `55cc8345863c7cc4c66a329aec7e433d2d1c52a9`
from the official `v6.1.0` tag, which runs on Node.js 24. This reuses the dependency already used
for Metal. The dependency review covers its CI-only scope, immutable pin,
trusted saves, cache isolation, and removal without build-command changes.
Pin updates require review; this change does not independently audit the
action's implementation or security history.

Pull requests restore caches but never save them. Only pushes to `main`,
scheduled runs on `main`, and manual workflow dispatches save. Dispatch requires
repository write access.
The Metal cache follows the same save rule. Cache access uses GitHub Actions'
cache service and runner credentials with `contents: read`; it adds no token
or repository write permission. Cached files contain dependency checkouts and
generated build files, not user data or release signing credentials. Caches
are not secret storage and can be read by pull requests under GitHub's cache
access rules. Nothing is added to the shipped app.

SwiftPM keys include runner OS and architecture, the full `xcodebuild -version`
fingerprint, job, configuration (Debug), `Package.resolved`, `Package.swift`, and source
commit. Fallbacks omit only the source commit, so changed dependencies or
toolchains cannot restore old build products. Every build and test command
still runs, including on exact cache hits; SwiftPM checks changed sources.
Cache misses run the existing commands from a clean build directory. Removing
the cache restores the previous build behavior. Local workflow checks cover
YAML syntax and the unchanged test timing rules; hosted cache behavior and
build-time measurements are maintainer checks with `workflow_dispatch` runs.

## CI runner recovery

`.github/workflows/rerun-unacquired.yml` uses `workflow_run` for completed CI
runs. It recovers GitHub runner-capacity failures without retrying tests that
ran. Only failed runs at attempt 1 or 2 qualify, so there are at most two
automatic reruns. GitHub's failed-jobs rerun also repeats dependent jobs such as
the required `test` aggregate.

The workflow has only `actions: write` (list jobs and rerun failed jobs) and
`checks: read` (read runner-acquisition annotations). All unspecified token
permissions are disabled. These permissions belong only to this Ubuntu
workflow; CI retains `contents: read`. Authentication uses the ephemeral
`GITHUB_TOKEN`, with no added secret, checkout, artifact download, cache access,
third-party action, or execution of PR code. It reads job metadata and check
annotations through GitHub's API and sends only the run ID for a rerun. No app
user data or release credentials are involved.

The decision checks jobs from the event's exact attempt. Excluding `test`,
every failed or cancelled job must have an empty steps array, or only unstarted
step placeholders and an annotation containing `not acquired by Runner`.
Missing step data blocks recovery. Any step with execution evidence blocks
recovery even if a runner annotation is also present. This preserves the
no-retry rule for flaky tests. If only the aggregate failed, no rerun occurs.
Before posting, it checks that the same failed attempt is still completed.
Payload values enter through environment variables, with numeric ID and attempt
validation. API paths stay within the repository; payload URLs are never fetched
and annotations are parsed as data, never executed.

Review this privileged trigger and its filters when changing it. Local checks
replay the decision against recorded capacity failures and real test failures,
and exercise refusal paths with fixtures. Token permissions, event delivery
and the rerun POST remain post-merge checks; local verification never posts a
rerun. Remove or disable `rerun-unacquired.yml` to stop recovery and remove its
write permission. Normal CI checks continue without automatic recovery.

The Ubuntu `guards` job installs `libxml2-utils` from Ubuntu's package archive
for the portable appcast test's `xmllint` command. It is a CI-only system tool
under libxml2's MIT license, with no shipped dependency or added token permission.
The test uses fixture XML and a stubbed network command. Remove the install step
and move the appcast test back to macOS to remove this build-time dependency.

## Saved Layout files

Only layout format version 2 is accepted. An unsupported layout remains in the
library as an unreadable entry with a reason. Reading, Import, Apply and
Automatic Apply refuse it without rewriting, renaming or deleting the file.

`App Groups.json` is a local file beside the Saved Layouts folder. It stores
group names, app display names and bundle IDs only. BetterTile never sends it
anywhere. Layout exports may embed the App Groups they use in an export-only
`appGroups` member. This adds no permission,
network use or dependency.

The Saved Layouts page stores its expanded/collapsed display-binding section as
`savedLayoutsBindingsExpanded` in the app's local UserDefaults. It defaults to
collapsed and contains only a Boolean. It is not exported or uploaded and does
not enable Automatic Apply. Removing the key restores the default.

Two more local UserDefaults values belong to the Features page.
`BetterTileSavedLayoutsEnabled` is a Boolean. While it is false, BetterTile does
not watch the layout library or read the list of installed apps for App Groups.
`BetterTileLastSwitcherShortcut` is the name of the last Window Switcher
shortcut choice. Neither is exported or uploaded, and neither adds a permission.

The Saved Layouts editor lets users prepare and exchange a layout without
capturing or controlling live windows. This is the user benefit for storing
app assignments. The editor stores local declarative files;
it adds no executable configuration, network endpoint, runtime dependency,
permission, private API, or application launch.

A library file stores a versioned `SavedLayoutDocument`: layout name, mode
(`manual`, `bento`, or `tabbed-v1`), pane gap, slot IDs, app bundle IDs and
App Group names in ordered `prefer` lists, `extraWindows`, `keepForNewWindows`,
relative rectangles, split axes and ratios, Tabbed tab groups, selected slot,
and deliberate floats. BetterTile writes header comments on save. Application
names, installation URLs, native display or Space IDs, process IDs, window IDs,
window titles, document paths, and AX handles are not copied into library files.
The shared application picker supplies bundle IDs. Resolved app names and
installation URLs are used for presentation only and stay in memory.

Library files live in `~/Library/Application Support/BetterTile/Saved Layouts/`.
Debug uses the separate `BetterTile Debug/Saved Layouts/` directory. Files
remain until the user deletes them. There is no telemetry, upload, retention
service, or automatic purge. Import reads the file the user selects and keeps
it unchanged; Save As creates a library copy. Export writes JSON only to a
user-selected destination through a native save panel. Exported files remain
at that destination until the user removes them. They can disclose the user's
chosen layout name and desired apps if the user shares them. A Saved Layout that
the user applies can open the apps that it names, as described under
[Desktop Workspaces](#desktop-workspaces).

Reviewable rationale: keep storage in the app layer and reuse the Core
validator for every editor/import/export boundary. This avoids a second
configuration schema and keeps OS identities out of persistence. Generated
file names separate names from paths. Existing files are atomically replaced
only after a byte comparison under native file coordination. External edits
block save/delete; invalid input and write failures retain the source file
and last valid draft. This protects normal coordinated external editing;
the editor does not watch files. The app-owned action catalog observes changes
with public file-system sources, as described below. The library uses regular
files, rejects symlink input, and enforces a 1 MiB input limit before decoding.
The most recent rejected input within that limit remains in memory until
another invalid read replaces it or the editor session ends; oversized or unreadable input stays on disk without an unbounded read.
No recovery copies or source paths are persisted elsewhere.

During a Saved Layouts canvas drag, BetterTile installs a temporary local
`keyDown` monitor. It runs only during the drag, reads only the key code to
detect Escape, and consumes Escape. BetterTile removes it when the drag ends.
It retains nothing and adds no permission. During the drag BetterTile also reads
the system-wide time since the last key-down using
`CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)`.
It reads no key identity and does not retain the timing value.


Automated editor tests cover app-assignment payload minimization, validation,
geometry and state transitions, byte conflicts, invalid reload/import,
read/write/export failure preservation, and library ownership. Offscreen native
Settings tests use isolated temporary storage and no live Accessibility.
[Saved Layouts](SAVED_LAYOUTS.md) documents the UI and exact schema.

### Saved Layouts Apply, Undo, and Save Current Layout

Apply arranges windows on one display's current desktop. An Apply that the user
starts first brings the windows that its panes miss. "Apply brings its windows"
and "Moving a window to another desktop" under
[Desktop Workspaces](#desktop-workspaces) describe when and how. It can also reuse
a window matching a preference from another visible display when it is unreserved
and belongs to no Adaptive or Tabbed pane there. Exact current-desktop membership
and both displays are revalidated. Automatic Apply uses only the target display. It
never launches an app, requests a window or takes one from another desktop. Ignore
rules exclude windows. An Apply that the user starts first leaves a full-screen
app on its own display. Full-screen apps on other displays stay in full screen.
Tabbed requires Stage Manager to be off. Apply does not check or change that
system setting. It waits up to three seconds for a target that is settling,
and tries up to three times, or up
to six times while each try shows a new size limit of an app. It
replaces a layout that waits for Repair Layout.

Window writes go through `WindowCoordinator` and revalidate participants.
Owner-guarded batches revalidate before each window's frame write and each
rollback write, including required and hidden Tabbed windows. If ownership
changes after a partial write, restoration stops. An Apply result then names
Undo; other results require Repair Layout on the affected desktop. Unguarded batches retain concurrent
application writes.

An app can answer a window move after Apply has tried the layout again.
To recognize that reply, BetterTile keeps the last requested frame for
each window in memory until the command ends. It uses the existing
window identities and frame checks. It requests no additional access.
It neither saves this list nor sends it anywhere. A move that looks
exactly like an app reply can still be mistaken for one.

Escape cancels through the final input checkpoint before session commit,
including input queued during frame writes. Once final validation and session
commit begin, a later Escape does not cancel that Apply. Cancellation restores
the pre-Apply frames while the same desktop owner remains valid. Recovery
accepts the frame an app actually took when it resized in steps. A newer
move or a replacement window still blocks the old write. If the displays
change, BetterTile checks the window identities again when recovery
resumes. Restore also checks Per-App Rules and the original window on
each individual retry. At the final input check, AppKit handles other
queued input as usual.
Apply revalidates the desktop owner and coordinator mutation generations before
committing the session. This uses no additional event tap, permission or
keyboard history.
Undo restores the previous session and frames only while the mode, preset and pane
membership of the touched desktops have not changed. If one of them does not show, Undo goes
there first, with the desktop shortcuts and the checks of Apply. It moves no window for that.
A transferred window's source desktop is included in this check. A repeat Apply
that writes no frame and changes no session keeps the original Undo checkpoint.
Save Current Layout and Update
from Current Desktop read eligible windows and save relative geometry and app
preferences, without titles, document paths, display, desktop or window identity.
Following a layout is in memory only.

During Apply, local and global AppKit key-down monitors detect Escape. They read
only the key code, retain nothing, and are removed when Apply ends. The **Choose
Window** list displays live window titles. Those titles stay in memory and are
never saved, exported, or logged. Snapshots from `knownWindows()` used to report
windows on another desktop also stay in memory only.

### Saved Layout position hints

User-started Apply optionally stores `Saved Layout Positions.cache` in the
Saved Layouts support folder (separate Debug directory as above). It holds
normalized verified post-commit frames, keyed only by library file name and
slot ID. It holds no native window ID, PID, window title, document content or
additional bundle data. It does not monitor later user adjustments. This local
cache improves repeated same-app window matching after relaunch. It is not
uploaded, exported or added to configuration schema 12 or layout files.

Reads reject symlinks, nonregular files, invalid paths, versions and rectangles,
and are bounded to 256 KiB. Invalid or oversized caches are ignored and preserved;
cache failures never block Apply. Coordinated atomic writes prune missing layouts
and evict older library entries to remain within 256 layouts and the byte bound.
Delete removes that layout's hints. Update retains only unchanged slot-ID/app
pairs. Undo conditionally restores prior hints only after a successful restore,
and cannot overwrite a newer write. Failed and rolled-back placements save nothing.
Removing this optional cache resets the hints. Preview reads the same eligible
plan as Apply without starting requests, creating reservations or writing windows.

### Saved Layout actions on this Mac

`Layout Actions.json` sits beside `Display Triggers.json`, outside the Saved
Layouts folder. It is optional and keyed by the library file name. Each entry
holds one keyboard shortcut (virtual key code, modifiers and its key label) and
two booleans: show in the menu bar panel and show in the Layout Wheel. It holds
no window titles, IDs, PIDs, frames, app bundle data, display identity or history.
The benefit is Apply without opening Settings. Nothing is uploaded or included
in a layout import/export, and configuration schema 12 is unchanged. Older
builds ignore the separate file.

Reads reject links, nonregular files, unsupported versions, more than 1,024
entries and files over 256 KiB, with a bounded read. Invalid data is ignored and
kept; writing remains blocked until it loads successfully. Coordinated writes
compare the last-read bytes before atomically replacing the file. A layout's
entry is removed when a readable library confirms its file was deleted or
renamed. A missing folder retains the settings until it can be listed again;
absent layouts cannot register actions. Renaming the layout's displayed name or
updating the same file retains its settings.

While the runtime action catalog is active, public Dispatch file-system sources
watch at most two directory roots: the library and its surviving parent. One
public FSEvents stream observes file changes below the configured parent once
that parent exists. The roots and stream count do not grow with the library.
No layout file descriptor is kept open. In-place edits, atomic replacements and
folder recreation trigger coalesced metadata checks, including with Settings
closed. Dropped events and root changes force a rescan and reattach the stream.

The stream starts at current events; it does not request filesystem event history.
Unrelated sibling paths are discarded after filtering and are not logged or
saved; their contents are not read. File identity and modification/change
timestamps remain in memory. Missing parents are followed with directory sources
rather than a recursive stream over unrelated Application Support folders.
There is no repeating timer. Stop, shutdown and destruction cancel pending work,
release the stream and its callback context, and close directory descriptors.
If the stream cannot start, directory additions/removals remain observed and
Reload retries full file observation. Existing bounded reads and file validation
still apply. This uses only local metadata and declarative layout data; it adds
no permission, third-party dependency, networking, persisted user data or AX
inventory.
The existing Carbon hot-key monitor registers local layout shortcuts alongside
window-action shortcuts. Recording suspends dispatch. Conflicts with BetterTile
bindings and known system combinations are refused; Carbon registration failure
is shown inline. Public APIs do not expose every user-defined system/other-app
shortcut, so Settings explains that limit. Input is not recorded or uploaded.
The target-display provenance is in memory for this session only: a managed
focus observation or a BetterTile action can remember a display; reconciliation,
launch initialization and display refresh cannot. Disconnect clears it.

### Saved Layouts display bindings

The Saved Layouts card can bind a layout to one display in an exact display set.
This adds local data that can identify the user's hardware.

- **What is stored.** For each display in a bound set: the display UUID, vendor
  number, model number, **serial number** (0 when the display reports none), a
  built-in flag, the display name, and its frame. The binding also stores the
  layout file name and two switches that are off by default.
- **Where.** `Display Triggers.json` in
  `~/Library/Application Support/BetterTile/` (`BetterTile Debug/` for Debug),
  next to the Saved Layouts folder. It is never uploaded, exported, logged, or
  added to a layout file. There is no telemetry.
- **How long.** Until the user presses **Remove** for the binding, selects the
  delete dialog’s **Also remove this layout’s display binding** checkbox, or
  deletes the bindings file. Deleting a layout file alone keeps its binding.
  Settings lists it as "Layout missing" with **Remove**. Automatic Apply silently
  skips a missing layout on connect; an existing but unreadable layout still
  reports a failure.
- **Source.** Public CoreGraphics and AppKit calls only. No private API.
- **Handling.** The read is limited to 256 KiB. BetterTile refuses a symbolic
  link or a folder, accepts only a plain `.json` layout file name, and writes
  through native file coordination after a byte comparison. A corrupt or
  newer-version file is reported and kept; BetterTile never overwrites it.
- **Not added.** No permission, dependency, or network use. The two switches
  are off by default; they enable the automatic Apply described below.

#### Automatic Apply

With **Apply when these displays connect** on, BetterTile applies the layout
to the bound display after the display set connects. This is a window write that
the user did not trigger at that moment, so it is limited:

- **Opt in.** Each binding starts off. Only an exact display-set match applies. An
  uncertain match only offers an Apply button.
- **Same engine.** It uses the Apply path of **Apply**: current desktop of one
  display, revalidation before every write, one Undo step for each display. It
  never opens or launches an app, and
  never moves a window from another desktop. It does not request new windows.
- **Stops on input.** While it waits or applies, a temporary AppKit mouse-down and
  key-down monitor cancels it. The monitor reads the event kind only, keeps
  nothing, and is removed when the wait ends. It is not installed otherwise.
- **No loop.** One connect applies once. A failed attempt, or one that input
  cancelled, is not retried, and a repeated display notification does not
  start another. One bounded exception: when a display change interrupts a
  started attempt before it places any window, the same task waits for the
  display hold to settle and the display to be ready, revalidates the binding,
  and applies once more. Input still cancels that wait and attempt. The wait
  lasts until the hold ends, then at most the settle limit. A second
  interruption, a lock or a session switch gets no further attempt.
- **Data and permissions.** No new permission, private API, dependency or
  network use. It reads window frames through the same Accessibility path that
  Apply uses, and only while a wait is pending. It also reads the frontmost app’s
  bundle identifier through NSWorkspace and observes session active/resign
  notifications to hold attempts at the lock screen or during a switched-out
  session. A hold cancels a started automatic Apply and blocks further frame
  writes, including restoration. Unused pending attempts settle again after
  the user returns. A started attempt is not retried after a lock or a session
  switch; only the display-change continuation above applies. Cancellation
  shows no result pill while the session is held. If windows were left
  changed, the result appears once after return; after an incomplete recovery
  it names Undo.
  These transient identifiers and notifications are not stored or logged.
- **Visible.** When windows change, a Result pill offers **Undo** and **Details**.
  Nothing to place or an already arranged layout produces no pill.

Tests cover the matcher, the file format, unknown keys, bounds, corrupt and
conflicting files, atomic writes, and the card states with a fake display reader.
Real multi-display behavior and identity values on real hardware remain manual
checks.

## App icon customization

The App icon picker saves a local `BetterTileAppIcon` preference and changes
BetterTile's Dock and Finder icons through public AppKit APIs. Dark, the
default, is saved as `dark` only while the pinned Dock tile must stay flat Dark:
after another icon was shown in the current Dock session, or while a custom
Finder icon remains. [Dark and Dock sessions](#dark-and-dock-sessions) describes
when BetterTile removes it. A value that a newer version saved stays. A missing
preference means Dark. A Finder override
writes generated icon data and Finder metadata at the running app bundle's
root. It requires a writable app and never requests elevation. A failed write is
reported in Settings when the user selects an icon, or resets Startup to its
default while an icon choice is saved; the saved choice remains available for
the Dock and for the next launch. After writing a custom Finder icon, BetterTile
records the style, app build, and bundle path in the local
`BetterTileFinderIconRecord` preference. It includes a SHA-256 digest when it
can read the written icon data. On launch, BetterTile skips rewriting a saved
alternate icon when the record matches the style, build, and path and a custom
icon is still present. When BetterTile launches with Classic or Ice Blue saved,
it replaces an existing custom Finder icon only if the record names the current
bundle path and the icon's digest matches. Selecting Dark, launching with Dark
saved, or Reset clears a custom icon only if its digest matches the record. A
launch without a saved choice also runs this Finder step when a record exists,
so a copy of the app whose icon was recorded clears that icon after Dark was
picked in another copy. Selecting Classic or Ice Blue in Settings can replace
an icon the user set in Finder. The record stays on the Mac.

This operation does not change the executable, Info.plist, signed resources, or
signing identity, and does not re-sign the app. Ordinary signature verification
passes in the isolated integration test. In that test, strict signature
verification failed with BetterTile's Finder override in place and passed after
a direct call to `AppIconStyle.dark.updateFinderIcon` removed it. Release
packaging retains its existing strict checks. No permission, private API,
dependency, telemetry, or network request is added. See [icon validation and
limits](icon-composer/README.md#finder-metadata-and-signature-checks).

### Dock tile plug-in

A pinned Dock tile can keep showing a cached icon after the app's Finder icon
changes. BetterTile therefore bundles
`Contents/PlugIns/BetterTileDockTile.docktileplugin`. The Dock loads it through
AppKit's public `NSDockTilePlugIn` extension point. Once loaded and attached to
a pinned tile, it can draw the chosen Classic or Ice Blue icon while
BetterTile is closed or while it runs with Show Dock icon off. Under the [code
injection rule in
SECURITY.md](../SECURITY.md#private-apis), a macOS process that loads a
BetterTile plug-in into itself through a public, documented macOS extension
point is not code injection. The maintainer approved this one.

The plug-in reads the app's bundle identifier, the `BetterTileAppIcon`
preference, and the matching bundled image when needed. If there is no saved
choice or the image cannot load, the Dock supplies the icon. Without a saved
choice, the Dock supplies Dark in the current macOS icon style, including Clear
and Tinted. When a saved `dark` value is present, the plug-in draws a flat Dark
image. See [Dark and Dock sessions](#dark-and-dock-sessions) for when `dark` is
saved. BetterTile posts a local distributed notification named
`<bundle identifier>.appIconChanged` when it applies an icon, including at
launch. The notification carries no payload.
The plug-in then rereads the preference and redraws if the choice changed or
the last draw failed. It sets no preferences, opens no network connection, and
needs no permission.

In development-signed Debug checks, the Dock sometimes loaded the plug-in
before BetterTile launched and sometimes waited until it launched. After one
app bundle replacement and Dock restart, the tile showed the primary icon until
BetterTile launched. Login behavior for a notarized build is not yet verified.

The Dock can host plug-ins from several apps in one helper process. A crash in
that process can interrupt every plug-in it hosts. In the Debug check on macOS
27.0.1, BetterTile's plug-in ran in a helper process of its own, with a memory
footprint of about 12 MB. The plug-in stayed loaded in that helper after the app
was moved to the Trash, until the Dock restarted. macOS showed a "Dock Tile
Extension Added" notification at first load. BetterTile has no switch of its own
for the plug-in. To turn it off, open System Settings → General → Login Items &
Extensions. Under Extensions, select By App. Click the info button next to
BetterTile, then turn off Dock Tile. In the Debug check, the pinned tile then
showed the primary icon while BetterTile was closed. Security tools that list
login persistence, such as KnockKnock, also list Dock tile plug-ins.

A source test checks BetterTile's plug-in code for constructs that can trap,
such as force unwraps and assertions. The release script signs the embedded
plug-in. It stops the release if the plug-in binary refers to a Swift isolation
check, assertion, `fatalError` or `try!` failure symbol, or contains a trap
instruction (`brk` or `udf` on arm64, `ud2` on x86_64). These checks cover
BetterTile's code, not the system frameworks that the helper also runs.

### Dark and Dock sessions

A picture cached in the Dock session stays on a pinned tile after the plug-in
hands the tile back to the Dock. In Debug checks, a tile that had shown Ice Blue
or Classic kept that picture after a switch to Dark. None of the five refresh
calls tested removed it. A Dock restart cleared it. So when Dark follows
another icon, BetterTile keeps `dark` saved, and the plug-in keeps drawing flat
Dark, until the Dock has restarted.

BetterTile saves a second local preference, `BetterTileDarkWaitsForDock`, next
to `dark`. It holds either `pending` or the identity of a Dock session:
`<process identifier>:<start seconds>.<microseconds>`. BetterTile finds the
Dock with `NSRunningApplication` and reads its start time with the public BSD
`sysctl` call (`CTL_KERN`, `KERN_PROC`, `KERN_PROC_PID`). This reads only the
Dock's process table entry, needs no permission, and sends nothing anywhere.
BetterTile compares identities for equality only, so a clock change cannot
release the flat Dark tile early. It reads the Dock identity only when applying
Dark needs to pin or compare a Dock session while a value is saved: `dark`
(also one that the same apply just wrote) or a value that a newer version
saved.

- `pending` means that another icon may be cached in a Dock session that
  BetterTile has not identified. BetterTile sets it when it applies Classic or
  Ice Blue. While `dark` or a newer version's value is saved, it also sets it
  when Dark is applied and a custom Finder icon remains on the app (also after
  a failed clear), or when the Finder icon record names another copy of the app
  that still has a custom icon, or whose icon BetterTile cannot look up.
  `pending` never releases the flat Dark tile.
- An identity is set when BetterTile clears its own Finder icon, forgets the
  record of this copy with no icon left, applies Dark with `pending` saved and
  no custom icon, or launches with a `dark` from an earlier version and no
  marker. In the first, second and last cases, the marker is `pending` when the
  Dock identity is unknown. A clear or forget writes `dark` when no value is
  saved; BetterTile never overwrites another saved value.
- BetterTile removes `dark` and the marker at the first launch or Dark pick in a
  different Dock session, when no custom Finder icon remains and no record
  names another copy with a custom icon. An explicit Dark pick or Reset with no
  marker and no custom icon removes `dark` at once. Reset never removes the
  marker by itself.

The check of another copy reads only whether that copy's `Icon\r` file exists
at the recorded path, with `lstat`. It reads no icon data from it. Only "no
such file" or "not a folder" counts as absent. Any other error, such as denied
access, counts like an icon that is present, so the flat Dark tile stays. The
check of BetterTile's own `Icon\r` uses the same rule. The check runs on the
main thread when BetterTile applies the icon, for example at launch.

The check of another copy skips the user's Desktop, Documents and Downloads
folders, iCloud Drive (`~/Library/Mobile Documents`), cloud storage folders
(`~/Library/CloudStorage`), and other volumes (`/Volumes`), so it does not look
inside those locations. BetterTile decides this from the path text, after it
removes a leading `/System/Volumes/Data`. It then looks up each folder of the
recorded path with `lstat`, which never follows a symbolic link. If the app or a
folder above it is a symbolic link, the check stops there, because the link can
lead into one of those locations. A copy that is skipped is not checked and
counts as having no icon, so it never holds the flat Dark tile. Its own pinned
tile can then show its own icon until it opens. In a live check on macOS
27.0.1, writing BetterTile's own icon into a copy inside `~/Downloads` raised
the Downloads prompt. That is existing behavior of the Finder icon write, not of
this check.

When BetterTile launches before any Dock runs, the identity is unknown.
BetterTile then observes `NSWorkspace.runningApplications` with
key-value observing until a Dock runs, applies the icon once more, and stops
observing. It logs that event once. A Dock restart while BetterTile runs is
seen at the next launch or icon pick.

Three cases never release the flat Dark tile: another copy of the app that
keeps Classic or Ice Blue at the recorded path and never opens again (open or
delete that copy), a recorded path that stays unreadable (open or delete that
copy, or restore access), and a custom Finder icon left on the app (remove the
custom icon). The Settings caption then says that the pinned icon follows after
the Dock restarts, which is not true until that copy, access, or icon is fixed.
Both preferences stay on the Mac.

## Distribution

Since 0.7.0, public beta builds are signed with the maintainer's Developer ID
Application certificate (Team ID `2BZVM9DDGQ`), use the hardened runtime with no
added entitlements, and are notarized by Apple. The app and the disk image
carry stapled notarization tickets, so Gatekeeper opens them after one
confirmation. The certificate requirement pins that team, so macOS recognizes
successive releases as the same application for Accessibility.

Betas 0.4.1 to 0.6.3 used the self-signed `BetterTile Beta` certificate, and
0.4.1 was the transition from the earlier ad-hoc identity. 0.7.0 is the
transition to Developer ID: it requires one new Accessibility grant, which its
release notes explain.

Sparkle independently authenticates update archives with the EdDSA key built
into the application. That key is separate from the code-signing certificate,
so the 0.7.0 transition kept the EdDSA key. The Developer ID private key, the
notarization credentials and their recovery details are not stored in the
repository or CI. Certificate loss, compromise, or a change of team breaks the
stable application identity and requires a warning and focused release tests.

The unsigned `CODE_SIGNING_ALLOWED=NO` builds produced by CI and by the release
script's internal build step are validation builds only and are never
distributed. The distributed signature is applied solely by
`Tools/release-beta.sh`; see [docs/RELEASING.md](RELEASING.md).

Release signing credentials and their recovery details stay outside this
repository and CI. Publishing requires an authorized release environment and is
never automatic.

Release builds contain only arm64 code for BetterTile and require macOS 26.0
or later. Sparkle's appcast hardware requirement keeps Intel installations on
the last compatible universal release. Before a release is created, the release
script requires the current public feed and checks that the generated feed
keeps every earlier item unchanged and the universal build without a hardware
requirement, so a failed or empty feed read cannot remove Intel installations'
update path. Sparkle's embedded helpers remain
universal. The release executable is stripped before signing. Its matching
dSYM stays beside the local release artifacts, outside the app and DMG; it
contains full symbols and source paths and is not uploaded by the script.
Dry runs use a disposable EdDSA key file and a temporary app public key,
without reading the release signing key or changing tracked key material.
