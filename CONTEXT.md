# Domain glossary

Shared vocabulary for BetterTile's domain. Terms here name concepts, not Swift
types; code and documentation should use them consistently. Product text names
the modes Adaptive and Manual; code identifiers still use `bento`, `manual`,
and `ghost`.

## Layout Wheel

BetterTile's pointer-centered chooser for window actions, Repair Layout, desktop
Mode, Choose Layout and Commands. Window actions use a captured window; desktop
commands can target a display without a focused window. Custom style presents
one or two concentric levels around a cancel hub. Grouped style presents command
groups with child fans and supports a quick flick directly to a child.

_Avoid_: Snap Wheel, radial menu, Layout Dial

## Wheel preset

A named set of Layout Wheel contents: its slots, its layout (Custom or Grouped)
and its number of levels. Triggers, size and appearance belong to the wheel, not
to a preset. One preset is active, and it is the wheel that opens. A **swap**
shows the next preset in the open wheel. It never runs a command.

BetterTile brings three **built-in presets**: Windows, Balanced, and Layouts &
Desktops. The user can edit, rename, duplicate, move, delete and reset them. A deleted
built-in stays deleted until the user resets the Layout Wheel. An edited wheel
from an older version becomes the preset **My Wheel** and stays active.

_Avoid_: profile, page, wheel theme

## Command

One named action that the Layout Wheel, the menu bar panel, a shortcut and the
Desktop Bar run and explain in the same way. Window actions, modes, Saved
Layouts, desktops, workspaces, the saved setup and switches are commands. A
command that cannot run always gives its reason. A command that a surface
excludes also has a reason. A command has one icon on every surface. A Saved
Layout shows its own panes instead. The Layout Wheel shows one general icon for
every Saved Layout.

_Avoid_: shortcut action, menu action

## Feature

A part of BetterTile that the user can turn off on the Features page: Drag
Snapping, Linked Resizing, Layout Wheel, Window Switcher, Dock Window Previews,
Desktop Bar, Saved Layouts and Focus Effects. Window tiling and the menu bar
panel are the **base** and have no switch. A feature's switch is the setting on
its own page, never a second one. A feature that is **off** does no work and
keeps the user's settings and files. Its commands stay in their places, dimmed,
and give the reason, such as "Saved Layouts is off."

_Avoid_: module, plug-in, component

## Window mutation

An operation that changes what the user sees on screen: moving or resizing one
or more windows, or minimizing and restoring them. Multi-window mutations are
all-or-nothing in intent — if part of one fails, the rest is undone.

## Mutation outcome

The terminal meaning of one window mutation. Exactly one outcome describes
exactly one mutation, and nothing about it carries over to the next. A mutation
either **applied**, **failed** (nothing visible changed — every window that had
already moved was returned to where it started), or ended **degraded**.

## Degraded

A mutation failed *and* the attempt to undo it was itself incomplete, so at
least one window was left away from where it started. A degraded desktop is in
an unknown arrangement: automatic corrections stop until the user starts a new
transaction or asks for a repair.

## Ambient layout transition

The complete result of reconciling one display's observed windows with its
active layout session during a background desktop sweep. It either updates
bookkeeping without moving windows, places the lone window of an Adaptive
desktop when its latch fires, or proposes an Adaptive layout for the mutation
path to apply atomically. A Manual desktop never receives an automatic
single-window placement; Repair Layout places its lone window on request.

## Native Space

One macOS desktop reported by the validated native observation capability.
BetterTile pairs its process-local identity with a display to select a runtime
layout session. It never persists the identity.

## Desktop Workspace

A name for a Native Space on a display. The workspace can set a default
window mode for new sessions. A linked Saved Layout is a reusable arrangement
that the user can apply. Several workspaces can use the same layout.
Changing the default or linking a layout leaves open windows in place.

## Saved setup

One local save of the regular desktops on all connected displays. It keeps
workspace names and defaults, desktop positions, apps, window positions and
the mode on each desktop. **Save Current Setup** updates this save.
**Restore Setup** reopens missing apps, brings windows back to their desktops
and restores positions and modes. A desktop that did not change stays as it is.
Restore leaves out what it cannot bring back and names it at the end. A disconnected display keeps its last save. The question at launch starts nothing until the user chooses Restore.

## Desktop Bar

The optional control beside the visible macOS Dock. It switches desktops
on that display and opens windows, workspaces and Saved Layouts. Its
miniatures show window positions. **Window Previews** can show windows
when the pointer rests on an app in the Dock, independently of the bar.
Optional still pictures help identify windows in hover cards, window lists
and **Window Switcher**, the keyboard picker for individual windows.

## Stage group

The real windows represented by one Stage Manager thumbnail. BetterTile may
select one validated frontmost member for a drag. It does not create a layout
session for the group or synchronize the other members.

## Adaptive

