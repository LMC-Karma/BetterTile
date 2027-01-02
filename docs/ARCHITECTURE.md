# Architecture

Product text uses **Adaptive** instead of Bento, **Manual** instead of Native, **Resize Preview** instead of Ghost Preview, and **Repair Layout** instead of Repair Bento or Repair Tabbed.

BetterTile separates deterministic placement policy from macOS side effects.

## About this document

This document describes how BetterTile is built: its layers, coordinate model,
window-mutation rules, and the design of each major feature. Read it before you
change a layer boundary, a coordinate conversion, a window mutation, an
application integration, or the update path. The rules in
[AGENTS.md](../AGENTS.md) summarize the layer limits. Product behavior and terms
are in [CONTEXT.md](../CONTEXT.md).

**Terminology.** In code and in this document, **Bento** is the code name for
the product's **Adaptive** mode. Type names, identifiers, and the `"bento"`
configuration value keep the old name. Product text, such as Settings and
release notes, says Adaptive. [CONTEXT.md](../CONTEXT.md) records this rule.

Sections:

- [Layers](#layers): The three layers and what each owns.
- [Application-level integrations](#application-level-integrations): How the app delegate owns Sparkle and other application-level work.
- [Feature switches](#feature-switches): The features that a user can turn off, and the setting behind each switch.
- [Time source](#time-source): The clock that Core and the app use, and how tests control it.
- [Coordinate model](#coordinate-model): Logical top-left points in Core, and conversion at the macOS boundary.
- [Snap Zones](#snap-zones): Zone selection and activation areas for drag snapping.
- [Window drag drops](#window-drag-drops): How one window drag becomes one drop decision.
- [Space boundary](#space-boundary): Which windows BetterTile manages and how it follows Spaces and displays.
- [Popup and fixed-size windows](#popup-and-fixed-size-windows): Windows that float and never join a layout.
- [Event ordering](#event-ordering): How display, sleep, window, and input events are ordered and settled.
- [Minimum sizes](#minimum-sizes): How BetterTile learns and applies window minimum sizes.
- [Unresponsive applications](#unresponsive-applications): How hung applications are kept from blocking window work.
- [Bento](#bento): The Adaptive layout tree, its reducers, and its resize and placement rules.
- [Tabbed panels on native Spaces](#tabbed-panels-on-native-spaces): Tabbed panes and their overlays on native Spaces.
- [Overlay appearance](#overlay-appearance): Overlay panels, including the pane application picker.
- [Linked resizing](#linked-resizing): Shared boundaries and linked resize behavior.
- [Window motion and focus](#window-motion-and-focus): Glide, the Focus halo, the Focus border and dimming.
- [Configuration](#configuration): The configuration file, schema, and migrations.
- [Saved Layouts](#saved-layouts): The Saved Layout document, its validation, and how a layout is applied.
- [Desktop Workspaces](#desktop-workspaces): Workspaces, Save and Restore Setup, Settings search, Window Switcher, Desktop Bar and window previews.
- [Security](#security): The security rules that affect the architecture.

## Layers

1. **BetterTileCore** owns geometry, actions, Bento placement, linked resizing, frame history, shortcut/configuration models, and migrations. It has no AppKit or Accessibility dependency. It contains no updater API and must not gain one: updating is a distribution concern, not placement policy.
2. **BetterTileMacOS** owns Accessibility, window-system integration, coordinate conversion, and window mutations. `AccessibilityWindowSystem` rejects scaled Stage Manager artifacts as windows and resolves a validated thumbnail group to one real member for the ordinary drag path. It also publishes AX window events. `WindowCoordinator` owns rollback-capable frame transactions and self-event suppression, and AppKit panels provide hover-only dividers and reusable ghost previews.
3. **BetterTileApp** owns the SwiftUI/AppKit application lifecycle and application-level UI integrations: the menu-bar and searchable sidebar Settings scenes, the main menu and status item, alerts, permission guidance, immediate visible-window reconciliation, shortcut registration, drag-snap lifecycle, Sparkle's `SPUStandardUpdaterController`, and user-requested `NSWorkspace` actions such as opening the Applications folder or the feedback form.

## Application-level integrations

The app delegate owns `SPUStandardUpdaterController` and implements
`SPUUpdaterDelegate` directly. This is an intentional clarification of the layer
boundary rather than an undocumented exception.

The shared Xcode target has two application identities. Debug actions build
**BetterTile Debug** with `com.lmckarma.BetterTile.debug`; Release and Archive
build the public **BetterTile** identity. Each identity has separate
configuration and `UserDefaults` storage. At launch, the app asks to quit a
running sibling variant before the model registers shortcuts or Accessibility
observers. This keeps one window manager active without adding another target
or scheme.

The only other target is `BetterTileDockTile`, a Dock tile plug-in that the app
embeds in `Contents/PlugIns`. The Dock loads it and keeps a pinned tile on the
chosen Classic or Ice Blue icon while BetterTile is not running, and also while
it runs with Show Dock icon off. Without a saved choice, the plug-in leaves the
tile to the Dock, which draws Dark in the current macOS icon style. The app
saves `dark` after another icon was shown, so the plug-in draws flat Dark over a
picture cached in the Dock session, until the first launch or pick in a
different Dock session. `DockSession` in `BetterTileMacOS` reads the Dock's
identity (process identifier and start time); `AppIconStyle.apply` in the app
owns the rules. The plug-in compiles `Sources/BetterTileApp/AppIconStyle.swift`,
`Sources/BetterTileApp/DockTileRefresh.swift`, and its own file, and links no
package library. Its entry point is nonisolated and moves each call to the main
queue without an actor isolation check, because the Dock can host several apps'
plug-ins in one helper process and a failed check would stop all of them. Debug
and Release use different Objective-C class names, so one Dock helper can load
both. Both targets take their version and build from the project-level settings.

There is deliberately **no updater service type and no updater API in
BetterTileCore**. Sparkle is an application-lifecycle integration in the same
category as the status item and the main menu, and an indirection layer would
add a seam without adding a decision.

What is extracted is only the framework-independent *decisions* those
integrations make, in `BetterTileMacOS/ApplicationUpdatePresentation.swift`:
`UpdateIndicator` (how updater outcomes retain or clear the available version
shown by the app UI),
`FeedbackLink` (what the feedback URL may contain), and `ApplicationVolume`
(whether the app must ask to be moved out of the disk image). These are pure,
import neither Sparkle nor AppKit, and are unit tested. The app delegate remains
responsible for translating Sparkle's callbacks into those inputs, persisting
the small reminder state, and applying the results to real AppKit objects.

Sparkle's own update UI, download, installation, bundle replacement, and
relaunch are validated as manual release checks; see
[RELEASING.md](RELEASING.md).

Sparkle starts only in Release. Debug keeps the framework embedded through the
shared target, but it has no feed URL, updater controller, update settings, or
manual update command.

`ConfigurationStore.load` returns defaults only for a confirmed missing file.
Lookup, read, decode, schema, and validation failures propagate to the app model.
The model retains the load error for its lifetime and blocks delayed saves,
explicit flushes, and shutdown saves. Settings shows a persistent explanation
independent of action status. Runtime configuration changes remain usable for
the session. Restoring a valid file and relaunching resumes normal saving.

## Feature switches

`AppFeature` in `FeaturesSettings.swift` lists the parts of the app that a user
can turn off. It stores nothing. `BetterTileModel.isOn(_:)` and
`setFeature(_:_:)` read and change the setting that each feature already has:

| Feature | Setting |
| --- | --- |
| Drag Snapping, Linked Resizing, Layout Wheel, Focus Effects | `configuration.json` |
| Window Switcher | Its shortcut in `UserDefaults`; off is the choice Off |
| Dock Window Previews, Desktop Bar | Their values in `UserDefaults` |
| Saved Layouts | `BetterTileSavedLayoutsEnabled` in `UserDefaults`; no value means on |

`setFeature` returns the reason when a feature did not start, and the row on the
Features page shows it. When the user turns Window Switcher off, BetterTile
stores the last shortcut, and turning it on uses that shortcut again.

`SavedLayoutActions.isEnabled` is the switch of Saved Layouts. While it is off,
the app starts no library watcher, no display-trigger runtime and no App Groups
load, so it does not read the list of installed apps. No layout is listed and no
layout shortcut is registered. Turning it off also stops a layout that is being
applied and ends following. It does not stop a workspace restore or an Undo,
which use the same applier. Following then ends when that run ends. `store`
keeps the settings of each layout, and `activeSettings` is empty while the
feature is off. A new shortcut cannot take the keys of a stored layout shortcut.
To name a layout that is still in a wheel slot or a list, the app reads that one
file, once.

`CommandCenter.offReason(_:)` is the one place that dims a command because its
feature is off. A command that turns a feature on has no such reason, and Undo
Apply has none while there is something to undo. The right-click menu follows
the same rule. Window Switcher runs from a command until the user turns it off.
A stored last shortcut is the sign of that. The choice Off alone is not, because
a user can have no Tab shortcut and still open the list with a command.

When Saved Layouts goes off, the Result pills with an **Apply** button close,
because the button needs the display bindings. Other pills stay.

Two features depend on another setting. Drag Snapping also provides title-bar
drags in Adaptive and Tabbed. **BetterTile keyboard shortcuts** also stops the
Window Switcher shortcut; the switch then stays on and its row gives the reason.

## Time source

`BetterTileClock` in Core wraps Swift's `Clock` protocol with `Duration` and
monotonic `ContinuousClock.Instant` values. Its live default uses
`ContinuousClock`. Its sleeps, including `sleep(for:)`, take an explicit
isolation parameter and start in the caller's isolation, so a main-actor caller
reads `now` before it leaves the main actor.
`BetterTileModel` passes its injected clock to
`WindowCoordinator`, idle observation retries in `DragSnapController`, and
display-refresh debouncing. It drives recovery,
window-event scheduling, Space stabilization, settlement, arrival confirmation,
configuration-save delays, and coordinator retry waits. Arrival dates project
elapsed monotonic time from one initial wall-clock date.
`ResultPillController` also accepts an injected clock for dismissal.

Application responsiveness holds and pane-application deadlines use separate
uptime callbacks, defaulting to process system uptime. Tests replace these
callbacks together with the clock so hold expiry and recovery deadlines agree.
The 10-second watchdog remains a native run-loop timer. DragSnap hover and
chooser delays and the pane-application picker retain separate UI timing seams.
Clock injection does not change the layer dependencies.

Saved Layout preview throttling and display-trigger settling and lock waits
also accept this clock.

Display-trigger elapsed time uses the same continuous clock as its waits and
includes system sleep. A settle wait that spans sleep can reach its limit when
execution resumes. The trigger reducer cancels and restarts waits on sleep and
wake events. Sleep during a settle wait remains a native manual check; fake-clock
tests cover cancellation and the settle limit.

## Coordinate model

Core geometry uses logical points with a top-left origin. Display visible frames and Accessibility window frames are converted at the macOS boundary. Core code never sees AppKit's bottom-left global screen coordinate system. With Leave space for Dock on, or with a Dock that never hides, the macOS boundary also removes the Dock's strip from its display's visible frame. macOS already reserves that strip for a Dock that never hides, but AppKit can report a secondary display's visible frame late after the Dock moves there or changes edge. The strip is the Dock's Accessibility list thickness plus 6 points, which matches what macOS reserves for a Dock that never hides, within a point. The list keeps its size while the Dock is hidden, so the work area stays the same as the Dock slides in and out. A Dock not shown since it started, as after login, reports no size; until it is shown, the thickness last measured on its edge stands in on the main display.

A lookup by display ID reads the current screens and measures the Dock in
primary-screen order. It uses the same sorted frames as the full display list.
Only the matching screen needs a snapshot. A work area lookup, such as one
sample of a linked resize, reads its visible frame without the persistent
identifier, scale or main-screen flag. Checks for connected displays use the
same screen and Dock measurement and read only the IDs from it. Saved Layouts
shares those IDs during one focus refresh. Apply checks the connection again
after reading focus. No lookup caches geometry between samples.

Pane ratios and logical pane geometry retain their precision. Adaptive window placements
snap pane edges to whole logical points before the content reserve and work-area
clamping. Half points round toward positive infinity on both sides of zero, so
whole-point gaps remain exact on negative-origin displays too. Origin and size
are not rounded separately.

Tabbed snaps the content edges after the tab-strip reserve to whole points.
Requests, stepped-size correction, resize classification, and overflow checks
use the same `windowFrame(forPane:)` projection, exposed by `contentFrames(in:)`.
Tabbed passes these expected frames to the shared divider fitter. The fitter
matches projected window edges to projected boundaries; its tolerance stays
unchanged. Logical pane frames and ratios remain precise.

Restore history stores absolute window frames. Before restoring one, the
coordinator checks its top 22-point strip as an estimate of title-bar access.
At least 220 square logical points of that strip must intersect one connected
display's whole frame, including menu-bar and Dock space. This minimum equals
10 points of width at the full strip height. It preserves reachable overhangs
regardless of window size while refusing narrower strips. A window whose whole
strip is smaller than the minimum needs all of its strip on one display.
Parked, spanning, and oversized windows remain valid. A fully off-screen window
or a title bar in the gap between offset displays is refused. If disconnecting
or rearranging displays made that frame unreachable, Restore reports the failure
without moving the window or consuming its history. A reachable frame on another
connected display remains valid. Restore does not infer new coordinates from a
changed arrangement.

## Snap Zones

Snap Zones settings keeps zone selection directly below the diagram, followed
by Activation area. Activation area offers picture choices: Narrow (3-point
edge, 48-point corner reach), Standard (5 and 69, the default), Wide (12 and
120), and Custom. Each preset picture is a small screen with edge bands and
corner squares and no menu bar, grey until chosen. The pictures exaggerate the bands
so the presets compare at a glance; the caption states the current values in
one sentence. Custom shows two steppers: Edge width, from 1 to 40 points, and
Corner reach, the side of each corner square from the display edge. Corner
reach stays between edge width + 16 and edge width + 160 points. When an edge
change pushes corner reach out of that range, corner reach moves with it and
the caption says so. Values apply live across displays. Standard is the
default; the screen edge actions have their own Reset to Default.

Configuration stores `snapEdgeActivationDistance` and
`snapCornerActivationSize` (the corner extension, so reach = edge + extension)
independently. The presets are derived values in `SnapZonePreset`; nothing new
is stored. Stored values that match no preset exactly show as Custom. Missing
values decode to the original 5-point edge width and 64-point corner
extension, for a 69-point corner reach. The diagram draws the bands at display
scale, clipped by its stage, and highlights the selected zone. An edge band is
at least 4 points thick so that it stays visible, and a corner is never thinner
than its edge band. At this minimum, Narrow, Standard, and Wide edges can look
the same; their corners still differ. The caption gives the exact values. The
diagram does not draw an overlay on a real display.

`SnapZoneDetector` tests corners before edges against full display bounds.
Placement uses the work area, which excludes the menu bar and reserved Dock
space. The same configured edge width determines where snapping wins over a
Tabbed tab strip. Outside that band, the strip wins over a corner area.
Pointer display ownership at shared edges stays unchanged. These settings do
not change macOS desktop-switch dwell handling.

## Window drag drops

A window drag has one decision: the drop that its overlay shows.
`DragSnapController` records that drop as a `WindowDropTarget` when it shows a
snap preview or an armed Bento cue. An ordinary snap records its action and
frame. A Bento or Tabbed drop records the `PreparedLayoutDrop` that the model
planned for the overlay: the outcome, the frames shown, and the Bento plan or
Tabbed arrangement. A Bento snap preview shows the planned frame of the dragged
window, with its gaps, and the frames of the windows that move. The value
clears when the overlay hides, for example when the pointer leaves the snap
area, a suppression modifier is held, or Escape cancels the drag.

A window drag waits for observed window movement before it shows a drop.
If a targeted read is unavailable or still reports the starting frame, display
ticks retry the latest sample no more than once every 50 ms, for three seconds
after the newest drag sample or desktop resume. This window covers a two-second
Accessibility responsiveness hold that starts early in the rest. A hold that
starts later can outlast the window. The preview then waits for the next drag
sample, and release still places the window.
Reads skip applications held as unresponsive. New samples retain display pacing;
resume evaluates the latest sample at once. Activation stops idle retries unless
a desktop change needs to resolve the held window again. Release and
cancellation clear the sample, retry deadlines and gate, so late observations
cannot restart the gesture.

A drop that cannot apply shows invalid feedback: a red snap frame or a red
pane cue. It is recorded as a non-committable target with a reason. Release
over it applies nothing and shows the reason in the result pill. A window
tiled in Bento or Tabbed returns to its slot. Any other window, such as a
Native window or a floating window, stays where the user dropped it, as after
any drag without a snap. A Bento snap whose remaining windows cannot fit, a
Tabbed snap that cannot keep its target, a Tabbed tab drop whose pane cannot
show the window as its selected tab, and a snap whose window minimum is larger
than the snap frame all show invalid feedback.

Release commits the recorded drop. It does not evaluate the release point
again, run the Bento hover delay again, or plan or fit the drop again. Before
any write, release checks that the desktop is the one the plan was made for:
the same layout session and revision, mode, Space, and work area. A plan from
another drag, or for a desktop that changed during the drag, writes none of
its frames, and the pill reports that the layout changed. After such a change,
every release, including one over nothing or over invalid feedback, puts the
dragged window in its slot of the current layout, for example after a shortcut
moved it during the drag. Settlement retries that write if the application
ignores it. A torn-off Tabbed tab returns to its pane if the pane remains;
otherwise the pill asks for Repair Layout. Nothing is written on another Space
or after a mode change. A Bento or Tabbed window released or cancelled without a drop
returns to its slot; a floating one stays where it is. Only a drop that the
overlay showed adds a window to the layout. Only a drag
that showed nothing, such as a fast flick to a screen edge, evaluates the
release point once. A suppression modifier held at release cancels the drop. A
Bento cue arms only after its hover delay, because the armed cue is the drop.
At a screen edge, a snap area wins over the edge of the pane under it, so the
overlay shows the snap and not a pane cue.

macOS can carry a dragged window to another desktop, for example when the
pointer stays at the screen edge. A desktop change suspends the window drag; it
does not cancel it. Suspension ends the Adaptive or Tabbed drag of the old
desktop with a restore, which writes nothing because its desktop changed, and
hides the overlay. While the drag is suspended, a release applies nothing. When
Space stabilization ends and the button is still down, the drag resumes: the
newest sample of the gesture resolves the drop on the destination desktop at
once. That sample can be one a display tick already evaluated, because a
pointer that rests at the edge sends no new sample during the change. If the
held window is not readable yet, the next display tick or sample reads it
again. If the button came up during the change, the drag ends with no drop.
macOS switches desktops again while the pointer stays at the edge; each switch
suspends and resumes the same drag. A display change, wake, and Escape still
cancel the drag.

The carried window need not belong to the destination layout. Until the
gesture ends, the destination neither places nor admits it. Refreshes leave
it out, so no single-window placement, first Adaptive layout or Tabbed
arrival moves it under the pointer. The destination session and its other
windows are observed as usual. An Adaptive or Tabbed destination starts its
own drag for the window. A destination that refuses the layout drag, such as
an Adaptive desktop with no tree, offers the plain snap areas. A snap there
also stops single-window placement from moving the window. Each carried
gesture records a topology change when it ends, so the next event pass
admits the window on the current desktop. This does not depend on a
stabilization refresh, which a failed observation can skip. A plain snap
whose rollback is incomplete also stops automatic writes on the destination
and offers Repair Layout.

Tabbed holds the carried window as a provisional float for fixed snaps and
Add as tab. A landed drop publishes pane membership; a snap outside the
panes keeps it floating. Every other exit removes the float. Failed
placement restores the membership from before the drag without the float and
adds no Undo step. Incomplete rollback suspends automatic writes and offers
Repair Layout; cleanup preserves that suspension. Each float records its
session and owner, first the drag and then its placement. Cleanup precedes
queued actions, pane-picker resumption and work-area refreshes, so new
placements and Undo steps use the cleaned membership and revision. Removal
uses the stored session ID even when inactive; it selects no session and
moves no window. A record ends when its session's display or Space
disappears. A new drag removes other windows' provisional floats in its
start commit, which already supersedes and cancels the older placement. Its
baseline, rollback and Undo retain only its own provisional float, if any.
Other windows arrive after that drag ends.

Tabbed Undo of a carried window's drop that landed restores the layout from
the start of the destination drag. That layout held the window as a floating
window, so Undo floats it again at its frame from that moment. It stays
floating: arrival admission does not take it into a pane, because it is a
floating member of the layout. Repair Layout does not return it either; a
window floated this way counts as one the user floated.

On a Tabbed desktop, a dragged window joins a pane as a tab in three places:
the center of a pane's selected tab, a pane's tab strip, and an empty pane.
This holds for a floating window and for a tab from another pane.
`BentoDragOutcome.tab` carries the pane and, for a strip, the tab index.
`TabbedOverlayController.tabDropZone(at:dragging:)` finds the strip or empty
pane under the pointer, with the strip insertion geometry of tab drags; the
model passes it to `DragSnapController` as a provider, so the macOS layer does
not read application state. The dragged window covers the strip, so the
insertion line is a floating-level panel, like the Bento drop cue. The
overlay plans the drop when it shows it: the window joins as the pane's
selected tab, and pane boundaries may adapt to show it. The cue says **Add as
tab**. A window that the pane cannot show does not join it as a hidden tab,
because its application could bring it in front of the other panes. The cue is
invalid and names the window and the axis, for example "Safari is too wide for
this pane"; `TabbedLayoutState.fitFailure(showing:in:windows:)` gives the
axis. A strip and an empty pane arm at once; a pane center waits for its
hover delay. A tab strip under the pointer wins over a snap area, except at
the screen edge itself, within the snap edge band: without a permanent menu
bar the top strips reach the top edge, and a pointer at that edge still snaps.
Farther inside the strip, the strip also wins over a corner area.
An empty pane does not win over a snap area. A pane's only tab dragged over
its own strip shows no drop, because the drop would change nothing. If the
placement of a floating window's tab drop fails, the window stays where it was
dropped and the pill reports the failure. Undo returns a floating window to its
frame from before the drag. Drop cue panels follow the General setting
**Show overlays in screen recordings**. They are excluded from capture by
default.

`PointerDisplay` maps the pointer to exactly one display. Display frames are
half-open, as in CoreGraphics: a point on an edge that two displays share
belongs to the right display of a side-by-side pair and to the lower display
of a stack.

The dragged window's own display does not take part in the drop. At a shared
edge, its center is often on the neighbouring display. Drag commits pass a
`DropDestination` to `WindowCoordinator`, which checks the dragged window's
reachability on the drop's display. Every other window keeps its own display,
so a window that an application moved to another display during the drag
makes the drop fail. Tabbed participant, restore, and rollback checks accept
the dragged window on either display. A frame that is mostly off the drop's
display is still rejected.

A snap preview shows the frame that the window will take. If the window's
known minimum size is larger than the snap area, the frame grows from the
snapped edges and stays inside the drop display's visible frame. Every drop,
including Bento, Focus mode, and Tabbed drops, carries the minimum sizes that
its overlay planned with. Release checks each frame against them, so a minimum
read again at release does not reject or change a drop that the overlay showed
as valid. A write that an application refuses still follows the usual readback
and rollback rules. Like any Tabbed placement, a Tabbed tab drop then retries
once with the size the application revealed, such as Terminal settling a row taller
than its pane: the tabs stay as the overlay showed, and only the panes adapt.
A Tabbed snap drag does not retry; it commits the snap the overlay showed or
fails.
A Bento or Tabbed drag stays on the display where
it started. If a Bento drop is not committed and the dragged window cannot
return to its frame from before the drag, BetterTile reports the failure and
stops automatic writes until Repair, as for a degraded mutation.

## Space boundary

BetterTile operates on eligible on-screen windows exposed by its macOS integration layer. It refreshes the current window set immediately when apps, Spaces, or displays change. A validated native desktop observation selects one process-local runtime layout session for each display and Space pair. Missing or malformed native observations retain the public-API window-overlap matcher. Empty window membership remains unknown, windows reported on several Spaces float, and native fullscreen Spaces expose neither automatic layout writes nor dividers. With separate Spaces per display, a window's center can lie on a display whose current Space does not hold it, for example while the window is dragged across a shared edge. A window whose one Space is current on another display stays visible and is reported on that Space's display; only a window whose Space is current on no display is left out. BetterTile never assigns a window to a hidden Space. An explicit display transfer
uses the destination display's current desktop.

After a Space change, empty Adaptive and Tabbed desktops share inventory
checks at about 100, 350 and 850 ms after stabilization. A known window
can still be unreadable when macOS reports focus or a frame change. Those
signals can start the same checks if the earlier ones have ended. A signal
in the last 100 ms can add a check 100 ms after that signal. New evidence
during that extra wait starts a fresh schedule for the waiting displays.
AX reports focus for an application without a window identity. To recover
unreadable focus, the application must own a previously observed window
missing from the latest inventory. If the adapter returns another app's
window, the sender must still own the foreground. Repeated unreadable
focus events within 100 ms share the immediate inventory.
Confirmed closures, minimizes and transfers with their own retry task do
not start these extra checks. Placement still needs a complete inventory.
The next Space change cancels the checks.

Only an empty managed destination starts a display transfer hold. If another
window arrives first, keep the hold until the crossing window returns, its
Space ownership changes or the original 850 ms limit expires. A gesture can
delay processing of a peer's native snap beyond that limit. A background
refresh leaves the source layout unchanged until the next event pass can
classify the buffered frames. This adds no transfer retries.

When a display disappears, or Mission Control removes a native Space, its
sessions move to an in-memory retirement list. Normal refresh retires them after
the display hold. An explicit action during the hold can retire missing displays
before activating its target. The list keeps at most 32 nonempty desktops in a
fixed order and drops the oldest. Empty and native fullscreen placeholders do
not enter it. Authoritative close and minimize events update retired Tabbed
state too; only closure removes an identity from restoration evidence.

A new session can restore the desktop with the most window overlap. At least
half of the new desktop's windows must overlap. Ties prefer the desktop covered
most fully, then the newest retirement when carry-over is on, the same display
UUID, and a fixed session order. Restoring removes copies whose entire window
set is both in the restored desktop's memory and in the current observation.
Neither alone proves a copy: remembered windows may have moved away, and macOS
can merge several desktops' windows onto one desktop of the new screen.
When a restore keeps another retired desktop whose windows it shows, those
windows count as merged into the restored desktop. With carry-over off, this
applies only to copies from the same screen; another screen's copy is kept on
purpose and its windows do not count as merged. While that other desktop is
remembered, they are not the restored desktop's evidence, also after a later
screen change retires it again: they prove no copy and add no match overlap.
Uncertain copies remain in the bounded retirement list. With carry-over off,
other screens keep their independent memories. One case stays ambiguous: a
desktop whose windows are also in another desktop's stale memory, for example
after a Mission Control move, can be removed when macOS merges them.
An empty first observation keeps the restoration opportunity until windows
arrive or the user chooses a mode or Tabbed arrangement. This opportunity is
separate from the first-observation flag, so later arrivals still receive their
minimum-size measurement before placement. A shortcut during the
hold selects the carried mode before interpreting the action. If the native
observation arrives later, its first matching window observation adopts the
restored inferred session instead of replacing it with a default.

The display UUID comes from public `CGDisplayCreateUUIDFromDisplayID`. It lets a
screen reconnect with different Core Graphics and Space numbers. Carry-over is
on by default; off permits restoration only from the same known UUID. A restored
session adopts the new display and Space IDs and invalidates its work area, so
the stored tree fits the new screen. It ends Saved Layout following and discards
old Tabbed entry frames, committed placements, frame Restore history and Undo
Apply checkpoints. Every restoration path, including Repair, clears this history.
Pane ratios, tab groups and reinsertion metadata remain. Continuing Tabbed does
not capture a new entry baseline, so leaving it keeps current frames. Sessions,
window identities, UUID associations and retired desktops are never persisted.
The existing private native-desktop observations are unchanged; this adds no
permission or dependency.

### Desktop state lifetimes

Long uptime must not keep state for desktops and windows that cannot return.
Each structure below keeps its entries while a return can still use them, and
otherwise follows a fixed limit. The limits are a bounded retention policy,
not a guarantee that any desktop can return after any amount of change.
Each cleanup builds its desktop owner sets once, from the session store's
state at that moment; no owner set is kept between cleanups.

- **Retired desktops.** The session store keeps at most 32 retired desktops,
  oldest dropped first, and forgets a retired desktop whose windows all
  closed. This limit is unchanged. A desktop dropped from the list can still
  come back on screen, but it returns as a new desktop with the default mode.
  Stored native Spaces have no such limit.
- **Desktop-owned model state.** Tabbed Undo, on-screen protected panes,
  application-recovery fallback matches, Space panel corrections and Focus
  Restore snapshots stay while the session store holds their session, stored
  or retired. During a display-change hold an absent display's desktops stay
  stored. The state goes when the store forgets the desktop.
- **What a restore clears.** When a reconnect restores a retired desktop, the
  store clears its observed frames, following state, last work area and
  Tabbed baseline frames. The model then clears that desktop's Tabbed Undo,
  committed Tabbed layout and Tabbed entry baseline, discards window move
  history for the restored windows, and invalidates Saved Layout Undo that
  involves those windows or the old desktop. Focus Restore snapshots,
  protected panes, recovery fallback matches, panel corrections and Saved
  Layout slot assignments stay.
- **Saved Layout desktops.** Remembered slot assignments, the Undo Apply
  checkpoint and its session cache stay while the desktop's Space exists on a
  connected display, while the model holds a session for it (stored or
  retired), or while it is one of the 32 most recently applied desktops that
  meet neither condition. A 33rd newer absent desktop evicts the oldest; if
  that desktop returns, it has no remembered slots and no Undo. The window
  sweep updates this list on every pass that has a native desktop
  observation. A missing observation releases nothing, and an Apply or Undo
  in flight keeps every checkpoint.
- **Inferred desktops.** Without native Space identity, a desktop can return
  only through its windows. The store records confirmed closures of an
  inferred session's windows. When every window identity that an inactive
  inferred session retains has closed, the store removes the session if its
  membership still lists closed windows, because no observation can match it.
  A session that was observed empty still matches a return to an empty
  desktop, so the store keeps it with its mode. It keeps only the newest such
  session for each display; choosing among several empty sessions was already
  arbitrary. An older kept session that changed after it emptied is kept.
- **Closed-window evidence.** Confirmed closure removes Adaptive return and
  following evidence from inactive stored sessions. The active session's
  reducer owns its own tree and frame observations and consumes the closure
  itself. Retired sessions keep observed frames and following state, which a
  restore clears, so a closure that changes nothing else does not advance a
  retired desktop's revision.
- **Processes and windows.** The unresponsive-application gate keeps entries
  only for running processes, hidden ones included; a new launch at a known
  process ID starts with no hold or timeout serial. Tabbed readoption markers,
  held move and resize events and known window snapshots go when their window
  closes.

## Popup and fixed-size windows

A popup window floats at its own size and never joins a Bento or Tabbed
layout. Examples are file pickers, settings and progress dialogs, and About
windows. `PopupWindowClassifier` in Core makes the decision from attributes
that `AccessibilityWindowSystem` reads. The rules adapt AeroSpace's
`isDialogHeuristic`; see [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md).

- A modal window is a popup.
- A window whose subrole is not `AXStandardWindow` is a popup.
- A window without an enabled full-screen button is a popup. Listed terminals,
  editors, Chromium browsers, and a few other applications are exceptions,
  because their ordinary windows can lack that button. Firefox and Ghostty
  have their own rules.

Some windows cannot be judged yet. A minimized or fullscreen window, a window
whose attributes cannot be read, and a window with an attached sheet get no
verdict, and a later sweep judges them again. A sheet disables its window's
close button, so a document with an open Save sheet stays tiled. A verdict
lasts for the life of the window.

A fixed-size window is a window whose size or position attribute is not
settable. A Bento pane would ask it for a frame it refuses, so it floats on a
Bento desktop, including after the desktop leaves Tabbed for Bento. Tabbed keeps
it as a tab. A window that cannot be resized keeps its own size, centred in
its pane's window area, and the pane must be large enough to hold it.

Only an answer makes a window fixed-size. A busy or unresponsive application
can fail the question with `cannotComplete`. The snapshot then keeps the
window's previous answer, or counts the window as movable and resizable when
it never answered, and the next snapshot asks again.
`WindowConstraints.settabilitySource` records which case applies. Before,
an unanswered question made the window unmovable for that snapshot: Tabbed
dropped it from its pane as ineligible and adopted it again later as a
fixed-size window, which could float.

## Event ordering

Display and sleep notifications start a `DisplayChangeHold` before refreshing
layouts. The Core reducer uses monotonic time and `DisplaySettleDetector`.
Two equal display and window observations 250 ms apart release the hold.
The public Core Graphics callback forwards its begin and completion flags, with
AppKit screen notifications as a fallback.
Any active-session hold that does not become quiet releases after five seconds
without a new display event. Sleep and an inactive or locked session wait for wake and unlock;
those events restart the deadline.
After sleep or session inactivity, the quiet observations must also contain, as
eligible, the windows that held a place in a layout: Adaptive panes, Tabbed
tabs and floating windows in either mode, except peers excluded by Focus mode.
An Adaptive desktop's only window counts too, although it has no tree.
Confirmed closures do not count, nor do minimizes recorded while the session
was active. The model captures that membership without reading Accessibility
while inactive, after the hold has stopped any gesture, so a tab that an
interrupted drag returns to its pane counts. Repeated wake events during the
hold keep the same captured set. This readiness wait ends at the same
five-second deadline; it does not add permanent membership protection. The
deadline counts from the last wake, lock or real display event: an unchanged
screen notification does not extend it. Every settlement clears the captured
set, also at the limit and at the early release of an unchanged arrangement.
Known limit: a Tabbed float that the user moved to another Space stays in the
float set, because the Tabbed sweep drops only tabs that belong elsewhere.
Accessibility does not list it after wake, so each return from sleep, lock or
the screen saver waits the full five seconds until that window returns or
closes. The layout is not changed.

Only a changed `DisplayArrangement` holds: the set of displays, their frames
and their pixel sizes. AppKit also posts screen-parameter notifications for
unrelated reasons. One that leaves the arrangement as it was when the last
hold settled starts no hold, and during a hold it does not extend it. A Core
Graphics reconfiguration still starts a hold at its begin flag. The callback
reaches the model through a main-actor task, so a busy main actor can handle the
begin after the displays already changed. The hold therefore settles at once
only when all of these are true:

- every pending reconfiguration has ended;
- the arrangement equals the one seen at the begin;
- the arrangement equals the one from the last settlement;
- no end callback reported an added, removed, enabled, disabled, mirrored or
  unmirrored display;
- sleep, lock or a real change does not also hold.

A stale settled arrangement only makes a spurious reconfiguration hold once,
which is the safe direction. The arrangement leaves out work areas. A Dock or
menu bar change moves no window between displays, and the ordinary work-area
reflow places windows for the new work area without delaying closes and
arrivals. The adapter reads the arrangement from Core Graphics when the model
handles the event. `NSScreen` can still describe the previous arrangement then.

The five-second limit is checked by time before each inventory that a hold
starts: by the sampler, the watchdog and every refresh, also a background
refresh after an explicit action released one display. Window inventories are
synchronous and can take seconds when applications do not answer
Accessibility. A hold past its limit settles without starting another
inventory, so it lasts at most about five seconds plus one read in progress.

During an awake, active hold, observations and closed or minimized evidence
accumulate. Sleep and lock holds do not sample windows; a slow public lock-state
check starts two seconds after lock begins and recovers a missed unlock notification. ScreenSaverEngine activation also
holds layout until the user returns.
Minimize events received while sleeping or inactive defer Tabbed removal until
the hold settles. A restore event before settlement clears the deferred removal
and the confirmed minimize evidence that Adaptive uses after the hold. A
minimize and restore pair during sleep therefore keeps Tabbed tab order and
selection, and leaves the Adaptive layout unchanged. A close event clears the
deferred entry and removes the window normally. Without a restore event,
settlement removes the deferred Tabbed tab, and Adaptive reconciles the confirmed
minimize evidence, even when the window is unread. Awake minimize events keep
their authority, including during a display reconfiguration.
Missing displays and Spaces keep their sessions. Automatic reconciliation,
minimum-size probes and frame writes wait. Removed displays hide their Tabbed
chrome. Settling runs a desktop-transition refresh followed by an ordinary event
pass. Explicit layout actions release their target display until the next hold
event. In-flight Automatic Apply cannot write forward or recovery frames during
the hold. Interrupted Tabbed placements hand recovery to the post-hold refresh
only while their session and revision still match; failed recovery stays suspended.
An interrupted Saved Layout Apply keeps the previous session and hands its
restoration to the same refresh. A refused ownership check is not a failed
restoration write. The coordinator records actual frame and rollback write
failures separately so a later display event cannot hide a genuine failure.
Manual Apply explains the interruption. Display Trigger waits for settlement
and retries an interrupted automatic Apply once under its original input
cancellation. An attempt that already placed windows is not repeated. A second
interruption receives no further retry.

Display changes stop divider and window gestures without restoring old frames
inside the hold. Native linked resizing stops too: its queued display tick, the
rest of the drag and the release resend write nothing. A press queued before
the hold does not restart it, on either input path. The AppKit fallback
reinstalls its mouse-down monitor, and the hold restarts the shared event tap,
so the old delivery generation is dropped. Only a linked resize that left its
windows in an unknown arrangement keeps a recovery. A resize that starts
during the hold is a new explicit action and links as usual. Recovery
checks the session, desktop and window processes again, then uses the current
work area. Recovery for a Manual desktop writes only the interrupted
transaction's own windows that started on that display; a window an Apply
pulled in from another display keeps its Apply frame. It skips a window whose
frame changed during the hold, moves the old frames with a moved display
origin, and writes nothing when the display changed size. A newer explicit
action on the display supersedes retained recovery. Escape outside a hold
restores normally.
A queued Tabbed exit retains its desktop owner, action identity and hold
generation. A newer hold defers it until settlement. Only a newer mode choice
supersedes it; other explicit actions, such as a snap or a refused drag, do
not. Its continuation never grants a new user override. Automatic
float checks whose deadlines fall inside a hold stay pending without spending
the busy retry budget. They run once after settlement. Departed displays discard
unused Tabbed placement handoffs.

Window identities survive off-screen and incomplete Accessibility sweeps.
After a successful application Accessibility inventory omits a window, cleanup
requires either its exact identity to be absent from the full public WindowServer
list or its cached Accessibility element to report `invalidUIElement`. The latter
confirms closure without an exact WindowServer identity. Other Accessibility read
failures do not confirm closure. Destruction events and application termination
also remove window identities. Confirmed destruction retires that window's
Restore history, write ownership, and placement baseline before gesture or Space
buffering. Cancellation restores only participants that still hold write
ownership. Temporary unreadability, minimization, and off-screen membership do
not retire it.

AX callbacks capture the known window identity and application observer's launch
and installation token on the main run loop. Deferred delivery rejects a closed
identity or replaced observer. Unknown callbacks never create identities; created
and destroyed callbacks can still request a topology refresh. Policy removal and
permission reset clear adapter caches without declaring surviving windows closed.
Those resets already discard identity mappings, so a later snapshot can assign a
new process-local ID; Restore across such a reset is not guaranteed.

Native membership includes retained, nonhidden, nonminimized window identities.
It keeps a temporarily missing pane in its desktop's tree. Confirmed destruction
and minimization still remove the pane, and a window observed on another display
is no longer protected on the old display.

Creation events on managed desktops queue the next main-actor pass without the
120 ms frame-event debounce. A creation callback also hands over its window's
Accessibility element. The adapter keeps it under an opaque token
(`WindowSystemEvent.creationToken`), and the pass reads that one window through
`CreatedWindowReading`: its attributes, its WindowServer record, and its Space
membership from the existing read-only native observation. No new private call
or permission is involved. A floating verdict this early can be wrong, because
a standard window may still be building its subrole and buttons. The adapter
keeps the element and judges again on the next read, and the model reads it
again every 120 ms until the readiness deadline. A utility panel or dialog
therefore costs a few single reads and at most one complete inventory, and never
a write. A window on the current Space joins the last complete inventory, which
any other window event invalidates. One WindowServer on-screen check covers
every window in that list. If a cached window failed it (hidden with Cmd-H,
moved to another Space, or closed without an event), the model takes a complete
inventory instead. The model then places the window from the list and the
stored layout state. With private APIs disabled, the window has no exact ID, the
targeted read answers "unavailable", and the complete inventory path runs. Placement keeps
every existing check: the minimum-size probe, rules, the Space and session
checks of the coordinator, and rollback. Tabbed starts its placement in the same
turn and reuses the focus that the pass read. One complete inventory then
validates the result after the ordinary delay; if it disagrees, the usual
reconciliation corrects the layout.

A targeted read names a window's application with the bundle identifier that the
complete inventory recorded for the same launch. A per-PID LaunchServices
lookup (`NSRunningApplication(processIdentifier:)`) can return nothing for a
running application for a moment. Saved Layout Apply compares each participant's
bundle identifier before every write, so such an answer used to refuse the whole
Apply with nothing moved. Bundle-ID resolution uses the recorded name when
available; it makes another per-PID lookup only when that record cannot name
the launch. Launch detection still asks LaunchServices on every targeted read.

Code that needs the running application of a process, for example to raise or
activate a window, to request a new window, or to keep a recovery hold, uses
`RunningApplicationLookup`. It asks the per-PID lookup first. When that answer
is nil, it reads the workspace's running-application list, which kept the
running application's entry during such answers. The fallback skips an entry
that reports termination. The list and that state change only when the main run
loop runs, so for a short time after an application quits the list can still
name it. Each caller therefore keeps its own checks of the application and its
windows.

An element that is valid but not readable yet is read again after 8 ms, within
the original 500 ms readiness deadline, and never through a complete inventory.
An invalid element, a window not on the current Space, a callback without an
element, repeated callbacks for several windows, pending frame events or
recovery, a missing inventory, and the deadline all hand the arrival to the
complete inventory. A repeated callback for one element keeps its token and
adopts the window once. Failed inventories retain the normal exponential
backoff; held applications use recovery instead. Gestures and Space
stabilization still defer discovery. Frame classification reuses its inventory
for arrival reconciliation only when it attempted no mutation. A mutation
attempt requires a new inventory before reconciliation.

A launched application's first window usually exists before the application's
observer is installed, so it sends no creation callback, and the sweep after
`NSWorkspace.didLaunchApplicationNotification` is its only prompt read. That
sweep reads the window-server list before it reads applications through
Accessibility, so a window that the application shows during the sweep is
readable but not on screen in that list. The sweep therefore checks windows
that it sees for the first time once more after the Accessibility reads
(`LateOnScreenRecheck`), with one targeted window-server read of their exact
IDs. A window without an exact ID is never admitted by this check; the next
complete sweep's frame filter decides it. If the launch sweep still returns no
ordinary window of a regular, visible, launched application, and a display
shows Adaptive or Tabbed, launch discovery reads that one application
(`LaunchedApplicationReading`, `LaunchedWindowVisibility`): its window list,
one targeted window-server read of their exact IDs, and its Space membership.
It never takes a complete inventory itself, and it never places a window that
it cannot identify by exact ID. Without exact IDs (private APIs disabled, or a
failed ID call), a scheduled turn that reads an ordinary window of the
application hands it to a complete inventory instead, at the arrival delay or
the active backoff, where the sweep's frame filter decides it. Focus-requested
reads never hand off, so one launch makes at most 16 such handoff requests,
one per scheduled turn, and none after discovery ends. A pass that the last
request queued, and the ordinary retries of a failed inventory, can still run
after that. With exact IDs none of this applies. An early floating verdict is
provisional, as for a created window's read. Turns follow
`LaunchDiscoverySchedule`: 7 in the first 0.5 s, then 9 more that back off to
one a second, 16 in all over about 6 s. A focus change of that application
asks for an extra read; these are coalesced, at least 100 ms apart and at most
8, and do not use up scheduled turns. A window counts by its current state, so
a window first read as floating or not yet eligible counts once it is ordinary.
Placement from a discovery read uses the same conditions as a created window's
targeted read (`canPlaceFromCachedRead`): with pending frame events, a focus
check, restore readiness, recovery work, an unresponsive application or a
failed-inventory backoff, a complete inventory places the window instead,
after the queued frame events are classified. Discovery ends when a read or any
inventory shows the application's first ordinary window, when the application
quits or stops responding, when no display places new windows, or at the
bound. A creation callback of the application does not end it: the creation
keeps its own arrival, token, deadline and targeted read, and discovery skips
its reads while that arrival is pending, because the created window can be a
splash or panel while the ordinary window was built earlier. Gestures, display
holds, Space stabilization and Saved Layout Apply defer its reads. A launch or
a termination retires only that process's pending arrivals and discovery; a
wake still clears all of them. Each discovery read also retries the
application's observer and its application-level registrations if they failed.

A Space change suspends an active window drag instead of cancelling it (see
Window drag drops). The suspended gesture still counts as active, so event
passes and arrival discovery stay deferred until the gesture ends. Every
refresh during the gesture leaves the carried window out of the destination
desktop's windows unless that layout already holds it. Suspension marks that
the gesture carried a window; the gesture end records one topology change for
the event pass after it, because a layout drag start on the destination clears
queued events. The drag resumes after the
stabilization refresh, also when a stabilization sample fails. The
destination session is then selected before the drag resolves its drop, and
the destination's Adaptive drag cannot make that refresh return early. A newer
Space change restarts stabilization and keeps the drag suspended; only the
newest stabilization resumes it. A drag that ended during the change ignores
the late resume.

Some applications close a document window without a destruction event; focus
only moves to another window. When focus lands in a Bento layout, the model
marks a check for the next event pass. It resolves the focused window when the
event arrives, so a later focus change elsewhere cannot clear the mark. The
event pass runs one check however many events marked it. The check reads the tiled panes of every
active Bento layout through the targeted cached refresh. A document closed on one
display can move focus to its application's window on another display, so the
check is not limited to the focused layout. If every pane is still visible and eligible,
no complete sweep runs. A missing, ineligible, or unreadable pane, or an
unavailable cache, requests the complete sweep above. The check only requests a
sweep; it never confirms closure by itself.

One listen-only session event tap forwards ordered scalar left-button values
from a dedicated run loop to the main actor. Drag snapping and linked resizing
share that stream. The Focus border listens to it too, also when both are off.
If tap creation or recovery fails, both consumers switch to
their existing `NSEvent` monitors as one unit so one physical event has one
owner. Those monitors read each event's own location, so a stalled
main actor cannot move a release point.

A press on a BetterTile AppKit window stays with that window through release.
Before either native-window gesture consumer receives the press, the app checks
public AppKit window hit testing at its recorded position. Click-through drawing
is skipped. This prevents a revealed Auto-hide strip from starting a native
window drag or linked resize on the selected window underneath it. Chooser and
application-request observations still receive the shared events.

Layout Wheel keyboard activation uses paired local and global AppKit monitors,
so it works whether BetterTile or another app receives the event. Modifier
monitors follow feature enablement. Key and pointer monitors exist only during
a pending or open gesture. Global monitors remain observation-only. While the
wheel is open, its local monitor consumes recognized wheel-navigation keys so
they do not also activate BetterTile's focused Settings controls; other local
keys pass through.

With two or more Wheel presets, one modifier swaps presets in the open wheel. It
is the first of Command, Shift, Option and Control that the trigger does not use.
A plain middle click holds no key and uses Shift, because two presses of Command
alone can open Type to Siri. The swap happens when that key comes up, because until then it can still become a
shortcut. Any other key, a second extra modifier, Fn, or a trigger key or mouse
button that comes up while it is down cancels the gesture. A hot key never
reaches the monitors, so the controller also compares the system's count of key
presses from when the modifier went down. The open wheel reads its preset from
its own session (`LayoutWheelPresetCycle`), so a swap changes no configuration.
It keeps the captured window and the centre, and clears the selection. The
pointer selects again when it is more than 5 pt from where it was at the swap and
100 ms have passed, so a flick cannot run a slot that is not visible yet. The read
at release obeys the same rule. Arrow keys and Tab select at once. The hub names
the new preset until something is selected. `onPresetChange` reports the new
preset once, after the wheel has closed, also after a cancel. When only a mouse
button opens the wheel, the modifier monitors exist only while a wheel that can
swap is open.

The optional Middle Click trigger has a separate suppressing
session event tap. It exists only while that preference is enabled, receives
only other-button down, drag, and up events, and consumes physical button 2
only with the chosen down-time predicate: unmodified or Option alone. Its
reservation lasts through button-up even when modifiers change. Keyboard holds
block new mouse reservations, and a reserved mouse button blocks keyboard holds
even after its wheel is cancelled. Only mouse-up commits a mouse gesture.
Tap failure disables that runtime path without disabling
keyboard activation. Both tap implementations copy scalar position, button,
modifier, timestamp, and event-kind values only.
Divider-local events, hover, Escape, and title-bar double-click handling keep
their AppKit paths.

Layout Wheel stores a `LayoutWheelStyle` beside its existing Custom assignments.
A missing style decodes as Custom; encoding Custom omits that key. Grouped
keeps eight fixed names and positions, with editable quick-flick commands and
zero through six ordered children per group. Grouped One Level puts the groups
in its only ring. Files from before the editor migrate Grouped to Two Levels,
because their stored level count controlled Custom only. Unknown commands in
Grouped inner slots become Empty without shifting the remaining assignments.
Two Levels adds independent Grouped inner assignments.
Neither style overwrites the other style's assignments. `LayoutWheelFanState` accepts monotonic time
and top-left pointer vectors. It owns rest deadlines, fan attachment, and
selection hysteresis independently of SwiftUI motion. A fan revealed under a
resting pointer keeps the sector's main action until movement exceeds 5 pt from
the reveal point. Directional fans use compass positions and stay
attached through gaps between their options. The controller schedules
one cancellable task for a pending 200 ms rest; it runs no display link.
Grouped resamples the pointer when keyboard modifiers are released, so queued
movement cannot leave a completed flick in the hub. Deliberate keyboard
selection stays selected until pointer movement resumes.
Fan space is reserved when opening, so expansion does not move the wheel.
Reduce Motion removes presentation animation without changing hit geometry.

A wheel can also capture a display without a window. On an empty desktop under
the pointer, it always opens, so that the user can swap presets there; this also
applies when the focused window is on another display. A desktop is empty when
it shows no window at all. In every other place without a window that the wheel
can act on (a full-screen app, an ignored app, or a dialog that cannot move),
the active preset decides: it must have a mode, Choose Layout or an
`AppCommand`, and a wheel of window actions stays closed. Such a target permits
no window action; those slots are dimmed with a reason. The check uses the
cached inventory and reads no application. A window counts for a display when it
is on that display or its frame contains the pointer. Without the native desktop
reading, or while an application does not answer, the windows that are known
decide, so a window of that application can be missed and the wheel then opens
without it. When no window is known at all, the wheel keeps the focused window.
When the wheel captured a window, desktop commands act on the display under the
pointer. Every other command of the wheel and of its two menus, and every command
when it captured a display only, acts on the captured display. Both
window and display targets retain display geometry, desktop session, native
Space, and mode for revalidation before commit. Mode uses the menu bar's model
function with the captured display and optional window. Adaptive entry and
Tabbed exit repair that display without looking up focus again; an empty display
needs no window writes. Choose Layout uses the Layout Gallery's preset intent
with tab groups retained. Neither adds a window-mutation path. Window actions
keep their existing coordinator plans and require the captured eligible window.

In Custom, `AppCommand` slots get their `availability` in a later main-actor
turn after the wheel is visible, and again after a swap. The names of Saved
Layouts and Saved Workspaces are read when the trigger goes down. A dot beside
the icon marks the mode that is on; it is not shown on the fan options of
Grouped. In Custom, releasing on Saved Layouts or Desktops closes the wheel and
then opens a native menu at the pointer. The key monitors see nothing while that
menu is open, so the controller reads the held keys again when a menu closes,
and for one more second while a trigger key is still down: a desktop shortcut
closes the menu before its keys come up. Without this, the next trigger press
would not count. Grouped browses Saved Layouts inside the wheel.

Divider and Tabbed tab-drag gestures install local and global AppKit key monitors
until release, cancellation, or overlay hiding. Both forward only the key code.
Escape cancels synchronously on the main actor, including when a managed app
retains keyboard focus. The global monitor only observes the event; the local
monitor consumes Escape and passes other keys through.

Auto-hide bars also observe Escape while revealed. Their local monitors yield
when a Tabbed chooser is key. The chooser's responder chain cancels composition,
clears a focused search, then closes on an empty search. Escape outside text
editing closes the chooser immediately.

All window mutations pass through the main-actor coordinator. Multi-window operations preflight every participant, apply in deterministic order, and roll back already-applied frames when a later Accessibility write fails. A committed layout writes each application on its own thread: shrinking windows first, in every application at once, then growing windows. Within one application the writes keep the coordinator's order. Saved Layout Apply (including Automatic Apply), display transfers and application
recovery explicitly request serial per-write validation when their desktop owner
can change during a batch. They still preflight all participants before the first
write. Ordinary Adaptive and Tabbed commits keep per-application concurrent
batches. Rollback revalidates its desktop owner before each restoration write.
Rollback reads every attempted window before it restores one. Ghost resize transactions do not mutate real windows before commit; live transactions can restore their original baseline on cancellation. A Ghost release whose post-commit correction fails or is cancelled also restores the baseline. AX move/resize events are debounced, while events matching a recent coordinator generation and expected frame are suppressed to prevent feedback loops.

Next Display and Previous Display plan the affected Adaptive layouts before any
window moves. The destination neighbours receive their frames first. The moved
window receives its frame next. Once its origin reaches the requested position,
the source windows close the gap. These passes share one rollback transaction.
A size readback can lag or settle in cell steps, so authoritative settlement
handles size and overlap differences. Both desktop sessions commit together. Settlement retains both owners. Only a
successful commit from those settlement tasks advances an expected revision;
a user action, desktop change or unrelated revision still invalidates the transfer.
If rollback is incomplete, automatic Adaptive writes stop on both desktops.
A Manual source can insert into an Adaptive destination. An Adaptive source also closes
its gap when the destination is Manual. Tabbed transfers keep their existing
path. The Layout Wheel previews the destination placement from the same plan.

Continuous resize gestures keep only the newest pointer or observed-window
sample and consume it on an AppKit display-link tick. Live Accessibility batches
request the display rate up to 120 Hz. Linked resize keeps the previous
60 Hz limit through its first successful shared-edge write. It hides the
hover handles until release, including during application activation.
A pending topology pass can refresh the handles on the next main-actor
turn without a separate inventory. If launch discovery ends during the
resize, that pass checks for the new window. A lost mouse-up event is
detected on an idle tick, which runs the same final validation. A new
press before that tick ends the old gesture. The controller leaves a
request already sent to the app alone. It neither resends it nor restores
the old frame over the new press. An expired application
recovery waits for release instead of waking repeatedly during a resize.
Two consecutive samples that average at least 70% of the frame interval
reduce the request to at most 60 Hz. Two consecutive
measured batches more than two points from the frames sent do the same.
A sample with no measured frames preserves the previous result. This can
also happen when an application clamps or rounds the requested size.
One sample taking at least 1/60 second also lowers the request. macOS
chooses the actual rate. Live Resize keeps this limit until release.
Linked resizing can return to the display rate after 30 consecutive calm
samples with a rolling load at or below 45% of the faster frame budget.
Each further drop doubles the required sample count, up to 240.
Each gesture starts fresh. Idle ticks and the
exact release bypass this budget. Ghost feedback follows the display's
native rate. Intermediate ticks reuse one frame transaction, skip unchanged
targets, and avoid repeated participant sweeps. They also skip the trailing
clamp-correcting size write; the next tick or the release corrects a clamp.
An intermediate write skips the position when the known origin is within
half a point of the target. A live write uses a 100 ms messaging timeout
per call. A timeout skips remaining writes to that process for this sample.
The first pause lasts 500 ms. Repeated timeouts double it up to two seconds.
An application that always takes longer can hold neighbours until release.
If a size change disturbs the origin, later samples also write the position.
Other applications continue. The transaction reserves the space covered by
the last known frame and unconfirmed requests until the window answers.
It retries even if the divider returns to its starting point. Release uses
the full write sequence and the normal timeout. If release cannot
validate a pending linked resize, BetterTile tries to restore the
neighbours to their original frames. The app controls the source
window. A successful restore can still leave a gap or overlap, so the
controller reports the restore separately from a failed rollback.
Live ticks read each written window back but never send a position nudge;
only a final write does, for a kept size the learned minimum does not already
explain at a frame that does not prove the write was processed. A single-window
write and a batched committed write use the same rule. The nudge counts only
when the window follows it and then returns to its position. It proves that
the application handles writes, not that the size is final, so the kept size
becomes a pending clamp; see [Minimum sizes](#minimum-sizes).
Each tick writes every application at once, one thread per application, and
returns only after every write. A shrinking window takes the new sample at
once. A growing window, or the growing axis of a window at a junction, takes
the previous sample, so it only enters space its neighbour gave up a tick
earlier. A growing window that would overlap a neighbour that refused its
size waits for the next sample or the release; a still pointer does not keep
the display ticks running for it. A rejected tick shrinks windows back before
it regrows their neighbours. Mouse-up bypasses coalescing, validates
the participants, and applies the exact final geometry. Linked resizing writes
only the neighboring windows; the application keeps control of the window the
user is resizing.

During a Live Resize, a window that holds a size larger than requested gives
a minimum for that gesture only. Each readback is compared with the size
before its write. An axis that shrank and stopped short of its request is a
refusal once a later tick, at least 50 ms later, still holds it. At 120 Hz a
60 Hz application can report one lagging length on two ticks in a row; 50 ms
spans three of its frames. An axis that kept its size is a refusal only after
it held for 0.25 s, because the application can still be applying an earlier
size. The persistent learner reads live ticks the same way: their readbacks
often trail the requests by a few ticks, so a shrink is measured from the
smaller of the previous readback and the previous tick's request.

A Ghost Preview release commits the previewed layout and reads every window
back. A window that shrank toward its size and stopped short of it gives a
measured minimum, and the release solves the layout again with it, at most
twice. Each commit is compared with the frames before it. A window that kept
its size or grew gives no evidence at once. A Bento release leaves it to
settlement. A native linked release, Ghost Preview or Live Resize, has no
settlement, so BetterTile reads its windows again 0.25 s later. A size still
held then, in the frame read back at release, is a refusal: the release is
solved again once with it, if the result stays inside the display without overlaps and above
every minimum. Otherwise the windows return to their frames from before the
gesture, and the release's Restore step is removed. The correction adds no
Restore step. A new gesture, another write to the windows, or a window whose
frame matches neither its release readback nor its placement, for example
after the user moved or resized it, ends the check. Undo history records the
release once, after any correction. If a correction fails or is cancelled,
every window returns to its frame from before the gesture.

When a write needs a frame readback, the adapter asks for position and
size in one Accessibility request. A malformed or unsupported response
falls back to individual reads of both attributes. The adapter never mixes
a partial result with another sample. A busy or unavailable application
gets no second request after a messaging failure. A missing measurement
leaves the write result intact. The same rule applies to a single window,
a committed batch and intermediate drag frames. The separate position
check for a possible size clamp still reads only the position.

Frame batches share enhanced-accessibility setup per application. The
coordinator keeps placement and rollback in one synchronous batch. The macOS
adapter restores each application's original setting before the batch returns,
including error exits. This avoids toggling the same application's setting for
each of its windows. Only Live Resize and native linked resizing hold a suspension across
an event-loop turn. Both hold each application's suspension
from its first write until the gesture ends, cancels, or the overlay hides, so
an application such as a Chromium browser does not toggle the setting on every
tick.

Tabbed selection preserves pane geometry when the selected window fits. It swaps
which window the pane's Bento leaf holds and checks both minimum dimensions.
If it needs more space, Bento's constraint solver adjusts the pane boundaries.
`TabbedLayoutState.preferredPaneRatios` records the pane sizes from the user's
own layout edits: divider drags, edge resizes, presets, splits, and pane
removal. An edit records new sizes only for the partitions whose ratios it
changed. Other partitions keep the size the user set, even while a larger tab
has grown them. Fitting a tab does not change the recorded sizes. With
**Restore pane size when switching tabs** on, every Tabbed placement starts
from those sizes when they fit. A pane that grew for a larger tab therefore
returns to its size when a smaller tab is selected, and when the larger tab
moves, floats, or closes. A tab that needs more room grows its pane again from
those sizes. With the setting off, a grown pane stays grown. A hidden
tab is measured with `probeMinimumSizes` before it is raised, while it is still
behind its pane's selected tab. An impossible arrangement retains the previous
selection. `TabbedLayoutState.fitProblem` then names the cause for the result
pill: a window larger than the display, a locked divider, or the panes that
would have to shrink below their own minimum sizes. A focus change
selects a tab only when that
window's application is frontmost. While BetterTile or an application it cannot
read is in front, `focusedWindow()` reports the last managed application's
window, and selecting it would take focus away. When `focusedWindow()` cannot
read an application's focused window, such as a small popup, it reports the
application's main window. A focus change therefore selects a tab or corrects
focus only when `TabbedWindowSystem.applicationFocus(of:)` confirms that the
application reports that window as focused. A missing focused window or a
failed read confirms nothing.

Settings records its own window number, display and current Space in memory
when it becomes key. Automatic placements that intersect it queue one
ordering check for the current turn. It checks each distinct overlap
until it finds one that needs a repair. A desktop change suspends the choice.
On return, the same window can resume its place above the managed windows.
The window list can settle before AppKit finishes ordering windows.
Settings checks again after 150 and 450 milliseconds. Each check requires
the same window number, display and known Space. Once the initial return
completes, a later check can raise Settings only if it detects an overlap.
A second desktop notification cancels the old checks. The new settlement
keeps any return still in progress. macOS can activate another regular app
automatically during the slide. A click or evidence of a keyboard choice
takes precedence. An activation alone can trigger an overlap check for up
to one second after a return. If the activation precedes a departure,
Settings suspends protection for up to 350 milliseconds to recognize the
switch. A choice on another desktop leaves the original choice suspended.
The check ignores a sheet, a key popover, another key window, a closed
or minimized window and a changed display.
It never activates the app, changes the level or requests keyboard focus.
A click away, a deliberate window selection, hiding the app or shutdown
retires the choice and cancels queued work. This applies in every mode.

Automatic Tabbed placement, including Automatic Apply, still updates frames
when BetterTile Settings or an app excluded from tiling is in front. Before
each raise, including retries, rollback and stacking repair, the model checks
the frontmost process and its bundle ID together. Both enabled exclusion rules
protect the foreground even if no window from that app appears in the inventory.
Entering Tabbed while Settings or Setup is in front leaves that window in
front. Direct tab selections and pane application requests keep their own
focus rules. A repair that needs a blocked raise leaves the curtain order
unverified. A focus change or the watchdog retries it on that display.
Floating tab strips hide where they overlap the protected app, even when
the order is unreadable. The app supplies its own visible Settings and
Setup frames. Moving or resizing either updates floating strips without
an Accessibility sweep. When the menu takes focus, automatic updates still
check the current rule for the previous app until it quits or another app
takes focus. Frame events for excluded windows also update floating strips
without a new layout. An unknown protected frame hides unanchored strips
on that display. Known hidden and minimized windows do not obscure strips.
If the previous app restores a window while BetterTile still has focus,
its frame stays unknown until that window returns to the inventory with a
visible frame. A different window of the same app cannot supply it.
Minimizing or closing the window ends the wait. A creation or focus change
can identify another window, so a previous minimize no longer proves that
all the app's windows are hidden. Hiding the app ends all pending restores.
If the owner has no readable window, classification and placement share one
check of that owner per full inventory. Its launch date must still match
the recorded launch, even for a creation without a window ID. An app can
unhide without activating. Each fresh inventory checks a hidden owner until
its frames return. Confirmed minimization alone needs no such check. A Space
change or a change of foreground owner discards pending restores for the old
context.

After a focus change, application activation, or tab selection,
`TabbedLayoutState.sharedCurtainStackingRepair` compares the WindowServer
front-to-back order with every tab on the display. It puts all selected tabs
above all inactive tabs. Windows already in front, including floating windows
in pane gaps, are raised again when needed to keep them above the shared
curtain. If a tab's identity is missing or a protected window cannot be raised,
no repair runs. A missing identity hides the curtain. An order that cannot be
verified keeps a curtain already shown, at the same bounds, for up to four
refreshes while the model checks again 80 ms later; then the curtain hides. A
window list that cannot be read hides it at once. The repair never activates an
application, changes keyboard focus or selection, or moves a window. A raise
of a window makes it its application's main window, so the key window can
lose focus. When the key window is a tab, a standard window including one the
user floated, a dialog, or a floating panel such as the Font panel, the repair
raises it again last. Floating windows, such as a dialog BetterTile floated,
keep their place in the order: the repair does not raise them above every pane
just because they are behind a selected tab. The curtain goes directly behind
the backmost selected tab or floating window, and hidden tabs go behind that
window. The repair still raises a floating window of the front application
when a hidden tab is in front of it, when a raised window would cover it, or
when it has focus and is raised again last. A raise of such a window would
take focus, and raising the key window again last would put it back behind
the selected tab. A background application's window often ignores the raise,
so the order would never verify and every focus event would repeat it. Such a
window behind a hidden tab stays under the curtain until its application is
activated. A floating window that is not eligible, such as one that cannot be
moved, has no validated window number; it is raised above the panes as before.
When the anchor window has no validated number, the curtain goes behind the
backmost selected tab. The front application's floating windows also keep the
older raise rule when its key window is transient, so those raises wait as
described below, and when no window has focus, such as on Finder's desktop, so
they run at once. A transient key window cannot get focus back by a raise:
a popup whose subrole is not standard, dialog, or floating, such as a browser
toolbar bubble, closes when it loses focus. A focused window that cannot be
read counts as transient too. The repair then leaves out every window of that
application and every other raise that would cover one of them. The rest of
the repair runs. The curtain is handled as for an unverified order, and the
left-out raises wait for the next focus change. The watchdog retries them, for
each display, in case the popup closed without a notification. When the
application's focus is on no window, such as Finder's desktop, there is no
focus to protect, and the repair raises normally. A Tabbed placement does not activate or order a
window in any pane of an application whose popup has focus. When the selection does not
change, it only orders a selected tab that already has focus. Without
a readable order, selection still raises the selected tabs of panes that
share the selected window's application, and activation changes nothing.

## Minimum sizes

Applications rarely report a minimum size, so `WindowMinimumSizeLearner`
learns it from evidence. Some applications, such as Chromium browsers, apply a
new position at once and the new size later. A window that moves to a display
with another backing scale can also report its old size for a moment. A
readback straight after such a write shows a size larger than requested that
is not a minimum.

The adapter reads each written window back, axis by axis:

- An axis that shrank toward the request and stopped short of it is the
  minimum at once.
- An axis that kept its size, or grew, proves nothing yet. If the write was
  processed, it becomes a pending clamp. A write was processed when the window
  moved to the requested origin, its size changed, or it followed a position
  nudge. An axis kept larger than its display's work area is no pending
  clamp: AppKit keeps a window that is larger than its screen rather than
  apply another size that is still too large.
- An axis that took the requested size lowers an older, larger minimum.

Tabbed placement writes accept stepped sizes (`WindowSystem.withSteppedSizes`).
Inside them, an axis that settles up to one step
(`SteppedSizeAcceptance.maximumShortfall`, 24 points) larger than requested
is the application's step, such as Terminal's next row, and proves nothing:
it is neither a minimum nor a pending clamp. A Tabbed size mismatch within one
step teaches nothing either. Other writes, such as Bento's and divider
drags', learn as before.

A pending clamp is confirmed axis by axis. An axis becomes the minimum only
when an observation at least 0.25 s after the write still shows the same
length. That observation can be a snapshot or the settled frame that Bento
settlement or the Tabbed placement loop reports. An earlier observation of the
same length leaves the axis pending. An observation with another length drops
that axis only, so a height applied late does not discard a width the window
kept. Any newer write to the window drops the whole clamp. The rule is
time-based: an application that applies a size more than 0.25 s after the
write still teaches the old size, until two smaller stable
snapshots lower it again. Chromium usually applies a size within a few display
frames, so 0.25 s leaves a wide margin while it still fits inside the
settlement and Tabbed sampling windows. The stable-mismatch path also learns a
shrink that settled short of its request. A minimum confirmed on any path
becomes the application's seed and invalidates cached snapshots.

Because of the delay, the sampling loops wait for it before they treat a kept
size as a refusal. Bento settlement keeps sampling, up to its usual limit,
while a changed window is larger than requested and larger than its known
minimum, until 0.25 s have passed. The Tabbed placement loop reports a stable
size mismatch, and gives up on a refused size, only after 0.25 s. The Tabbed
fit retry runs when the mismatch report learned a minimum or when the window's
refreshed constraints show a larger minimum, because a snapshot can confirm
the clamp first.

A new window on a managed desktop is measured before its first placement:
`probeMinimumSizes` writes a 1×1 size, reads the size back, and restores the
original frame within about 10 ms. Only an axis that shrank and stopped is a
measurement. A window that kept its size stays unmeasured, because the restore
leaves nothing to confirm later. Entering a mode or returning to a desktop
measures nothing, because those windows are already visible. A window is
probed at most once, even when the probe measures nothing, so an application
that applies its minimum late is not resized again on every selection.

Each application also keeps a seed: the latest measurement from any of its
windows. Only a proven measurement or a confirmed clamp becomes a seed, never
a pending clamp. A new window plans with its application's seed until the probe
measures it. Its own measurement then replaces the seed for that window and
becomes the application's new seed. BetterTile drops an application's seed
when a process of that application quits, so a relaunch starts without it.
Hiding an application keeps its seed. Measurements and seeds stay in process
memory and are never saved. `forget(windowID:)` drops one window's measurement
and pending clamp without probing it again, and `forgetApplication(_:)` drops
a seed. So far only `remove(_:)`, for a closed window, calls
`forget(windowID:)`. `WindowConstraints.minimumSizeSource` names where a
minimum came from: the default floor, an application hint, a seed, a learned
clamp, or a probe. A hint, a learned clamp, and a probe count as proven.
A seed keeps the window's own minimum and its source in
`unseededMinimumSize` and `unseededMinimumSizeSource`. The write veto and
every place that ignores a seed use that minimum, so a seed that raises one
axis never drops a hint on the other.

## Unresponsive applications

An Accessibility call to a hung application blocks the main actor until its
messaging timeout. The timeout is 0.35 s for a read and 1.5 s for a frame
write. `UnresponsiveApplicationGate` in Core limits that cost to about one
timeout for each hang.

- A call that fails with `cannotComplete` after at least 0.3 s holds its
  application for 2 s. This call hold stays 2 s after any number of stalls,
  so a shortcut, a Layout Wheel action or a frame write reaches an
  application that recovered quietly within 2 s.
- Complete sweeps use a separate inventory backoff. It starts at 2 s and
  doubles with each further stall before the application answers: 4 s, 8 s,
  16 s, then at most 30 s. A fixed 2 s interval was shorter than one sweep over
  nine hung applications, so every sweep waited out every timeout again, about
  3.2 s each time.
- A quick `cannotComplete` is a busy application that answered. It neither
  starts nor ends a hold.
- Any completed call ends the hold and the backoff. So does an activation of
  the application, and any Accessibility notification that it posts, because
  both show that it runs again. A window that the application announces with a
  registered notification therefore does not wait for the end of a long
  backoff. A failed application-level registration, such as the window
  creation notification registered when the observer is installed, is retried
  only by launch discovery reads of that application. Otherwise the fallback
  is an activation, a completed call, or the end of the backoff. A failed per-window registration of a
  managed or recent window, such as its destroyed notification, is retried by
  the next sweep that reads the application.

`ApplicationInventorySweep` chooses which applications a complete sweep reads.
It sends no message to an application during its backoff. After one call in a
sweep times out, the sweep also keeps every later application that stalled
before and has not answered since. A per-application timeout serial detects
the timeout, so a completed call earlier in the same read cannot hide it. The
sweep still reads every other application. Applications that already stalled
therefore cost at most one timeout per sweep, and the growing backoffs spread
their later reads apart. An application that stalls for the first time is
always read, so two applications that start to hang in the same sweep cost two
timeouts.

A kept application is reported with its inventory deadline, exactly like a
held one. Its windows stay out of the sweep and keep their identities.
`unreadableApplicationWindowIDs` lists them, and the model passes them to the
Adaptive reducer through `heldWindowIDs`. Native desktop membership stays
separate and keeps its finite absence budget. An unread pane therefore stays
when native observation is unavailable, too. Native
membership on another desktop still lets such a pane leave, and confirmed
destruction and minimization still remove it.

An unread application's window can also close without a destroyed event, for
example after a failed notification registration. Accessibility gives no
evidence for it, so `UnreadWindowClosureEvidence` uses the full public
WindowServer list that the sweep already builds, which includes other Spaces
and minimized windows. Two consecutive lists must omit the window's exact
identity. A window without an exact identity closes only when the list has no
window of its application at all. A missing list, or one with no on-screen
window, is not evidence. A confirmed closure retires the identity and reaches
the model as a destroyed event, so the pane leaves and its neighbours fill.

The exemption has limits:

- With private APIs disabled, windows have no exact identity. A closed window
  of an unread application that keeps another window keeps its pane until the
  application answers a sweep.
- Without native observation, a window that the user moved to another Space
  keeps its pane until its application answers.

A recovery sweep leaves a kept application's PID eligible, so it is not
charged a recovery attempt. Kept applications stay due, so recovery sweeps can
come about once a second. Each one reads and charges at least one due
application, so the three-attempt limit still ends them.

`AccessibilityWindowSystem` routes reads, settable checks, frame writes, and
notification removals through `gatedCall`. `requireResponsive` stops a frame
write or minimum-size probe before its first call. While an application is
held, these calls fail at once, as a timed-out call would. A sweep already
treats a failed read as an unreadable application and keeps its windows, so
its panes stay in the layout. A frame-write sequence stops at the first
refused call.

After reconciliation omits a held application, the app model schedules a fresh
sweep 0.1 s after its inventory deadline. One main-actor task covers all held
applications. Each application gets at most three automatic recovery attempts,
with at least 1 s and then 2 s between attempts, and always after the latest
inventory backoff ends. Recovery sweeps admit only due applications whose retry budget
remains. Each actual inventory probe consumes one attempt, including probes in
follow-up sweeps during the same recovery pass. A completed sweep that reads
the application clears its retry budget. After exhaustion, the ordinary watchdog remains the fallback. A process
that quits needs no recovery sweep.

Recovery retains no layout proposal. A Space switch cancels the pending wake-up,
and its generation is checked again before recovery. The new desktop's sweep
can schedule its own check. Recovery observes current windows and session state,
so a newer mode change or manual action keeps its result. The normal session
revision check still precedes placement. Recovery also refreshes the native
Space observation and checks its generation immediately before committing a
Adaptive proposal, after minimum-size reads. Recovery minimum-size probes, Adaptive
placements, Focus drops, and measured-clamp corrections validate the Space
generation and session identity/revision after coordinator preflight snapshots,
before mutation dispatch. A delayed recovery settlement keeps that generation
for its correction and any authoritative placement retries. Topology, watchdog,
and direct refresh passes capture recovery's generation before observations
whenever an application hold or unreconciled returning window is pending,
including recovery without a frame callback. A visible-window read that releases
a hold records the returning window identities in the model. An activation read
queues the existing debounced topology pass, even though the hold's timer has
ended. A failed or stale sweep keeps those identities. A successful current
reconciliation retires only the windows it observed on that desktop; a Space
transition alone does not retire them. Tabbed retires them after its placement
commits. Destruction, including process termination, and shutdown discard them.
This evidence contains no frames or placement plan.
Tabbed rechecks its desktop after hidden-tab preflight reads
too. Stale work requests reconciliation.
An incomplete placement rollback or probe restoration remains degraded after a
generation change or cancellation. It reports Repair Layout and suspends automatic
writes on the session that owned the transaction. The store marks that session's
current value suspended without selecting it, replacing its layout or observed
frames, or mutating any window. Feedback identifies Repair Layout on another desktop
when that session is inactive. Only a failed transaction with a complete rollback
can become stale.
Active gestures defer reconciliation through the existing topology-event
buffer. Recovery uses that same buffer, so pending native snaps are handled
before arrivals are reconciled. A recognised snap supersedes an older
settlement only when that display has an observed retained or pending recovery
window. Absent evidence still guards stale dispatch without changing ordinary
settlement ownership. A returning snapped window joins the session before its partition
is applied, so the next sweep preserves that partition. Frame events from held
applications survive normal event acknowledgment until a sweep can read them.
The first sweep that reads them classifies their current frames before arrival
reconciliation, including ordinary topology sweeps and the watchdog. That pass
keeps recovery's Space checks even when the recovery timer did not start it.
Direct application launch, termination, and wake refreshes use that classifier
before probing or placing arrivals. The event pass supplies its results to its
trailing reconciliation, which does not classify the same batch again.
Retaining them schedules no extra sweeps during the hold. Window destruction or
process exit retires their retained evidence. Space stabilization can clear the
ordinary event buffer; the first readable sweep still includes retained recovery
frame identities in snap classification. Hold release alone does not retire an
absent window's event. Known native membership, unknown membership, and the
public fallback use the adapter's existing identity lifetime: confirmed closure,
process exit, or an identity-cache reset ends it. Recovery adds no identity
expiry or size cap. A current event pass consumes observed frame identities only
after successful classification; an attempted mutation is not success. Rejected,
stale, degraded, and deferred results keep each observed identity. An unresolved
Adaptive display defers arrival reconciliation while other displays continue.
Its destruction and minimization evidence also waits for reconciliation.
Confirmed peer removals reduce into a provisional recovery transaction after
settlement ownership is checked. Snaps, divider fitting, and layout restoration
share that reduced tree, which commits only with the frame transaction.
Recovery selects current session bookkeeping before classification can defer a
display. Native observation selects the exact session. If no exact session exists,
a visible overlap anchor can bind the current inferred session to that native
identity, preserving its mode, layout, and suspension. Space stabilization defers
new exact-session creation while an inferred owner has a pending application hold,
reconciliation, or retained frame event. Stable membership then binds an eligible
visible overlap even while the recovery window remains held or off-screen, or
selects a distinct unmatched desktop. Established exact sessions still select
immediately. Retained frame evidence also captures the recovery generation when
a completed adapter read has already released the hold. Public fallback uses the
existing overlap matcher without reusing an unmatched active session. A display
without an overlap anchor keeps its evidence and waits. The operation records only
whether that session matched the public observation. Its preflight and delayed
settlement checks require the same observation capability; a capability change
rejects dispatch. Such a stale result waits for a later existing reconciliation,
while session revision conflicts keep their usual reconciliation request. Consuming
the first-observation marker before classification keeps initialization from
replacing an adopted native snap. No frame or retry plan is retained.
Degraded sessions retain their suspension and Repair Layout feedback. A later existing
reconciliation reads the current frame and tries again; recovery adds no retry
task or retained plan. Only readable retained identities enter targeted event
reads. Absent identities remain retained without adding sweeps to unrelated
callbacks. A stale desktop or generation also keeps them. Transition-only
membership and observed frames do not count as Adaptive tree or floating adoption.
Stabilization queues returning evidence before ordinary arrival reconciliation.
Held frame callbacks retain their exact identity before gesture buffering.
Exact destruction clears both recovery maps before either buffering guard;
identity-cache reset and shutdown clear both maps too.

Writes that put a user's window back stay ungated: the probe's size restore
and the position restore. The enhanced-accessibility restore is gated. If the
application is held or does not answer, the restore waits. BetterTile tries
it again at the start of the next frame batch and when it refreshes its
application observers. When BetterTile quits, after its last frame writes, it
makes one last ungated try; a restore that fails stays pending. An application that quit needs no restore. A notification removal
that does not complete stays recorded, because the notification may still be
registered.

While the front application is held, `focusedWindow()` reports it as not
responding. It does not fall back to a recently used application, so a
shortcut never acts on a window the user is not looking at.

A permission refusal also ends a focus lookup. The adapter checks the
candidate on systems that support per-app trust. The result is advisory.
A synchronous read records a denied attribute until the candidate returns,
including an error embedded in a successful batch. A refusal discards even
a partial snapshot. A missing value alone still permits the ordinary main
window and recent-app fallbacks. Neither the grant nor the refusal is reused
for the next command.

## Bento

Bento uses a binary split tree held by each display's runtime `LayoutSession`. Leaves reference currently visible windows and branches carry an axis, normalized weight, and lock state. Closed or hidden windows are removed from the current tree. `BentoResizeEngine` changes branch weights and recursively derives all affected frames, `BentoLayoutFitter` adopts native edge changes, and `BentoBoundaryResolver` exposes only shared segments verified against current window frames.

`BentoSessionReducer` removes a pane on direct evidence or after a
corroborated absence. A destroyed or minimized event removes the pane in the
next ordinary sweep. A window that a sweep does not observe loses its pane on
its third consecutive miss. A window that macOS still reports on this desktop
loses its pane on its fifth consecutive miss, and no earlier than 1.4 s after
its first miss. Events make sweeps more frequent, so the count alone can pass
in under half a second, for example while Accessibility exposes a desktop's
windows one at a time after the user returns to it. The app model gives the
reducer the sweep time from its injected clock. Desktop membership delays the
removal but does not prevent it, because an application can keep a closed
window alive off screen. A window of an application skipped as unresponsive
keeps its pane even without native membership, because the sweep did not read
that application. Known membership on another desktop or a readable window on
another display still lets it leave. Confirmed closure or minimization also
removes the pane.

Positive on-screen evidence protects a live window that Accessibility omits.
Each complete sweep already reads the WindowServer window list. The adapter
reports the windows that this list shows on screen, at the normal window layer
and for the same application, but that the sweep did not return
(`unreadOnScreenWindowIDs`). It needs no extra enumeration. A window that is in
this set and that macOS reports on this desktop keeps its pane through every
absence budget. On-screen evidence alone does not protect a pane, because it
does not say which desktop's layout the window belongs to. A destroyed or
minimized event still removes the pane at once. A closed window that an
application keeps alive off screen is not on screen, so it still loses its
pane on the fifth miss.

When native observation is unavailable, on-screen evidence alone cannot keep
an omitted pane. The next reconciliation uses the ordinary three-miss budget.
If native observation returns before removal, protection resumes and clears
the absence tally. After removal, a readable returning window joins through
the ordinary arrival path. The full eligible inventory excludes windows read
on another display from native membership in ambient, command, recovery and
settlement reconciliation, including when displays share a native Space.

A protected pane has no absence tally, so no follow-up sweep is pending for
it. The app model records which missing panes each ambient reducer pass kept
only because of on-screen evidence. The watchdog then applies the reducer's
protection predicate to its own complete sweep and native desktop
observation: the window must still be on screen and still a member of only
this display's current desktop, and the inventory must not place it on another
display. When a recorded pane fails this check, the watchdog reconciles again,
even if the visible windows and the work area did not change. That pass starts
the ordinary absence budget. So a window that leaves the screen, or that moves
to another display's desktop or onto every desktop while Accessibility still
omits it, gives its room back. The watchdog compares with the recorded state,
not with the adapter's previous set, because another complete read can replace
that set first. Suspended and Focus mode sessions and held windows are not
checked.

While a pane is missing, the app model starts another sweep after a 250 ms
wait and the 120 ms event debounce. An inferred closure then takes about
0.9 s, or about 1.6 s to 1.9 s with desktop membership.

A desktop-switch sweep keeps the stored tree and does not run the reducer. It
also keeps destroyed and minimize evidence for the next ordinary sweep. It
restarts every absence tally and every membership start time of an Adaptive
session that is not suspended. A window that the switch sweep observes was
present, so its earlier run of misses has ended. A window that the switch
sweep does not observe starts a new run on this desktop: time spent on another
desktop is not evidence, and Accessibility can expose windows late after a
return. A restart, not a pause, is the simpler rule. It can only delay a
removal: the full budget runs again after the last switch, through ordinary
sweeps. The switch sweep covers every display, so a switch on one display also
restarts the tallies of the other displays' sessions. While the user keeps
switching desktops on one display faster than one budget, a pending removal on
another display waits; it completes once the switching stops. If the
stored tree holds a window that the switch sweep does not observe, for example
a window that closed just before the switch or that left while the user was
on another desktop, an ordinary sweep follows 250 ms later. If the switch
sweep observes a window that the tree does not hold, an ordinary sweep follows
400 ms later to place it.

`BentoPlanner` places a new window in this order. An explicit **New window
side**, described below, applies first. Bento holds at most six windows; a
seventh floats where it is.

1. While the tree still matches the automatic layout, the planner rebuilds the
   automatic layout with the new window.
2. Otherwise the largest empty slot takes the new window before any pane is
   split. An empty slot is a region of the tree without a window, such as the
   rest of the screen after a half-screen snap.
3. Otherwise the new window splits the focused pane along its longer side
   (`BentoLayoutState.split(_:inserting:in:)`). A wide pane gets the new pane
   beside it, a tall pane gets it below, and a square pane splits side by side.
4. If that split leaves a pane too small to use, the planner tries a split
   beside every pane on every edge. It keeps the layout whose smallest pane is
   largest, then the layout that moves existing windows least.

A window restored without a reinsertion anchor, and a window dropped onto
another window, also split their target along its longer side. Snaps can leave
an empty slot on purpose. Repair Layout removes empty slots, and the panes
beside a slot take its space.

After a placement writes the full Bento tree with multiple windows,
`commitBentoProposal` reads their measured sizes. If an application clamps a
window larger than requested, BetterTile solves the same tree with the learned
minimum sizes. A changed, valid solution gets at most one correction write
through `WindowCoordinator` within that commit, avoiding a later placement
jump. Only a shrink that stopped short of its request is learned in time for
this correction; a pending clamp is corrected by settlement once it is
confirmed. Settlement compares against the corrected frames. A failed correction
with a successful rollback keeps the first placement. If the correction and
its rollback both fail, the outcome is degraded and automatic writes stop
until a new transaction or Repair.

Authoritative settlement for Repair Layout and display reflows accepts up to
2 logical points of difference in each frame component (x, y, width, height).
A direct AX-write reproduction requested a 665.5-point height at the work-area
bottom edge and read back 664 points, a stable 1.5-point shortfall. AppKit screen
constraints or origin rounding may explain this shortfall; neither cause is
established. The tolerance matches minimum-size learning and ordinary Tabbed
frame acceptance.

Before accepting the layout, both the model's scheduling gate and authoritative
settlement check the actual frames with `BentoLayoutVerifier`. Its existing
2-point overlap allowance still applies. Combined component differences that
exceed that allowance report settlement failure. Accepted differences need no
extra settlement pass. Larger component differences retry only the mismatching
windows, at most twice, before reporting failure. The tolerance does not change
planner geometry, stepped-size acceptance, rollback verification, or display
ownership and reachability checks.

The **New window side** preference applies only to new Bento insertions.
Automatic retains the existing insertion policy. An explicit side favors a
constraint-valid insertion toward that edge within the existing partition tree.
Vacancies take priority, and an unavailable preferred split uses the normal
insertion policy. Minimized windows retain their reinsertion anchors, and
Space transitions retain their stored layouts. Changing the preference does
not rearrange existing windows.

The **Balance on new window** preference is off by default and applies only to
Bento. After a new window is inserted, `BentoBalancer` gives the children of
each partition equal shares. A child that cannot shrink to its share keeps its
minimum extent, and its siblings split the rest equally. A locked divider stays
in place, and each side of it is balanced separately. If the balanced tree
cannot meet the minimum sizes, the unbalanced insertion stands, so balancing
never turns a placement into a failure. A size an application refuses on write
goes through the same learned-minimum correction as any other Bento placement.

Hidden applications leave the Accessibility inventory. The macOS adapter reports
`hiddenApplicationWindowIDs` from public application state, matched to the
current application launch. Adaptive removes panes of hidden applications with
the same reinsertion anchors used for minimized panes. Their return restores the
prior positions and ratios even when focus or the new-window side preference
changed. Floating windows of hidden applications retain their user or overflow
disposition. Focus-covered peers keep Focus's existing exclusion and minimize
policy when their application is hidden in the same pass. Confirmed closure
still removes a pane permanently. Unknown absence keeps its existing
corroboration policy. This adds no AX reads, permissions, or persisted data.

Each reinsertion anchor stores a neighbor, an edge, and the tree from just
before the minimize. Restoring several windows rebuilds the largest stored
tree. A drop, swap, partition, Layout Wheel command, or divider move clears
the stored trees, because restoring one would undo that change. The anchors
keep their neighbor and edge. A Focus mode drop, such as Maximize or macOS
Fill, keeps the stored trees, because Focus mode restores the tree from before
it began.

`BentoDropPlanner.focusActions` names the actions that enter Focus mode on a
tiled Bento window: Maximize, Almost Maximize, Center, and Center & Resize. The
keyboard, the Layout Wheel, the menu and a title-bar double click use the same
focus plan as a drag to such a zone. The model retains the previous tree and the
action for that desktop session. A different focus action places the window
again and minimizes no more peers than the plan names. Restore, the same action
again, and a peer restored from the Dock share one bounded wait for the covered
peers to return before restoring that tree. A missing Accessibility snapshot does not mean that a peer
closed. The wait retains confirmed closures against its saved panes and covered
peers, even after background sweeps consume their events. Only a visible
eligible peer or a confirmed closure satisfies the wait before its deadline. A
peer still minimized or unread when the wait ends leaves the tree like any
minimized window: the available windows fill the display, and the peer's
reinsertion anchor keeps the previous tree for its return. Confirmed closures
remove their panes permanently. A rejected layout restore suspends automatic
placement until Repair. Background sweeps retain represented panes, floats and
the covered Focus peers without moving windows while the wait owns that
session. Unplaced arrivals stay outside committed membership so they remain
eligible for the guarded minimum-size probe. A newer layout action cancels the
wait. After a committed or stale restore, an ordinary topology pass measures
arrivals before their first placement without waiting for another notification.
Rejected or degraded restores leave them unprobed and unmoved until Repair.

Restore outside Focus mode does not apply a tiled Bento window's history, which
can hold a frame from before the layout. It applies the session's tree again,
or refuses when the window is already in its pane. A history frame on another
display still applies, because it follows a move between displays.

A peer that does not come back stays known to the model, per desktop session:
macOS refused its restore request, the peer was still away when the wait ended,
or a newer action cancelled the wait first. The Restore command names the
application in a pill with a fixed title, so an application name never selects
the title. Restore reports only definite failures. A refusal shows "Use
Repair Layout" at once. A peer whose application is not responding shows the
same title, at once or at the deadline. A peer that is still minimized at the
deadline is not reported, because an application can take longer to show its
window; it stays recorded, and a window that arrives later joins the layout as
usual. A peer that is not minimized, for example one on another display, is
not reported either. Repair, including a mode command that chooses
Adaptive, asks macOS to restore each recorded peer again, and the peers that
Focus mode still covers. It waits for them with the same bounded wait
before it lays out the display. A peer still read as minimized after that
turns the result into "Layout partly applied", which names its application.
A peer leaves the record when it is seen on screen, sends a restored or
destroyed notification, or its application quits. The record ends when the
desktop leaves Adaptive or a Saved Layout apply resets Focus mode state.

A stopped or hung application cannot answer Accessibility reads, so its peer
cannot be read back. Such a peer counts as away only with direct evidence
that its application stopped answering, and only while WindowServer does not
show the window on screen. The WindowServer read asks no application. Before
a read, only the adapter's 2-second call hold after a timed-out call skips
it. After a failed read, the evidence is that hold, or the last complete
sweep leaving the application unread during its inventory backoff. The hold
alone can expire while the application is still stopped, because a sweep in
backoff does not message it. The sweep's unread set alone can be stale: an
application that becomes active again releases the call hold at once, but
the set changes only at the next complete sweep, so a recovered application
is read before it is judged. The pill then says that the application is not
responding and that Repair can bring the window back when it responds. A
held application is not read again during the same check, so a hung
application costs at most one timeout per check. A peer that the desktop
observation places only on Spaces that are not current, including its own
full-screen Space, leaves the record without a report, and Repair does not
restore it: the user moved it, and Repair cannot bring it back to this
desktop. Any other unreadable peer is not reported, even when macOS refused
its restore: it may have closed, or, without a desktop observation, it may be
on another Space. Pills name the application from the process and bundle
recorded when Focus mode began. The bundle must still match, because a
process number can be reused.

Keyboard and captured Layout Wheel partitions use the same peer-return wait.
When all peers are visible, the partition runs synchronously. Otherwise it
keeps the original target and replans after the peers return or the 1.5-second
deadline expires. It does not restore the previous tree before partitioning.
The resumed command validates the captured window, display, Space, session,
mode, and application rule again. Shortcut cycling still applies to keyboard
commands. A newer partition replaces the pending command and retains its
returning peers. Repair waits behind the command. Mode changes, a different
session, a newer gesture, and shutdown cancel the wait. Failed restore requests
and peer-return timeouts are logged. At the deadline, available peers join the
requested partition without waiting indefinitely for missing peers.

### Tabbed on Bento

Tabbed is Bento with tab groups. A Tabbed desktop's `bentoState` is its layout;
`LayoutSession.tabbedState` adds only tab membership (`BentoTabbedLayoutState`)
and the pane that receives new windows. Reading `tabbedState` follows any
change a Bento operation made to the tree; writing it also writes the tree.

`TabbedLayoutState.returnSlots` remembers a tab's pane, tab index, and selection
when the window is temporarily unavailable: minimized, hidden, full screen,
unmovable, reported on another display, or assigned to another desktop. The tab
leaves the pane but keeps its return slot. A returning window tries this slot
before Saved Layout preferences and the active pane. The existing fit check
must prove that the pane can show it, with boundary adaptation if needed;
otherwise ordinary arrival routing takes over. The slot is consumed in either
case. A floating window keeps its floating state while unavailable.

Returns preserve tab order even when several windows leave or return in a
different order. Removing, moving, floating, or reordering a peer updates the
other reserved positions. A selected tab returns selected unless a selection
changed in that pane while it was away. Selecting a newly adopted window counts
as a change. A selection in another pane does not prevent restoration.
Automatic replacement of an absent selected tab does not count as a selection
change. Undo treats windows still open but unavailable as temporary absences;
close evidence has already removed closed windows from Undo steps. A tab that
returned after the Undo snapshot uses that snapshot's return slot and the
same fit check as any return, so Undo does not move it to the active pane
while its own pane can show it.

An open window that stays ineligible keeps its slot without a timeout. It can
still return to that pane later, but a newer selection in the pane prevents it
from taking selection back. Close evidence deletes the slot, including for an
inactive desktop. Presets, Repair Layout, Saved Layout Apply, leaving Tabbed for
Adaptive, removal of the owning pane, and an explicit move of that window also
clear it. Leaving Tabbed for Manual and switching desktops retain slots. Tree
synchronization keeps them while their pane exists.

Slots and selection generations remain part of full session equality and
revision checks. A sweep uses `layoutEquals` to decide whether to place windows;
return bookkeeping alone cannot start a placement. Tab interactions also use
`layoutEquals`, so return-only changes do not cancel a drag or pending drop.
Saved Layout Apply excludes this metadata and entry-frame cleanup for the absent
tabs from its owner checks. It still rejects changes to membership, selection,
mode, pane geometry, following, and other session state. Its final commit merges
return bookkeeping changed since its baseline, so it cannot restore a slot that
was closed during Apply. Ordinary session commits still require the exact
revision. These values exist only in memory and are never persisted.

- Each pane is a Bento leaf holding its selected tab, or a vacancy with the
  pane's identity when empty. A pane follows its selected window, so a swap
  carries the whole group. Selecting a tab replaces the leaf's window.
  Boundaries move only when the selected window needs more space.
- The tab strip is a Bento content reserve,
  `BentoLayoutMetrics.contentTopInset`. Placements start each window below it,
  the constraint solver adds it to each pane's minimum height, and the
  boundary resolver expects it between stacked windows. Tabbed also sets
  `vacantMinimumSize` so empty panes stay large enough to receive a tab. With
  both at zero, Bento behaves as before.
- **Tab bar presentation** lives in Settings → Window Layout → Tabbed.
  `TabbedStripPresentation` persists Always visible (the default), Compact,
  or Auto-hide. Missing configuration fields retain Always visible. Their
  reserves are 34, 24, and 6 points. `TabbedLayoutState` carries the reserve in
  its Bento metrics, including empty-pane minimums. Fitting, snap plans,
  previews, stepped-size correction, and settlement use those metrics. A
  setting change re-fits the layout; an unchanged setting writes no frames.
  Compact draws every app icon and only the selected title. Tooltips,
  accessibility labels, and the pane menu retain full titles.
- Auto-hide reserves its 6-point band once. Revealing a 34-point strip changes
  the panel frame and overlays the selected window. It does not mutate an
  application window. Both states span the pane's full width. The collapsed
  band draws a three-point line with the strip's regular glass at reduced
  opacity. Dark appearance adds a 15-percent neutral tint beneath the glass line.
  The active pane's line is slightly brighter, without accent color.
  Revealed tabs use the Always visible height, titles, and controls. A 160 ms
  clipping animation expands the strip without scaling its content; Reduce
  Motion disables it. Content fades in over the final 60 percent. Lower-pane
  bands start inside their pane, after the gap.
  Before reveal starts, a normal-level strip is ordered again directly above
  its pane's selected window. A click can raise an already-focused window above
  the strip without a focus event, so this restores the strip's place. Hover,
  holds, Show Tab Bar, and a hover that reverses a collapse share this path.
  Collapse and Space suspension add no orders.
  Local and global pointer-only monitors receive every mouse move and drag
  while Auto-hide is active, not only near a strip. Each sample reads the
  pointer location and acts only inside the six-point hidden band, the full
  revealed strip, or a pane that shows a request status. The controller caches
  pane frames and these areas until the layout state, the bounds, or the request
  pane changes. A sample outside every area returns before per-pane work unless
  a hover must end, and `ignoresMouseEvents` is written only when it changes.
  Passing through the band cancels dwell before the pointer reaches the
  traffic-light controls or menu bar. The monitors stop on hide, Space
  suspension, mode change, and teardown. The seven-point side lanes give
  divider handles and resize corners input priority without insetting the glass.
  Divider gestures suppress pending reveal. `TabbedBarVisibility` receives
  monotonic time and owns the 80 ms dwell, 300 ms leave delay, and drag, menu,
  selection, keyboard, gallery, and application-picker holds. Pointer samples
  are coalesced once per display refresh, so the dwell starts at the first
  display refresh after the pointer enters the band. The controller schedules
  its next deadline and cancels it on hide.
  While a selection hold exists, a 50 ms button-state check releases a lost mouse-up
  before the normal leave delay. Dismissal and teardown clear that tracking.
  Floating fallback panels recheck the latest obscuring frames when their
  chrome changes, including reveal and collapse.
  Escape dismisses revealed bars. Auto-hide removes no curtain cutouts in
  either state, so hidden tabs cannot show through a collapsed band.
- **Show Tab Bar** is an unassigned global action in the Tabs shortcut group
  and an application menu command. It reveals the active pane and makes its
  existing nonactivating panel key, without activating BetterTile. Only this
  command enables that panel's `canBecomeKey`; pointer clicks retain the
  existing focus model. Arrows move a separate focus marker and scroll it
  into view. Return selects that tab; Escape returns to the selected app.
  Both use the existing selection intent and WindowCoordinator focus path.
  Losing key focus releases the keyboard hold. Ending keyboard navigation
  orders a key panel out so AppKit releases focus, then restores its validated
  stacking anchor or floating occlusion policy. It never calls `resignKey()`
  directly. Reveal must pass the occlusion check before the panel becomes key.
  No event tap or alternate Accessibility mutation path is added.
- Only selected tabs count toward minimum sizes. Hidden tabs are placed at
  their pane's window frame, stacked behind the selected tab, as best effort
  (`WindowCoordinator.applyTabbed(required:)`): a hidden tab that refuses the
  size never fails the layout. Only hidden tabs whose frame changes are
  written, in the same frame-write batch, and they return if the layout fails.
- Some applications resize in steps, such as Terminal on whole character
  cells. Such a window settles at its pane's origin up to one step
  (`SteppedSizeAcceptance.maximumShortfall`, 24 points) larger or smaller
  than its pane. The placement accepts that frame once it is stable. A larger
  frame must also hold for the 0.25 s refusal delay, because it can be a size
  applied late.
  - The model remembers each window that settles more than half a point off
    its request, until it closes or its desktop leaves Tabbed, with each
    length it settled at off its request. A length that takes its request,
    or that the window's known minimum explains, is not recorded. The
    lengths give a grid
    (`SteppedGrid`): the step is their greatest common difference when it is
    2 to 24 points. Terminal's heights on one display, for example, are
    4 + 15·k. A larger common difference leaves the step unknown, because
    lengths 60 points apart can be steps of 15, 20, or 30; the known lengths
    are used until another length shows the step. One length can be a
    minimum the window never reported, so it only grows a pane too small for
    it, and the window is asked for it only in an area within 2 points of it;
    a larger area, such as after a small divider drag, is given whole.
    Lengths that share no step
    of 2 points, such as rounded fractional cells, give no grid. A window that
    settles off a length on its own grid, for example after a font change,
    starts its lengths again from the new one and snaps in the same
    placement.
  - Before it writes, a placement moves each divider beside a remembered
    window by at most 24 points, to the closest position where the most such
    windows fill their window areas exactly on their grids
    (`TabbedLayoutState.fittingSteppedGrids`). Hidden tabs count too, so a
    pane keeps its edge whichever tab is selected. Ties go to the smaller
    move, then toward the top or left. Each remembered window is then asked
    for the largest length on its grid that fits its area
    (`requestingSteppedGrids`), so it settles exactly there, and switching
    tabs writes nothing. Without a known step, it is asked for the largest
    known length within one step of its area. With more room than that, it is
    asked for the midpoint of the known lengths around the area; a step is at
    most 24 points, so it settles between them and shows a new length. Example: two Terminals in 2 Rows on a 968-point
    work area have 894 points of window area. 439 + 454 fits with one point
    to spare, so the divider moves 7 points: one Terminal fills its pane and
    the other leaves a one-point gap.
  - A window without a grid snaps instead. One more write fits the panes
    to it (`TabbedLayoutState.snappingToSteppedSizes`). On each axis, one pane
    edge moves so the window area equals the settled size. The neighbour gives
    or takes the points, above its own minimum and across an unlocked divider.
    The far edge moves first; a pane at the display edge moves its near edge.
    The edges of panes that hold a remembered window, or another window that
    settled off its pane in this write, stay in place. When no edge can follow,
    a smaller window keeps its gap, and a larger window is asked for its
    settled size less 25 points, one whole step and a point, but never less
    than a minimum that is not a seed. A window whose area is smaller than
    every length it took is asked for the smallest less 25 points, which
    teaches its step.
  - A window that rounds up toward its area is accepted. A window that still
    keeps its whole size refuses the request: the minimum is learned, and the
    retry fits or floats it as usual. After either write, a selected window
    larger than its window area would overlap its neighbour, so every window
    returns to its frame from before the first write. When that window grew
    within one step and that changed its grid, the retry plans with the new
    grid. A rollback accepts a remembered window that lands within one step
    of its old frame; any other window must land within 2 points.
  - Like a fit, none of this records pane sizes. Each snap writes a debug
    line in the `Tabbed` log category with the window, the axis, the points,
    and the neighbours.
- One Tabbed curtain covers the display's work area.
  It sits below every selected tab and above inactive tabs, including portions
  that extend outside their panes. `TabbedOverlayController` orders this
  normal-level, nonactivating panel below the backmost selected window with
  public `NSWindow.order(_:relativeTo:)`. The model verifies the WindowServer
  order and every tab identity before supplying that anchor. Missing
  identities hide the curtain. Unverified ordering keeps a curtain already
  shown for up to four refreshes, then hides it. It never guesses from a
  frame or parks a window. Native frosted glass conceals inactive window
  detail. Rounded cutouts exclude Always visible and Compact occupied strips,
  including during resizing. The curtain keeps its rectangular input surface; the strips above
  it own tab interaction. Disabling glass, Reduce Transparency, and Increase
  Contrast use an opaque surface.
  A click selects the selected tab in that pane, or activates an empty pane;
  it does not reach an inactive tab. Curtains have no accessibility navigation.
  They hide with the overlay on mode exit, fullscreen, display removal, and
  shutdown. Exact native Space sessions retain their curtains on Space changes;
  display-scoped fallback curtains hide until the new desktop settles.
- With the same identity, tab strips and empty panes are normal-level panels
  ordered directly above the selected window, or above the active pane's
  selected window for an empty pane. Any window in front of the selected tab,
  including BetterTile's floating Settings window, therefore covers them.
  Without the identity, they float above normal windows and hide only under
  the focused window, as before. `AccessibilityWindowSystem.stackingOrder`
  reads on-screen normal-level windows with `CGWindowListCopyWindowInfo` and
  skips BetterTile's Tabbed panels. Cross-application ordering still needs
  live validation.
- Bento owns every layout interaction in Tabbed: divider drags (including the
  minimum-size state), window drags, and minimum-size solving. After a Bento
  commit, Tabbed re-applies its state so hidden tabs follow their pane and the
  strips move. During a divider drag, the strips and curtains follow each
  accepted sample without repeating tab ordering; hidden tabs follow at
  release. A window drag first tears the tab out of its
  group when the group has other tabs. A press and release without any drag
  sample is a click and starts no drag. A sample suppressed by the snap
  modifiers still counts. A drop on a pane's center, its tab strip, or an
  empty pane adds the window to that pane as its selected tab, or shows
  invalid feedback when the pane cannot show it (see Window drag drops). A
  torn tab dropped nowhere returns to its group.
  When no selected tab moved, it returns without a placement.
- Fixed partition snaps use `TabbedSnapPlanner` through one model route for
  keyboard/menu actions, captured Layout Wheel commands, and native snap zones.
  Commands use the pane scope: the source's pane moves with all its tabs,
  swapping with a pane already at the exact logical region. Otherwise it
  reserves the requested region and the other panes are assigned to a
  deterministic subdivision of the remainder; extra regions become empty
  panes. Native snap zones use the window scope: only the source window moves
  between groups. An exact logical destination pane receives it; otherwise a
  new pane reserves the requested region and every retained pane is assigned
  to the remainder. A floating source always uses the window scope.
  Assignment memoizes pane subsets, bounded by the 12-pane cap.
  A conservative subdivision may refuse an otherwise possible packing.
  Pane matching and the fixed-target invariant use gapless logical geometry;
  normal gaps and the tab-strip reserve apply once to window placements.
- Snap membership remains provisional until all selected frames settle.
  Learned-minimum retries replan from the original state and must preserve
  the exact requested region. Stepped-size corrections keep that region too,
  asking for a smaller cell inside it when an edge cannot move. Snap rollback
  verifies the actual checkpoint within the normal frame tolerance on both
  axes; a held size alone does not prove a resize step. Hidden tabs remain best
  effort on success; rollback verifies the prior selections too. Native snaps keep the original
  group state and verified frame checkpoint, including the mouse-down frame
  of a user-floated source. Undo records one successful change and retains
  that float frame without changing the Native-exit baseline. Queued snaps
  keep the captured window/action and replan against the current session.
  Work-area, Space, session, mode, and rule checks protect asynchronous work.
- A user's edge resize of a selected window follows Bento's rule
  (`TabbedLayoutState.adoptingResize`), committed only after the mouse button
  is released. While the button is held, the same rule drives a preview of the
  tab strips and curtain; it moves no window. A shared pane edge moves that
  divider, stopping at each pane's minimum. Any other change, including One
  Pane, an outer edge, a move, or a macOS destination, puts the windows back.
  Hidden tabs and strips then follow. An edge released where it started
  changes nothing, and the strips return from the preview to the panes.
- Divider and native-edge resize proposals remain provisional until every
  selected window accepts its frame. Recovery uses the session's last verified
  frames, even when a divider gesture begins with a displaced window. Current
  observed frames remain separate inputs to the Accessibility write planner.
  Minima learned on live release allow at most two corrective solves before
  completion. Width and height retain independent refusal evidence. Failed or
  unsettled corrections restore the gesture checkpoint.
  Rejected proposals restore the checkpoint only while its desktop, display,
  and participants remain valid. Bounded readback lets accepted restoration
  settle before classifying an incomplete restore as degraded.
- Tabbed's pointer dividers use pane boundaries even when an application has
  displaced its selected window. Inactive tabs and BetterTile panels do not
  suppress the handle. The on-screen window stack determines which foreign
  windows are in front of the seam's participants. Only windows at or below
  the handle's floating level count. Higher levels, such as the Dock's
  display-sized window on macOS 26, already draw above the handle. The handle
  and its track stop at the edges of exposed seam segments. Hover caches the stack for
  150 ms and invalidates it on boundary refresh or application activation.
  A gesture reads the stack once at its start and recomputes coverage from
  those frames as the seam moves. Missing stack data or an unresolved exact
  identity for any managed member retains the previous floating-window
  fallback, including when private APIs are disabled. Known inactive tabs
  absent from the on-screen stack do not disable coverage. A captured drag
  keeps its input window until release; when less than 24 points remain, its minimum knob can overlap a
  cover. A captured junction also retains its central target if a cover
  reaches it. The junction's rectangular input frame is bounded against
  diagonal covers as well as covers over its arms.
  Third-party transparent overlays at or below the floating level still cover
  the seam when their window alpha is above 0.01. Bento's divider
  handle appears only on hover, so the Tabbed overlay adds a
  VoiceOver slider over each divider. The slider ignores the mouse; increment
  and decrement move the Bento divider by five percent of the area it splits.
- New windows join the active pane as its selected tab. An arrival that cannot
  fit there joins, as a hidden tab, the other pane that can show it with the
  least change to the panes: as is, or after boundaries adapt. If no pane can
  show it, it floats at its own size, moved fully onto the work area when it
  fits there, and the result pill says it does not fit in any pane. It does
  not join as a hidden tab: a hidden tab larger than its pane extends past the
  pane, and while its application is frontmost it can cover other panes. The
  decision log says whether the window fits no pane of this layout, or is a
  fixed-size window or a window with a proven minimum (see
  [Minimum sizes](#minimum-sizes)) larger than the work area below the strip.
- Result pills name a window by its title, so two windows of one application
  are told apart. A window without a title is named by its application. A
  long title is shortened, not the words around it, so the one-line pill
  title still says what happened.
- `TabbedLayoutState.automaticallyFloatingWindowIDs` tells these automatic
  floats from the user's floats. Moving, splitting, adding, floating by hand,
  or closing the window ends an automatic float. The set is part of the
  state, so Undo and rollback keep it. Each new automatic float is checked
  again once, 1 s after its placement settles or fails, with fresh
  snapshots; an Undo that brings floats back does not start that check.
  When a committed placement changes the pane frames or the set of selected
  tabs, for example after applying a preset, a removed or added pane, a divider or
  pane-size change, a new work area, or a smaller tab selected or a large one
  closed, every automatic float that was already floating is checked again.
  The comparison is per session and starts again on each entry to Tabbed. A
  window that a pane can show joins that pane as its selected tab, and the
  boundaries adapt as for an arrival. If that pane shows the focused window,
  the returned window joins it as a hidden tab instead, so a check the user
  did not ask for never hides or unfocuses the focused window; the 1 s check
  and the return on entry to Tabbed follow the same rule. Any other window stays an automatic float. This
  check is silent: a failure is logged and shows no pill. A
  window moved to another display leaves this layout and joins the other
  display's layout as an arrival. Repair Layout adopts each automatic float again: it keeps a proven
  minimum, ignores the application's seed for that decision, and probes only
  a window that was never probed. A returned window becomes its pane's
  selected tab, or a hidden tab beside the focused window, as in the checks above. The pill counts the windows returned. User
  floats stay floating. Every Tabbed sweep and placement ignores a seed
  larger than the work area below the strip, so the write shows the
  window's real minimum. A
  hidden tab larger than its pane, for example after its pane shrank, is
  moved back inside the work area, where the curtain covers it. Entry captures
  its frame baseline before placement, but shows strips and the curtain only
  after placement succeeds. A rejected entry restores the previous mode and
  layout, or Native for a desktop that started in Tabbed, and reports failure.
  A degraded outcome still suspends automatic writes. Later sweeps
  do not retry a rejected mode switch. Each adoption, return, and float writes a debug line
  in the `Tabbed` log category with the window's frame, its resizability and
  minimum with their sources, and the result for each pane it tried.
  Entering Tabbed from Adaptive uses the starting layout
  (`defaultTabbedPreset`). `tabbedEntryPlacement` puts all windows in one pane
  by default. One per pane lists panes in screen reading order: top to bottom,
  then left to right within a row. On entry from Adaptive or Manual, or on a
  desktop that starts in Tabbed, Core jointly matches windows to panes. It
  maximizes total window overlap with the pane frames, then minimizes total
  squared distance between centres. Each term is rounded to 1/1024 pt², and
  the terms are summed in pane order, so evenly split panes and coincident
  windows tie exactly instead of by rounding noise.
  With fewer windows than panes, every pane can take a window, so an empty
  pane can be anywhere. Equal scores use window reading order (top edge, left
  edge, then ID) in pane order, and an empty pane ranks after every window, so
  ties leave empty panes last. The assignment also chooses which windows
  become overflow tabs. A bit-mask search uses at most 64 transitions per
  window for the presets' four-pane limit, plus window sorting. More than four
  panes falls back to window reading order to bound the search.
  Overflow windows are taken in window reading order. Each joins the pane it
  overlaps most as a tab, then the nearest pane by centre distance; a window
  that overlaps no pane joins the nearest. Remaining ties keep the panes in
  turn: the i-th overflow window prefers pane i modulo the pane count. Each
  pane selects its first member, and the incoming focused window stays
  selected and keeps focus when it becomes a tab. If it stays floating, entry
  requests no focus change. Keep Adaptive panes adopts the Adaptive tree
  instead.
  The first entry from Manual also uses the starting layout; Keep Adaptive
  panes behaves like All in one pane there. Returning from Manual restores
  the last tab groups regardless of these settings.
  Distribution runs before the first placement and adds no Undo step. Menu
  bar, Layout Wheel Mode commands and shortcuts share `setMode`; Saved Layout
  Apply keeps its own placement policy.
  Direct entry from Adaptive carries its floats. Windows that Adaptive floated
  on its own, such as a seventh window, stay automatic floats and are offered
  a pane again. User-floated windows stay floating. A first entry from Manual
  does not carry floats from an earlier Adaptive visit. Leaving for Bento gives
  Tabbed's automatic floats back to Bento as its own.
  Leaving for Bento gives every hidden tab its own pane (`unstacked(in:)`) and
  removes the reserve. Hidden tabs fill empty panes first, largest empty pane
  first, each taking the next hidden tab from the nearest pane. The other
  hidden tabs split their own pane along its longer side. An empty pane left
  over is removed, so Bento shows no empty slot. Leaving for Native restores
  the pre-Tabbed frames and keeps the tab groups for the next Tabbed visit.

Tabbed overlay lifecycle and resize hit-testing fixtures record the controller's
frame requests separately from native panel frames. They use a fixed screen
reference for coordinate conversion and bypass AppKit's screen constraining.
The tests compare requested frames with pane geometry, check native panel and
content sizes after deferred layout, and deliver synthetic drags. They inject
native origin shifts; they do not reproduce a display reconfiguration. Ordering
is simulated. The native-focus lane retains production panels and real ordering
checks.

## Tabbed panels on native Spaces

An exact native Space session owns its `TabbedOverlayController` and panels.
`BetterTileModel.spacePanelOverlays` retains those controllers. The display map
selects only the current session's controller for input. A background sweep can
observe a new Space before its notification arrives; it detaches and suspends
the outgoing controller without hiding that desktop's retained surfaces. Panels omit
`.moveToActiveSpace` before their first ordering on the owning desktop. AppKit
keeps them on that desktop, so a warmed strip can appear during the Space slide.
No API assigns an application window or panel to another Space. Sessions without
exact native identity keep the display-scoped hide-and-refresh behavior.
Ownership is checked again after focus, stacking, and window-number reads,
immediately before ordering. A changed Space or observation capability defers
presentation until a current refresh.

A Space change cancels interactions, the pane application picker, Layout Gallery,
keyboard holds, and visibility timers. Retained surfaces stay ordered on their
own desktops. Auto-hide bars collapse without ordering a panel. Pointer clicks
never request key focus; the explicit Show Tab Bar command keeps its existing
keyboard behavior. Intents and pane application requests validate their session
and current native Space. Picker dismissal also checks the display and session,
so an inactive overlay cannot cancel another desktop's request.

Confirmed destruction and minimization update retained session membership before
Space stabilization or gesture buffering. Application termination already emits
confirmed destruction for each known window through the Accessibility adapter.
Every retained controller that contains the identity updates its cached tab
content and empty-pane frame without ordering panels, reading foreign windows,
or writing application frames.
A removed selected tab hides the curtain until stacking can be verified on
return. Minimization preserves the entry restoration frame. Destruction removes
it. The normal post-arrival membership stabilization and placement remain the
safety net for unobserved changes and replacement selected tabs. Reconciliation
compares selections with the last successful placement, so immediate lifecycle
bookkeeping cannot bypass replacement fitting.

Ended sessions, removed Spaces, disconnected displays, and leaving Tabbed release
their controllers. Observation loss discards exact panel ownership and rebuilds
display-scoped chrome for the current overlap-matched session. Its historical
Space ID does not confer native presentation ownership. Native observation
recovery replaces fallback panels with an exact controller; panels from the old
ownership are never reused. Callbacks require the current controller as well as
the current session and observation capability. Placement and pane application
requests capture current capability and reject a change during preflight or
completion. Permission loss hides every retained surface; shutdown hides and
releases all controllers.
Stacking and divider coverage exclude panels of inactive sessions too.

Panels use `.transient`, which AppKit documents as hiding in Mission Control.
Exact Space strips, empty panes, and divider controls use AppKit's default
animation behavior; curtains and fallback panels use `.none`.
`.stationary` would keep them visible; `.managed` would include them in the
overview. `.auxiliary` governs Stage Manager and fullscreen, rather than Mission
Control entry, and is not added. The relevant public API contracts are
[transient](https://developer.apple.com/documentation/appkit/nswindow/collectionbehavior-swift.struct/transient),
[stationary](https://developer.apple.com/documentation/appkit/nswindow/collectionbehavior-swift.struct/stationary),
[managed](https://developer.apple.com/documentation/appkit/nswindow/collectionbehavior-swift.struct/managed),
[auxiliary](https://developer.apple.com/documentation/appkit/nswindow/collectionbehavior-swift.struct/auxiliary),
and [animation behavior](https://developer.apple.com/documentation/appkit/nswindow/animationbehavior-swift.property).
Mission Control entry fades retained strips over about 100 ms, starting as
windows shrink. macOS gives no earlier public signal, so this is a known
limitation. Native fullscreen creates no Tabbed chrome. No new private API, permission, configuration field,
dependency, persistence, or diagnostic log is introduced.

## Overlay appearance

### Pane application picker

Empty panes and populated tab bars expose **Add App**. The overlay emits an
owner-bound callback to the app model. `PaneApplicationPicker` wraps the shared
`ApplicationPicker`; it adds no catalog or persisted setting. The shared
picker lists Recent, Running, and All Apps, and records each choice in the
local Recent list described in [SECURITY_DISCLOSURES.md](SECURITY_DISCLOSURES.md#permissions-and-dependencies). `RecentApplications`
keeps the last loaded lists in memory, so a picker opens with its rows in place.
The first display that shows Tabbed loads them once, off the main thread. A
removed app leaves Recent before the next picker draws. A nonactivating
bar's **Show Tab Bar** keyboard path also accepts `+`. Native buttons and
existing-window choices have accessibility labels. One presentation holds
Auto-hide open through application selection, creation, fallback and placement.
The picker closes after an app is chosen. The request then appears in its
pane and keeps Auto-hide open until it ends. Dismissing the picker cancels
only application selection. No synthetic tab enters the layout. The shared
picker's optional window provider expands current-desktop window rows inline;
callers without the provider keep the application-only picker. The pane request
builds its window map once on opening and updates it from normal window and
application events. Row rendering only looks up that map. It reads no model,
Accessibility, running-instance, or Space state.

The app model captures the pane, display, session, Space, work area and Space
generation. A stopped app launches through `NSWorkspace`; a running app asks
`WindowCoordinator.requestNewApplicationWindow` to invoke an actually exposed
public menu operation. Exact **New Window** and recognized complete localized
window titles take priority. Bare ⌘N qualifies only from the File menu (by
position) and only with an allow-listed complete window or generic document
title; otherwise reopen, then **Use a window from this desktop**. The small
localized title table is disclosed in SECURITY_DISCLOSURES.md. Unknown titles use reopen. There is no consent UI, answer store,
or unanswered-question reservation.
The obsolete defaults key is ignored. Several instances use the active or
frontmost instance automatically. Missing menu commands use
`NSWorkspace.openApplication` at the running process's validated bundle URL
to reopen the existing app. Reopen always requests background operation and
makes no preliminary process-activation call. An app can still activate itself
or create no window; the arrival timeout and explicit window fallback remain.
Menu discovery reads only menu attributes on a detached background task. Its
read budget checks the deadline before every AX call and sets that element's
messaging timeout to the lesser of 50 ms and the remaining 500 ms budget.
Traversal reads at most 32 top-level entries and 128 direct items per menu;
child-array IPC payloads add only one overflow sentinel to those limits. No
per-item destination or window inventory validation runs. An already found command survives deadline expiry.
The coordinator's main-actor request path revalidates the destination and process
after discovery and before the bounded AXPress. Re-reading command metadata also
runs in the background, with a fresh budget. Pane destination validation
refreshes native desktop observation with cached windows, without an AX window
inventory. Placement still validates a full snapshot. Tests use fake AX trees
and delayed readers. Unsupported menu operations try reopening automatically. If no window arrives
within the request timeout, the pane offers current-desktop window choices. Launch and menu requests can create no window. They
cannot be undone by frame rollback. See [SECURITY_DISCLOSURES.md](SECURITY_DISCLOSURES.md#permissions-and-dependencies) for the
exact operation and retained-data scope.

Before ordinary Tabbed arrival routing, the model reserves new windows of the
chosen app as deliberate floats. They receive no measurement or frame writes.
The request waits up to 10 seconds for a running app, or 30 seconds for a cold
launch, for a new eligible window ID of the requested process on the current
display and desktop. Cold launches show **Still opening…** after 10 seconds.
Request-local creation order (including unresolved creation tokens), then
first-observed order, selects the earliest eligible arrival independently of
window ID spelling or inventory order. A running process also needs exact
creation evidence received after the request: the callback's window ID or a
creation token resolved by the existing targeted read. Request-owned tokens
are also resolved when a full inventory bypasses the optimized event path.
The request keeps creation evidence separate from explicit-choice arrivals and
re-evaluates eligibility until its deadline, including after an early
unconfirmed observation. The automatic-arrival helper itself checks creation
evidence, order membership, PID, bundle ID, baseline, display, desktop,
eligibility and resizability. Restoration and baseline IDs cannot qualify. A new process's first eligible window can qualify without
a callback. Dialogs, sheets, fixed-size and multi-Space windows cannot auto-place.
The request places a qualifying window in the same event pass that first reads
it, before ordinary Tabbed reconciliation can place the previous selections.
It uses the final fitted pane frame and the existing transaction and readback;
it does not run a minimum-size probe or wait for the request's 200 ms poll.
Fake-system coverage verifies one frame write for a window that accepts that
frame. No click-wait state is shown for it. The coordinator brings it forward only while the request's focus intent is
current. Workspace activation observations and a final frontmost-app check
suppress raising after the user changes apps. The coordinator checks the dynamic
predicate after writing frames. Reopen disables workspace activation and makes
no preliminary activation call. One MainActor-owned `ApplicationRequestIntent`
records focus intent across all in-flight pane requests.
Each request registers its targets and expected launch, menu and reopen
activations. A failure clears that operation's expectation. Cancellation
unregisters the request. Successful placement transfers a qualifying focus
helper to the bounded observation window below. An opening timeout also
unregisters it.
An unconfirmed arrival keeps its helper only until the automatic-placement
deadline, even if **Use here** remains available until the separate click
deadline. An expected activation from any live
request does not become another request's user choice.

The main-queue workspace observer delivers each activation to this record once,
before a queued placement continuation. A genuine app activation, a fresh
hit-tested click on any window (including a target), or an activation after newer
keyboard input records the latest user choice. Clicks must fall within the
request lifetime and be no more than one second old. Both the shared event tap
and the AppKit mouse-down fallback forward these choices. Without the tap, the
fallback also forwards left-mouse drag and mouse-up events to a pending request
through monitors of its own, with snapping on or off, so a click on an
unconfirmed arrival can complete. Chooser dismissal still receives only
mouse-down. `WindowHitTesting`,
`ApplicationActivating`, and `ApplicationWindowRequesting` are required by the
app's window-system interface. The coordinator also requires activation and
new-window requests and calls them directly. A missing capability fails to
compile instead of silently disabling click observation, restoration, or the
New Window command. Observation stays
active while any request is pending, including with snapping and linked resizing
off. Cancellation
cannot record a late choice.

Automatic pane placement checks focus when membership commits. If a genuine newer choice still
qualifies, a completed request observes target activation for two seconds after
placement or the request's terminal state, whichever is later. One expiry task
releases that helper; shutdown releases it early. Each target
activation rechecks the latest shared choice and can restore it once. Restoration
requires a requested app in front, a different latest user choice, and an
unchanged public keyboard-event count. That counter reads no keys or text.
Newer input conservatively suppresses restoration, including typing in Source.
The record consumes the choice's one restoration attempt before activation.
A choice keeps the process that made it: the hit-tested window's process or the
activated process. Restoration goes through the coordinator, which sets the
public Accessibility frontmost attribute on that process, as `raiseWindow` does.
BetterTile is not the active app then, so a public `NSRunningApplication`
activation request is only the fallback; macOS can decline it. Without a known
process, only a single running copy qualifies. Its resulting activation is
expected, not another user choice. No other request can restore again for that
choice. There is no activation loop or retry. The `request-focus` unified-log
category records request, phase, choice, activation, placement, restore
decisions and the activation result without titles or app content.

One coordinator frame write is a transaction, not an atomic WindowServer frame
change. The public AX adapter writes size, position, then a final size to correct
application clamping. Its settlement loop reads frames without rewriting them.
An application may animate or change its frame independently. A WindowServer
geometry sample alone cannot identify which AX calls occurred. Opening feedback is published synchronously before the task
performs any AX inventory. A waiting/placing request rejects duplicate choices;
a successfully dispatched command is never followed by reopen. A retry
publishes Opening synchronously even if reconciliation is busy, then dispatches
once after the placement releases the display. A second retry during Opening
cannot queue another dispatch. Add App and Open App queue one picker behind a
busy placement; tab-drag enablement does not disable application selection.
The queued picker revalidates its display, desktop and pane owner. A focus
observation in another pane changes selection without cancelling the captured
request destination.
An unconfirmed arrival or eligible existing window keeps the explicit **Use here**
path. The previous hit-tested click fallback remains for unconfirmed arrivals.
Fallbacks and late arrivals keep their original frames until explicitly chosen.
**Use here** in BetterTile's pane UI chooses placement, not an app switch. Its
transaction raises the chosen window only if the target app is frontmost when
the coordinator finishes its frame writes. A later app choice prevents that
raise. Explicit placement uses the same shared, one-shot focus restoration
boundary at successful completion.

The selected candidate moves through the ordinary fitted `applyTabbedState`
transaction. It fills an empty pane or joins an occupied one as selected.
Membership and one Undo step commit only with successful placement. Failed
placements retain the prior membership. Incomplete rollback suspends the owning
session through the existing degraded path. Preflight and delayed writes retain
the captured request check, including current display and native membership of
the chosen window. A separate floating Undo source retains its original frame
without granting the cross-display exemptions used only for window drags.

Cancellation, a newer manual destination or gesture, pane removal, mode/Space/
work-area changes, permission loss, owner teardown and shutdown discard the
request. Cancelled or expired creation keeps a 30-second guard without a
destination. On Tabbed desktops its late arrivals stay floating; another
creation for that app waits for the guard to expire or the user chooses an
existing window. The exception is a guard whose recorded process (process ID
and launch date) no longer runs in any activation policy. The process counts
as ended only when neither the bundle ID's running applications nor
`RunningApplicationLookup` names it. Such a guard no longer refuses, and the
new creation drops it when it dispatches. A guard without a recorded process
still waits. The pane's explicit **Try Again** action can repeat the request;
the earlier guard remains unless its process has ended, and only eligible
creations of the new request may auto-place. Offering choices also retains this
guard, even after an explicit selection, because the request may still produce
another window.
After the guard expires, new unseen arrivals follow ordinary policy.
The 200 ms timer runs only while waiting, placing, or offering the bounded
arrived-window click fallback. Choosing and other fallbacks retain no polling
task. Window and application events update their choices. Pane, session, mode,
Space, work-area, permission and shutdown events invalidate their owner.
A placement completion also resumes an explicit choice queued behind it.
Full inventories run during the bounded arrival wait. Fallback lists use current
window observations and stay live when the user brings the app forward with **Show App**. New windows
of that app stay outside the layout while the request offers choices. No new
background restoration trigger is added.

Tabbed's empty pane card and pane menu open the same native Layout Gallery
panel. Its scope is the whole display. Miniatures use the preset geometry;
hover and keyboard focus draw the candidate panes with the existing placement
wireframes. Previewing and cancelling do not change the session or write window
frames. Apply emits one preset intent through the model and WindowCoordinator.
The Core preset policy keeps tab groups by default. Distribute windows flattens
the panes' tabs in pane order, fills each new pane once, then appends remaining
tabs round-robin. Windows the user floated stay outside the panes; automatic
floats can return through the usual recovery. A successful change
uses the existing Undo Layout Change history. Local split and remove actions
remain separate. A state or work-area change dismisses the gallery.

The pane picker and Layout Gallery share `TabbedChooserPresenter`. It owns an
independent borderless `.nonactivatingPanel` at `.modalPanel`, above normal
curtains and floating pane panels. Both popups use the surface, 22-point corners,
hover and selection of the window previews and the Window Switcher. The shared
values are in `FloatingPanelStyle`. The app supplies the surface through
`TabbedOverlayController.popupSurface`, because `BetterTileMacOS` cannot import
the app layer's views. Saved Layouts keeps its 12-point glass container and does
not animate.
The panel never attaches as a pane's child, so pane refreshes cannot reset its level.
It uses `.transient` and `.ignoresCycle` collection behavior and does not hide
on deactivation. Showing and closing do not activate BetterTile.

The Layout Gallery does not take the keyboard when it opens. An inside click
makes it key without activating BetterTile, so Escape works after a shape or
button click. The pane picker is a `WorkspacePanel`, as the switcher is. It takes
the keyboard when it opens, and the first key opens the pop-out search. The
search stands above the panel. The presenter keeps space for it (`topReserve`),
so the list does not move. `WorkspacePanel.deliverMove` hands the panel the
pointer moves that macOS sends to the application in front. Without them the
rows lose hover. A click in the clear gap between search and list closes the
picker.

Closing returns the keyboard at once, before the exit animation ends. An
invisible panel takes the keyboard from the picker and is ordered out. AppKit
then returns the keyboard to the window that had it. The picker itself stays on
screen for its exit and can no longer become key.

`WorkspacePanelMotion` is the only definition of opening and closing for the
previews, the switcher and the Tabbed popups. A popup grows from the button that
opened it in 0.165 s and returns to it in 0.14 s. A close during opening starts
from the shown size and opacity. If the same button opens a popup that is still
closing, the new one continues from there. A Space change or a hidden overlay
removes a closing popup at once (`TabbedChooserPresenter.finishLeaving`). A new
layout lets it finish. Reduce Motion leaves only the short fade.

A panel without a window shadow fades its layer, not its window alpha. AppKit
steps window alpha on the main thread, and the first step can jump to the end.
A Tabbed popup therefore drops its window shadow when it starts to close. The
time of a layer animation starts when it is sent to the screen, normally at the
end of the current pass of the main thread. An exit is sent at once, so it does
not wait for the work that follows.

`TabbedGalleryPreview` draws the layout under the pointer in the Layout Gallery.
One clear window opens with the gallery and holds all panes, because a new window
reaches the screen after much of its fade is over. Panes fade with the popup's
timing. A pane that two layouts share stays as it is. Drop previews and the
Layout Wheel keep `PlacementWireframeController` and its own motion.

While a panel has the keyboard, macOS draws a wide shadow around its glass. The
switcher, the drawers with search and the Tabbed popups end at their glass, so
the square window would cut that shadow off. `clippedToPanel` keeps only the
glass, and the window shadow follows its outline, as in a Dock preview. The
window shadow is recalculated while the search field moves. It outlines a faint
field as strongly as a solid one, so in a panel the field grows out of the
magnifier and shrinks back into it. It does not fade.

Its frame is calculated from the anchor control in AppKit screen coordinates,
then clamped to the full pane on each axis where it fits. A smaller pane falls
back to the owning display's visible frame on that axis. AppKit has no popover
placement step that can reposition this final frame.

The app forwards the existing shared left-mouse event stream to both chooser
owners before processing arrival clicks or gestures. Outside mouse-down closes
the panel; inside mouse-down, drag and mouse-up do not. A queued event older
than the presentation is ignored. The existing DragSnap NSEvent left-mouse-down
global fallback supplies other-app left clicks when the shared tap is unavailable.
Global AppKit monitors exclude BetterTile's own events, so the presenter also
installs a temporary local left/right mouse-down monitor while shown. It checks
the event's own screen position synchronously before control dispatch, returns
the event unchanged, and therefore cannot dismiss a chooser opened by that
dispatch. A temporary global right-mouse-down monitor supplies other-app right
clicks. Both use the same frame and opening-time checks and are removed on
dismissal or presenter destruction. Opening a chooser keeps the existing left
observation paths enabled even with snapping off.
Escape is handled by the key panel, including when its search editor has focus.
Choosing an item, owner removal, work-area or display change, Space change and
Tabbed exit close the panel through the owner's existing cancellation paths.
Gallery cancellation clears its wireframe preview without a layout mutation.

`OverlayAppearance` stores the shared Liquid Glass preference and frosting
strength. Settings presents its inverse as **Glass transparency**, from
Opaque to Transparent. The default strength of 0.5 shows as 75 percent. The
clear side of the default has little room before text is hard to read, so it
takes one quarter of the slider and the solid side takes three. The persisted
value keeps its existing meaning; no migration is needed. Invalid strength
values fail configuration validation. Appearance changes update visible views
without placing windows or cancelling a gesture.

`OverlayGlassView` uses native AppKit regular glass under a plain shade: charcoal
in Dark, white in Light. The slider changes only the shade. AppKit owns the
blur, color and optics. `GlassShade` holds the shade's opacity for each surface
at the clear end, the default and the solid end, and joins them with two
straight lines:

| Surface | Dark | Light |
| --- | --- | --- |
| `popup`: popups, menu bar panel, empty panes, drop targets | 0.13, 0.24, 0.72 | 0, 0.18, 0.75 |
| `small`: tab strips, result pills, dragged tabs, float target | 0.42, 0.50, 0.82 | 0, 0.18, 0.75 |
| `curtain`: the Tabbed curtain | 0.14, 0.25, 0.72 | 0.14, 0.25, 0.72 |
| `panel`: window switcher, drawers, guided windows, the Tabbed app picker and Layout Gallery | 0.38, 0.51, 0.85 | 0.12, 0.51, 0.85 |
| `regularPanel`: a panel with the Regular finish | 0.48, 0.64, 0.90 | 0.25, 0.64, 0.90 |

The clear end is chosen from window-server captures over a photo, a white page,
dark code and saturated color, because offscreen bitmaps do not show native
glass. Labels in the full text color measure at least 4.5:1 there in both
appearances, except these:

- 4.4:1 for a drop target's large label over saturated color in Dark.
- 4.2:1 for a pressed tab that is not selected. It shows only while a drop
  settles.
- 4.4:1 for the selected tab of a pane that is not active, over dark code in
  Light.
- 2.7:1 where a separator crosses the wheel's icon ring over a white page in
  Dark. The icons themselves keep 3:1.

White fills dim white text on Dark glass. So a tab there has a fainter fill than
a card without text, and a stronger edge marks the hovered tab and the selected
tab of a pane that is not active (`drawCard`, `carriesText`).

The thin mark of a hidden tab bar keeps the default `popup` shade.

In the same captures, a quarter of the slider moves popups, tab strips and panes
by a CIEDE2000 difference of 3 to 7 over a photo or saturated color. A
difference of 2 is easy to see. The step is only 1 to 2 where the shade is close
to the backdrop: white pages in Light and dark code in Dark. The clear quarter of
the Dark wheel moves by 1 to 4.

macOS draws small Dark glass much lighter than a large popup, so `small` needs
more shade to look the same. The curtain uses the window background color, has no
outline around the work area, and hides the text of inactive tabs at every level.

Disabling glass, Reduce Transparency, or Increase Contrast selects an opaque
surface. Display-option changes apply while views are visible. Decorative glass
never owns pointer events. The Desktop Bar has its own finish setting and does
not follow the slider.

The menu bar panel, the Settings pickers, tab strips and empty panes share a lit
rim. The first two use the 12/8/6-point radius family in `PopupGlass`. The
Tabbed app picker and Layout Gallery use the material, outline and radii of the
window switcher (`workspaceGlass`, `FloatingPanelStyle`). The effective appearance of the view selects the
shade, including when BetterTile and macOS use opposite appearances. Text on
Dark popup glass is white, because the system's Dark label color is slightly
gray. AppKit content uses `PopupGlass.labelColor(onGlass:)`. `popupInk(_:)` sets
white as the inherited SwiftUI style, so it reaches only text with no style or
with a hierarchical style such as `.primary`. Text that sets an explicit color,
such as `Color(nsColor: .labelColor)`, keeps that color. Glass dims that color in
Light too, so popup buttons and links use `.primary`. Under the same conditions,
the menu bar panel's cards, the rows of a request panel and secondary buttons
are darker wells, because the system's fill would lighten the glass behind text.
Popup glass covers the menu bar panel, the pickers in Settings, and a pane while
it shows a request panel. Popup controls live inside the native
`NSGlassEffectView.contentView`, so AppKit can adapt their foreground to the
backdrop. The shade and rim stay behind the controls and pass through
input. Popup content has no full-surface background. Text uses semantic label
colours; size and weight carry hierarchy. The application picker and window switcher
share a native search field. The switcher draws a light inset over regular
material. The native editor fills the entire inset. The app picker uses
the semantic text background at 74% opacity to preserve contrast over
unpredictable glass backdrops. Reduce Transparency or Increase Contrast
makes both fields opaque. The field resolves label colour in the popup
window’s app appearance. Placeholder opacity is 0.84 in Light and 0.90 in Dark.
The opaque fallback moves the same content host above its plate, so controls
remain visible and reachable without replacing their state.

The menu panel's custom mode buttons decline automatic `NSButton` vibrancy,
so their opaque shaded-accent fill stays equal to a primary `OverlayButton`.
Unselected ink keeps the semantic primary label colour.
The field, editor and caret use the full normal label colour, resolved to RGB in
the popup window's app appearance so glass does not dim the typed text.
The field declines vibrancy to keep that surface and ink together. Its magnifier
uses primary ink within the native search cell's hit rectangle. Native selection,
clear-button drawing and editing actions are retained. Add Rule uses a secondary
`OverlayButton` for Cancel, retaining
its native Escape equivalent and the panel's search-first Escape routing. The pane
chooser also sends Escape through its text editor first: cancel composition,
clear a non-empty query, then dismiss an empty search. Escape on non-text controls
still dismisses the chooser directly.
The Cancel and native confirm wrappers return their natural widths and a fixed
24-point height from `sizeThatFits`, independently of parent proposals. Call sites
retain `fixedSize()` in `OverlayButtonRow` to measure their full one-line widths.
The row uses `ViewThatFits` to stack actions when horizontal space is limited.
The participation editor's Suggested tag uses an opaque `accentShadeColor`
capsule with white text, following the same contrast palette as primary overlay
buttons. It has no separate hover or press colour variant.

Settings presents Add Rule and Add Floating Window in a transparent,
key-capable child `NSPanel` using `PopupGlassHost`. This replaces only their
opaque system-sheet presentation. A dimmed input blocker and a temporary local
event monitor block the owning Settings window while the picker is open. Other
windows and Browse sheets keep their normal input. The panel follows the parent
frame. Completion, Cancel, Escape, parent closure and Space changes detach it
and remove the blocker and monitor. Ordinary dismissal restores the parent's
previous responder without bringing a hidden parent onscreen. No configuration
migration, placement policy or new permission is involved.

`MenuPanelHolder` keeps the closed menu bar panel for one minute, then frees it.
The panel goes at once when its menu bar icon is hidden. It is never freed while
it is open or while its closing animation runs, and the wait starts again while a
menu is open.

`SettingsWindowHolder` owns the Settings window while it is open and for one
minute after it closes. Closing stores a number that is still being typed and
ends open sheets. An opening within the minute shows the same window again, with
its page and scroll position. After the minute the window is freed with its
pages, previews and lists, and the next opening builds a new one at the same size
and place. Both are centred when their title bar can no longer be reached. An
unsaved layout or workspace draft stays until the user saves or discards it. The
search text, the page and the scroll position do not stay in a new window. A
reopened Saved Layouts page shows the last run of its own file again, with Undo
Apply.

A new Settings window gets its style, size and last frame before it gets its
page. SwiftUI lays the page out again for each change after that.

The menu bar panel is a transparent, key-capable, borderless `NSPanel` with
`PopupGlassHost` as its only material. Its glass, plate and hosted text use
BetterTile's app appearance. The panel keeps its 332-point width, uses a
12-point corner radius and the window shadow, and has no popover arrow. A
status-item click toggles it. The status button uses the public push-on/push-off
type, with `state = .on` while the panel is open and `.off` on every dismissal.
A guarded callback reapplies that state after mouse-up tracking. Programmatic
close and context-menu completion also restore the current panel state.
Visible highlighting depends on the native status bar; no custom pill or
pressed image is drawn. Both outside-click monitors exclude the status
button's screen bounds. Global mouse-down routing runs synchronously before
the status button's mouse-up toggle, so a non-key panel closes only once.
The existing outside-click monitors and Escape close it. Escape
passes through while Settings or Setup is the key window. Opening scales the
SwiftUI content from the status item's position on its top edge over 260 ms.
The glass host stays stationary while the window fades, so the material keeps
its appearance. Closing reverses toward that anchor over 180 ms. Reduce Motion
uses only a 120 ms window fade. The window frame and hit regions stay fixed.
Closing disables mouse and keyboard input. It clears the first responder and
the status highlight immediately. Reopening restores the saved responder. A generation
check keeps an interrupted close from hiding a reopened panel. Commands and Settings use
the same close path. A mode change keeps the menu open and key: Tabbed
placement still orders its windows, but defers application focus while the menu
is shown. Successful placements retain their latest focus target, including
window arrivals. When the panel is dismissed, before its fade, the model
focuses that target if it remains a selected tab on the same desktop. macOS
reports a Space switch only when its animation ends, about half a second after
the switch key, so a focus at the end of the fade could activate a window on the
desktop the user is leaving. When native observation is available, BetterTile
drops deferred focus if macOS reports no Space for the window or cannot confirm
its exclusive membership of the captured desktop.
Only status-item toggles and Escape can replay deferred focus while BetterTile
remains active. Commands, Settings, outside clicks, programmatic closes and app
deactivation discard deferred focus. A placement decides the deferral once per
request, and a size retry keeps it. A placement that commits after the dismissal
waits 0.7 seconds for the Space to settle, then checks the desktop, the
dismissal and BetterTile's activity again before it focuses. One dismissal
focuses at most once. A Space change, reopening the panel, another app's
activation and any later user command discard a pending replay or wait. User
commands include shortcuts, menu commands, tab-strip and pane-button choices,
Saved Layouts, opening or committing the Layout Wheel, window and tab drags, and
divider or linked-resize gestures. The panel sits 4 points
below the menu bar, with an 8-point side and bottom inset. It resizes with its
content while keeping its top edge fixed.
Outside the selected mode, menu-panel text uses semantic primary label ink, including captions,
shortcuts and the enabled Settings and Quit buttons. Size and weight carry the
hierarchy. Feedback and permission messages use primary text with a coloured
symbol. Dark cards use the semantic quaternary fill; Light keeps its existing
card fill. Repair Layout retains its stock accent appearance.

The menu mode picker alone uses a drawn 284-by-24-point track with three equal
segments, a semantic fill one step above the card, and radius 6. Native buttons
own focus, mouse and keyboard activation. The glyph canvas is unchanged and
the title gap is 4 points. Unselected ink is the primary label colour. The
selected fill is inset 2 points inside the track with radius 4. It uses
`PopupGlass.accentShadeColor` with white ink; pointer feedback uses the overlay
buttons' black 8-percent hover and 16-percent press. Arrows move focus without
changing the mode; Space or Return selects. The picker is one Tab stop under
Full Keyboard Access. Each segment has a label and selected value. Saved
Layouts retains its native `LayoutModePicker`.

The menu panel uses the same shade as every other popup. There is no separate
panel value. The Settings menu editor shows the same shade through `GlassBacking`.

The non-Metal Layout Wheel fallback hosts `LayoutWheelGlassView` in its
nonactivating AppKit panel. One native SwiftUI regular-glass annulus covers both rings. The well
is a separate fixed-centre circle. A long centre label extends that same glass
shape with a capsule; both share the well plate and stay fixed at the centre. The raised inner step, edge light, recess
shade and faint separators are drawn decoration. They add depth without
sampling the screen or changing input regions. Native glass never flips its
foreground, and measuring the backdrop would need Screen Recording. So the
wheel follows the popup recipe: untinted regular glass under a
`windowBackgroundColor` plate of 0.20 + 0.20 x strength. The Glass transparency
setting moves that strength from 0 at the clear end through 0.30 at the default
(a plate of 0.26) to 2 at the solid end. The ring floor is capped at 0.20. The well has its own plate floor of
0.47, above the cap. The centre well uses a darker plate so Cancel and the
hovered names stay readable over bright windows. Ink is white at 94
percent in Dark and black at 86 percent in Light, with no halo or shadow. The
panel takes the system appearance from the global `AppleInterfaceStyle`
preference, not BetterTile's Settings override. The global glass switch, Reduce
Transparency and Increase Contrast select opaque shapes. The renderer reads
those options through an injectable provider so tests can drive them.

`LayoutWheelDrawnMetrics` supplies scaled icon frames, optical arrow shifts,
separator segments and lens bounds. Only the hub radius changes, to 32 points
at Medium for both styles. All other hit radii, Core selection, fan dwell,
hysteresis and dispatch stay unchanged. The Settings fan editor keeps these metrics and its stable sector controls.
Its rehearsal preview embeds the liquid renderer described below.

`LayoutWheelCentreLabel` measures the real system fonts before drawing. It
tries the full name in the well on one, two, then three balanced lines at
base size. It next tries one or two compact lines, then the tag, then a
permitted Custom short name. Three compact lines are not used. Every fit
reserves the fixed unavailable mark, regardless of availability. Tag text
also keeps clear of the drawn lens outlines, while its plate clears the icon
boxes. Grouped parents show their name and main action; children show
only their own name. The view draws those exact measured lines. Unavailable
commands keep the same layout with dimmed text and a slash mark. Their full
reason stays in the existing release handler. The centre content reads only
the Core selection and fan state; it owns no dwell or redraw timer. The centre
ink is content of the view carrying the native glass effect, so the container
captures it above the glass. `LayoutWheelLabelPresentation` caches first-ring
ink boxes and the joined outline when semantic input changes. Display-link
frames reuse that immutable preparation. When a
name uses the tag, the existing cosmetic spring eases ring lean to zero so
icons keep clear of the fixed tag. Other names restore the shared lean amount
in `LayoutWheelDrawnMetrics.leanDistance`.

`LayoutWheelGlassRenderer` drives the existing cosmetic springs with a public
AppKit display link only while they move. It stops at rest and removes the
hosting tree when closed. Terminal presentation freezes semantic input.
Commit applies one parent opacity after glass, ink and decoration compose.
Cancel replaces native glass with opaque shapes before shrinking the whole
presentation. Reduce Motion snaps presentation channels and exits immediately.
The renderer owns no command callback, window observation or mutation path.

`LayoutWheelController` creates the presenter and prepares the Metal pipeline
at launch if the Layout Wheel is enabled with a keyboard or mouse trigger.
Otherwise it waits for the first configuration change that meets both
conditions. It applies the current capture setting and prewarms the presenter
before installing input monitors. A wheel that can no longer open, because it
is off or has no trigger, frees its presenter: the panel, the observers and the
Metal objects. The shared Metal pipeline goes too when no Settings preview
draws with it, or when Settings closes later. One minute after its last use, an
enabled wheel frees its Metal layer (`IdleRelease`). It keeps the icons and the
encoder, because a middle click opens the wheel with no hold to prepare them in.
Icons, names, the atlas and hidden panel content
prepare when the trigger hold starts, within the existing 220 ms hold. An open
wheel refreshes changed drawing content and appearance in place. Every cancelled hold releases its drawables. Opening uses the
captured pointer and the content's full fan extent when clamping to the display.
Missing Metal or shaders, allocation failure during preparation, and open failure
log a fallback to `LayoutWheelPanelPresenter`. A late fallback resets placement
to the panel's geometry before input resumes. Placement previews still use
`PlacementWireframeController`; neither renderer mutates windows.

`LayoutWheelFanState` owns one configured selection state, command resolution,
rest deadline, keyboard navigation and terminal reset. Liquid pointer geometry
uses a locked sub-menu: after a 200 ms rest, a group opens as a tight fan or as a
cluster grown from its chevron (`LayoutWheelSubmenuLayout`). The group stays open
inside its sector plus 10 degrees. An aimed child changes only when another is
within reach and 6 points nearer. The default keeps the aim beyond the rim; the
bounded policy includes every edited child's angular extent and rearms only on
return to the ring. One Level uses the configured inner group ring. Two Levels
uses independent grouped inner slots. The fallback retains its original fan
attachment geometry in the same state type; it shares rest/open, sector
stickiness, command, keyboard and reset logic. `LayoutWheelSubmenuState` is only
an SPI compatibility alias for the prototype harness.

`LayoutWheelLiquid` in Core is deterministic presentation, driven by supplied
time: closed-form springs, an outline stored as 32 Fourier harmonics with a
capillary-wave spectrum, area-preserving bulge and pointer-stretch targets, fan
droplets with attach/detach hysteresis, and separate open, commit and cancel
motions. Reduce Motion keeps the outline circular and uses short fades.
Reduce Transparency, Increase Contrast and the global glass switch's off state
use opaque body/well fills without blur, including changes during a gesture.
`isAtRest` is a fixed point, so the clock can stop. The model never selects.
Fan necks, attachment impulses and the shader's smooth union use
`LayoutWheelLiquidDroplet.openingConnectionWindow`: full for 220 ms, easing to
zero by 500 ms. Settled bubbles add no rim
pull or bridge. The aimed slice keeps its independent bulge. These presentation
channels never change hit geometry.
A preset swap calls `change(to:)`. The new icons turn into place while the old ones
fade. Reduce Motion only fades them. A preset of the same size keeps the outline. Near
a screen edge it can need another centre, and then glides there; Reduce Motion fades it.

No edge moves to another size. macOS can show a change of the behind-window blur
several frames before or after the drawing on it, also when both belong to one
transaction, so blur and drawing would part. A preset of another size starts at its
own size, and `change(to:)` returns the old wheel. The presenter draws both for
0.12 s with opacities that add up to 1 (`bodyOpacity`,
`LayoutWheelLiquidEncoder.Body`), so the area that both cover stays the same. There
the blur mask does not change either; only what lies outside the shared area fades.
A late blur then makes that part fade a little later and leaves no hole.
`LayoutWheelLiquidContent` reads the panel's semantic slot resolver for command,
icon and availability parity, including edited groups and current desktop mode.
The controller and adapter cache content independently of pointer samples.

`LayoutWheelLiquidDefaults` maps the saved liquid appearance, tuning and
sub-menu settings into the presenter and content. Prewarm keeps effective dark
appearance and Names in its cache key. Tuning-only changes can reuse the atlas;
a Light/Dark or system-theme change prepares matching ink before the next open.
The wheel keeps its own Light and Dark translucency at the default Glass transparency.
`LayoutWheelLiquidDefaults.translucency` moves the tint all the way to fully
translucent at the clear end in Light, and 20 percent of the way in Dark, where
white icons have almost no room over a white page. In Light the blur keeps the
wheel's own value there, so text behind the wheel is no sharper than at the
default. Both move down to -1 at the solid end, where the tints thicken past the
wheel's own range. The configuration stores only 0 to 1, so the overlay and the
Settings editor pass the effective values to the renderer.
The global glass switch still selects the opaque fallback.
`LayoutWheelLiquidPreview` embeds the same renderer in Settings without showing
a panel or accepting a window-mutation callback.
The overlay gesture and the Settings preview are one path. Both write the saved
configuration into the renderer with `LayoutWheelLiquidDefaults.apply`, build
content and state with `LayoutWheelLiquidScene`, and aim submenus with
`LayoutWheelLiquidDefaults.updateFan`. Content is built once and cached; state is
built for every pointer sample, so a sample stays cheap. Offscreen parity tests
drive both paths as the app drives them (the real controller and adapter against the
preview hosted by SwiftUI), draw them in the same states and compare the pixels,
the content and the state.

When the liquid renderer fails, the panel fallback serves that gesture only. A
failed preparation or open does not stay with the session: the start of every
later gesture, whether a keyboard hold or a mouse button, tries the liquid
renderer again, and a hold that ends before the wheel opens takes its fallback
with it. One failure is different. When the Metal device or the shader library is
missing on first preparation, the pipeline marks itself failed for the process.
The panel wheel serves the whole session. Neither the device nor the library
can change while the app runs. A retry would cost a failed pipeline build on
every hold.

What still differs is real:

- The window and its backdrop. The overlay blurs the live desktop in a click-through panel,
  and its blur takes the wheel's Appearance. The preview sits in the Settings window over an
  illustrated desktop, and its blur material takes the Settings window's appearance.
- The target's availability. The overlay dims commands that cannot run, such as every window
  action when no eligible window is focused. The preview draws every command available.
- Choose Layout on a desktop that is not Tabbed. The overlay keeps that group's submenu closed,
  because it passes the target's availability to `updateFan`; the preview always opens it.
- The real pointer and placement, and the preview's scaling to fit its area.

A group without a quick flick takes the Action tint colour of the first command assigned to it, so
reordering an edited group's children can change its highlight.
The liquid Grouped wheel uses
the Custom radii plus 10 pt of chevron room. `LayoutWheelLiquidPresenter` draws it in a
click-through panel. At the back, one system blur view is masked by the drawn
outline and droplets; the 128-point mask sits 1 pt inside the edge, is
rebuilt only when a point moves by more than 0.4 pt, and shrinks instead of
turning translucent while the wheel fades. Where the shape passes the mask,
the shader adds the blur material's tone. One Metal pass draws the body and,
from a packed icon texture, every icon, so icons and liquid move on the same
frame; only the centre name is a layer. When presets can be swapped, the panel
covers the area that all of them need, and so do the Metal layer and its drawables.
A swap then moves the wheel only inside the picture. macOS can show a layer's new size
or place on another frame than the picture drawn for it, so no layer may change either
while the wheel is open. A Grouped preset's
icons can take longer than one frame to draw, so the open wheel draws the next
preset's atlas ahead, for about a quarter of a refresh at a time. It also measures the inner icons, which
the hub name needs. A swap that comes sooner does the rest. Closing stops this work
and drops an unused atlas. A sprite mask tints aimed main icons,
chevrons and bubble icons in the shader, with a 120 ms model-time cross-fade.
Aim changes never rebuild or upload the atlas. Other main icons dim to 50%
while a sub-menu is open. Mist and Clear keep black ink in Light; Ice and Ember
still tint. All styles tint in Dark (white over white is visually unchanged
for Mist and Clear). `CAMetalDisplayLink` supplies ready
drawables on the main run loop. It replaces drawable acquisition in the
main-thread frame path. Model advance, encoding, the blur mask and the centre
label use the same callback. The Metal layer presents with that Core Animation
transaction after its command buffer is scheduled. Opening requests the first
callback; it does not draw synchronously. The blur and centre label stay hidden
until a body frame is accepted. Time inside `open` therefore does not measure
open-to-first-visible-frame latency. Measure that interval from the open request
to visible content in a timestamped compositor frame, separately from the time
waiting for command-buffer scheduling. The encoder skips a frame
instead of waiting if all three data buffers are in flight. SwiftUI icon
renders are copied into owned bitmap pixels before caching, so cached images
do not retain the render backend. One icon renderer is reused within each
atlas preparation and released when preparation finishes. The icon and text
caches each retain at most 512 KiB of bitmap pixels and 128 images. They evict
the least recently used image. One packed atlas is retained, and a second one only
while a wheel that can swap is open. The shader is precompiled into the
package's `default.metallib`, the pipeline is built once, and
`prepareToOpen` does the remaining setup during the trigger's hold. Its first
GPU submission warms both pipelines into a one-pixel target without acquiring
a drawable. The display link runs only while the model moves. Stopping invalidates it, clears
its callback and rejects callbacks from an earlier run. Closing releases the
link and shrinks the drawables to one pixel. Each frame and each mask rebuild
is an `os_signpost` interval (category `LiquidWheel`). Tuning, time scale and
frame observers
are `@_spi(LiquidWheelPrototype)` for the local prototype harness only.

Divider handles use public Core Animation layers and a retained Core Image
`CIGlassLozenge` filter on each colored track. The handle is clear at rest.
Grabbing fades in the track and stretches only the length over 0.18 seconds;
the glass width stays at the Divider width setting plus 4 points. The shadow
stays constant. Tracks stop at the supplied room on each arm. Glass transparency
controls the white body's opacity and adds up to 2.5 points of Gaussian blur
above the default frost level. Thin white edge rings and cap glints define the
lens; an orange track and hairline indicate a resize limit. All shadows have
explicit paths and the lens uses no masks. Geometry is cached per capsule set,
unchanged appearance updates return immediately, and pointer samples update
named filter parameters instead of replacing filters. Settings changes update
visible or grabbed handles without window placement. Glass off uses the
configured width and a frosted grey surface: a HUD material clipped to the
handle outline, under a translucent grip tint and a light rim. It turns blue
when grabbed and orange at a resize limit. Unavailable Core Image filters also
use the frosted surface. Reduce Transparency and Increase Contrast use a solid
fill. Hit testing and window resizing keep their existing
behavior; junction input frames keep their earlier width, which contains the
narrower lens.
At rest, a separate click-through panel below the handle supplies the track and
shadow. During a divider drag, one reusable click-through panel contains the
track, shadow, and knob, plus the preview views in Ghost Preview. Its frame stays
at the display's visible bounds and it is ordered below the input handle once.
Each display tick updates all drawing in one transaction with layer actions
disabled. The input handle stays visible and stationary, with its drawing hidden.
Live Resize needs this too: moving the panel that owns the drag on every tick
made Chromium browsers block their own window writes for 80–150 ms while they
were the active application. A drawing
sample forwards geometry, limit, stretch, and appearance changes to the overlay.
Ending the gesture restores the handle frame and drawing before hiding the
overlay and retracting. Settings uses the same lens views.
The preference also covers tab strips, Tabbed drop targets, resize ghosts,
the Layout Wheel, the menu bar panel, and result feedback. Snap and Bento
placement/swap previews retain their light outlines, tint, and pulse.

Tab dragging changes a provisional display order, without mutating the layout.
The lifted tab follows the latest pointer sample on each display tick, and
native layer springs move its neighbors. Insertion uses stable target geometry,
not animated positions. The same tick scrolls crowded strips at held edge
positions. The spring is critically damped, so a tab never passes its slot.
Without a drag, an added or closed tab fades in 0.12 s, a changed selection and
hover fade in the same time, and the other tabs spring to their new places.
During a drag nothing fades. The strip glass, its outline and the curtain cutout
use one radius, `FloatingPanelStyle.stripRadius`. Unchanged destinations retain their preview frame and window order.
Tooltips and accessibility children refresh when the drag presentation ends,
instead of on each provisional move. Mouse-up bypasses coalescing, recomputes
the exact release destination, and emits one intent. The released tab stays at
its destination until that placement completes; failure restores the committed
order. Clicks during a pending drop capture the displayed window identity and
queue selection behind placement. New tab drags wait for any pending placement
to finish. A blocked drag does not become a click on release. Escape, hiding,
or a layout change clears the provisional order, queued samples, springs, and
scrolling. Reduce Motion disables the springs.

Tabbed retains accepted commands in order while a placement is pending. On
completion, a consecutive run of selections keeps the last choice in each
pane, using the now-committed membership. Moves and other commands separate
these runs. Synchronous commands do not discard deferred reconciliation.
Native center drops use the original group and frame checkpoint for rollback;
membership and Undo commit only after placement succeeds. Returning a torn tab
to its origin restores its original order and selection without adding Undo.
A native drag supersedes the prior unfinished placement and commands queued
before capture. Commands accepted after capture wait for release; the cancelled
placement cannot discard them or unlock tab dragging during the native gesture.
Release drains those commands even when no new placement is needed.

## Linked resizing

The linked-resize engine detects and merges shared boundary segments within a configurable tolerance. Linked and Bento boundaries share the same overlay interaction model, but Bento resizing stays tree-aware instead of applying flat per-window deltas. The requested operation clamps against recursive subtree minimum sizes and visible bounds.

Native linked resizing captures window geometry at mouse press only when the
pointer's display allows linked resizing. When the adapter supports window hit
testing, the target must also pass the same eligibility and application rules
as admission. This skips the inventory for Adaptive and Tabbed displays,
ignored applications, floating windows, and desktop clicks. Admission resolves
focus after the press, so clicking an unfocused window selects the correct
source. It reuses the captured geometry when that source is still on the same
display; otherwise it reads a fresh baseline. Admission releases the press
snapshot, and ending or cancelling the gesture clears it. The shared event
tap delivers the press to linked resizing before drag snapping reads focus
and visible windows. The inventory uses the earlier hit-test frame for the
same window on the same display. An app can still move its edge before the
main actor receives the press. Release applies the latest observed source frame even if no
display tick ran during the gesture.

## Window motion and focus

A display link requests up to 120 Hz for live resize. A slow write can
lower the rate. Linked resizing can raise it again after a run of fast
updates. These rates are requests. A blocked application can still delay
a neighbouring window. Release always checks the last source frame.

`WindowCoordinator.withWindowMotion` scopes one discrete action.
Keyboard and drag snaps, the Layout Wheel, Adaptive changes, Saved
Layout Apply and Repair Layout can use Glide. Live resize, recovery,
Tabbed placement, reviewed workspace Restore and its Undo stay instant.
A floating window on a Tabbed desktop is not a Tabbed placement.
Entering Focus mode moves only its own window with motion. The minimize
requests and any rollback run inside that motion's one commit, and macOS
animates the peers. Ending Focus mode moves the returning layout as an
Adaptive change. A macOS Fill command has already moved its window, so it
gets no motion.
A motion never writes a real frame. The coordinator keeps the mutation,
history, rollback and error handling in the synchronous transaction.

Instant is the default. A saved Glide choice also needs a local
approval for the visible picture area. The router checks the effective
choice, current grant and private API switch before the
coordinator does any picture work. The coordinator verifies the process
launch and reads each window number from its current Accessibility
element. A cached number alone cannot authorize capture. The coordinator
sends the engine only windows whose frames change. `WindowPictures`
takes one visible still before the write. It covers the union of the
starting and destination frames, including the gaps between them and a
48-point shadow margin, clipped to one display. The budget uses the
whole crop. All participants must stay on that display. A window that
another moving window covers has no complete picture, and a second
blocking capture would pass the limit below. That placement uses Instant.

The stills of moving windows need only descriptions of the display and
of BetterTile itself. The engine looks them up after a focus change, an
approval or a launch, and keeps nothing else of the answer. The
coordinator verifies the windows, and the capture confirms them in the
window list. The worker reads that list for the first still, because the
main thread waits for it. The main thread reads it for every later still.
A read on another thread would hold a window-server lock while it waits
for a window update of the main thread, which needs that lock. macOS ends
this only after 500 ms. The grant and the window stack are checked in
parallel. Both checks must pass before a capture.

The production wait for preparation is bounded at 150 ms. The first
capture after a few seconds of rest takes up to 120 ms, and the next ones
take about 60 ms. That limit
excludes the initial permission check, Accessibility work and panel
ordering. A timeout or a picture that arrives over budget skips the
animation. Placements use Instant for the next 500 ms. The worker
drops late results and accepts no new blocking
capture until the previous one finishes. A busy worker emits a signpost
without window identities. Stack checks run on both sides of the
screenshot request. They check sharing for all visible non-desktop windows
in the crop, including windows below normal level. BetterTile's own
overlays are exempt, because the filter leaves out BetterTile as an
application. `OverlayPanel` lists the open overlays, because a halo has
the normal level, like Settings. An ordinary BetterTile window in the crop
stays in the picture. That capture leaves out overlays by number and needs
a window lookup, as does the still of the area behind the windows. The
pointer is exempt too: macOS lists it as a window while something records
the screen. An exemption from the obstruction check never
exempts a window from the sharing check.
After preparation, including a timeout, the coordinator checks all
participants again. A change to the process, window binding, display,
desktop, constraints, frame or caller authorization interrupts placement
before the first write.

macOS shows a new panel a few refreshes after it is ordered in. The flight
starts four refreshes later, or after 50 ms on a faster display, and the
pictures hold their places until then. A panel that is already on screen
turns at once.

A second placement in another area needs a new panel. It opens above the
old one, plays the rest of the old motion and turns when it can be seen.
Core Animation hides the old panel at that time, even while the main
thread is busy. So the window does not step back, and
the real window does not show in between.

One normal-level panel sits above the highest moving window. A flipped
AppKit view keeps its layers in top-left coordinates. Stationary layers
show the still over the real destinations. The live desktop appears where
the windows leave. Where a destination meets a departing window, a
stationary crop covers the overlap, so any target inside the area is
covered. Windows that trade places would show the old windows there. The
engine then requests one still of the area without the moving windows,
while the pictures already fly, and fades it into those crops. It does not
wait, because the windows would start later. A later still that fails is
taken again. One that shows another window over a moving window's new
place is refused, or that window's pixels would travel along.

A picture is never scaled. It is pinned at its natural size to the
top-left corner of a shell that carries the window's frame, shadow and
focus edge. A clip inside the shell cuts it to the corner radius. When
the shell is larger, `contentsCenter` repeats one row and one column near
the far edges. The worker picks the middle of the calmest band there: the
column in the right margin, the row within 80 points of the bottom.

After a size change the engine requests a still of the windows at their
targets. A window that kept a slightly different size still counts, and
the picture records its real frame. If the shared part of a window looks
like the previous picture, the application has not drawn yet. The engine
tries again after 16 ms, at most five times. New content fades in over
0.12 seconds above the old picture, which stays opaque. This work is
asynchronous and never delays a placement or a landing.

A new action turns the pictures from their place and velocity when it has
the same evidence and its targets stay inside the area. Otherwise it takes
a new first still, without the panel of the motion that is still flying,
and continues from the same place and velocity in a new panel. A
correction outside the area ends the motion and runs through the original
write guards without capture. The panel always requests nonsharing because
it can show another app's window. A confirmed title-bar drag, a window
closing or minimizing, or an application hiding or quitting ends the
motion. Cancellation or a failed commit releases the visual resources at
once. After a landing the panel first fades for 0.1 seconds, so a late
layout or a shadow never jumps.

The spring is critically damped and never passes a target. It starts at
four times the travel per second and reaches 95% in about 153 ms and 99%
in about 217 ms. `SpringMotionSession` samples it at 120 Hz and
`SpringMotionOverlay` rounds each edge to device pixels. Core Animation
plays those keyframes in the render server, so a slow Accessibility write
does not hold them up. Position and size share the samples, so a docked
edge does not move. The keyframes request the display maximum. Low Power
Mode caps the request at 60 Hz. The OS controls the actual rate.

The pictures appear before the real write. They also start to fly before
it, unless a window leaves a place that no moving window goes to. The
real window would still show there, so that flight starts after the
write. The engine's own clock only waits for the end of the flight and
then reads the real frames, at most 60 times a second.

A measured minimum-size correction and a same-action Repair Layout replan
share the first placement's window and desktop checks. The coordinator
keeps them until the synchronous action ends, including when a capture
times out or access changes. It verifies every original participant
before each corrective write and rollback. If the first batch fails,
the coordinator also rechecks its original evidence before each rollback
write, even for a placement with no measured correction. If an attempted
write could cross displays, the coordinator reads all participants again
before each rollback. A window can be on its original display or its own
approved destination. Each window must be on the single desktop recorded
for that display before the action. Losing that evidence stops the writes
and prevents an overlap replan from retrying.
If picture evidence was unavailable from the start, both the first write
and the correction use the normal Instant placement checks. An unchanged
request leaves a previous flight alone.
For a drop across a display edge, only the dragged window can change
display. A correction checks the drop destination and, if the first write
had desktop evidence, its current desktop at release. It checks all the
original bindings. It retires the source picture before the correction.
The engine retargets the existing picture from its current position and
velocity. A newly moving participant without a picture ends the motion and
uses Instant. Neither path waits for another picture.
A visible Focus halo stays while pictures are prepared. Capture leaves out
every `OverlayPanel`, so the halo cannot mask a neighbouring source. Other app
windows still block capture.

The Focus halo requires the foreground app to confirm keyboard focus on
the exact window. A main-window fallback cannot start or continue it.
A remote picker selection must reach the intended desktop and window.
A verified moving picture carries a narrow highlight from its first frame.
The model checks the owner, window number and focus again on landing.
A click-through panel
above the real window continues the same fade with a transparent center.
The halo never changes its strength within one frame. It rises in 0.1 seconds.
When its window loses it, it leaves in 0.12 seconds. A second halo on the same
window keeps its panel and goes on from the strength it has.
A Glide that starts while a halo plays takes the halo into its picture at the
same strength. The panel's halo goes when that picture is on screen. A change
of direction in flight keeps the highlight.
The rise on a new picture waits until the panel can be seen. The end does not
wait, so it stays in step with the halo on the real window.
A Glide that ends early gives the halo back to the real window at the same
point of its fade. This happens before the next window write, without an
Accessibility read. The halo ends without a fade when its window closes, moves
with the pointer or lands in another place, because its outline would stay
behind.
Closing or minimizing any window ends the group picture, except a peer that
Focus mode minimized. That peer is in no picture.
When a Glide starts, the halo opens its own panel with hidden layers. A new
panel draws one refresh late, so this lets the still halo replace the
moving picture in one Core Animation transaction at landing.
The rim, its light and the glow follow a continuous corner, the curve that
macOS uses. BetterTile does not read a window's real corner radius. The halo,
the Focus border, Resize Preview and the Glide shells use 16 points for every
window. Titled windows measured 16 on macOS 27.0.1. macOS 26 rounds a window
with a toolbar more, so the outline can differ there. The glow's strength
depends on the distance to that outline.
While a halo plays, it compares its frame with the bounds WindowServer
shows for that one window. It moves without restarting its fade, so an app
that resizes late, in steps or twice keeps its halo. The halo ends when the
window closes, is hidden or minimized, or leaves the desktop. A layout batch
does not end the halo.
Hidden tab writes and Tabbed checkpoint recovery end an earlier flight
before changing frames. Focus mode does so when that flight includes a
peer. The Result pill has a separate lifetime.

The Focus border and the dimming stay while a window has focus. With brief
dimming, the desktop darkens for 1.2 seconds and clears in 0.4 seconds. Each
halo starts it. With the halo off, each focus change starts it. A new start
extends the dimming without a step in its strength. An action during the last
0.4 seconds takes the same panels back, and a Glide picture that opens then
fades in step with them. Two dark layers never lie on one another. The
dimming also clears this way when the focused window closes.
`FocusFrameHookup` reads focus after a focus, window, desktop or display
event, and twice more within 600 ms, because an app can raise its windows
after it reports focus. No timer runs while nothing changes.
`FocusFrameController` keeps one click-through panel just above the focused
window for the border, and one per display just below it for the dimming. Core Animation shapes draw both, so
there is no bitmap. After a possible move, the controller compares the frame
with WindowServer up to 60 times a second until the window rests for 0.4
seconds. `FocusBorderGeometry` keeps the border inside the usable area.
A Glide picture draws the same border on its moving window and darkens its
still parts by the same amount. The panel hides its own border at the moment
the picture appears. When the picture lands, the panel shows its border again
under the picture's one, and the picture fades out over it. Changes in two
windows can reach the screen one frame apart, so there is always one border.
If the focus moves to another window during the Glide, the picture's border goes
and the other window gets its own. A click raises that window, and the desktop's
dimming with it, above the picture. An app can raise its window a moment after
it reports the focus. The controller therefore asks WindowServer up to 60 times
a second whether the desktop's dimming is above the picture. Only then does the
picture's own dimming go.
The border hides as soon as the pointer drags the window by its title bar or an
edge, before drag snapping has found the window.
Reads of the window order leave out every `OverlayPanel`.
A click can raise the focused window above its border without an event. A
press in the window therefore puts the border one window level higher, and
150 ms later the panels go back around the window in the ordinary order. They
do so again at 500 ms, because a busy app can raise its window late.
During a Glide of other windows, the picture opens above the border and the
dimming. The border then goes above the picture until its panel is gone. After a drop,
the border fades in when the window has landed and the picture is gone.
A sheet or a popup of the same app keeps the effects on the window behind it.
A click on the desktop and a full-screen window remove them.
A window that is not on screen gets no effects.

## Configuration

`keepsDesktopLayoutsAcrossDisplays` controls whether a retired desktop may match
windows on another screen. It defaults to true, including when an older file
omits the key. The optional field follows schema 12's existing compatibility
convention. Window Layout exposes the setting with the native switch and includes
it in the Window mode reset. Changing it affects future matching, not current
window positions. Only the preference is saved; runtime desktop memory is not.

Pane gap changes publish to Settings immediately. Settings edits the gap with a
number field and a stepper, so each typed value or step is one change. Window
placement consumes the latest value once per 75 ms interval; steps made within
one interval share one pass. Pending changes share one task and retain the
previous runtime gap until that pass. A pressed primary mouse button (a held
stepper arrow, or a native window resize that no controller tracks), window
drags, divider drags, linked resizing, Space stabilization, and pending layout
placements defer the pass. It reflows only
active Adaptive displays through their normal constraint, coordinator,
and rollback paths. Reconciliation changes the session metrics; changing them
before reconciliation would hide the geometry change from Adaptive. A failed
inventory or placement retains the request until the active Adaptive sessions
commit the new gap. Later refreshes, including watchdog inventories, retry it
without starting a 75 ms inventory polling loop. Tabbed keeps its own preset
spacing and strip reserve. Shutdown cancels the timer and clears the pending
request.

Window Layout → Tabbed stores `tabbedEntryPlacement`: `allInOnePane` (the
default), `onePerPane`, or `keepAdaptivePanes`. A missing key uses
`allInOnePane` without a schema bump. Existing configurations therefore use the
starting layout when switching from Adaptive; Keep Adaptive panes restores the
previous entry behavior. Reset to Default restores this setting together with
the starting layout and tab bar settings. Changing it affects future entries,
not the current layout or Saved Layout Apply. Apply to This Desktop applies
the starting layout while keeping the current tab groups; it does not use
Place windows.

Settings use a versioned Codable envelope. Version-1 display-keyed Bento states are discarded during migration because their Accessibility IDs cannot survive relaunch; all other supported preferences migrate. Runtime display sessions are not persisted. Writes use Foundation's atomic file replacement.

### Commands and wheel presets

`AppCommand` in Core is the catalog. It gives each command one stored ID, a
title, search words, a group, and the surfaces that can hold it. An ID that this
version does not know decodes to `unknown`, is kept on save, and never runs.
`CommandCenter` in the app runs a command from any surface, answers
`availability` with a reason, and builds the matching items of the right-click
menus. It forwards to the model and to `WorkspaceRuntime` and owns no placement.
`reachability` answers whether a desktop command can arrive. It runs the checks
of a visit without the activation, so call it after a surface is visible. Only a
certain `no` dims a command. The Desktops menu reads the windows once after it
opens and answers every desktop from that read.

A wheel or shortcut press can arrive while its keys are down. Desktop steps wait
until every key is up, add up to one visit, and give up after two seconds. A
press during a visit stops it. The modifier keys of that press go down first and
can end the visit. The visit is then over, so the Window Switcher and every
other command work at once. A separate mark, `stopsNextPress`, stays for the
desktop commands only: while it is set, the press stops the old move, starts no
new one and shows no message. The mark ends when the keys and mouse buttons are
up, when the desktop settles, or after two seconds. A scroll or a key press does
not stop a move that macOS already began, so the desktop can arrive after the
visit ended. It has 1.5 s from the last step. If it is not visible then, a
Result pill gives the advice. A move that never began reports without this wait. A new visit, the Window
Switcher or a stop removes the mark and the wait without a message. A desktop
on the way does not end the mark. A menu, the panel and the Desktop Bar
do not read it, so a choice there starts a new visit.

Saving or restoring the setup from the wheel or a shortcut asks first. A panel tile
or a menu item does not ask, because a click on its name is deliberate. Turning on
Glide or Window Previews opens its row in Settings and changes nothing, because
each needs its explanation there. When Focus Effects is off, the command for the halo, the border
or the dimming turns on that effect alone.

`Command Settings.json` sits beside `configuration.json`. It holds the wheel
presets, the active preset, command shortcuts, menu bar panel items, and a mirror
of the wheel and panel parts of `configuration.json`. The schema of
`configuration.json` does not change, and a slot with a newer command is written
there as Empty. An older version can edit that file. At launch, BetterTile
compares it with the mirror and merges each edit into the active preset; the
other presets, the commands and the shortcuts stay. If that file holds the wheel
of another preset, as an older version reads it, the older version was running
during a preset change. BetterTile then makes that preset active and merges no slot.

`addBuiltIns()` appends the built-in presets once for each file, after the merge.
The file records this in `hasBuiltIns`, so a deleted built-in does not come back.
An unedited wheel becomes the Windows built-in. Any other wheel stays first and
active as My Wheel. Reset Layout Wheel restores the three built-ins and keeps the
presets that the user made. `CommandSettingsStore` refuses a new preset when the
file would come within 32 KB of its size limit.

Settings → Layout Wheel shows the presets as cards on one line that scrolls
sideways. A click chooses a preset. The arrow keys only move a mark: Return or
Space chooses the marked preset, and Delete asks before it deletes. A double click
on a name edits it in place. Each card has its own actions, and they work on that
card without choosing it. A copy becomes active only when the original was
active. A swap in the open wheel follows the order of the cards. The second click
of a double click belongs to the card that took the first one, because the line can
scroll between them. A repeat click whose first click no card got is a first click.

The line opens with the chosen card in view. The page sets the first position of
the line and does not scroll later, because the first layout of the page undoes a
scroll from `onAppear`. That first layout is narrower than the page. When all cards fit
in the end, the line returns to its start, because it would keep the old offset and
leave out its first cards. Tab stops at the marked card, then at the actions of the
chosen card. The view that takes the keys is behind the cards, so it does not hide
the focus ring of a control on a card. SwiftUI's menu opens by click only, so Space,
Return and the down arrow open the same menu with `NSHostingMenu`. A name field asks
for the keys when it comes into view: SwiftUI drops the request of a field that is
still outside the line.

`LayoutWheelPicture` draws a preset's rings and slots with the icons of the open
wheel. In a menu the icons would be too small, so the picture is the rim of the
wheel with a dot for each command: strong for a window action, light for any other.
The card and the menu take the contents from `wheelContents`, so an edit that is not
saved yet shows at once. The pictures draw themselves as vectors. BetterTile keeps
no cache of them, and they go away with the Settings window or the menu. macOS 27
hides menu pictures by default, so the preset menu asks for them.

A save has three steps: this file with the new and the previous mirror, then
`configuration.json`, then this file without the previous mirror. At launch
`configuration.json` can match the new mirror, the previous mirror or neither, so
a stop after any step loses nothing.

The first step always compares this file on disk with the last known bytes, also
when this session changed no preset, because a second copy of the app may have.
If the file changed or cannot be written, `configuration.json` is still saved, but
with the wheel slots, wheel layout and panel actions that it already holds. The
next launch then compares the same two files again, so it finds the same match, or
the same edit of an older version. If `configuration.json` is missing or cannot be
read at that moment, it gets the last wheel and panel that this session knows to be
stored. Settings says that the changes are not saved, and the save stays pending:
the next change or quitting tries it again.

A file that is damaged, too large or from a newer version at launch is never
written; the session uses `configuration.json` alone.
After a failed load of `configuration.json`, no preset changes.

`SavedLayoutShortcutPolicy` is the one conflict check for window actions, the
wheel trigger, Saved Layouts, the Window Switcher and commands. A command uses
the named channel of `GlobalShortcutMonitor` with the prefix `command:`. Stored
clashes do not make the configuration invalid: the command loses, shows the
conflict and is not registered.

`showsOverlaysInScreenRecordings` defaults to false, including when the key is
missing. General Settings can enable capture of the Layout Wheel, snap previews,
drop cues and their placement wireframes, and the Tabbed Layout Gallery hover
preview wireframes. `OverlayCapturePolicy` maps the value to AppKit's
`.readOnly` or `.none` sharing type. Each controller passes one policy to its
owned panels, including the wheel's liquid and fallback presenters. The policy
updates existing panels immediately and applies the current value when a later
panel is created. The model also updates inactive Space overlays that it retains
for a later return. Startup's Reset to Default turns this setting off. Tab bars,
the curtain, empty panes, dividers, result pills and the menu bar panel keep
their existing capture behavior. This setting adds no permission and starts no
capture. It only changes how BetterTile's own windows participate in a
screenshot or recording that the user starts. Capture tools and macOS versions
can differ in how they honor AppKit's sharing type.

`resultPills` defaults to `.problemsOnly` on first launch, when a file has
no value and when the user resets Startup in General. Explicit values survive.
`resultPillsShow(_:)` controls ordinary action and automatic results, including
Apply and Undo. Both presenters record `lastActionFeedback` before the check.
Settings, Saved Layouts, Undo Apply and Copy Diagnostics keep the outcome
even when the pill stays hidden. A preference change hides suppressed pills
without changing `statusMessage` or interrupting Save or Restore.

The panel holds any command that `AppCommand` allows there. `panelCommands` on the
model lists them in the user's order; a command from a newer version stays in the
file and is not shown. `setPanelCommands` writes the window actions to
`configuration.json` and the whole list to `Command Settings.json`. A tile is dim
only for a known reason, which is its help text. A window action explains itself
when it runs. A switch and Next Preset keep the panel open and show their state.

`AppCommand.symbolName` is the only list of command icons.
`AppCommand.layoutGlyph` and `WindowActionGlyph` replace the symbol of a mode, a
starting layout, Next Preset and a window action with a drawing. Next Preset and
the preset row have the mark of the Layout Wheel, which Settings draws with the
same proportions. A tile of a Saved Layout draws the panes of that layout. It
draws windows only when the layout has no panes, because a large floating window
would cover them. `MenuPanelRow` gives each row of the panel the icon of its
command or Settings page, and `MenuPanelLabelStyle` puts every icon in one 18 pt
column. Help text, counts and states at the end of a row have no icon. macOS 27
hides the images of menu items unless an item asks for them.
`NSMenuItem.showIcon` asks in the panel's menus, the Desktop Workspaces menu and
the right-click menu of the menu bar icon. The application menu keeps the choice
of macOS. `MenuPanelIconTests` checks the rows and the menus. It does not draw
the update row or the Undo Apply button.

`MenuPanelDesktops` is the Desktops row: the desktop of the display under the
pointer, its neighbors, and the Desktops menu of the Layout Wheel. Before the panel
shows, it reads the desktop order, and the focused window once when a mode or Save
Current Layout needs the display in use. It reads no list of windows and no file.
What the order rules out is dim from the start. The rest needs one read of every
window for `reachability`. That read starts after the opening animation, once the
pointer and the keys rest. Each desktop then has its own short step, so a click
does not wait for all of them. Every control stays enabled until the answer.

The row also shows while a desktop or a display settles. While the panel is open, it
reads the order again when that ends, when a workspace gets a new name, and when
the pointer enters the row, because macOS does not report a desktop that is added
elsewhere. If its display leaves, the row goes and its place stays empty until the
panel opens again, so nothing moves under the pointer. All of this ends when the
panel closes. The preset menu shows while the wheel is on and has two or more
presets, and its button shows the Layout Wheel mark. Neither takes space in a
panel that opens without it. The editor in Settings shows a sample of the row
that does nothing.

`CommandSection` groups the catalog for Settings → Menu Bar and Settings →
Shortcuts, and `CommandLists` supplies both lists and their search. Both pages use
the same titles as the commands themselves. Numbered desktops go up to the longest
row of desktops on this Mac; a stored higher number gets its own row. Only a window action has a default shortcut, so only
it shows Modified and Reset, and only it can be tried from its row.

Settings → Menu Bar owns the status items. `showMenuBarIcon` shows both items.
`showRepairMenuBarItem` shows the Repair Layout item beside the BetterTile item;
it defaults to true, including when the key is missing, and needs no schema
bump. Both items are created at launch with their autosave names, and the app
delegate changes only `isVisible`, so AppKit keeps each item's saved position.
Repair Layout stays in the menu panel either way. The icon style is a user
default, `BetterTileMenuBarIcon` (`classic`, `filled`, `outline`, `small`,
`framed`); a missing or unknown value means `classic`, so no migration runs.
`MenuBarIconImage` draws the template image for the status item and the
Settings tiles. The update mark is a second user default,
`BetterTileMenuBarUpdateMark` (`dot`, `arrow`, `arrowIcon`, `none`); a missing
or unknown value means `dot`, so no migration runs. The mark shows only while
an update is ready, and the accessibility description stays the same for every
mark. `dot` and `arrow` add a separate `MenuBarUpdateBadgeView` on the status
button, because a template image cannot keep a color: a 4 pt `systemBlue` dot,
or a 9 pt `systemBlue` circle with a white down arrow. Both badges sit at the
centre of the image's alignment rect plus a fixed offset: the dot top right, the
Arrow badge bottom right. The image clears a
circle under the badge: radius 3 under the dot, only for the drawn styles that
reach it, and radius 5.5 under the Arrow badge for every style (6.5 for Classic at
1x, where its off-grid edge fills a one-pixel gap). Classic's Arrow
image redraws the symbol at its own size and keeps the symbol's alignment
rect, so the button places it like the symbol. `arrowIcon` replaces the image
with `arrow.down.circle` on the 22 × 18 pt canvas and adds no badge. The
Arrow badge's frame grows to whole backing pixels and the badge draws at the
exact centre. At 1x the white arrow inside moves to the nearest pixel centre, at
most half a pixel, so its 1 pt stem fills one pixel column and stays sharp; the
circle stays on the cut. The badge places itself again when its backing scale changes,
for example when the menu bar moves to a display with another scale, and when
the button changes size. `MenuBarStatusPresentation` is the pure decision from
style, mark and update version. Debug builds show the selected mark only with the
`--diagnostic-menu-bar-update-dot` launch argument.

Schema 12 configurations gain a nested `layoutWheel.appearance` value with
`surfacePreset`, `surfaceStrengths`, and `size`. This additive change needs no
schema bump: missing fields migrate by presence. Reset Layout Wheel restores the triggers, size, style and built-in presets. Appearance-only
reset is described below; it preserves the legacy compatibility snapshot.
`groupOverrides` and `groupedInnerSlots` sit beside appearance. Missing group
overrides use the fixed Core definitions. Explicit Empty children stay in order;
an unknown child command is dropped individually on decode. Normalization caps
each group at six children and removes legacy Custom Zone commands. Fan geometry,
selection, rendering, and Settings all read the same resolved group contents.

`appearance.liquid` adds Style (Ice, Ember, Mist, Clear), independent
System/Light/Dark appearance, Look, Motion, Feel and Sub-menus without changing
schema 12. The stable style IDs are `ice`, `warm`, `frosted` (Mist) and `mono` (Clear).
Styles are defined by their highlights: blue, warm gold, soft white, and colorless
glass brightening. Mist supplies white to the shared tinted Gaussian cloud;
pale clouds use extra coverage and a neutral Light shade to stay visible on
white. Clear adds a faint neutral contour only when the shader's effective dark
flag is false; Dark retains its screen brighten. The contour also stays in the
opaque Light fallback. Ice, Mist and Clear share the standard non-highlight baseline;
Ember retains its bouncier feel.

The additive `liquid.styleRevision` is 2; the configuration schema remains 12.
A missing marker, an integer below 2, or a wrong marker type resets the selected
style's tuning once. Revisions **2 and higher** retain edits, including files
from a future build. This applies to all four presets, including Ice and Ember.
The reset restores these fields to the selected preset's defaults:

- Look: `highlightColour`, `names`, `actionTint`, and the retired `material`
  compatibility field (automatic). Glow policy is derived from the highlight;
  there is no separate saved glow field.
- Translucency: `light` and `dark`.
- Motion: `opening`, `closing`, `pointerLean`, and `leanAmount`.
- Feel: `tension`, `ringing`, `bulge`, `stretch`, `splash`, `magnetDamping`, and
  `dropletResponse`.
- Sub-menus: `arrangement` and `keepOpen`.

The selected preset, Appearance, Size, assignments, triggers, legacy
`surfacePreset`, and all three `surfaceStrengths` remain unchanged. Current
saves write revision 2, so later edits survive reload. A pre-marker build saving
again can cause one more reset; the next current save is stable.

A style-revision bump is an explicit tuning-reset migration, not a configuration
schema bump. The next preset-baseline change must deliberately advance both the
written marker and the reset threshold together (for example, to 3), state which
older tuning resets, and test the reset and subsequent edit/save cycle. Do not
reset merely because a file has a higher revision than this build understands.

The retired Material field remains decodable and encoded, is excluded from
Modified, and is ignored by presentation. A reset writes its automatic default.
Blur follows Appearance. Its approved opacity curve is unchanged through
translucency 0.85, then ramps to no blur at 1.0.
Missing liquid settings start fresh on the complete Ice baseline. Legacy Liquid
Glass maps to System, Light to Light and Dark to Dark. Old strengths do not seed
translucency or physics. Missing nested objects and fields use the selected
style's baseline. Unknown enum strings use their documented default. A malformed
liquid object falls back to Ice while preserving the legacy appearance snapshot.
The legacy appearance fields keep their strict type checks.

Core stores physical Feel values. Values clamp to their physical ranges on
mutation and decode; NaN uses the selected style's baseline and infinities clamp
to the range ends. Numeric normalization rounds to nine decimal places so a
slider round trip cannot mark an untouched preset Modified. Modified compares
all active extra settings with the complete selected preset; it excludes
Appearance, Size and the retired Material field. Selecting a Style or Reset to style defaults replaces every extra
setting while preserving Appearance, Size, assignments and triggers. Reset
appearance restores Ice, System and Medium only.

An explicit Appearance choice also writes the legacy `surfacePreset`: System
maps to Liquid Glass, Light to Light and Dark to Dark. Reset appearance selects
System for both renderers. All three `surfaceStrengths` remain unchanged. This
keeps the panel fallback aligned with the chosen Appearance.
Size edits still use `appearance.size`. A file without `liquid`, such as one
saved by an older build, starts on Ice and maps Appearance from the retained
legacy preset. Tests decode the legacy projection with frozen pre-change
decoders; they check the projection, not that an older build loads the file.

The App presents Fine-Tuning as a native sheet with Look, Motion, Feel and
Sub-menus tabs. Only the App maps the inverse Wobble length, Snap bounce and
Sub-menu speed sliders. `LayoutWheelLiquidDefaults` maps every saved setting to
the product renderer and embedded preview. System translucency follows the
same system-dark preference as the presenter. Ice blue is a shared fixed color;
only System accent uses the system accent. Highlight raw value `none` uses
an achromatic screen blend that preserves glass alpha. The approved selection cloud has a flat angular plateau with soft edges across
the slice dividers and a long inward fade whose peak is at the outer rim. It
slightly lights the glass beneath the accent. Travel still widens and reduces
its intensity. Clear retains its neutral contour in Light.

The preview replays on style changes and Play. Ordinary edits update the look
and semantic content in place. Feel changes apply on Play or the next open;
the sheet says "Play to feel the change." Size changes reopen with Reduce Motion
for a settled resize. Preparation and late-open failures both install the panel
fallback and switch pointer selection to its matching metrics. Neither preview
can dispatch a window action. Closing Settings stops the embedded renderer.

Style pictures use the existing Metal shader, icon images and sprite layout on
an owned offscreen texture. Settings caches at most eight images, keyed by style
and theme, and clears them on size changes or window close. No panel, display
link, retained drawable pool or DEBUG-only API is used. Each picture is rendered
at no more than 256 px and keeps its logical size. A full-size picture is 589,
736 or 884 px for Small, Medium or Large; the cap keeps eight cached pictures to
about 2 MB instead of up to 25 MB. The 72 pt cards therefore look slightly
smoother than the previous downscaled full-size render. This visible difference
was accepted on 2026-11-09. If rendering fails, the
approximation remains, with the same style description. Legacy Strength is encoded for compatibility but
is not read by either wheel; the panel fallback uses 0.30.

The surface is independent of the content style, Settings appearance, and shared
`OverlayAppearance`. Liquid Glass defaults to strength 0.30; Light and Dark each
default to 0.55. Switching presets retains all three strengths. Construction,
decoding, and writes clamp finite strengths to 0...1 and round to 5-percent
steps, with midpoint ties rounding up. Nonfinite values and missing strengths
use the preset's default. Unknown surface names select Liquid Glass; unknown
size names select Medium. Unknown names and strength keys are dropped on the
next save. Older builds are not guaranteed to load a file saved by this
build. For example, older decoders reject a Custom slot assigned a Mode or
Choose Layout command. The legacy fields that remain encoded serve the panel
fallback; they are not a downgrade guarantee. Invalid JSON types still fail
loading, so the existing save protection applies.

`LayoutWheelSize` stores Small, Medium, or Large, with scales 0.8, 1.0, and 1.2.
A missing appearance uses default surfaces and strengths. A missing size
migrates from the nearest legacy scale, with midpoint ties going to the larger
size. The compatibility `scale` remains encoded at its original value so the
panel fallback and its Settings preview do not change on migration. The liquid
wheel draws, places and hit-tests at the selected size's exact scale. It backs
`appearance.size` in memory, keeping both values consistent without two stored
sizes. An explicit conflicting size wins on decode. A legacy scale that maps
to a known explicit size is retained, including on later saves. An unknown size
always selects Medium's exact scale.

New Settings UI must write `layoutWheel.appearance.size`, never a continuous
scale. A size write sets the compatibility scale to the preset's exact value.
When the panel fallback also reads the size, remove the compatibility property, its continuous
backing value, and its 0.8...1.3 normalization; store size directly and retain
legacy scale decoding for older files. If an old-renderer compatibility key is
still needed on save, encode `size.scale` for that key.

The liquid renderer reads `layoutWheel.appearance.size.scale` and
`layoutWheel.appearance.liquid`. The panel fallback reads the compatibility scale and the selected preset's
strength. Light and Dark select fixed ink and plate appearances; Liquid Glass
follows the system appearance in the runtime panel. Its injectable
system display options continue to select opaque fallbacks for Reduce
Transparency and Increase Contrast, as does the shared glass-off switch.
These overrides never rewrite the saved preset or strengths.

`layoutWheel.triggers` groups keyboard enablement, keyboard kind, ordinary
modifier chord, and the mutually exclusive mouse choice. Missing nested triggers
migrate the old fields. An unknown keyboard kind disables keyboard activation.
Ordinary chords still require at least two modifiers.
Right Control is a distinct kind, never a single-modifier chord. Encoding keeps
valid legacy fields: Right Control projects to keyboard disabled, and Option +
Middle click projects to mouse disabled. An older build that loads the file
therefore cannot reserve a broader gesture. Reset triggers assigns one default value. The macOS controller
retains a scalar input snapshot with virtual key code, aggregate modifiers and raw
side bits. Right Control has a distinct session trigger. It requires a fresh right
key-down, the right-side bit, no left Control or other ordinary modifier, and a
matching current snapshot at the hold deadline. Ambiguous identity or a missed
release cancels. It remains hidden in Settings until real keyboard and Jump
validation. All keyboard monitoring restarts require a neutral state before a
new hold when current state is available. A left or right mouse-down cancels a
pending or open Right Control hold through observation-only AppKit monitors. A disabled idle middle-click tap is re-enabled;
continuity loss during a reserved gesture ends its reservation and discards
callbacks from the retired generation.

Layout Wheel Settings uses expanded editing geometry with one fan by default,
an All fans switch, and a command inspector beside the wheel. The inspector can
assign Empty, reorder, add, remove, and reset children without dispatching a
command. A separate preview view uses the current renderer and Core fan policy.
It owns temporary selection and dwell state and has no window-mutation callback.
Appearance resets assign defaults directly, including a migrated legacy size;
they do not depend on equality with a legacy continuous scale.

The Edit wheel draws the wheel body with `LayoutWheelEditorBody`
(BetterTileMacOS), not a second live Metal view. The product renderer draws one
neutral, label-free still, with no selection highlight and no material
stand-in, straight into an IOSurface; Grouped adds one fan droplet surface. The
page shows each surface as layer contents over its own masked within-window
blur, so the pixels exist once. SwiftUI overlays draw the glyphs, selection,
hover, chevrons and fan children. The cache key holds the style, level count,
appearance, Reduce Transparency (opaque body), tint and blur translucency (zero when opaque),
highlight colour, and pixel density in quarter steps. Size is not in the key:
the editor always renders Medium and scales it. One picture is kept; a new key
drops the old picture first. A tint-only change keeps the old picture on screen
until the new one renders. The cache frees the picture, and the page clears
its layer contents, when the Settings window closes or the page disappears, and
renders again on return.

## Saved Layouts

`SavedLayoutDocument` in Core describes one desktop on one display. Its
versioned JSON stores app bundle IDs, slot IDs, relative rectangles, split
ratios, Tabbed membership and selection, and deliberate floats. It stores no
window titles, document paths, runtime window IDs, or native desktop identity.
It is separate from application configuration and does not change its schema.

`SavedLayoutValidator` serves both canvas editor changes and file imports.
It reports plain-English errors with JSON paths. `SavedLayoutDraft` retains the
submitted bytes and replaces its last-known-good document only after successful
validation. Unsupported versions are rejected before the body is decoded.
These types perform no disk I/O and cannot overwrite an invalid source file.

`SavedLayoutCapture` converts runtime input into a document. The planner assigns
eligible open windows using ordered app and App Group preferences, then fills
free panes and handles extras according to the mode. It returns a plan without
mutating windows. The app layer owns the local files, editor and group store.
Only Apply and Undo arrange windows through the coordinator. Capture and Update
read the current desktop. If Focus mode is on, they first end it, so its
minimized windows come back. Update keeps the file that the user confirmed: a
layout that the user opens meanwhile is not touched, and an edit made meanwhile
stays open as an unsaved change. See [SAVED_LAYOUTS.md](SAVED_LAYOUTS.md) for the
format and assignment policy.

### Display sets and display triggers

A display trigger binds a Saved Layout file to one display in an exact display
set.

- **Core.** `DisplayFingerprint` (UUID, vendor, model, serial, built-in flag,
  name, frame) and `DisplaySetMatcher` are pure. The matcher returns `.exact`,
  `.uncertain` (serial-less same-model displays paired by left-to-right order), or
  `.none`, plus the stored-to-live index pairs. `DisplayTriggerDocument`
  encodes and decodes `Display Triggers.json`, checks bounds, and keeps unknown
  keys. It does no disk I/O.
- **MacOS.** `DisplayFingerprintReader` reads identity from public CoreGraphics
  and AppKit calls (`CGDisplayCreateUUIDFromDisplayID`, vendor, model, serial,
  built-in, mirror state, bounds, `NSScreen.localizedName`). It skips a display
  that mirrors another. It never touches a window.
- **App.** `DisplayTriggerStore` owns the file next to the Saved Layouts folder:
  a bounded read, a coordinated atomic write, and a byte comparison against the
  last read before every write. An unreadable file is reported and kept, and
  saving stays blocked. `DisplayTriggerCard` in Saved Layouts settings binds the
  open layout, stores the two switches, and starts Apply on the target display
  through the page's `SavedLayoutApplySession`. It reuses the Saved Layouts Apply
  path unchanged.

The card refreshes on `NSApplication.didChangeScreenParametersNotification`.
`BetterTileModel.displayTriggerStore` is the one store that Settings and the
automatic Apply share. The Saved Layouts page reads the file again each time it
appears.

### Automatic Apply

- **Core.** `DisplayTriggerReducer` is pure: events (`displaysChanged`, `wake`,
  `locked`, `unlocked`, `lockExpired`, `settled`, `interactionEnded`, `userInput`,
  `applyFinished`) in, actions (`settle`, `apply`, `cancel`, `suspendApply`) out.
  A lock cancels a started Apply while keeping an unused pending attempt for
  fresh settling after unlock. It remembers the last known display set
  (the sorted UUIDs), so the same set again starts no wait, a repeated change
  restarts one wait, and an attempt is used up when it is handed out. Only
  exact matches of enabled bindings become fires; uncertain matches become
  offers. `DisplaySettleDetector` is the pure quiet-window check.
- **App.** `DisplayTriggerRuntime` owns the waiting. The model calls it after the
  existing `DisplayRefreshDebouncer` and from the wake notifications. There is
  no repeating timer or poll outside pending work. During settling it reads
  window frames every 150 ms; an interaction hold checks again every 250 ms.
  While a wait or an Apply is pending (and only then) it
  holds a temporary AppKit mouse-down and key-down monitor that reads the event
  kind and nothing else. It calls the applier, so every window write still goes through
  `WindowCoordinator` and the same transaction and Undo as a manual Apply. The
  applier keeps one Undo step for each display. The runtime tracks this user's
  session activity separately from the lock wait, so another session's app
  activation or an expired wait cannot release an inactive session. Session
  availability travels with an automatic transaction through forward-write and
  recovery validation. A hold cancels the owned Apply task and applier operation;
  the completed result remains available without a pill while the session is held.
  The applier retains at most one deferred changed result per display. Session
  return, lock release and Apply completion can drain it once the session is
  available, including when return precedes the runtime's completion callback.
  Repeated notifications do not replay it. No changed frames means no deferred
  pill; stopping clears deferred results. After an incomplete
  recovery the result names Undo, which is offered only while that run's
  checkpoint is valid.
- **Pills.** An automatic Apply shows one `ResultPillController` for each display.
  The runtime keeps the newest result for each layout file for the Last run row.
  It releases a result when a readable library listing no longer contains the
  file and no trigger names it. An unreadable or missing library folder
  releases nothing.
  An automatic Apply with nothing to place shows no pill.


`SavedLayoutPositions` owns optional `Saved Layout Positions.cache` in the library
folder. Its non-JSON extension keeps the library listing from showing this cache.
It contains only normalized post-commit frames keyed by file name and slot ID;
The cache is separate from layout files and configuration schema 12. Reads are bounded to 256 KiB and validate
version, paths, slots and geometry. Missing or invalid hints fall back to saved
rectangles without blocking Apply. Coordinated writes prune missing files and
evict older library entries to remain within 256 layouts and the byte bound.
Delete removes an entry; Update retains only unchanged slot-ID/app pairs. Export does not copy the cache. File-owned candidate contexts prevent a delayed choice from writing
another file's hints. The run's Undo checkpoint retains previous hints in memory;
a successful Undo restores them only if its recorded hints are still current.
Neither rollback nor failed Undo records a frame as successfully placed.

Saved Layouts preview inventory revisions follow window creation, destruction,
minimization, restoration and focus, application topology changes, and completed
desktop stabilization and display reconfiguration. Reconciliation compares each
eligible window's display and cached Space membership. Move/resize bursts that
only change frames on the same display and desktop do not invalidate the preview.
A changed display or desktop does invalidate it. The page coalesces inventory
bursts; Apply always reads a fresh inventory.

### Saved Layouts Apply and Undo

Apply plans against eligible open windows on the target display's current
desktop. A user-started Apply first brings the windows that its panes miss; see
[Desktop Workspaces](#desktop-workspaces). It may also reuse an unreserved
preference-matching window from another visible display when it is outside that
display's Adaptive and Tabbed panes. Automatic Apply stays on the target display
and does not open apps or request windows. The coordinator revalidates participants and owns window
mutations. Escape cancels through the final input checkpoint, including input
queued during frame writes. Once final validation and session commit begin,
a later Escape does not cancel that Apply. Synchronous AX batches can occupy
the main actor, so Apply waits for an AppKit input turn before final validation
and session commit. At the next before-waiting phase, a one-shot main-run-loop
observer dispatches pending application events in queue order through AppKit's
normal monitors and responders. The batch is capped at 256 events; a one-second
injected-clock deadline bounds the wait. Other queued commands can also run;
final validation checks coordinator mutation generations as well as the desktop
owner before committing the proposed session.
Cancellation or a failed input checkpoint restores the baseline through the
existing owner-guarded recovery path. Changed ownership still stops restoration.
The key monitors are installed before App Group loading and inventory, and stay
installed through this checkpoint.

One window does not stop an Apply. `SavedLayoutPlanner` returns the windows that
do not fit in `oversized`. It keeps the smallest windows in the panes and places
the others as floats, clamped into the work area. `SavedLayoutApplier` makes up
to three tries, with a 150 ms pause on the model's clock. A try that shows a new
minimum size allows one more, for at most six. Before each try it
waits up to three seconds for stabilization and display readiness. Each try is
one complete coordinator transaction: it commits, or it restores the frames
before the next try. The next plan uses what the failed try showed. A size that
an app kept becomes its minimum. A window that did not move is planned as left
in place; a window whose write failed gets a second try first. Once a try shows no
new size, the next one accepts a kept size at the pane's origin
(`acceptsKeptSizes`). The last try always does. In Manual, an app that stays larger
than its place moves inside the work area in the same transaction. In Tabbed, a tab
that stays larger than its pane does the same. If the app refuses that move, the
other windows keep their places.

For Manual windows and Adaptive floats, Apply and Restore check the destination
display and position before committing the session. An app can
ignore a move even when the write succeeds. A window that keeps its own size
counts if it reaches its position or the position that fits inside the work
area at that size. If a window stays behind, Apply leaves it out of the next
plan. Restore retries the desktop. If the batch fails again, Restore
checks the windows individually. It checks eligibility and Per-App Rules
before each move. It leaves out a window that still refuses to move and
names its app in the result. The coordinator checks Tabbed windows separately.

If Escape interrupts placement, recovery checks the positions and
sizes the apps accepted. A terminal can resize in steps in Manual,
Adaptive or Tabbed. If an Adaptive window already fits its pane,
Apply protects its original frame from the start. A retry can leave a
window in place while its app still owes a reply to a different frame
request. Apply compares a change against that request. It can correct
an exact reply, a split reply or a size rounded to one step. A different
move stops Apply. The command drops the requests when it ends.

For a pane that needs a move, Adaptive keeps the first validated size until the
coordinator confirms the requested frame or sees the same accepted
size after a retry. A later move or resize while another pane waits
stops Apply. A retry or Escape leaves the new frame alone. An app
that adjusts its size after confirmation can also stop Apply because
the adjustment can look like a user edit.

Tabbed checks each window between writes. It keeps the first frame at the pane and
the corresponding write generation for rollback. A larger window can
shift left or up to stay on the display. Apply checks that it still
spans the pane along each shifted axis and uses the settled size to
make room on the next try. A background tab
can accept a different size from the selected tab in the same pane.
Its frame helps with recovery but does not decide whether the pane fits.

macOS can report a window's size and position separately. Manual windows
and floating windows can still show their old frame or just one part of
the requested frame. Before treating that as a refusal or moving an
oversized window back onto the display, Apply checks again. It allows
up to three 50 ms intervals for the group. A window already at its
requested frame needs no wait. The same check covers Undo. Adaptive
panes use their existing settlement check.

During the check for Manual windows and floats, an app can round its
width or height to a resize step. The size change must stay within one
step of both the request and the last reply. After a click, Apply can
continue if the frames stay the same or the outstanding move reaches
its exact destination. If BetterTile sees a pointer press and a different
move or resize, it stops.

Escape can arrive between reads. The last verified frame identifies
which placements were still in progress. Recovery can then recognize
the other half of the reply even if the first half arrived after the
last read. A resize of an already placed window still stops recovery.
BetterTile checks the returned frames before it decides whether the
attempt still needs Undo. A pointer press can block a write. It does
not prevent the final read of a return that BetterTile already sent.

If a selected tab rounds up past its pane, Apply can try a smaller size.
Before that second pass, it checks that the windows still match the
first pass. If the coordinator rolls back just the second pass, Apply
also restores the first pass to the original positions. Both checks
use each window's ID. A new owner, a later write or a physical move
can prevent the retry or rollback. For a selected tab or floating
window, the coordinator can also confirm a second size within one
resize step of the request, or a shift to fit the display. Apply uses
that evidence only if it saw no pointer press during the pass.

When Escape interrupts Tabbed placement, a tab may still show its
original frame. If the coordinator already sent a change and the tab
has not answered, it sends the original frame again. That write
supersedes the pending change. The check includes background tabs.
They can use the rest of the recovery time, but a missing reply from
a background tab does not fail the group.

Each write during rollback changes the window's generation too.
`WindowCoordinator` reports that generation to Apply. While the app
returns a window, its position and size can match different frames from
the same operation. Apply can recognize that intermediate frame and
continue restoring the other windows. It must still own the writes
and have seen no pointer press. A newer write stops recovery. After a
late cancellation, the last check only reads the frames. It does not
send another move.

If a display change delays recovery, Apply checks the original windows
again when the display settles. A complete rollback removes that
attempt's Undo and keeps the earlier Apply's Undo when it is still valid.
Partial recovery retains the checkpoint for windows still out of place
as long as BetterTile can identify them. If an ID now belongs to a
different window, Apply stops retrying, withdraws the affected Undo
and reports the change. Matching frames cannot prove identity. An
earlier checkpoint that uses other windows can remain valid.

All tries of one Apply share an Undo checkpoint. It holds the frames
from before the first try. After a failed placement, Undo keeps only the
frames of windows that Apply asked to move in any try. A user can move
a window that already fit its pane, and Undo leaves that move alone.
Tabbed placement, a return to Tabbed and a display change can affect
all the windows, so their checkpoints keep all the frames. When the
requested windows are back and the sessions have recovered, Undo keeps
the previous Apply's checkpoint.

The result for the layout and each pane includes moves from all tries
of the current Apply. A direct move between displays keeps the original
desktop and its session even if only the first try moved that window.
Undo can then visit the source desktop after a switch. A change to the
original layout session invalidates that Undo.

When a window leaves an Adaptive desktop, Adaptive can forget that it
floated or that it already had its initial position as the only window.
Undo keeps the original session for that display. It restores only the
returning window's state in the same session. It preserves the distinction
between a window the user floated and one that did not fit. A routine
check of that display waits while Apply commits or Undo runs.

An app can return a window after Undo or a cancelled Apply has ended.
While that Undo remains valid, Adaptive can recognize the returning
window once. It checks the process, window binding, session, desktop
membership and original position. The size can still be the last size
seen at the end of the attempt if the app sets the position first.
Once Adaptive processes that window, a later arrival counts as new.
This check adds no wait to Apply or Undo.

A first Undo can return a window to another display while an app
ignores a different move. The next Undo skips the returned window
only if it matches the original process, display, desktop and frame.
The original desktop must be showing and the window must belong to
that desktop alone. Each write still checks the returned window's
identity and desktop and both layout sessions. The final check reads
all the original frames, including those this try did not write.
If the window was replaced, the checkpoint expires. If its frame
changed before the retry, BetterTile names the app and leaves it alone.

A pointer drag, a newer user action on that display, Escape, a cancelled
task, or another desktop ends the tries. Automatic Apply does not try again when
a window could not be restored. A reviewed Restore gets one try without a retry delay,
and its windows, panes, frames and generation must still match the review.
A session whose automatic writes are suspended accepts an Apply. The commit
resumes the writes. A committed Tabbed layout counts as an entry that is done, so an
app that refuses its pane on a later visit cannot turn the desktop back to Manual.

Undo restores the previous session and frames when safe. A window that stood mostly past the edge of the display goes back there while its title bar shows: `WindowCoordinator` checks the `earlierFrames` of the run as it checks its own history. A followed layout keeps its pane preferences in the runtime session and gives matching new
windows priority for empty panes. Following is not persisted.

### Saved Layouts outside Settings

`SavedLayoutActionStore` owns optional, bounded `Layout Actions.json` beside the
display triggers, keyed by library filename. `SavedLayoutActions` uses public
Dispatch directory sources and one recursive FSEvents stream while its runtime
catalog is active, including with Settings closed. The watch set contains at most
two directory sources and one stream, independent of library size. Individual
layout files hold no watch descriptors. The stream covers in-place JSON edits,
including files whose modification dates are preserved; directory roots cover
renames, additions, removals and folder recreation. While the configured parent
is missing, only the surviving directory roots are watched. Creating an
intermediate parent reattaches observation closer to the library. The stream
starts at current events and filters unrelated sibling paths. Dropped events or
root changes force a coalesced rescan and stream reattachment.
File events reset a 150 ms trailing wait on the injected clock. Changed files
that do not decode are retried every 50 ms, up to 500 ms after the last event,
before publishing the catalog. A continuous event stream forces a check within
one second of its first event, including incomplete writes; the next event then
starts a new burst. Stop clears that burst deadline. An idle catalog has no
queued wait. Duplicate notifications with unchanged metadata do not decode the
library again. File identity and change timestamps detect replacements and
same-size in-place edits even when modification dates are kept. Attribute-only
changes can also trigger a decode. An ancestor event
only scans the library if the library, parent or actions-file identity changed.
A failed event stream leaves directory additions/removals observed and reports
partial coverage. Reload retries the stream or a failed directory watch. No
periodic timer or fallback poll runs. Stop, shutdown, destruction and root
replacement release the corresponding sources, descriptors and stream context.
A missing library folder keeps its local action settings until a readable
directory confirms removed files.

The model validates shortcut conflicts against all window actions, the wheel
trigger and other layouts before either Settings page can commit a conflicting
edit. It also checks the Window Switcher and command shortcuts. The one Carbon
monitor uses named IDs after the
fixed window-action IDs; retired named IDs are not reused. Failed registrations
are reported, and externally introduced conflicts disable both actions.

Panel, wheel and shortcut dispatch resolve the file again and call the existing
`SavedLayoutApplier.start` with an explicit display. The model's action resolver
can require session provenance: only managed focus observation and explicit
BetterTile actions record it through `rememberUserActionDisplay`. Reconciliation
and initialization never grant it; disconnect clears it. Settings uses its
existing picker rule. Its Apply session can adopt an outside run and retain Undo. All new target reads happen on events or clicks.

The wheel's catalog is transient `LayoutWheelConfiguration` state excluded from
encoding. It changes Choose Layout's child contents, retaining eight groups and
the existing geometry/renderer/shaders. Category hover changes navigation state;
category release commits nothing. More release opens a native chooser through a
separate navigation callback. Hover checks cached library data and captured target/session provenance, without
an Accessibility read; release resolves focus again and enters the existing applier.

The menu bar panel draws each layout with `SavedLayoutMenuThumbnail`,
a 56×42 pt picture in a 56 pt row. It fills each pane and draws its icon in pane
order, so a later window or float covers the icons
below it. Each pane shows the icon of its first preference at 70% of the pane's
shorter side, from 8 to 20 pt; a pane too small for 8 pt shows no icon.
`SavedLayoutMenuIconCache` holds only the icons that the pictures draw, as 16, 20,
32 and 40 px bitmaps. It is a least-recently-used cache of at most 64 icons. Its
key is the app's bundle URL, the bundle's modification date and the light or dark
appearance. Each time a picture is built, it asks LaunchServices for the URL again,
so a replaced app bundle gets a new icon, and an uninstalled app gets none and
leaves no entry. Settings pictures
fetch icons without this cache and are unchanged.

## Security

Accessibility is required to manage windows. Window Previews and Glide share
the optional Screen Recording grant. BetterTile does not inject code or
disable SIP. Prefer public Apple APIs. A private API integration requires the
design review, approval, fallback, testing and disclosure defined in
[SECURITY.md](../SECURITY.md).


## Desktop Workspaces

The app delegate owns one `WorkspaceRuntime`. It loads saved bindings
before the model creates the first layout session. The menu, switcher
and Dock panels share those bindings. An unnamed desktop follows its
current number. A custom name stays with the live workspace. An optional
starting mode overrides the app default for a new session on this desktop.
Saving a default leaves an existing session intact. Use Now runs the normal
mode transition. An optional link refers to a reusable Saved Layout.
The link and the saved setup each have their own mode. Applying a layout
or restoring positions requires a verified current desktop. Visiting a
desktop never applies a layout.

**Save Current Setup** and **Restore Setup** do every step themselves. One
window, app or desktop that does not work out is left out, and the others go on.
The result names it in one short note. `WorkspaceTour` holds what both share, and
an Apply that the user starts uses it too:

- It goes to a desktop, reads the windows there and returns to the starting
  desktops.
- If the user clicks or types, it waits until the input ends and goes on from
  the desktop that shows then. Restore puts back the windows of one desktop in up
  to three rounds with four tries each. After 120 pauses of 350 ms without a quiet moment
  the command stops and says that the Mac stayed in use. A quiet moment starts the
  count again. Before the first desktop, `settleForSetup` ends Focus mode, leaves a
  full-screen app and frees the keyboard. It looks up to 90 times, 350 ms apart.
  An Apply keeps the desktop where the user started it through all of this and goes
  back to it. Save and Restore begin on the desktop that shows after it. The keys of a visit that macOS ignored are not the user's. A visit
  that the user stopped is no failure of the desktop. The pauses after an
  interrupted visit do not count as evidence that the user is still active.
- `WindowCoordinator.workspaceInput` distinguishes quiet input, an isolated
  hardware modifier that has stayed down for over a second, and other input.
  Only quiet input permits travel. Save can read windows in place with the
  modifier down when their desktops are known. A required visit waits up to
  16 pauses of 350 ms for the modifier to clear. Further visits share that
  wait until the key is released. Secure Input, a held mouse button or
  fresh keyboard, click or scroll activity still blocks the read.
- After four interrupted visits to the same desktop in Focus mode without
  new input, Save leaves that desktop in Focus mode. `WorkspaceSetupCapture`
  skips both remote and local reads of that desktop. This preserves its saved
  windows, including the ones that Focus mode minimized. Save names the
  skipped desktop and continues with the others.
- A password field can have the keyboard as soon as its desktop shows, and
  BetterTile presses no shortcut while Secure Input is on. After two seconds
  without input `takeKeyboardFromPasswordField(waitingSince:)` makes BetterTile the
  active app, so that the field lets go. If the user typed or clicked during this
  wait, it takes ten seconds without input. It
  leaves the prompts of macOS and of menu bar apps alone. The app needs a key window
  on this desktop: otherwise macOS can go to a desktop where BetterTile has a window.
  If the desktop of such a field shows at the end, its app becomes active again.
- If an app opens in full screen, or the user goes to one, it first presses the
  shortcut for the previous desktop until an ordinary desktop shows.
- It stops at once when the user presses Escape or chooses **Cancel**, when the
  saved file changes, or when a display is connected or disconnected. A changed
  work area is no reason to stop. Then it goes back to the starting desktops,
  unless the user already does something else or something else replaced the saved
  file.
- It keeps one progress notice on the display until the command ends. The results
  of the single steps stay silent. Save and Restore use `SetupProgressView`
  through the Result pill controller independently of the pill preference.
  An app launch or a desktop switch can
  show the notice immediately and cancel its delayed appearance. A question
  hides the notice until the user answers. The desktop marker indicates the
  position on the current display. It does not assume that earlier desktops succeeded.
  The panel never requests focus. Updates keep the
  same rotating arrows. Only the matching command's full success can change
  them into a checkmark. A later command cancels the old dismissal. Apply
  and Undo keep their existing notices.
- Save supplies bundle identifiers from the observed windows and then the
  draft. Restore supplies the saved apps for this desktop and can indicate
  the app it is opening or moving. The notice shows each app once.
  `SetupApplicationStrip` resolves up to seven icons per row on a background
  executor. It can retain the preceding row on the same display. A change
  of command, display or input state clears the rows. The desktop map tells
  the controller whether a trip is possible. An ordinary AppKit panel
  slides with the desktop. On macOS 26 and 27,
  [WindowCoordinator](../Sources/BetterTileMacOS/SetupPanelSession.swift)
  can attach one new panel to a temporary layer for Save or Restore.
  `SetupPanelSession` owns the panel and the layer until dismissal. It
  checks membership before reuse and after a move. The
  [disclosure](SECURITY_DISCLOSURES.md#save-and-restore-progress-panel)
  lists the limits and off switches. A failed Escape listener or secure
  input prevents the cover. The Workspaces page still offers Cancel.
- If attachment fails, the ordinary panel shows a smaller card for the
  trip and the result. A click, an input wait, a two-second wait for a
  new app window or eight seconds of unchanged progress on the layer
  retires the cover. The same view moves to the ordinary panel. Progress
  continues without another attempt to cover the desktop. Escape, sleep
  and session interruption hide the panel immediately. Success turns the
  arrows into a checkmark. An incomplete result shows missed apps and
  Details on a smaller card. A quick command can skip straight to the card.
- Workspaces reads the selected desktop's summary from the saved setup.
  The linked Saved Layout has its own **Preview…** action. It shares the
  Desktop Bar's Apply confirmation and plan checks. A changed link or
  desktop invalidates that choice. Direct Apply stays a separate command.
- It tries a desktop twice. Save and Restore try the desktops that did not show
  once more at the end. After that the desktop is out of reach. The way back to the
  starting desktop gets more tries. If it stays out of reach, the result is a warning.

**Save Current Setup** stages one snapshot for all connected displays.
`WorkspaceSetupMap` requires unique display UUIDs and complete, distinct
desktop orders. `WorkspaceSetupCapture` reads each desktop, from a distance if
the evidence is complete, otherwise with a visit. A visit ends after two equal
looks. Without them, that desktop counts as one whose windows keep
changing. If a window moves between desktops, Save checks both again.
After three rounds it keeps the earlier save for each desktop where
the last check shows a new arrival, a departure or a closed window.
It also keeps the previous save if a captured window is now in the Dock,
hidden, full screen or excluded by a Per-App Rule. Missing desktop
information alone does not prove that a window moved.

A desktop that was read from a distance is read once more at the end, after a visit or a
pause. If its windows,
their places or its mode are different by then, Save goes round again. Two points are no
difference, because some apps correct their frame between two looks. A desktop that
keeps changing keeps its earlier save.

A desktop keeps its earlier save if BetterTile cannot reach it, if its windows
keep changing, or if an app has fewer windows there than in the earlier save and
did not answer or has an open window whose desktop macOS does not tell. Save visits
such a desktop before it decides. An app that hangs can therefore not remove saved windows. The
desktops that an earlier version saved one by one become a part of the setup at the
first save, also when that save cannot read them. A close or a move
that settles in time does not prevent a new save. Save skips apps
that were already hidden. If a captured window drops out of the list,
Save checks twice before it treats the app as hidden. When the window
is listed, its own visibility counts. If a visible copy of the app did
not answer and windows are missing, Save keeps the earlier record
even when another copy of the app is hidden.
A Per-App Rule that excludes the app still takes precedence, even if
macOS did not report the desktop of one of its windows. If macOS
reports no desktop for any window, Save changes nothing.

Two kinds of window do not count, because nobody can see or reach them.
`UnreachableWindows` holds the rule:

- WindowServer places the window on no desktop, and its app does not report
  it. The app never showed the window, or it is a tab behind another tab.
  Minimized and hidden windows keep their desktop.
- The user closed the window, but its app keeps it. From another desktop it
  looks like an open window. BetterTile can tell only while that desktop shows:
  the window is off screen, and the app reports its windows without it. An app
  can leave out an open window for a moment, so two settled sweeps have to
  agree. A sweep with any other answer starts the count again. BetterTile keeps
  the result in memory until the window opens again, moves or goes away.

An unknown answer never leaves a window out. Every settled refresh checks the
known windows of the desktops that show. If the app reports the window as
destroyed, BetterTile no longer knows it, and only the next visit gives the
answer. A window that looked closed without a settled second read leaves
nothing out. It only makes Save visit the desktop before it takes the window.
Save also visits a desktop with a known window that no app returned.

Restore can meet such a window too. Before it opens a new window of an app, it
looks once at each desktop where a window of that app did not answer. An app
whose windows are all closed can reopen, although it still keeps one.

Save and Restore include every window of an Adaptive or Tabbed desktop, also
one without a pane:

- A floating window comes back at its saved place. `automaticFloats` in the file names the
  windows that had no room in a pane. They stay automatic, so they get a pane when there is
  room. A float of the user stays one. A save of an earlier version has no such field. In
  Adaptive, a float without room in the panes then counts as automatic, but not one that the
  user floated in this session. In Tabbed, only a window that BetterTile had floated itself
  before Restore does.
- Adaptive never puts a window with a fixed size in a pane. Save treats it as
  floating. If the window of a saved pane has a fixed size when it opens again,
  Restore leaves it out of the panes and names its app.
- A window over an edge of the display comes inside with its size, because the
  file has no place outside the display.
- Adaptive has no pane for a window that is alone. Save keeps its place with one
  empty pane. Restore puts it back without panes, so the next window still
  makes them. If it shares its desktop with a new window by then, Adaptive has given both
  a pane, and Restore moves neither. An app can keep a size of its own there, so Restore
  compares only the corners.
- An app can need more room than at the save, or the display can be smaller. The planner
  keeps as many saved windows in panes as fit, and Restore plans the desktop again without the
  others. An app can show its limit only when it is placed, and then its neighbour can. Restore
  plans again for each window that shows a new one, up to four tries, and each plan decides anew
  which windows get no pane. Those float where they are, and they count as automatic floats, so
  they get a pane when there is room. At the end, each window without its place
  moves inside the display. If it is larger than the display, it gets as small as its app allows.
  A window that is less than 24 points
  too large stays, as for an app that resizes in steps.
- Tabs come back in their saved order, with the saved one in front. Windows that
  were not saved follow them in the order that they have, in the pane that has most of its
  saved tabs from theirs, or at the same place if none of those is open. A window that
  comes out of the Dock on its way to another desktop is in front for a moment, so Restore
  visits a Tabbed desktop that was done again. An app that just opened has
  the keyboard, and Tabbed would show its tab. So Restore, Apply and Undo Apply give
  the focus to the planned tab of that pane. A layout that a connected display starts
  never moves the focus.
- The last Tabbed state of an Adaptive desktop is only a memory of its tabs. When
  one of its windows closes, only the Adaptive reducer changes the panes, so no
  empty pane stays behind.
- A desktop that has not shown since BetterTile started has no session. If its
  starting mode is not Manual, Save visits it, so that the save has its mode.

Save, Restore and Apply end Focus mode first, because its peers are minimized. If the large
window is gone or the desktop changed its mode, Focus mode has nothing to return to. Its peers
come back, and its record ends. A drag, a double click on a title bar and Fill start Focus mode without
a record of the layout before, so the excluded windows of a session count too.

After a display change, a retired session can still own windows in the Dock. The desktop of
its remaining windows tells BetterTile where to end Focus mode. A visit can restore the session
under a new desktop number. If macOS merged the windows into an existing desktop instead,
only the list of minimized peers goes to that desktop. A restored window leaves the list even
when its desktop does not show. On quit BetterTile asks macOS to restore the peers before
it loses their identities.

Apply ends Focus mode on its own desktop, including when the Desktop Bar or Settings names that
desktop. Focus mode stays on for the other desktops, unless a window for a pane comes from
there. If no window left such a desktop, Focus mode starts there again, also when Escape or
an error ends the Apply. Save Current Setup, Restore Setup and an Apply that the
user chose give a desktop three tries of up to seven seconds each. Four stopped
visits to that desktop also end the attempts. An Apply that needs it stops.
Save and Restore name the skipped desktop and keep its saved record. Restore
reserves its windows in `WindowGathering`, leaves hidden apps hidden and avoids
opening replacements. If one of those windows moves to a different desktop,
Restore skips the layout there as well. If the skipped desktop no longer
belongs to the verified map, the command stops.

An automatic Apply and Save Current Layout end
Focus mode on their desktop without a visit and wait up to 1.9 seconds. A peer that stays
minimized is not in the save, and a note names its app. Adaptive waits for its peers before it
arranges them. In Manual and Tabbed no layout waits, so `awaitFocusPeers` does it for the
command, up to 1.9 seconds.

After a visit, Save and Restore wait up to five seconds for Adaptive to arrange the windows.
An app can refuse its pane again and again, so each desktop gets one such wait.

With verified membership, an incomplete supplemental read retains the
reserved identity and desktop only. It supplies no picker card or
picture. Save visits that desktop. Save does not leave a starting desktop that
has no way back: neither a window to return to nor a desktop shortcut. The other
desktops of that display then keep their earlier save.
An empty desktop keeps its mode without a layout document. A visible
desktop keeps the mode it used when Save started. For an inactive desktop
without a session, Save uses the default from the same edit. If no window is
open on any desktop but an earlier save has windows, Save asks before it
replaces them.

After placing windows, Restore checks the saved empty desktops against
the latest list of regular desktops on each display. A desktop can
disappear during a visit. Restore must not create a session for it
or count it as restored. A confirmed window leaves the desktop and its
mode alone. If the window list is incomplete, Restore can still recognize
the saved mode in a single matching session whose writes are enabled.
For an unvisited desktop with no retained session it checks the workspace
default, then the app default, just as Save does. This check changes no
session and cannot authorize a window move.

The remaining desktops share one 80 ms pause and one fresh observation.
Restore checks cancellation, input, the saved setup and the displays
before it continues. It does not visit a desktop for this check. Only a
complete observation of an empty desktop can authorize a mode change.
The result distinguishes desktops with windows from those that BetterTile
could not verify. It gets their positions from the setup map.

A full picker read can limit an unanswered app to the desktops now
showing. The same public window list must contain a visible normal-layer
window of the app. For every process of that app, Restore checks for
offscreen windows on the normal layer. It uses the same minimum size
as the picker (80 by 48 points) to exclude menu bar strips. An offscreen
window of that size still counts if its opacity is zero or missing.
An incomplete list, duplicate number, unknown app or unlocated window
prevents this conclusion. Restore still checks each
desktop for observed and unresolved windows. The result names the app
only for desktops that passed the other checks. It reports other
unverified desktops separately. Either case shows a warning even after
a partial restore. A new window on a desktop saved empty is an expected
change.

A live binding takes priority over a saved position. A missing desktop
does not displace its neighbor. Restore reports missing desktops and
leaves their records intact. The next explicit save replaces positions
on connected displays, retaining detached custom names and defaults.
Unplugged displays keep their records. The runtime commits the staged
catalog only after the owner-only file has been replaced. Saving ends
legacy automatic updates. After Forget Setup, only a verified empty
document can become the initial baseline for a new save.

At startup, `WorkspaceBindings` can link a saved desktop to its current
position on the same display. An earlier individual reminder can still
reconnect at sign-in. Missing positions stay reserved. Reconnection
never visits desktops, moves windows or creates desktops.
Create Desktop, Use This Desktop and Connect Workspace update an existing
reservation to its verified new position on the same display. A workspace
without a reservation, or one linked on another display, stays linked until
quit. Workspaces and the Result pill say so. After sleep, lock or a loss of
Accessibility access, links return only after fresh desktop evidence shows
the same desktops. Lost access also pauses automatic updates. Earlier version 1
records keep their optional reminder, position and checkpoint fields.

**Ask to Restore on Launch** starts on after **Save Current Setup**.
An earlier checkpoint alone remains available for manual restore. A failed
read skips the offer and leaves the switch available to turn it off.
**Forget Setup** clears the preference.

On a manual or login launch, `reviewLaunch` offers the saved counts once,
as soon as BetterTile starts. It needs Accessibility access and a readable
setup. Diagnostics, previews, fixtures and setup assistant pages skip the
offer. What’s New waits for the answer and any restore to finish.

The nonactivating panel opens on the display of the pointer and shows on each of
its desktops. It cannot become key and has no keyboard shortcuts. The user can keep
working while it is open. Opening Settings or the menu leaves it open.
Save, Restore, Forget, any other change to the saved workspaces, loss of access or
turning off the switch closes it. The check box counts with either button, also
while a command runs.

**Restore** checks the revision and file again and runs the same command
as **Restore Setup** in Settings. **Not Now** starts nothing. Either button
can turn off future offers. A click authorizes opening missing apps for an
unchanged local save. Earlier or changed snapshots still need review.

**Restore Setup** runs one operation across displays. `WorkspaceRestoration`
handles one saved desktop after another. The desktop where the user started
comes last, so Restore ends there. AppKit’s main screen can change with keyboard
focus, so the display check compares only identity and frame.

During Restore, Adaptive defers automatic follow-up checks for arrivals and
closures on desktops with a saved split. It does the same when the first
inventory shows at most one open window on a target desktop. A window in
transit could otherwise trigger a temporary split and a second placement.
If the desktop has several windows and only one was saved, Adaptive still
makes room for its neighbours before placement. Window events, outstanding
writes and checks on other desktops continue. Restore checks for the
last pending event after 50 ms and backs off to 350 ms. The total wait for
a busy desktop stays at 5.25 seconds. When Restore ends, fails or the user
takes over, BetterTile schedules a check for any deferred work. Hidden
desktops get their normal checks on the next visit.

A desktop that is done can change again: a window goes from there to another
desktop, or an app opens its window late. After each round Restore compares the
windows of every desktop with the ones it left there, from a distance. It restores
the desktops that changed, also one that had no window until now, and the ones that
failed in the first round. There are at most three rounds. A desktop that is done and
where the user then clicked or typed stays as the user left it (`usedByUser`), unless
a window that never came can come now. Then only the windows of such an app come, and the windows
that are there get their saved places again. A desktop that is done stays done when a later round
cannot improve it.

A separate local digest records which snapshots the user saved on this Mac. A matching
save can reopen missing installed apps with the click that starts Restore. Older or
modified snapshots need one review. `WorkspaceRuntime.reviewSetup` asks before Focus
mode ends or a desktop changes, and passes the bundle IDs that it named.
`WindowGathering` limits all launch, reopen and New Window requests to
those apps (`allowed`), even if another app quits or restarts after the
review. Each app chooses its documents.

For each desktop, `WindowGathering` first brings the windows that are missing
there. `WorkspaceWindowSupply` in Core compares the saved windows of each app with the
open ones and picks the next window:

1. A window of the app that is already on this desktop, minimized or not. A
   hidden app is shown first.
2. An extra window of the app from another desktop of this display, then from
   another display. It never takes a window that another saved desktop needs.
   When an app has several windows, each one counts first for the desktop where it
   was saved, and then for the desktop where it is. So two windows that changed
   places both go home. After waiting for input to stop, Restore checks
   both desktops again. If the source lost another window in the meantime,
   it can keep the one that was going to leave. The check ignores the
   current move attempt. Taking a window out of the Dock can bring it
   to the front. If it has no known home, Restore keeps that choice
   when another open window of the same app can fill its place on the
   source desktop. The other window must be free of any saved assignment.
   On its desktop a window gets the position that it had in the save,
   so two windows that the user swapped go back too, and a new window gets the
   position that is free. BetterTile knows this only for windows that stayed open since the
   save or the last restore, and only until BetterTile quits. `WorkspaceRuntime.seats`
   holds the open window of each saved position, and `homes` is the desktop that follows
   from it. No window identity goes into the file. For other windows the nearest
   position counts, and at the same centre the size decides.
3. A new window. An app that does not run starts. For Restore and Apply,
   a launch gets the same ten seconds for a reply from macOS as a reopen.
   Without a reply, BetterTile moves on and says the app may still open.
   It does not repeat an unanswered request. The separate pane picker
   still allows 60 seconds. Restore and Apply check for windows as soon as
   the request returns. When the app needs to supply only one window,
   the next two checks are 150 ms apart. This allows the model to process
   the window event before confirming the window and its desktop. Further
   checks, or checks for several missing windows, are 350 ms apart.
   If several apps are missing on one desktop, an app that is still
   starting and has no usable window can wait while the others run.
   This also applies after macOS accepts a launch that shows no
   window yet, or just a floating panel. The command checks each
   request separately, then looks at the whole desktop again. Only
   the same running instance gets credit for time already spent.
   The first accepted launch, reopen or New Window request identifies
   the running app for the rest of the command. If two copies are
   open, only that copy can get the next request. If it quits, Restore
   and Apply cannot restart it or ask its replacement for a window.
   An app that has received no request can still start. The same
   PID with a different launch date is a different process. If the
   first window appears while another app opens, the next desktop
   still allows time for the same launch to supply more windows.
   Apply on multiple displays keeps following a new window from
   one launch at a time, in case it first opens on another display.

   While macOS reports a launch in progress, Restore and Apply stop
   waiting after 8.4 seconds without a change in that app's window
   list. This is the usual 24 intervals of 350 ms. A startup panel
   appearing or closing gives the app more time. The longer check
   still ends after 60 observations. A timeout cannot trigger another
   launch or a New Window request. Escape cancels the wait.
   An unfinished start is separate from a refused request. The
   remaining desktops skip that wait. If the app finishes starting
   during Restore, it gets its turn on later desktops. At the end
   of each of the first two rounds, Restore checks which earlier
   desktops can now get their missing windows. It still respects
   Per-App Rules and any changes the user made. An unanswered
   request keeps its original reason on every desktop.

   An observation can fail after six reads. While waiting for a new
   window or a window in the Dock, BetterTile checks each failed
   observation against the time of the last successful one. After
   8.4 seconds without desktop information it stops the command.
   When the last check for a new window fails, it also stops. It never
   uses a missing observation as evidence that the app needs a window.
   If the entire desktop list is still unavailable, the return trip
   allows about one more second across all displays.

   A finished app can still be preparing its first window. For a launch
   under 20 seconds old, Restore and Apply check whether BetterTile already
   saw a regular window from that launch. This age selects the check.
   It does not set a 20-second delay. A complete inventory records a
   yes or no on the existing launch record. The process ID, launch date
   and running instance must still match. A start screen, an unanswered
   window state or a fixed-size window cannot establish that the app
   already showed a regular window.

   If the app showed a regular window and now has none, BetterTile can
   request an immediate reopen. Otherwise a recent launch or a background
   start gets at least until four seconds after launch. The same finished
   process must also report no windows through Accessibility and
   WindowServer for at least 1.75 seconds. The intervals overlap. A
   window, an unreadable list or a different process interrupts the latter
   check. Every reopen still requires both window lists and the same app
   at the installed URL.

   Before it asks an app for a window, BetterTile counts the missing
   windows again. A window that just appeared here or can come from
   another desktop takes priority. A startup panel can become a regular
   window without changing its window number, even if the app also
   opens a floating inspector. If consecutive checks disagree about
   whether an app still needs a window, BetterTile
   counts again, then allows one retry after a pause. A third
   disagreement skips that app so the others can finish.

   An app that quits again gets about two seconds to come back.
   A running app without windows can receive one inactive reopen request
   if macOS supplies its launch date. Without a date, as can happen with
   Finder, BetterTile keeps the live `NSRunningApplication` and compares
   it with the current instance using `isEqual`. It can use only the
   matching app's New Window menu command. It checks the process again
   after finding the menu item. For a first window it also checks both
   window lists again. A process ID alone never authorizes a request.
   Finder can list its desktop as one Accessibility scroll area.
   Only the verified Finder process can use this exception. The owner,
   role and second count must agree within the original read timeout.
   WindowServer must still report no ordinary window on any desktop.

   A running app with other windows gets one press of its New Window
   command for each missing window. A launch at login can bring back several
   windows, just like a launch by Restore or Apply. When one is present and
   more are missing, the command gives the app eight intervals to supply
   them. Once this desktop has its windows, one confirming observation
   suffices if macOS also identifies their desktops. Restore can then
   arrange this desktop while the app is still opening windows for later
   desktops. When another desktop still needs that app, Restore continues
   the startup check before asking for another window. A successful
   New Window command asks for just one window. Its reply does not
   start another wait for the app to restore a group of windows. Restore
   asks for no more windows than the desktop misses, unless the last one opened on
   another desktop that needs it too. Restore never asks an app again that opened none. It waits for a
   window that fits a layout. Before a delayed request it checks Per-App
   Rules again. While it looks up New Window, it also checks whether a
   window has arrived. If an existing window enters full screen,
   the command stops waiting and leaves that window there. If a
   missing desktop or window observation
   prevents a menu press, Restore and Apply wait 120 ms and try the
   lookup once more. They check the original desktop, process,
   permission and current need again. A failed or unanswered press
   never triggers this retry. A start window goes away by itself. An app that
   accepts a reopen can take about eight seconds to show a window before
   BetterTile tries New Window. A dialog such as an Open panel can also
   stay visible for about eight seconds. If New Window adds a second
   panel and both stay visible for eight intervals without a usable
   window, the app has answered. A panel that disappears, a missing
   observation or no new panel leaves time for a late window.
   A new window in the Dock counts as the window, and Restore opens it.

macOS can show a window and tell no desktop of it, for example the first one after a login. It
lists such a window only while it is on the screen, so it counts for the desktop where
`WindowGathering` sees it first (`sightings`). No shortcut can take it along, and Restore leaves it
where it is. If macOS tells no desktop of any window for six looks, Restore and Apply go on
(`knowsNoPlaces`), and Save stops. Restore and Apply check this again before
New Window. They can still reopen an app that both window lists confirm
has no windows. When desktop information is available, two settled
observations on a window's desktop can confirm that its app still
keeps a closed window. Only the same launch can use this evidence for
an initial New Window request.

Apply uses the same steps for one desktop. `WindowGathering.choose` picks an app for each pane.
An app that Per-App Rules turn off, that has a window in full screen, or whose windows
cannot come leaves the pane to its next choice. The preview uses the same rules
(`SavedLayoutApplier.coming`). Apply counts again after each attempt.
For a pane with several preferences, Apply checks for new windows of
the other apps while it waits. It counts windows it can bring from
other desktops and displays, windows in the Dock and, before a request,
hidden apps. It uses the same allocation with opening disabled to check
whether the new windows could fill more panes. This includes a window
that frees another app for an empty pane. Extra windows at login do
not cut short the wait for an unrelated app.

Apply counts again when a pane can be filled. It also removes a failed
app from the choices, including App Group members. Each step that reduces
the number of missing windows or removes an app allows two more attempts
to handle windows that disappear. On the last attempt, Apply lets the
current wait finish. Choosing again preserves an unfinished launch.
An unanswered reopen cannot cause a second reopen of that process.
An app can supply another window for a different pane if its other choices
fail and the plan uses every window the app has here. Apply does not repeat
a failed request. At the end the other displays show their desktops again, with up to
six tries. If macOS still refuses, the result says so.

The Desktop Bar checks the layout file and the target desktop again after
the user confirms **Apply Here**. It also checks that Focus mode is still
in the state the user saw at confirmation.
When every window is already available, Apply checks the exact plan. When
Apply must first bring windows or end Focus mode, the plan can change.
If a window refuses its place in an exact plan, Apply can adjust sizes or
use another window from that plan. It cannot add a transfer from another
display or take a window that opened after confirmation. An explicit
choice that cannot move leaves its place empty on the next attempt.
The preview and Apply count each window once. Both reserve each window
the user chose for a specific pane. The preview keeps other eligible
windows from the source displays for **Choose Window**. Only the proposed
or chosen transfers enter the placement plan. Gathering leaves chosen
windows for final placement. Apply checks each choice between apps and
before a delayed request to open a window. It retries an unreadable
desktop count up to twice. While it looks for New Window, it checks
that the chosen windows still belong to their desktops and that the
ones on visible desktops remain usable.
If a chosen window is missing from an otherwise stable
desktop, Apply waits up to three seconds only while macOS still lists it
on a visible desktop. A window on a source desktop that Apply temporarily
left remains reserved while macOS still lists it there. The final plan
checks the live window again after the return. A lost choice stops Apply
and leaves the other valid choices available for the next attempt.
The confirmation distinguishes existing windows from additional ones
that the same app needs to open. A hidden app or a window with no known
owner can suggest a match. When several apps are running, the same
unidentified window can belong to any one of them. The preview describes
that uncertainty for each app. Allocation still uses each window only
once. The confirmation says when Apply may need to open a window.
It names possible transfers from other displays if a preferred app fails.
When the same alternative can move from another display or open a
window, one line names both options. Ending Focus mode can change
the plan even if the preview has a window for every pane. The confirmation
also names possible transfers in that case. It lists other apps that
can fill a pane if its first app fails. This includes apps already here
that may need another window when the plan changes panes or tabs.
Agreeing to move a window alone gives no permission to reopen its app.
`SavedLayoutReview.gatheringApps` limits launch, reopen and New Window
requests to the bundle IDs the confirmation lists for opening windows.
An empty set permits only existing windows, even if one closes during Apply.
`bringingApps` also includes the apps named for transfers. The initial
count, gathering, final plan and placement retries use the same list.
An unnamed window already open here can fill a pane, but Apply does
not take it from another display, switch desktops to bring it, show
its hidden app or bring it back from the Dock.
If one pane uses an existing window and another can use the same app
as a fallback, the confirmation can allow a request for an extra window.
`requiredOpenWindows` records how many windows of that app must be
open here first. The count includes windows already here, windows to
bring back from the Dock and windows to move from another desktop or
display. This permission allows only New Window. It cannot start the
app or replace a closed window.

Right before a move, Apply and Restore check the window identity, the
app rule, the source desktop and whether the window is still needed.
For a move to another display the target desktop must also show there.
Turning the app off in Per-App Rules stops the trip. The last check
before New Window counts late windows, including one that macOS shows
without naming its desktop and one that cannot leave another display.
Checking one app does not clear the last observations of the others.

A window that did not answer can still be the one, or its app can keep it after
the user closed it. Restore looks twice at its desktop before it opens another.

`WindowCoordinator.carryWindow` brings a window from another desktop. macOS has
no public call for this. `WindowCarry` does what a person does: it holds the
title bar with the pointer, presses the macOS desktop shortcut and lets go. It
grips the window between its title bar buttons, because apps can fill the rest of
a title bar with tabs. First it moves the pointer down until the window follows.
macOS keeps a window for about 40 points at an edge of the display and at the edge
of another window, and there it ignores a slanted move. So the pointer goes
straight down, by 60 points at most. Then the window goes back to its exact place.
If it does not follow, the carry tries again, up to three times, because an app can
need a moment. Each time it reads the points again and uses another one, because an app that draws its own
title bar can keep one for itself. Right before the press it checks that the point is still
between the buttons, because the window can have moved. Every way out releases the button and puts the
pointer back. A carry counts its own events,
so a click or key of the user ends it. `WindowCarryShield` keeps the user's mouse
presses from macOS while the button is held: a second press would leave the window
stuck. The setup cover can hide the title bar from the hit test. Only while
the shield is active does the cover pass the drag through. The carry still
checks the front window and the title bar before pressing. It restores the
cover's click handling before releasing the shield.
An interruption by the user does not count as a
try. The result counts only when macOS reports the window on the new desktop. Each
window gets three tries. A carry goes desktop by desktop, with the shortcuts for the
next and previous desktop. If a full-screen app is on the way, it uses the number
shortcut of the desktop instead. If macOS did not take a window along, its next try uses
the other kind of shortcut. If a window of an
app failed three times, the other windows of that app get two tries each, and after
two of those Restore leaves the app out. If macOS took none of the first six
along, each app still gets one try with each kind of shortcut. A stopped carry can leave
its window on a desktop on the way. `WorkspaceTour` keeps the first desktop of each such
window, and the result names it if it is on neither end, however the command ends. The events carry a mark, so that drag snapping and linked
resizing ignore them. A window on another display gets a frame on this display instead,
and follows it to the desktop that shows.

An Adaptive desktop that still looks as it did at the save stays as it is
(`WorkspaceRuntime.isAsSaved`). Its apps can need more room than their panes have, and
Adaptive placed them one after another, so a new plan would move them. Only a window
past the edge of the display moves inside. Save records the frames used
for this check when it accepts each desktop. If an app resizes a window
while Save reads the other desktops, Restore still compares the window
with its size at capture. BetterTile keeps these frames in memory until
it quits.

Then `SavedLayoutApplier` places the windows with the reviewed plan. Restore
compares the reviewed window identities, panes, frames and desktop generation
again before the first write. A failed try rolls back first. After two
failed batches, Restore tries each window alone. A pause can separate
two attempts. Before each write, Restore checks the app, the window's
identity and position, Per-App Rules, desktop membership, the work area
and the session owner again. A newer move also blocks a correction at
the edge of the display. Restore checks the result of an edge correction
even when the Adaptive split still matches the save. If input interrupts
this last correction, Restore waits for quiet and checks the original
review once more. It leaves a window the user moved alone. If a float stays
over the edge, the result names its app. A window already left out does
not add a second warning when another window fills its place.
Restore leaves out windows that refuse to move
and plans again. A window that came but needs more room is planned with
its new limit first. A desktop gets four tries. A click or key of
the user costs none of them, up to twelve times. An empty position
in the saved layout stays empty or closes up, and extra windows stay where they
are. A new window can have no desktop for a moment. One that still has none at the third try
stays out of the plan, and a note names its app.

A full-screen app has no place in a setup or a layout. If one shows, Save, Restore
and Apply press the shortcut for the previous desktop until an ordinary desktop
shows. macOS can put a full-screen app beside another desktop than the one where
it was opened, so they then go to `lastDesktop(on:)`, the desktop that the display
showed before.
If macOS stays in the app on one of several displays, Save and Restore leave that display
alone (`WorkspaceTour.leftAlone`, `WorkspaceSetupMap.excluded`). It keeps its save, and the
result names it.
`keepPointer(in:)` puts the pointer on the display whose desktops must change,
because macOS moves the display under the pointer. The pointer returns at the
end.

An Apply that the user starts runs the same steps for one desktop.
`SavedLayoutApplier.applyWithItsWindows` plans the layout with the windows that
are here. Each pane without a window of its own apps is a `SavedLayoutDemand.Pane`,
also when a window that the layout does not name would fill it. The `gather` hook
passes these panes to `WorkspaceRuntime`, which chooses one app for each. An app
with a free window somewhere comes before one that must start. Then the layout is
planned again with everything that came. A pane whose app did not come goes to
another window as before, and the result carries the reason as a note. The model
does not cancel the layout for the desktop changes of this step (`isGathering`).
While one window is on its way, another one that only shows on another display can lose
its pane or leave the desktop that shows. So when a window is missing, that one comes in this
step too. Afterwards each other display goes back to the desktop where the user was last.
`commandTrips` notes each step that the command takes (`noteStep`), so a desktop that the user
chose meanwhile stays. A swipe on the trackpad is no input that BetterTile can see. But then a
desktop shows that no step asked for. macOS can also show one by itself, when an app opens or a
full-screen app is left. After that, only a desktop where the user clicked or typed counts as
chosen (`isUserChoice`). A command that input stopped waits about a second before it goes on,
because a desktop switch of the user takes half a second. macOS can show the
window of an app that Apply opens on another display first. It gets no pane there
(`BetterTileModel.arrivingWindow`), so the windows of that display and its Focus mode stay
as they are. `applyDesktop` keeps the step away from a display with a full-screen app in front.
A layout that applies by itself, a Restore plan and a reviewed plan without missing
windows skip the step.

Once Apply starts, it remembers newer window commands on the target
display. A newer command can stop desktop preparation before Apply
ends Focus mode. It can also stop the search before Apply asks another
app for a window. The order of Tabbed commands follows the click or
shortcut, even when a queued command finishes later. Once a window
command has stopped Apply, choosing the same layout starts a new request.

An app that already received a request can still open. A waiting Apply
starts tracking commands when its own turn begins. A later snap
must not become the starting position for a retry that would undo it.
A held pointer also blocks a retry. A command on a different display
does not interrupt Apply.

An extra window that joins an Adaptive pane has the same checks as a
window chosen for a slot, even when its frame already fits.
If a fitted pane moves before the first write, Apply keeps the previous
Undo and stops. A failed write to a different pane can cause another
attempt. Apply compares a fitted pane with its frame from the previous
attempt before writing to it. This protects moves during the failed
write and the retry delay. A reply to an earlier request can still
change the plan. The checks end when the command finishes.

One Apply waits at most. `SavedLayoutApplier.start` keeps the newest one while a
capture, another Apply or a setup command runs (`mustWait`), together with the desktop
where the user chose it (`destination`). While the display shows a desktop where a step of the command
ended or can still end, that is the desktop where the user was last, or the one
where the command started (`commandHome(on:)`). Any other desktop is one that the user went
to, so the choice belongs there. If the user is on the way to another desktop when they choose, `Place`
reads the desktop when that switch ends, also while the command goes on. A step of the command itself is no such
switch (`isLeaving`).
Escape drops a waiting Apply together with the command. A capture, an Undo and, while an
Apply, an Undo or a capture runs, a setup command wait in the same place, and the newest
request replaces the one before. A setup command also waits for up to ten seconds until the Window Switcher closes or a question
has its answer (`Answer`). Escape then drops the command too. The same rules admit a request from the menus, the Layout
Wheel and a shortcut. In Settings, **Apply** on a layout waits during a save or a restore too, and the other buttons are off until the command ends. A waiting Undo
keeps its record, also when Saved Layouts is turned off. An Undo that the user chooses during an Apply undoes that one. If there is
nothing to undo when it starts, it says so. An Undo that finds the windows in their places
goes back to the desktop that showed before. A waiting Apply runs only the layout that the user
chose: if its file changed meanwhile, it stops with a message.
`goTo` brings a capture that waited and an Undo to their own desktop with the steps of Apply.
If the user went on during the switch, a capture reads the chosen desktop and
returns to the one the user reached. Apply ends on the chosen desktop.
Escape cancels the capture task and drops its queued action. The task checks for
cancellation before and after travel and after Focus mode ends, before it can
save or update a file. A capture that left the user's desktop to read another
one tries to return if its target still shows. An interrupted Undo also goes back.
macOS ends a slide that began, so a stopped command first waits for it (`isLeaving`, at most
2.3 s after the last key, because some displays need more than a second) and then goes back. A second Escape or a click only makes it wait. It gives up only when the user
goes to another desktop or stays active.
A window that a stopped carry left on a desktop in between comes along (`takesAlong`). If that
fails too, the result names the window and its desktop (`lostWindow`).

Restore changes only the exact session’s mode and leaves its starting default
intact. Completed desktops and opened apps stay in place after an interruption.
If BetterTile has no way back to the starting desktop, it stays on the last
restored desktop and adds a note.

WorkspaceSetup decodes a portable recipe into validated Saved Layouts
and unbound catalog entries. The app previews those values, checks names
again and creates new files. If import fails, rollback deletes only the
unchanged files created by that import. The optional `remindAtSignIn` key
requests a reminder. A setup file can use the older `prepareAtLogin` spelling
instead. Supplying both keys is an error. Neither reserves a desktop.

The Settings search has four parts. `SearchIndex` in Core matches and ranks
text and knows nothing about Settings. It ignores case, accents and small
words. It accepts the start of a word, a synonym, British spelling and one
typing error in a word of five letters or more. `SettingsSearchIndex` lists
every page, group, setting and command, with plain synonyms, what
hides it, and where to land while it stays hidden. A command leads to its row
in Shortcuts. A setting or a page with the same title comes first. Add an entry there with
each new row or titled group. `SettingsSearchIndexTests` fails without one.
It also opens every entry and checks that a marked control shows.
`SettingsSearchModel` holds the results and what the page shows for them.
Results and marks follow each keystroke. When a text finds nothing, the last
ones stay until the empty state shows. Everything that moves waits for a 500
ms pause: the page, an opened tab or section, scrolling and the empty state.
The page is then always the page of the selected result, whatever page
showed before. A new page, or a tab or section that opens, shows the result
in the same step. A result that another setting hides shows that setting
instead. Only a result that needs nothing opened scrolls to its place.
Return and a click act at once. A page the search picks is not a visit, so
Back skips it. A page the person chooses is one. Sheets open only for a
chosen result. Clearing the search closes what it opened, unless the person
chose a result.
`SettingsSearchHighlight` draws the marks. `SettingsRow` and `SettingsGroup`
look themselves up by title, so a page adds code only for other content. The
marks change no layout. With Reduce Motion they change at once.

Workspaces, Window Previews, Window Switcher and Desktop Bar are destinations
in the main Settings window. Requests from the menu or Saved Layouts use
the same navigator, clear the sidebar search and preserve Back and Forward.
The Workspaces page draws every desktop of every display with
`LayoutPicture`, and so do the cards of Saved Layouts. A saved desktop shows
its saved windows. The page edits a draft of one desktop. A picker keeps its
choice at once. A name is kept with Return, when the field loses the focus,
when another app comes to the front, and before another desktop, another page
or Restore Setup. Each time the
runtime rechecks the desktop and the catalog. A choice belongs to its own
desktop: `taking(changesOf:)` puts it on a fresh draft, so it is also kept
after the user went elsewhere, added a desktop or saved the setup. While a
command, a visit or a drag runs, the page keeps what it shows
(`canReadDesktops`) and keeps the choice afterwards. A choice that cannot be
kept stays in the draft with **Revert** and **Keep**, across page changes too.
Save Current Setup can include the draft. A request from Saved Layouts
supplies a desktop and a proposed layout, which waits for **Keep**.
Apply on a Saved Layouts card opens that layout first. Unsaved edits of the
open layout ask before that, and the Apply follows only when the user
discards them.

The three Switching & Dock pages and Setup share the same preferences,
sample artwork and permission controls. Window Previews owns picture
access, including the separate choice for other desktops. Window Switcher
controls which windows can appear. Excluding other desktops there also
excludes their pictures. Setup keeps its own guided flow.
Only its glass background ignores the safe area. Workspace dialogs,
the switcher and Desktop Bar use one outer glass surface per panel.
The Clear and Regular finishes of the Desktop Bar use SwiftUI glass and a light
backing. Clear adds a soft reflection and a thin rim. The bar has its own
finish setting and does not follow **Glass transparency**. The sample Dock
uses the Clear treatment too. The glass and the panel
share the continuous corner radius from the bar geometry.
For a 72-point Dock the radius is 23 points. A folded handle stays a capsule.

Idle desktop numbers have no tile. Hover, the current desktop and keyboard selection show
feedback inside each hit region. Text panels keep labels outside the
regular glass and use a tinted backing. Solid, Reduce Transparency,
increased contrast or disabled glass use an opaque system background. The reveal follows the
Dock edge. Its frame rate is capped at the display rate or 120 Hz. With
Reduce Motion, Dock panels only fade and the switcher appears at once. Keyboard selection never waits for animation.
The Settings samples use the same cards and layout calculations with
invented windows. Sample actions change only those windows. After Close or
Minimize a sample panel closes, like the real one, and offers Show Again.

Reset to Default on each Switching & Dock page restores the choices of that
page only. It keeps the shortcut choice, the window picture choices, the
Screen Recording access and the saved workspaces. Desktop Bar and Dock hover
are separate choices. An older version turned hover on with the bar. The
first change of the bar stores the hover state in use as its own choice.

The new desktop form distinguishes identically named displays by their
index. It checks the selected display again after confirmation. An optional
workspace name and default take effect only after verified arrival. The app
does not apply the default on arrival. With a workspaces file, the name and
the position of the new desktop are saved together. Without one, the form
says that the name lasts until quit.

Failures and every outcome of Add a Desktop use
a Result pill on the display concerned. Workspaces also shows the full
status line. A success that is already visible has no pill. The sign-in
check stays quiet about success and about an unplugged display.

The Command-Tab tap takes the first Tab without waiting for the main actor.
The main actor opens the picker when it is free. A release that arrives in
the meantime stays queued behind the press, so a quick tap still switches to
the previous window. Each chord has a number. Cancelling a gesture retires
its own number and keeps a newer press.

A press stays with macOS until Command lifts in two cases:

- A BetterTile dialog or menu is open, or the pointer holds a window by its
  title bar, an edge or a divider. The main actor sets this flag before the
  press, and the tap only reads it.
- The main actor has not received an earlier press for more than 2 seconds.
  The queued presses are dropped, and a picker that an earlier press opened
  closes, so no late picker follows the system one.

A press can arrive while the desktop changes, a layout applies or a desktop
visit runs. It waits up to 2 seconds and opens on the
settled desktop. A picker that a desktop change closes during the hold opens
again in the same way, with the Tab presses of the gesture. After 2 seconds, a result pill gives the reason and
macOS handles Command-Tab until the desktop settles. Escape or another
shortcut ends the wait.

The tap checks trust on each new chord. Every 5 seconds its own thread checks
trust and whether macOS disabled the tap. Without trust, the tap closes and
is never enabled again. After a failure, the runtime starts a new tap in
250 ms. Each further attempt doubles the delay, up to 30 seconds. Sleep, lock
and a session switch stop the tap. It returns with the wake or unlock event,
before the displays settle, and never while the screen is locked.

BetterTile does not move its tap ahead of one that another app installs
later. That tap can only consume the event or pass it on, and two apps that
reorder their taps would compete without end.

A held Tab adds no steps until the picker is visible. The tap passes arrows and typing
to the visible picker without reading any characters. The key panel uses
the current keyboard layout to interpret text without the held modifier.
It gives text to the native field editor locally. If another global
shortcut takes the event before it reaches the panel, BetterTile dismisses
the picker after 250 ms. Typing, Find or a click cancels that dismissal. A shortcut
before presentation cancels the pending picker. Recording a shortcut pauses switching.
Finishing recording or enabling shortcuts rechecks registration and conflicts.
A conflict with another BetterTile shortcut pauses the switcher. It returns
when the conflict ends. While the shortcut is paused, Settings and
Setup name the reason from the live state.
Losing focus retires the matching gesture. Held Tab repeats cannot reopen
it after release. A late callback cannot retire a newer session.

Typing or clicking hands control to the panel. Further shortcut presses
cycle through the filtered windows in that same session. A picker opened
from the menu behaves the same way. Each step cancels a pending window
action, even if the panel never receives the Tab key. Escape closes the
panel during a hold. Releasing the modifier after a search leaves the
panel open for Return or Escape.

Option-Tab uses registered Carbon hotkeys. If Option is already up during a
Tab event, the switcher allows one 10 ms poll interval for queued Tab pairs.
It compares the Carbon event time with the first observed release. A later
press starts a new gesture. Two separate taps that both reach the queue
before the first observed release can still look like one gesture.

A held shortcut keeps the input check anchored to the original release
through picker dismissal, activation and arrival. The Command tap checks
the event timestamp before queuing delivery. Option uses the last time
the modifier was known to be down, including a queued Carbon Tab press.
It converts the age to uptime and allows one millisecond for the press
itself. Two polls can both see Option held even when it was released and
pressed again. If a modifier changed between them, advance the boundary
only after checking for later input. A registered Tab press, including a
repeat, supplies its own event time. An invalid boundary or new input
cancels the pick. A click or
Return in an interactive picker starts a separate request.

Window Switcher uses one sweep and its native desktop observation. Each Tab
advances one window, including siblings in the same app. A single tap can
switch without loading icons or building a panel. The reveal deadline is
95 ms from the first step. The pictures of the cards that will be in view are
requested at that first step, the highlighted window first. A quick tap
discards them. A second Tab requests the panel immediately.
Browsing and filtering use immutable rows and cached icons. A panel
reads only the screen labels it needs. It reuses each result, including a
missing label, until dismissal. Display names never determine ownership.
For a window on another desktop, keep the desktop and display separate
from the document title. List puts the display under the desktop name.
Grid and the Dock keep the icon and document in place while buttons
appear beside the destination. Search and VoiceOver use the full label.
List and Grid share a session, recency order and search field. Grid is the
default for new preferences. The panel centers in the visible area of the
pointer's display by default. Users can choose the active window's display
or the main display. Missing screen information falls back to the other
usable display and then the first screen. The unfiltered window count,
available area, picture slots and size preference determine the panel size.
Each row keeps its height as pictures arrive. The panel records the
pointer position at presentation and on Tab. Motion of two points or more within a
row selects that window. Opening the panel, paging under a stationary
pointer and loading images cannot override Tab. Moving the pointer never
takes over the held gesture. Releasing the key selects the highlight.
Selection scrolls only the clipped edge into view.
The browsing responder handles arrows until the user starts editing.
The first text event goes to the native field editor, including an input
method composition. Typing, Find or the magnifier reveals the search field.
Typing, Find or a mouse press in the panel ends the held shortcut.
Releasing the modifier then
leaves control with the panel, even before the mouse button comes up.
Return or a click selects a window. Escape cancels. An offscreen row needs
a current observation. If Settings is in front, Accessibility can report
a previous app's window. The switcher keeps that window available to select.
A change of foreground app before selection cancels the switch. After an
explicit visit, verify the new foreground and the original window again.
Only the application's focused-window attribute can confirm keyboard
focus. A main-window fallback cannot complete a visit, record the
confirmation or show the halo. When the foreground app reports no focused
window, the switcher can request focus on the chosen window once. It
rechecks that state after resolving the target. An inconclusive read
waits for another observation within the original deadline. It leaves
the single request available if a later read confirms no window has
focus. If focus remains unconfirmed after arrival,
BetterTile shows a warning, not a failed visit.
A hidden tab uses the Tabbed transaction on the owning display. A remote
visit waits for any current placement before it requests selection once.
Completion wakes the waiting visit. Both local and remote picker choices
verify the committed session and revision, the selected tab, the original
binding and keyboard focus before showing the halo. Both carry the release
time through placement. Input, cancellation or a new picker prevents a
later raise or highlight. The halo rechecks the request after reading the
window number. A local picker reports unconfirmed focus
even with the halo off. For one second after a local selection commits,
BetterTile can correct one focus change to a sibling in the same pane
and application. The original input boundary, binding, desktop and
committed revision must still hold. After a correction, the original
deadline still applies. A late positive focus observation clears the
warning and can show the first halo. The Result pill for a local pick waits
until that second ends, so a late confirmation shows no pill. The warning
belongs to one window. It ends when that window gets verified focus at any
later time, or when focus moves to a different window. Input during the
halo lookup ends the pick, so the stacking repair after a correction does
not run for it. Duplicate sibling notifications
cannot repeat the correction. A remote visit uses its own confirmation
deadline.
Other local windows use WindowCoordinator. Prefer a single verified destination for the
whole app. A picker read also checks for visible omissions and offscreen
window numbers missing from that process. An incomplete list blocks
activation. The selected window can still be reached with a desktop shortcut.
When the app spans desktops and no shortcut is available, require the
app to confirm the exact selected window as its focused window. Check the
binding and input again before each activation request. Compare the same
launch, every reviewed window number, the on-screen and off-screen sets,
and their desktop memberships just before each send. A minimized sibling
on a visible desktop still belongs to the off-screen set. A repeated
window number for any ordinary window in the app blocks activation.
Query those numbers together without another Accessibility sweep.
A stale decision cancels travel. Never raise a remote sibling to try to
make it the focused window.
An exact first-visit match can use its new Accessibility handle only
while the original reservation still agrees. A declined or unanswered
activation is not sent again. If an activation has left the desktop
unchanged for 1,200 ms, BetterTile validates the foreground, window and
order again before it requests one visit. This time starts again when another
app comes to the front. New user input
cancels the pending operation.
Each step waits for a notification and settlement. Settlement wakes the
pending check. Focus and inventory events also wake the window check for
the chosen app. A wake ends one sleep and grants no authority to write or
activate. The elapsed time bounds the fallback and the final deadline even
if many notifications arrive. Each check verifies input, generation, window
binding and foreground again. Quiet periods still use bounded polling.
The Accessibility window list can lag behind the Space notification. Wait for
the selected ID without raising a sibling. A failed switch uses status
feedback and leaves the user in control.

With **Use desktop shortcuts**, which is on by default, a visit takes the
first of these routes that applies:

1. The numbered macOS shortcut for the destination. This needs one display.
2. One app activation, when the trip would pass other desktops.
3. The numbered shortcut of the desktop closest to the destination, then the
   shortcuts for the next and previous desktop.
4. Those two shortcuts alone, one step at a time.

`DesktopShortcutTravel.swift` posts the keys. The shortcuts reach a desktop
without a window. BetterTile never changes them. The third route needs fewer
moves than steps alone. With shortcuts for
Desktops 1 to 7, a visit from 1 to 8 is Control-7 and one step to the right.
The stop can lie just past the destination if no desktop on the way is as
close. The steps back can then cross a full-screen Space. The step shortcut
from the stop must be on before the trip starts. A stop has the same checks
as any step: its own verified arrival, no user input and the same desktop
order. Numbers skip full-screen Spaces, and steps do not. Desktop Bar lights
the destination from the click on, not the stop. The cells keep their widths
until the desktops are read again, and a name shows only in the wide cell.
Save Current Setup and Restore Setup use the shortcuts too.

With several displays, the numbers count the desktops of all displays, so
BetterTile uses only the two step shortcuts. macOS applies them to the display
under the pointer. A choice in Desktop Bar or Window Switcher never moves the
pointer. For another display it needs an app with a window on the destination.
Save Current Setup and Restore Setup put the pointer on that display first.

`requestDesktopActivation` looks for an app whose windows are all on the
destination. Without one, it accepts an app that reports a window there as its
focused window. macOS must follow an activated app to its desktop. System
Settings can turn that off, and BetterTile then sends no activation, because it
would only take the focus. As the second route, the activation also needs
**Automatically rearrange Spaces based on most recent use** to be off, because
macOS could otherwise move the app's desktop during the trip. That setting is on
by default, so a missing value counts as on. When BetterTile knows which window
the user used last on the destination, it activates only the app of that window.
It sends nothing if that app also has windows elsewhere, or if any app did not
answer.

macOS can accept the request and stay. After 1,200 ms without a report,
BetterTile checks the input, desktops and order again and continues with the
next route. This time starts again when another app comes to the front, because a
slow app moves its desktop late. If the wait ends in any other way, the trip
ends too. That includes the limit of 2,200 ms for the whole wait and a newer
trip. Save Current Setup and Restore Setup do not start with an activation.
With no usable shortcut from the starting desktop, the activation is the only
route.

macOS names a new desktop only when the slide has ended, about half a second
after its start, and sends its notice up to 200 ms later. A command that the
user chooses in that time is for the next desktop. `desktopMotion` reads the
windows on screen and their desktops: on macOS 27, the windows of the next
desktop were on screen 50 to 200 ms after the keys, and the old ones left when
the next desktop was empty. To detect the latter case, `checkingForDepartures`
looks for a missing window exclusive to the departing desktop. The macOS layer
rules out hidden apps, closed windows, windows already minimized at launch and
windows still visible above the normal layer. Direct evidence of an incoming
window takes precedence.

Apply, Undo, Save Current Layout, Update from Current Desktop, Save Current
Setup and Restore Setup use `arrival`. On a populated desktop without recent
keys or motion, a click starts the command immediately. A key in the previous
400 ms can precede the first visible motion. Even a command shortcut can
hide a desktop key just before it. Allow 200 ms for the slide to appear.
During Secure Input BetterTile does not check the key age. A command for
one display still allows 200 ms. Setup has its own Secure Input check.
An empty desktop at rest looks like a slide to an empty one, so a command
chosen there can wait 800 ms.

Once the slide shows, wait up to 1,500 ms for macOS to name the new desktop,
report the change and update the layout session. A command queued behind
another can observe a slide for up to 3 seconds. A new desktop on the target
display restarts the timer. If several key presses could still be queued,
look for motion for another 200 ms after each user switch, including
when a command waits behind another one. This includes choices in the
first 300 ms after the layout session settles. Steps made by the running
command do not move the choice. Other displays can hold
the command briefly, but only the chosen display resets its timer. Setup
checks all displays. A late notice alone does not cancel Apply or Undo
while the chosen desktops still show. Undo can retry an interrupted read.

Once the running command ends, Apply, capture and Undo check again for
motion. A slide during this check can delay the command. It cannot
replace the desktop that the user chose. If the user moved on, a
capture tries to return there after reading the chosen desktop.
A queued Apply or capture can wait up to 1,500 ms for the session of
its chosen desktop. This includes Apply on an edited draft. A later
choice replaces it and Escape cancels it. Before gathering windows,
the session must match the visible desktop.

A window that an app has closed but retained can look like the start of
a switch to an empty desktop. If no incoming window appears, a command
can check just the missing windows' owners twice near the end of the wait.
Both times, the same windows must be off screen on the same desktop and
absent from their owners' Accessibility lists. A failed read or an unknown
window reference keeps the command waiting until its deadline. Two
matching reads clear the switch check for this command only. The two
settled sweeps in `UnreachableWindows` still decide
which windows count as closed.

If macOS does not return the list of windows on screen, the desktop number
alone cannot prove that a switch has ended. A failed observation neither
restarts the timer nor releases a waiting command. If the chosen display
still slides, has no confirmed desktop or
has a session belonging to a different desktop at the deadline, stop
before opening apps, moving windows or writing files. Capture checks the
session against the window inventory again before using its mode or panes.
A replaced request releases its observer.

`DesktopPick` keeps the desktop of the choice. With no key in the last
1.5 seconds, a switch seen only after a click counts as a later gesture.
With recent keys, a new slide can still belong to an earlier shortcut.
A key less than 50 ms old can be the command itself. In that case further
input before the slide pins the choice to the stationary desktop. Once
motion is visible, a later key does not redirect the choice. A swipe can
leave no input timestamp. If it coincides with a shortcut, BetterTile cannot
always tell which came first. It cannot pick a desktop that macOS skips.

The running command can press its own desktop shortcuts. A slide already
underway when it presses a shortcut still belongs to the user. A step
that already arrived when the user chose the next command cannot account
for a later slide, even if its notice has yet to arrive.
When a stopped step has one possible destination and that desktop
appears, `confirmStep` records its arrival. A switch back to the desktop
it just left can then belong to the user. The press time must still
match, so a late observation cannot finish a newer step.

If a key came after the command's shortcut and before the choice,
`userOvertakes` allows 200 ms after each arrival for another slide to
appear. An interrupted step can still arrive for up to 2,300 ms after
its shortcut. Each desktop that appears starts a new 2,300 ms limit.
A failed read does not restart it.

The running command can send another shortcut while macOS is still
showing the desktops the user picked. The waiting choice tracks input
before each step and checks whether the user stopped that step. This
keeps the command's own keys and drags from counting as user input.
After an interruption, the running command waits for that choice before
it sends another desktop shortcut. Otherwise both could request the
same desktop and hide the user’s last switch. This uses the existing
5.25-second limit in `WorkspaceTour.settle`. An uninterrupted command
or one with no waiting choice does not wait for this check.

An app can be in front although its only window is on the destination. The
Accessibility request then still moves the desktop. The fallback request
does not.

Save Current Setup counts a window on the starting desktop as a way back only
while macOS follows activated apps. An app in front can turn the system
shortcuts off for itself, as remote-desktop and virtual-machine apps do. No
public call shows that. The keys then go to that app, no desktop changes, and
the visit ends.

`VisitObstacle` names what can stop a visit. If **Use desktop shortcuts** is
off, the Result pill has a **Turn On** button. If macOS has its two step
shortcuts off, the button opens Keyboard Settings and a second pill keeps the
steps on screen, because macOS has no public address for the list itself. The
user makes the change. While shortcuts are missing, the Desktop Bar and Window
Switcher pages name the desktops without their standard numbered shortcut. A shortcut that is off or has other keys counts as missing.
Settings reads them when its page opens and when BetterTile becomes active.
That list needs one display and more than two desktops.

Hover exposes Close and Minimize on the pointed window in Window Switcher
and Dock app previews. These controls are siblings of the selection button.
Each has a 28 point target and a 15 point mark. Small cards place both
marks at the top left of the picture without a backing. Wider cards
reserve trailing caption space on hover. Only a larger compact picture
needs a shared backing for the controls. Hidden controls cannot receive
clicks. Both actions are available to accessibility clients. Grid shows the app
icon and name below a picture. An icon also identifies windows without pictures.
Option can make applications act on all windows. The key panel waits for
release and drops the pending action on dismissal or other input. A passive
Dock preview cannot take the release. It refuses Option-clicks. The switcher
checks the filtered results and ends without a selection. A Dock preview
checks its presentation revision and membership before dismissing.
Both paths require a fresh read of the clicked window. The presentation
keeps the identity registry's revision. A change to the selected window's
exact number or Accessibility reference invalidates its button, even if
the old number returns. Changes to other windows do not affect it.
Without exact WindowServer evidence the switcher can offer local focus
but hides Close and Minimize. Additional windows follow the same stable
window ID order as the local sweep until a focus event changes their rank.
WindowCoordinator sets the minimized attribute or presses the window's own
close button.
The app handles any save sheet.

The app's Accessibility window list can be empty after a Space change.
Each live identity with an exact window number retains its Accessibility
reference until that identity is removed. Only a picker that includes other
desktops rechecks omitted references. A Dock app preview and a visit
check limit this work to the selected app. Local arrangement matching and
arrival checks skip it. The sweep must have read the same launch and found
a normal offscreen window of that process on one inactive desktop.
The WindowServer index distinguishes on-screen and offscreen windows on
the normal layer from other layers. Only the first record for each window
number supplies its owner and visibility. Frame matching still considers
every visible normal-layer frame.
Before a first visit, an app may omit inactive windows. The picker
batches its Accessibility window list, focused window and main window.
Supplemental checks share a 50 ms budget. A verified, omitted window can
supply a title and geometry to the picker without entering layout caches.
A missing reference can still permit a first visit.
Only a successful app window list read can admit a new offscreen candidate.
Require a known launch, a unique normal-layer window number, nonzero
opacity, usable bounds and one verified ordinary desktop. Reserve an ID for that launch and number
outside the Accessibility registry. The picker alone sees this provisional
membership. When Accessibility supplies no usable title, it uses a
numbered fallback label. It never reads WindowServer titles. Close and Minimize remain unavailable. A later exact Accessibility
match can claim the reserved ID. Losing the window number or the launch
retires it. A window with a live Accessibility binding cannot become a first-visit
candidate when its recheck fails.

The adapter reads the attributes into a presentation copy. These reads
cannot update minimum sizes, layout metadata or the visible window cache.
The selected reference stays separate from layout elements during a
synchronous action. Without fresh evidence there is no row.
A remote action also rechecks the process launch, Accessibility identity,
exact number, Space, session and popup state. The visit decision confirms
ownership only. Close and Minimize never request navigation.

A Save dialog can delay the reply to the press. BetterTile limits that wait
to 50 ms when the button accepts a timeout. It neither retries the press
nor treats a late reply as proof that the application stalled or the window
closed. The reads before the press still respect the responsiveness check.

Each card has its own AppKit menu. The card's ellipsis and a secondary click
open the same one: Switch to Window, Move & Resize, Minimize, Close, and Hide
or Quit for the application. Move & Resize appears only for a window that is on
screen now. The choice focuses the exact window, then runs the ordinary
`WindowCoordinator` action, so tiling modes and undo behave as with a shortcut.
Minimize and Close use the same checks as the hover buttons. Hide and Quit
check the window and its owner first, and Quit leaves any save prompt to the
application. BetterTile's own windows offer neither.

The ellipsis in the header belongs to the whole panel. It lists minimized,
hidden and full-screen windows, then the view options and the Settings page of
that panel. The switcher and a Dock preview stay open behind both menus, and
Escape returns to them. The list drawer closes first. A menu retires the held
gesture. A choice runs after tracking ends and only if the desktop generation
still matches. Interruption and Quit cancel tracking. Confirmations and forms
use a solid background.

The switcher takes the keyboard while its application stays in the background.
macOS then sends most pointer moves to the application in front, and the cards
lose hover. The panel's global move monitor gives those moves back to the
panel. Dock previews do not take the keyboard and need no such step.

Minimized and full-screen windows come from the picker sweep. They cannot
enter quick switching or thumbnail requests. When the menu opens, the
running app list supplies hidden apps. A mixed Dock preview appends a
Restore & Focus card for each verified minimized window. A minimize event removes
layout membership. The picker reads those memberships separately and
checks again before Restore. A Dock app with no normal rows can offer
the actions directly. If it has none, the hover stays quiet
until the pointer moves off that app or a window notification arrives.
WindowCoordinator validates the launch before unhiding an app. A restore
requires the same minimized window, process, bundle, display, offscreen
WindowServer evidence and current Space. A remote restore rechecks the exact
owner and desktop order before a visit. It requires verified transitions
and a fresh observation on arrival. The menu does not send a separate raise.
For a direct Dock selection, WindowServer can report a window on screen
while the Dock still animates it. Wait for two matching frames before
asking the app for its windows. Recheck the current Space, app and exact
visible window before requesting focus once. New input cancels pending
focus. The restore request is never repeated.
An Adaptive Focus transition blocks individual restores.
A full-screen selection requests focus on one verified window and checks
the same full-screen Space, process, topology and focused window. Failure
does not open the overview or take the window out of full screen.

Desktop Bar can follow the Dock or use one screen edge. Left of Dock and
Right of Dock use the display containing the Dock. With a Dock at the side of
the screen, they mean above and below it. Match Dock size reads the full
thickness of its Accessibility list and estimates the center of the
visible glass from its outer gap. Fit the tools and optional fold button
at both ends of the list. The chosen end wins when both show as many desktops.
Until the choice changes, keep the same end while it fits. Try a single
row, then two rows at least 58 points tall, even on a thin Dock. When
neither end fits all desktops, Pages uses the fewest pages that fit.
It distributes desktops evenly across those pages and centers each row.
The widest row sets the strip length, so the tools stay still when the
page changes. Scroll keeps all available columns, pairs adjacent desktops
and settles on whole columns.
Navigation never changes the desktop. Both modes share geometry with
the pointer and the Settings sample. An unverified order or a very narrow
gap leaves the tools. A full Dock leaves a side handle with list and grid
actions. This fallback leaves the saved style and placement intact.

Left Edge and Right Edge use the main or pointer display. Fit a single
vertical bar in the visible frame, leaving room to cross the display
seam and clearing a revealed Dock. Stay visible keeps it there without a
Dock hover. Otherwise the pointer reveals it at the chosen edge. Hide it
when the display disconnects or shows a full-screen Space. App preview
hover resolves the Dock display separately. The bar slides in from its
edge and fades over the outer half of the way, in about 300 ms, and leaves
the same way. It turns around from its current position and speed. While it
arrives, its visible shape keeps a plain click and gives it to the control
under it when the bar rests, for up to one second. A release beside the
control cancels, as it does at rest. A bar that turns around or shows other
desktops forgets the click. While the bar leaves, clicks pass through.

A desktop change, a window drag, an open switcher or Secure Input can stop
workspace actions for a moment. The bar keeps its panel and its last
snapshot meanwhile and refuses actions. The drawer closes. The panel joins
every desktop of its display and shows the number of the chosen desktop at
once. While macOS slides the desktops, the bar moves away with the old desktop.
It is back in its place about 0.35 to 0.5 s after the click and then takes the
next one. A click at that place during the slide reaches the window below, and
a click just as the slide starts can be lost. The `.stationary` collection
behavior does not hold the bar in place on macOS 27.0, so the bar keeps
`.transient`. The bar never joins a full-screen Space. Lost
Accessibility access, a removed display, a full-screen Space on that
display and turning the bar off remove the bar.

A desktop click checks the displayed identity and order again before a
visit. It cannot add a desktop. If the desktops changed, BetterTile draws
the bar again and asks for a new choice. The bar cannot act while a visit
settles. It keeps only the last desktop click that reaches it in that time,
for up to two seconds, lights its number at once and visits that desktop when
it can act again. It drops the click if the pointer leaves the bar, other input arrives,
the order changes or another BetterTile action starts. It also drops the click
if the current desktop is not one that the visit started from, stopped at or
was going to, for example after a swipe. Miniatures keep their number and use session
geometry. Hover diagrams clip verified frames to the display, use cached
app icons and request optional snapshots for eligible windows. An unnamed
desktop keeps its number in the bar, the list and the grid. Opening any of
these views creates no workspace records. The four-column grid uses the
same desktop destinations as the list. Its Add button opens the creation
form with the Dock display selected. Creation still requires confirmation.

**Show chevron** reserves a button at the end closest to the Dock or
at the bottom of a side bar. Beside the Dock, the bar folds along the Dock
toward that end and the chevron turns in place. A side bar folds from both
ends to a small upright tab at its center, against its own screen edge.
The chevron of a closed bar points where the bar opens. The tab opens
both ways, so it has a chevron at each end and the number between them. In
the open side bar two chevrons point at each other. That pair fades out
first, and the closed pair rides in on the two ends of the glass. The folded handle
shows the current number when the desktop order is verified. Its highlight
keeps an even inset inside the whole handle.

`DesktopBarFold` in Core gives the frame, radius, highlight and content
positions for any point of a fold. One 0.38 s spring without bounce drives
them all, so a second click turns back from the current shape. The pointer
region is the shape on screen during the whole fold. The panel shrinks to
the handle only when a closing fold rests. It grows before an opening fold
starts. Reduce Motion replaces the movement with a 0.16 s cross-fade
between the two finished shapes.

Dock preview placement, magnification and collision checks reserve just
the handle while folded. Revealing the bar also reveals the active
desktop. The panel clips the host to the visible rectangle. Its rounded
corners pass clicks through. A partial slide exposes no controls to the mouse
or to accessibility. A drag of five points or more cancels a desktop
click. An explicit overflow arrow press can give the panel keyboard
focus. Hover and scrolling leave focus alone.

For a bar beside the Dock, `DesktopBarSlide` in Core follows the Dock. The observer
reads the Dock's list on a background queue and stamps each position with
its time. The samples set position and speed. A display link asks the
slide for a position at the time each frame appears, so no frame waits for
the Dock, and a missed read does not stop the motion. The slide assumes no
duration or curve. After 30 ms without an answer a leaving bar finishes on
its own. The link runs only while the bar moves. Reduce Motion replaces
the slide with a short fade.

A hidden list on one unambiguous edge can prepare an offscreen panel.
The initial estimate uses a 10 pt list inset until the actual resting
position is known. Each frame translates a fixed-size view and clips the
panel against its display. Partial controls ignore input. A previously
visible bar stays reachable while crossing to it, using it or an open
drawer, even when the Dock retreats. A 220 ms grace interval covers the
crossing. Motion toward the destination renews that interval. A bar that the
pointer holds after the Dock left still reads the desktops after each change
and at each regular check. It uses the last resting place of the Dock, so the
bar comes back at the same place after the desktops slide and accepts the next
click there. Its frame stays the same too. A bar with a wide cell for a name
moves that cell to the current desktop, even one without a name, unless another cell would then be under the pointer. A
bar without a wide cell gets none. The normal widths return when the pointer
leaves the bar. The system
composites the two processes separately.

Geometry-only samples can track a magnified tile without reading its URL.
A projecting tile affects the bar, preview and drawer clearance. The
topology read skips window membership. A stationary bar refreshes the
desktop order every three seconds. A temporary mouse listener wakes
it on movement. If the display stops delivering frames, the next regular
check places the bar at the end of its motion.

An app or desktop preview opens after 230 ms of hover. A 200 ms grace
period covers short gaps. The path from a magnified tile to any visible
card stays inside the preview. Center the preview on the tile and leave
six points beside the nearest usable edge. A bar adds clearance only
where its projection crosses the strip. Moving the panel with the same
tile preserves the current cards, their bindings and the scroll position.
The panel clears the Dock, tile, bar and display bounds. It can appear
independently of the bar.

An open preview belongs to the pointer, not to the Dock. It stays while
the pointer is inside, while it holds the keyboard or while its window
menu is open, even after the Dock hides. The path from a hidden tile stops
holding it after 500 ms. A desktop change reads the windows again into the
same panel. Until then every card refuses actions, because its revision
and generation are old. A removed display, a full-screen Space, lost
access or turning the feature off closes the preview. When the pointer
leaves, the preview gives up its role at once, takes no clicks and fades
toward the Dock in 140 ms. Its pictures are released after the last frame.

Side by Side
and Stacked use a single scrolling strip with up to eight whole cards,
an app header and a visible range. Keyboard navigation requires an explicit
request. A passive hover does not take focus. App and desktop previews
exclude their transparent corners from panel and view hit testing. They
reuse the Dock observer's pointer sample on appearance, movement and resize.
The app installs no extra monitor for a passive preview. Regular shows the title and
desktop. Compact keeps the caption until an image arrives. The Dock alone
requests a title bar measurement. Only standard title and close button
geometry permits trimming. A hidden title bar keeps the whole picture.

The explicit drawer opens on Windows in either List or Grid. The Desktops
section includes linked and unlinked workspaces. Layouts opens the existing
Saved Layout review for the current desktop. Modes changes the window mode of the
bar's own display through `CommandCenter`; a choice for a desktop that has left
changes nothing. Changing sections or switching
views retains the inventory and the in-memory query for each section. Tab
and Shift-Tab cycle sections in the search field. Closing search clears the
queries. The drawer and Window Switcher reserve room above their results
for a 40-point search
field and a 10-point gap. Opening adds 50 points to the top of the panel.
The glass alone stretches. The field uses its final size for immediate
input. Text fades in once the glass reaches the magnifier. Reduce Motion
places it at the final size immediately. The panel has no rectangular
shadow. Its input region tracks the rounded field as it grows or shrinks,
even under a stationary pointer. The corners and the gap pass clicks through.
Closing the drawer search releases keyboard focus after the animation.
The switcher returns to browsing. A revision distinguishes two toggles in
a single update.
A refreshed inventory rebuilds the index and keeps valid selection.
Return can focus a matching window. A workspace, layout, desktop or mode needs
an explicit click. The drawer keeps its outside-click monitor while the
Dock slides away. One missed Dock read changes nothing. A Dock that stays
away parks the bar behind the edge.

The drawer checks Saved Layout use across independently verified displays.
A layout reference must still match a committed session. An Undo or
replacement invalidates that evidence. Resuming here preserves current
windows and Undo. A visible destination on another display can focus only
a verified member. A Space visit uses the selected display’s own origin
and the coordinator's arrival check. Apply Here shows matched
windows, proposed frames and transfers from other displays. Confirmation
requires a fresh match to the reviewed plan and target desktop. Empty
positions use the fitted pane geometry or the saved Manual rectangles.
If windows must come first, the review names their apps. The plan then changes
after the review, so Apply Here submits the layout instead of the reviewed plan.

DesktopNavigation validates the desktop order. DesktopRoute snapshots
the origin, the destination, the desktops of all displays and the Spaces
between, including full-screen Spaces. Only ordinary desktops get numbers.
Each step requires fresh evidence. The shortcut route checks
the exact system action and idle input, posts one key pair and waits for
both the key receipt and the expected desktop to settle. The first receipt
sets the input boundary for the next step. An unconfirmed post ends the
trip without another post or an activation request. Without a usable shortcut,
a verified app or exact window can request activation. A failed attempt never opens
Mission Control. The adapter uses the system Dock and WindowManager
Accessibility controls only during explicit creation. It checks the display,
button roles, control count and desktop order again before each press.

A confirmed creation presses Add once. A new ID must appear on the chosen
display with all previous IDs in their original order. Only then can the
coordinator press that desktop. A visit can reorder desktops, so arrival
checks the active ID and membership sets. The app waits for one settled
Space change before pairing a workspace or revalidating a window. No
automatic action retries a press or deletes an unconfirmed desktop.

`WindowPreviewAccess` separates opt-in from the macOS grant. `WindowThumbnails`
owns the visible rows and images for one panel. Opt-in reserves the space
for each picture. Icons appear while visible rows wait for permission.
The macOS adapter checks the grant off the main actor before enumerating
windows, before capture and before delivering an image. These checks do
not prompt. One check covers the start of a request and the window list
that follows it. Every capture has its own check before and after it. On return, cancellation and revocation take precedence over
a pending result. The app checks that the same row is still visible.
New visible requests keep their arrival order. A missing offscreen picture
can retry once after fresh requests. A stale callback cannot supply an image
to the retry or a recycled row.

A Dock item or desktop preview opens after the pointer rests on its target
for 230 ms. Once the pointer has been still for 50 ms, `WorkspaceRuntime`
reads the windows once and requests the pictures of the cards that will be in view. The panel takes
over this read and this `WindowThumbnails` session when it opens. A pointer
that keeps moving over a target requests nothing. `PointerRest` counts
movement within 4 pt as still. A window that
opens or closes before the panel makes it read again. If the pointer leaves or moves
to another target, or if the Dock, the desktop or a permission changes,
`dropPreparedPreview` closes the session and discards its pictures. No
picture outlives its hover. The first request of a session starts at once.
Later requests come from scrolling and wait 55 ms for rows that only pass
by. The window server draws one capture at a time, about 25 to 30 ms each,
whatever it shows. Windows on one display that do not overlap therefore share
one capture of that display, which names only those windows
(`WindowThumbnailProvider.batches`). Each window is cut out into its own
picture. A pixel that two windows share belongs to neither. If one of them
moved meanwhile, or a cut is empty, each window gets its own capture before the
windows that come later. Windows in one capture never
overlap each other, so a stack of windows needs one capture for each layer. A
window that crosses a display edge or is on another desktop always gets its
own. Three workers keep it busy during the permission checks and the title bar
read. At most three title bars are read at a time. More workers do not make it faster. A picture that arrives after its
card fades in over the icon. A discarded picture disappears at once.
The macOS adapter checks window identity and sharing state before
and after each ScreenCaptureKit request. General and the switching pages
use an asynchronous system preflight on appearance and reactivation. They
do not start capture or turn previews on.

For an inactive desktop, both the cross-desktop list and picture options
must be on. Existing opt-ins default to local pictures. Only verified
offscreen rows with one known inactive Space can request a remote
picture. The provider filters ScreenCaptureKit results by the original
window number, PID, bundle, layer and visibility. It does not add windows
to the inventory. The adapter verifies the original binding, process launch
and exact Space membership before capture and before accepting the image.
Turning off pictures from other desktops removes those images and pending
requests. Visible local pictures survive. Interrupted local requests can
resume. Revoking access or turning off previews clears both. The same session supplies
the Dock preview, desktop diagram or switcher currently on screen.

A desktop card without a picture states its reason. `DesktopPreviewContent`
compares the window read with the desktop membership of every known window.
**No windows** needs a complete read. A minimized window, a hidden app or a
window that BetterTile cannot read or draws no card for has its own text.
The window list does not include accessory apps or BetterTile itself.
A miniature has only the last layout of its desktop, and a layout leaves out
floating, fixed-size and excluded windows. `emptyDesktops` therefore keeps the
desktops where the last settled look found no visible window of any kind. There, a small
dashed outline stands where a window would be. A desktop that was not seen, or
that got a window since, shows its number only. An app can also open a new
window on a desktop that is not on screen. The outline then stays until the
next visit.

The Clear bar draws its reflection and rim inside its own edge. The system
glass supplies tint, blur and refraction. Drawers and previews keep a separate
backing for readability.

Hover lights the control under the pointer. Its label, icon and hit area
stay in place. The accent color marks the current desktop. Reduce Motion
turns off the hover and press animations.

The Dock drawer fits the number and type of rows up to 320 points.
It scrolls beyond that limit. The bottom edge
stays fixed above a horizontal Dock. Beside a vertical Dock, the drawer
stays centered on the pointer or control within the available bounds.
The panel and hover hit test share the same fitted frame. See [the privacy disclosure](SECURITY_DISCLOSURES.md#desktop-workspaces).