A per-desktop layout mode that divides the work area among up to six visible
windows. Its layout is a tree of splits: a new window takes room from existing
panes, and a closed window gives its room back. A region of the tree without a
window, such as the rest of the screen after a half-screen snap, is an empty
slot.

_Avoid_: Bento (in product text)

## Repair Layout

A command that rebuilds the current desktop's layout from its visible windows.
On an Adaptive desktop, it picks the arrangement closest to the current
window frames, with equal shares and no empty slots. It ends Focus mode and resumes automatic
placement after a degraded mutation. With one window, it restores that
window's configured placement instead. On a Tabbed desktop, it rebuilds panes
and tabs from current windows and returns automatic floats that a pane can show.
In Manual, one window moves to its configured placement and the desktop stays
Manual; several windows are arranged and the desktop switches to Adaptive.

_Avoid_: Repair Bento, Repair Tabbed, Arrange with Bento

## Balance on new window

An Adaptive setting, off by default. After a new window joins, each partition
gives its children equal shares. A window that cannot shrink that far keeps
its minimum size. Tabbed is not affected.

## Tabbed

A per-desktop layout mode that divides the work area into panes and shows each
pane's windows as tabs. It is not native macOS window tabbing: BetterTile draws the tab strip and brings the
selected window forward.

_Avoid_: Tabs mode, stacking mode

## Pane

One rectangular region of a Tabbed layout. A pane has ordered tabs, at most
one selected tab, and stays visible when empty. The active pane receives newly
opened windows.

## Tab

A window that belongs to a pane. The pane's content region is shared by its
tabs. The selected tab's window is in front; the others stay open behind it.

_Avoid_: native tab (the tabs inside one application's window)

## Hidden tab

A tab that is not its pane's selected tab. It stays open behind the selected
tab, at its pane's window frame. Only the selected tab counts toward the pane's
minimum size, so selecting a larger hidden tab can grow its pane.

## Tabbed curtain

A single frosted surface behind all selected tabs on a Tabbed display. It
covers hidden tabs, including portions that extend beyond their panes.

## Floating window

A window on a managed desktop that the active layout leaves in place. The user
can float a window out of Adaptive or out of a Tabbed pane. BetterTile floats
popup windows, such as file pickers and dialogs, and windows that appear on
several Spaces. On an Adaptive desktop it also floats windows that cannot be
resized or moved, and a seventh window. On a Tabbed desktop it floats a window
that no pane can show, even after boundaries adapt. A floating window keeps
its own frame until the user returns it to the layout, for example by dragging
it into a Tabbed pane as a tab. A dragged window joins a Tabbed pane only as
its selected tab; a window that the pane cannot show stays floating.

## Automatic float

A floating window that Tabbed or Adaptive floated on its own, for example a
window that no pane can show, or a seventh Adaptive window. Tabbed returns it to
a pane when a pane can show it. It checks on each entry to Tabbed, once about
1 second after the window floats, again when the pane layout changes, and when
the user chooses Repair Layout. A window the user floated never returns on its
own.

## Focus mode

A temporary Adaptive arrangement that shows one window and minimizes its peers.
Maximize, Almost Maximize, Center, and Center & Resize enter Focus mode. The rule
is the same from the keyboard, the Layout Wheel, the menu, a title-bar double
click, or a drag. Restore, the same action again, or restoring a peer from the
Dock ends it and returns the previous Adaptive layout after the peers return.
Another of the four actions resizes the window and keeps its peers away. Repair
Layout also brings the peers back. A partition shortcut ends Focus mode before
applying the requested partition. Saving or restoring your setup ends it on every
desktop. Save Current Layout and Update from Current Desktop end it on that
desktop. Applying a Saved Layout ends it on that desktop, and on another desktop
only if a window for the layout comes from there.

Outside Focus mode, Restore returns a tiled Adaptive window to its pane. In its
pane already, it stays there and the Result pill says so. A tiled window never
floats over its peers after Restore.

## Tabbed preset

A starting pane arrangement for Tabbed: Single Pane, 2 Columns, 2 Rows,
Main + 2, or 2×2 Grid. The user picks the default in Settings. It applies when
a desktop enters Tabbed from Adaptive or first enters from Manual. Keep
Adaptive panes preserves the Adaptive arrangement instead. Returning from
Manual restores the last tab groups.

## Minimum size

The smallest size a window accepts. Applications rarely report it, so
BetterTile measures each new window with a brief size probe and learns from
sizes a window refuses. Each application keeps a seed: the latest measurement
from any of its windows. A new window plans with the seed until it is measured,
and the seed is dropped when the application quits.

## Resize Preview

A resize feedback mode for shared dividers. During the drag, BetterTile draws
the new frames and moves no window. Release applies the previewed layout, and
Escape cancels it.

_Avoid_: Ghost Preview

## Manual

A per-desktop mode that leaves windows where they are, while BetterTile's
snapping and linked resizing remain available.

_Avoid_: Native (as a mode name)

## Live Resize

A resize feedback mode for shared dividers. Windows follow the divider during
the drag. Escape returns them to their frames from before the drag.

## Window motion

The animation setting for a snap or another discrete layout change.
**Instant** is the default. It places the window without a picture.
**Glide** moves a picture while the real window goes to its final frame.
It needs approval to include the visible background in the snap area.

## Focus effects

What marks the window you work in: the **Focus halo**, the **Focus border**
and **Dim other windows**. Each has its own setting, and one switch turns all
of them off. The halo is brief. The border stays on the window with keyboard
focus in any app that has a Dock icon. The dimming stays with it, or lasts
about a second and a half.

## Focus halo

A brief outline around the window that received focus. The default shows
it after a BetterTile action: the Window Switcher, a window preview, a
shortcut, the Layout Wheel, a menu command, the Repair Layout icon, a
title-bar double click, or Saved Layout Apply. A drag shows no halo, because
the pointer already marks the window. The halo can also follow every focus
change or stay off.

## Focus border

A steady line around the focused window: thin, medium or thick, and solid,
gradient or glowing. It sits outside the window and moves inside where a
screen edge, the menu bar or the Dock would hide it. A drag hides it until
the window rests. A Glide carries it along.

## Dim other windows

A darker desktop behind the focused window. **Keep dimmed** sets how long it
stays: **Always**, or **Briefly**. Brief dimming comes with each Focus halo.
With the halo off, it comes with each focus change.

## Result pill

A short message capsule that reports the outcome of a user action on its
display, such as "Pane added" or "Couldn’t apply layout". A failure pill can
add a second line that gives the reason. The pill dismisses itself after a
moment. A Saved Layout result pill offers **Details** and, when available, **Undo**.
It stays while the pointer is over it.
**Result pills** in General defaults to **Only problems** (warnings and
failures). **Always** adds successes. **Never** hides routine results.
Saved Layouts keeps its results and Undo in every case. Save Current Setup
and Restore Setup have their own progress and completion screen under all
three settings. **Copy Diagnostics** always confirms success or failure.
It is unavailable while a workspace command uses that screen.

## Saved Layout

A local file that describes a shape and ordered pane preferences for one
current desktop of one display. It stores app bundle IDs, App Group references,
relative geometry, mode and related layout settings, not window or desktop
identities, titles or documents.

## App Group

A named, ordered list of apps shared by Saved Layouts. An App Group is flat and
can be used as an item in a pane preference. Always include “App” in its name
to distinguish it from a Layout Wheel group or a Tabbed tab group.

## Pane preference

An ordered list of apps and App Groups that a Saved Layout prefers for a pane.
An empty list accepts any eligible window. Preferences do not require an app to
be open.

## Followed layout

An applied Saved Layout whose preferences guide new windows into matching empty
panes until following ends or the user selects **Stop**. It exists only in the
current session.

## Display set

The exact group of connected displays, identified by each display's identity
(UUID, or vendor, model, and serial number), not by resolution or position. A
display binding ties one Saved Layout to one display of one display set. A set
with an extra or a missing display is a different set.

## Automatic Apply

An Apply that BetterTile starts when a bound display set connects, or when the
Mac wakes for a binding with **Also after wake**. It runs only for an exact
match, waits for macOS and BetterTile to finish settling, and stops when the
user presses a mouse button or key. It uses eligible windows on the target display and never opens an app.

## Apply

The operation that arranges windows using a Saved Layout on one display's current
desktop. When the user starts it, it first brings the windows that the panes miss:
minimized or hidden ones, ones from another desktop or display, and new ones of an
app that is closed. An app that cannot come leaves only its own pane, with a short
note. Automatic Apply uses only the windows that are on the target display.
Escape cancels through the final input checkpoint before session commit,
including input queued during frame writes. Once final validation and session
commit begin, a later Escape does not cancel that Apply. Cancellation restores
the original frames while the desktop owner remains valid.
An automatic Apply shows no result while the screen is locked or this user's
session is inactive. If windows were left changed, it shows one result when
the user returns. Incomplete recovery explains that Undo or Repair Layout is needed.
Undo restores the previous session and frames while the session structures of the
touched desktops have not changed. It goes to those desktops first. Mode, preset, Repair
Layout, and pane membership changes expire Undo. A repeat that leaves every window
and the session as they were keeps the original Undo checkpoint. A later Apply that
leaves a window in another place or changes a session replaces its previous checkpoint.

Saved Layouts can also Apply from the menu bar panel, the Layout Wheel, the
Desktop Bar drawer or a Mac-local per-layout shortcut. The drawer uses the
desktop of its own display. The other routes use the focused managed window's screen,
else a display remembered from real focus or a user action in this app session.
They refuse when no such target exists. Settings keeps its independent On:
picker. The routes share Apply and Undo.
