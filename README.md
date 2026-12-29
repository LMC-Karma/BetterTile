<p align="center">
  <a href="https://lmc-karma.github.io/BetterTile/">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://lmc-karma.github.io/BetterTile/assets/identity/app-icon-native-dark-256.png">
      <img src="https://lmc-karma.github.io/BetterTile/assets/identity/app-icon-native-light-256.png" alt="BetterTile app icon" width="160" height="160">
    </picture>
  </a>
</p>

<h1 align="center" id="bettertile">BetterTile</h1>

<p align="center"><strong>Your windows working together</strong></p>

<p align="center">
  A free, open-source window manager for macOS.<br>
  Drag the edge between two windows and both resize together. Open a new window and Adaptive tiling makes room for it.<br>
  Add Tabbed panes, a Layout Wheel, and Saved Layouts that bring back a desktop's arrangement.
</p>

<p align="center">
  <a href="https://github.com/LMC-Karma/BetterTile/releases/latest"><strong>Download</strong></a>
  · <a href="https://lmc-karma.github.io/BetterTile/">Website</a>
  · <a href="#everything-it-does">Features</a>
  · <a href="#default-shortcuts">Shortcuts</a>
  · <a href="#install">Install</a>
  · <a href="#troubleshooting">Troubleshooting</a>
  · <a href="#faq">FAQ</a>
  · <a href="#private-by-default">Privacy</a>
  · <a href="https://github.com/LMC-Karma/BetterTile/issues/new?template=bug.yml">Report a bug</a>
  · <a href="SECURITY.md">Security</a>
</p>

<p align="center">
  <strong>This page describes the next release.</strong> The latest download, 0.7.4, does not yet have Desktop
  Workspaces,<br> Window Switcher, Desktop Bar, Window Previews, Glide, focus effects, Layout Wheel presets or the Features page.
</p>

<p align="center">
  <a href="https://github.com/LMC-Karma/BetterTile/releases/latest"><img src="https://img.shields.io/github/v/release/LMC-Karma/BetterTile?include_prereleases&label=release" alt="Latest release"></a>
  <a href="https://github.com/LMC-Karma/BetterTile/actions/workflows/ci.yml"><img src="https://github.com/LMC-Karma/BetterTile/actions/workflows/ci.yml/badge.svg" alt="CI status"></a>
  <a href="#what-you-need"><img src="https://img.shields.io/badge/platform-macOS%2026%2B-lightgrey.svg" alt="macOS 26 or later"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--3.0--or--later-blue.svg" alt="License: GPL v3 or later"></a>
  <a href="#bettertile-is-free"><img src="https://img.shields.io/badge/price-free-brightgreen.svg" alt="Price: free"></a>
</p>

<p align="center">
  Requires an Apple silicon Mac, macOS 26 or later, and Accessibility permission.<br>
  Signed with an Apple Developer ID and notarized by Apple.
</p>

<p align="center">
  <a href="https://lmc-karma.github.io/BetterTile/#overview">
    <img src="https://lmc-karma.github.io/BetterTile/assets/media/overview.jpg" alt="Watch the full BetterTile tour: snapping, linked resizing, Adaptive, Tabbed, the Layout Wheel, Saved Layouts, and multiple displays" width="800" height="450">
  </a>
  <br>
  <a href="https://lmc-karma.github.io/BetterTile/#overview"><strong>Watch the full tour · 38 seconds</strong></a>
</p>

<h2 align="center" id="everything-it-does">Everything it does</h2>

<p align="center">
  Feature demonstrations. For videos with playback controls, <a href="https://lmc-karma.github.io/BetterTile/#features">visit the website</a>.
</p>

<!-- Rendered product demonstrations of 0.6.0 (the interface has changed since), exported at 800 × 450 and 20 fps. The GIFs are hosted with the website on GitHub Pages. -->

<h3 align="center" id="resize-neighbours-together">Resize neighbours together</h3>

<p align="center">
  Drag the shared boundary between adjacent windows. Both windows resize together.<br>
  Choose <strong>Live Resize</strong> or a <strong>Resize Preview</strong> that applies when you release.
</p>

<p align="center">
  <a href="https://lmc-karma.github.io/BetterTile/#linked">
    <img src="https://lmc-karma.github.io/BetterTile/assets/media/gifs/bettertile-resize.gif" alt="Linked resizing demonstration: moving a shared boundary resizes neighbouring windows together" width="800" height="450">
  </a>
</p>

<h3 align="center" id="adaptive-tiling">Adaptive tiling</h3>

<p align="center">
  Open a window. Adaptive makes room in the layout while keeping movement and resizing to a minimum.<br>
  Swap windows, adjust the layout, or float a window out when it needs its own space.
</p>

<p align="center">
  <a href="https://lmc-karma.github.io/BetterTile/#bento">
    <img src="https://lmc-karma.github.io/BetterTile/assets/media/gifs/bettertile-adaptive.gif" alt="Adaptive demonstration: each new window takes a pane and the layout makes room" width="800" height="450">
  </a>
</p>

<h3 align="center" id="tabbed-panes">Tabbed panes</h3>

<p align="center">
  Group windows into resizable panes. Select a tab to bring its window forward.<br>
  Drag tabs between panes, or drag a floating window onto a tab bar to add it as a tab.
</p>

<p align="center">
  <a href="https://lmc-karma.github.io/BetterTile/#tabbed">
    <img src="https://lmc-karma.github.io/BetterTile/assets/media/gifs/bettertile-tabbed.gif" alt="Tabbed demonstration: tabs switch the visible window, a tab moves between panes, and a floating window joins a pane as a tab" width="800" height="450">
  </a>
</p>

<p align="center">
  <strong>Layout Gallery</strong> shows a picture of each pane layout and applies it to the whole display.<br>
  The <strong>+</strong> button opens an app straight into a pane. Tab bars can hide until you point at them.
</p>

<p align="center">
  <a href="https://lmc-karma.github.io/BetterTile/#tabbed">
    <img src="https://lmc-karma.github.io/BetterTile/assets/media/gifs/bettertile-layout-gallery.gif" alt="Layout Gallery demonstration: the gallery opens from the tab bar menu, previews a 2 × 2 grid, and applies it" width="800" height="450">
  </a>
</p>

<p align="center">
  Turn off Stage Manager for Tabbed. Pane assignments last for the current app session.<br>
  Cross-display tab dragging is unavailable.
</p>

<h3 align="center" id="saved-layouts">Saved Layouts</h3>

<p align="center">
  Save a desktop's arrangement and bring it back with one click. <strong>Undo Apply</strong> puts the windows back.<br>
  Each pane can prefer apps or an <strong>App Group</strong>. Bind a layout to a set of displays to apply it when they connect.<br>
  <em>Next release:</em> Apply also brings windows from other desktops and opens an app that is closed.<br>
  <a href="docs/SAVED_LAYOUTS.md#desktop-workspaces">Desktop Workspaces</a> lets you name a Space, set its default and remember a different arrangement.
</p>

<p align="center">
  <a href="https://lmc-karma.github.io/BetterTile/#saved-layouts">
    <img src="https://lmc-karma.github.io/BetterTile/assets/media/gifs/bettertile-saved-layouts.gif" alt="Saved Layouts demonstration: a layout applied from the menu bar panel arranges three windows, then Undo puts them back" width="800" height="450">
  </a>
</p>

<h3 align="center" id="layout-wheel">Layout Wheel</h3>

<p align="center">
  Hold Control + Option + Shift, choose a sector, and release. The center or Escape cancels.<br>
  The default wheel places windows and has <strong>Repair Layout</strong> at the bottom.<br>
  The <strong>Grouped</strong> style fans out groups such as Size, Thirds, Displays, Mode, and Choose Layout.
</p>

<p align="center">
  <a href="https://lmc-karma.github.io/BetterTile/#wheel">
    <img src="https://lmc-karma.github.io/BetterTile/assets/media/gifs/bettertile-wheel.gif" alt="Layout Wheel demonstration: the wheel opens at the pointer, places a window on the right half, then Repair Layout arranges the desktop" width="800" height="450">
  </a>
</p>

<p align="center">
  Configure the style, trigger, size, and actions on the Layout Wheel Settings page.<br>
  The optional Middle click trigger reserves unmodified middle-click system-wide while enabled.<br>
  Other apps receive that button again when you turn the option off.
</p>

<h3 align="center" id="more-ways-to-arrange-your-windows">More ways to arrange your windows</h3>

<p align="center">
  <strong>Drag snapping</strong><br>
  Drag a title bar toward an edge or corner. Preview the placement before you release.
</p>

<p align="center">
  <strong>Repair Layout</strong><br>
  Rebuild the current desktop's layout from its visible windows, with equal shares and no gaps.
</p>

<p align="center">
  <strong>Multiple displays</strong><br>
  <strong>Next Display</strong> and <strong>Previous Display</strong> make room on the destination and close the gap on the source.
</p>

<p align="center">
  <strong>Keyboard shortcuts and undo</strong><br>
  Place windows with <a href="#default-shortcuts">global shortcuts</a>, with duplicate checks for BetterTile actions.<br>
  Undo a placement to restore an earlier window frame.
</p>

<p align="center">
  <strong>Window Switcher</strong><br>
  Switch between single windows with Option-Tab or Command-Tab. It is off until you choose a shortcut.
</p>

<p align="center">
  <strong>Desktop Bar and Dock window previews</strong><br>
  Show your desktops beside the Dock or at a screen edge. Point to an app in the Dock to see its windows.
</p>

<p align="center">
  <strong>Focus effects</strong><br>
  A halo, a border or dimming shows which window has focus.
</p>

<p align="center">
  Turn each part on or off in <strong>Settings → Features</strong>.
</p>

<p align="center">
  <a href="https://lmc-karma.github.io/BetterTile/#snapping">Watch drag snapping</a>
  · <a href="https://lmc-karma.github.io/BetterTile/#more">Watch Repair Layout and multiple displays</a>
  · <a href="https://lmc-karma.github.io/BetterTile/#keyboard">Watch shortcuts and undo</a>
</p>

---

## Default shortcuts

These bindings are on in a new installation. Change or clear any of them in
**Settings → Shortcuts**. You can also give a shortcut to the modes, desktops,
Saved Layout commands and switches there. Drag snapping and the Layout Wheel have their own
Settings pages. In the table, ⌃ is Control, ⌥ is Option, and ⌘ is Command.

| Action | Shortcut |
| --- | --- |
| Left, right, top, or bottom half | ⌃⌥ with ← → ↑ ↓ |
| Top left, top right, bottom left, or bottom right quarter | ⌃⌥ with U, I, J, K |
| Left third, center third, right third | ⌃⌥ with D, F, G |
| Left two thirds, right two thirds | ⌃⌥ with E, T |
| Maximize | ⌃⌥↩ |
| Restore the previous size | ⌃⌥⌫ |
| Center | ⌃⌥C |
| Grow or shrink width | ⌃⌥= and ⌃⌥- |
| Next display, previous display | ⌃⌥⌘→ and ⌃⌥⌘← |
| Open the Layout Wheel (hold, pick a sector, release) | ⌃⌥⇧ |

Other actions, such as the sixths, Almost Maximize, Tabbed tab commands, and
height changes, have no default key. Assign them on the Shortcuts page.

Drag snapping is also on by default. Drag a title bar to an edge or corner:
left and right edges give halves, corners give quarters, and the top edge gives
Almost Maximize. Hold Option while dragging to skip snapping. A double-click on
a title bar maximizes the window when the double-click action in **System
Settings → Desktop & Dock** is **Do Nothing**.

---

## What you need

- An Apple silicon Mac with macOS 26 or later. Intel Macs are not supported by current releases.
- Accessibility permission to manage windows.
- Optional Screen Recording access for **Window Previews** and **Glide**
  window motion. Window Switcher and Desktop Bar also work with icons and
  titles. Without access, windows move without animation. Check both permissions
  in **Settings → General**. Desktop Bar uses macOS desktop numbers
  without any setup. To name a desktop or give it a default Saved Layout,
  open **Settings → Workspaces**.
- To build from source: Xcode 26.6 or later with its Metal Toolchain component. See [Development setup](docs/DEVELOPMENT.md).

## Install

1. [Download the latest beta](https://github.com/LMC-Karma/BetterTile/releases/latest).
   Open the `BetterTile-*-beta.dmg` and drag BetterTile into **Applications**.
2. Launch BetterTile. It is signed with an Apple Developer ID and notarized by
   Apple, so macOS asks once to confirm that you want to open an app downloaded
   from the internet. To check the download first, see
   [How do I verify the download?](#how-do-i-verify-the-download)
3. Choose **Open Accessibility Settings** and turn on BetterTile. If it is
   missing, drag BetterTile from the guide into the list or click **+** and
   choose BetterTile in Applications. Confirm if macOS asks.
4. Choose **Manual** to keep your windows in place, **Adaptive** to arrange
   them automatically, or **Tabbed** to group them as tabs. Start immediately
   or take the optional tour. You can skip the tour at any time.
5. To return later, open **Setup Assistant** from the BetterTile menu bar
   icon. If you chose **Set Up Later**, grant access before managing windows.

### Updates

BetterTile checks its GitHub-hosted update feed every four hours by default.
It shows release notes and asks before downloading or installing. Turn automatic
checks off in General Settings, or use **Check for Updates…** at any time.

Sparkle verifies each update's EdDSA signature against a public key built into
the app. This is separate from the app's macOS code signature. Since 0.7.0,
releases are signed with the same Developer ID, so macOS keeps your
Accessibility permission across updates. Betas 0.4.1 to 0.6.3 used a
self-signed certificate; the update to 0.7.0 needs one new Accessibility grant,
which its release notes explain.

### Build from source

Follow [Development setup](docs/DEVELOPMENT.md) to configure your free Personal
Team, open `BetterTile.xcodeproj`, and run the shared **BetterTile** scheme.
The Debug app has its own configuration and Accessibility grant, separate from
the public beta. `Package.swift` exposes supporting libraries only; the runnable
app comes from the Xcode project.

### Keeping Accessibility permission across rebuilds

Use your Personal Team in the gitignored `Config/LocalSigning.xcconfig` and keep
the bundle identifier unchanged. Ad-hoc signing changes the app's identity on
each rebuild. See [the signing guide](docs/DEVELOPMENT.md#2-sign-the-app-with-your-own-free-personal-team)
for setup and the one-time permission reset.

## Private by default

Window geometry and configuration stay on your Mac. BetterTile has no
advertising, behavioral tracking, or sale of user data. It explains
Accessibility permission before requesting it.

BetterTile moves and resizes your windows through public Apple APIs.
It uses [private observations](docs/SECURITY_DISCLOSURES.md#private-window-observations)
to identify windows, check minimum sizes and work with Spaces and Stage Manager.
On macOS 26 and 27, **Save Current Setup** and **Restore Setup** can use a
[temporary layer](docs/SECURITY_DISCLOSURES.md#save-and-restore-progress-panel)
to keep their progress screen still while desktops move. Only BetterTile's
own panel goes on this layer. It takes no screenshot and adds no permission.
BetterTile uses no code injection or SIP workaround.

The Dock uses a public macOS extension point to load BetterTile's Dock tile
plug-in. It can show Classic or Ice Blue on the pinned icon while BetterTile is
closed. With Dark, the default, it leaves the icon to the Dock. It reads your
saved icon choice, sets no preferences, opens no network connection and needs
no permission. To turn it off, open System Settings → General → Login
Items & Extensions, select By App under Extensions, click the info button next
to BetterTile, then turn off Dock Tile. See the [Dock tile plug-in
disclosure](docs/SECURITY_DISCLOSURES.md#dock-tile-plug-in).

BetterTile observes limited pointer and keyboard input for snapping, resizing,
and the Layout Wheel. **Update checks and downloads contact GitHub**, which
receives ordinary connection metadata. These requests send no window data,
configuration, analytics, telemetry, crash reports, or system profile.
**Send Feedback** opens a GitHub form with the app version and build in its
suggested title; it submits no issue automatically. **Copy Diagnostics** puts a
plain-text report of versions, displays, layout modes, window counts, and
settings on the pasteboard for a bug report. It contains no window titles, app
names, or file paths, and BetterTile sends nothing.

Read the [privacy notice](https://lmc-karma.github.io/BetterTile/privacy.html)
for how the website, the app, and bug reports handle data. Read
[Security and privacy](SECURITY.md) for the policy and vulnerability
reporting, and [Security disclosures](docs/SECURITY_DISCLOSURES.md) for the
input scope, network disclosure, private observations, and fallback behavior.

## Known limits

These come from macOS or from the design. There is no setting that changes them.

- **Windows stay on their desktop.** BetterTile does not move windows between
  macOS desktops.
- **Tabbed needs Stage Manager off.** With Stage Manager on, dragging a group
  moves only its front window.
- **Tab groups last until you quit.** Pane assignments, followed Saved Layouts
  and undo history belong to the current app session. You cannot drag a tab to
  another display.
- **Apps decide their smallest size.** Some windows have a minimum or fixed size,
  and BetterTile cannot make them smaller.

## Troubleshooting

Find what you see, then try the answer. Entries marked *Next release* are about
features that 0.7.4 does not have.

### Known problems, not fixed yet

- **The pinned icon still shows the old style after I choose Dark.** The Dock
  keeps the old picture until it restarts. Log out and in, then open BetterTile
  once. If the icon stays, remove a custom icon that you set in Finder, and open
  or delete other copies of BetterTile. Details are in the [Dock tile plug-in
  disclosure](docs/SECURITY_DISCLOSURES.md#dock-tile-plug-in).
- **A quick second click on the Desktop Bar does nothing.** *Next release.* While
  macOS slides to the new desktop, the bar moves away with the old one. Click
  again when the slide ends.
- **BetterTile does not switch to another desktop.** *Next release.* It presses the
  macOS shortcuts **Move left a space** and **Move right a space** for you. If they
  are off, the message has a button that opens Keyboard Settings. Turn them on
  under **Keyboard Shortcuts › Mission Control**. With several displays, keep the
  pointer on the display that you want to switch. A remote-desktop or
  virtual-machine app in front can take these keys for itself. Click another app
  first.
- **The switch passes other desktops.** *Next release.* With one display, turn on
  **Switch to Desktop 1** and the others in the same list. BetterTile then goes
  there directly.
- **A shortcut stops before the window moves.** *Next release.* With Glide on, the
  action stops if the window changes size just as you press the shortcut. Press it
  again.

### Permission

- **Windows do not move, but BetterTile is on in Accessibility.** In System
  Settings → Privacy & Security → Accessibility (macOS 27: **Device Control and
  Data Access**), remove BetterTile with **−**. Then open BetterTile, choose
  **Request Access…** in Setup and turn it on again. This also helps after an
  update from 0.6.3 or older.
- **I see icons but no window pictures.** *Next release.* Pictures need Screen
  Recording access and **Enable Window Previews…** in Settings → Window Previews.
  If macOS asks you to reopen BetterTile, do that first.

### Windows and layouts

- **Two previews appear when I drag a window to an edge.** macOS has its own edge
  tiling. Turn it off in System Settings → Desktop & Dock, or turn off **Drag
  snapping** in BetterTile.
- **A window leaves a gap or overlaps another one.** The app does not allow the
  smaller size. Give that window a larger pane, or float it.
- **A window does not join the layout.** Dialogs, file pickers and windows shown
  on several desktops float on purpose. Adaptive also floats windows that cannot be
  resized, and the seventh window on a desktop. Check Settings → Per-App Rules too.
- **The layout looks wrong.** Choose **Repair Layout** in the menu bar panel. It
  rebuilds the desktop from the windows you see.
- **A double-click on a title bar does not maximize.** BetterTile does this only
  when the double-click action in System Settings → Desktop & Dock is
  **Do Nothing**. Otherwise macOS handles it.
- **A glow appears around a window after I move it.** *Next release.* This is the
  focus halo. Change it in Settings → Window Layout → Focus effects.
- **My other displays turn dark.** *Next release.* Turn off **Dim other displays**
  in the same place.
- **Windows jump instead of gliding.** *Next release.* **Instant** is the default.
  Glide needs Screen Recording access.

### Shortcuts and mouse

- **All BetterTile shortcuts stopped working.** They pause while a shortcut field
  waits for keys. Open Settings → Shortcuts and press Escape. Then check that
  BetterTile keyboard shortcuts are on.
- **One shortcut does nothing.** macOS or another app uses the same keys.
  BetterTile cannot see every other app's shortcuts. Choose different keys.
- **Middle-click stopped working in other apps.** The **Middle click** trigger of
  the Layout Wheel reserves that button. Turn the trigger off.
- **⌘ Tab opens the macOS switcher.** *Next release.* macOS keeps the keys in a
  password field, while you hold a window by its title bar, and while a desktop
  takes more than two seconds to settle.

### Desktops

- **Saved Layouts or Workspaces?** *Next release.* **Save Current Layout** keeps
  the windows of one desktop as a layout that you can apply again on any desktop.
  **Save Current Setup** in Workspaces keeps all desktops at once. **Restore
  Setup** reopens the apps and restores the positions and modes.
- **Restore Setup or a layout did not bring everything back.** *Next release.* A short note
  names what was left out and why. Apps decide which documents they reopen. To
  move a window to another desktop, BetterTile needs **Use desktop shortcuts** in
  Desktop Bar settings and the shortcuts under **Mission Control** in the macOS
  Keyboard settings.

### Still stuck?

Choose **Copy Diagnostics** in the BetterTile menu and paste the result into a
[bug report](https://github.com/LMC-Karma/BetterTile/issues/new?template=bug.yml).
The report has no window titles, app names or file paths.

## How it compares

BetterTile is not the right tool for everyone. This is a short guide. Each
description comes from the other app's own public page as of November 2026, so
check that page for current details.

- **[Rectangle](https://github.com/rxhanson/Rectangle).** Keyboard shortcuts and
  drag snap areas for halves, quarters, and thirds, from a mature open-source
  project. It supports macOS 14 and later and installs with Homebrew. Pick it for
  simple, proven snapping or an older macOS. Pick BetterTile when you want
  linked resizing, Adaptive tiling, Tabbed panes, or Saved Layouts.
- **[Loop](https://github.com/MrKai77/Loop).** A radial menu triggered by a key
  press, with cycles, a resize preview, and stashing windows at the screen edge.
  It supports macOS 13 and later. BetterTile's Layout Wheel is similar. Pick
  Loop for an older macOS, cycles, or stashing. Pick BetterTile for the layout
  modes around the wheel.
- **[AeroSpace](https://github.com/nikitabobko/AeroSpace).** An i3-like tiling
  window manager. It uses its own virtual workspaces, not macOS Spaces, and a
  plain-text configuration and command line. Pick it for keyboard-first tiling
  that you script. BetterTile works with native Spaces, uses a menu-bar app
  and Settings, and does not move windows between desktops.
- **[Magnet](https://magnet.crowdcafe.com/) and [Moom](https://manytricks.com/moom/).**
  Magnet snaps windows into tiles by dragging, shortcuts, or the menu bar, and it
  is on the Mac App Store. Moom offers a pop-up palette, custom actions, and
  saved window layouts. Pick them if you prefer their approach. BetterTile's
  Saved Layouts and linked resizing cover similar ground.

BetterTile needs an Apple silicon Mac and macOS 26 or later, and its Tabbed mode
needs Stage Manager off. If one of those blocks you, pick one of the tools
above.

## FAQ

### Is BetterTile notarized?

Yes, since 0.7.0. Releases are signed with an Apple Developer ID and notarized
by Apple, and each app and disk image carries its notarization ticket. macOS
opens BetterTile after one confirmation, without **Open Anyway**. Sparkle also
checks each update's EdDSA signature against a public key built into the app.

Betas 0.4.1 to 0.6.3 were self-signed. After updating from one of them, grant
Accessibility once more: in System Settings → Privacy & Security →
Accessibility (on macOS 27: **Device Control and Data Access**), remove the old
**BetterTile** entry with **−**, then choose **Request Access…** in BetterTile's
Setup and turn it on.

### How do I verify the download?

Check who signed the app. Releases from 0.7.0 on are signed with BetterTile's
Developer ID and notarized by Apple. Drag BetterTile into **Applications**, then
run this before you open it:

```sh
spctl -a -vv /Applications/BetterTile.app
```

The output must say `accepted` and `source=Notarized Developer ID`. The
`origin` line must end with `(2BZVM9DDGQ)`, BetterTile's Apple Team ID. An app
signed by another team is not an official BetterTile release, even when macOS
accepts it. Earlier releases, including 0.5.2 for Intel Macs, were self-signed,
so this check does not apply to them; use the checksum below. To print only the Team ID, run
`codesign -dv /Applications/BetterTile.app 2>&1 | grep TeamIdentifier`. It must
print `TeamIdentifier=2BZVM9DDGQ`.

Every release also has a `.sha256` file beside each `.dmg`. Download both into
one folder, then run this in that folder:

```sh
shasum -a 256 -c BetterTile.dmg.sha256
```

Use the file name of the disk image you downloaded, for example
`BetterTile-0.7.0-beta.dmg.sha256`. The command prints `OK` when the file
matches. The checksum comes from the same release page as the download, so it
detects a damaged download. It does not prove who built the file; the signature
check above does.

### Does it run on an Intel Mac or on macOS before 26?

No current release does. Releases from 0.6.0 run only on Apple silicon Macs with
macOS 26 or later. The last release for Intel Macs is
[0.5.2](https://github.com/LMC-Karma/BetterTile/releases/tag/v0.5.2-beta). It
also needs macOS 26, and Intel Macs are not offered newer updates. No release
supports macOS before 26.

### What data leaves my Mac?

Only update checks and downloads contact a server, and that server is GitHub.
They send no window data, configuration, analytics, telemetry, crash reports,
or system profile. **Send Feedback** opens a GitHub form in your browser and
submits nothing by itself. Read [Private by default](#private-by-default), the
[privacy notice](https://lmc-karma.github.io/BetterTile/privacy.html), and
[Security and privacy](SECURITY.md).

### Can I turn off the private APIs?

To keep desktop lookup and turn off only the temporary layer, follow the
[progress panel instructions](SECURITY.md#private-apis). Save and Restore
then show a small card during desktop switches.

The broader switch below turns off the layer and the
[private window observations](docs/SECURITY_DISCLOSURES.md#private-window-observations).
Commands that need a verified desktop then become unavailable.
Some public calls still use undocumented system names, including Enhanced
accessibility. The
[API reference](docs/API_REFERENCE.md#switch-for-private-capabilities)
lists what changes and which controls are separate.

Quit BetterTile and run this command.

```sh
defaults write com.lmckarma.BetterTile disablePrivateAPIs -bool true
```

Open BetterTile again. To restore automatic use, run the following command
and relaunch BetterTile.

```sh
defaults delete com.lmckarma.BetterTile disablePrivateAPIs
```

### Where are my settings stored?

- Configuration: `~/Library/Application Support/BetterTile/configuration.json`.
- Layout Wheel presets, command shortcuts, and menu bar tiles:
  `Command Settings.json` in the same folder.
- Saved Layouts, App Groups, and display bindings: other files in
  `~/Library/Application Support/BetterTile/`.
- **Save Current Setup** stores workspace names, desktop positions, apps,
  window positions and modes in `Workspaces.json` beside the Saved Layouts
  folder. **Forget Setup…** clears these records. See
  [Workspaces and Restore Setup](docs/SAVED_LAYOUTS.md#desktop-workspaces).
- Some preferences: the `com.lmckarma.BetterTile` defaults domain, in
  `~/Library/Preferences/com.lmckarma.BetterTile.plist`.

A Debug build uses separate copies with `.debug` and `BetterTile Debug` names.
None of these files is uploaded.

### How do I uninstall BetterTile and reset its Accessibility permission?

1. Quit BetterTile from its menu bar icon.
2. If you turned on **Launch at login**, turn it off in **System Settings →
   General → Login Items**.
3. Delete BetterTile from **Applications**.
4. To remove its data, delete the `BetterTile` folder in
   `~/Library/Application Support/` and run
   `defaults delete com.lmckarma.BetterTile`.
5. To remove its Accessibility permission, run:

```sh
tccutil reset Accessibility com.lmckarma.BetterTile
```

To reset the permission without uninstalling, run the same command, then open
BetterTile and grant permission again.

If you allowed screen capture, you can also turn off BetterTile in
**System Settings → Privacy & Security → Screen & System Audio Recording**.

### Where do I get help or report a bug?

Report bugs and request features on
[GitHub Issues](https://github.com/LMC-Karma/BetterTile/issues/new/choose).
Report security problems as [SECURITY.md](SECURITY.md) describes, not in a
public issue.

<h2 align="center" id="bettertile-is-free">BetterTile is free</h2>

<p align="center">
  Free. No paid tier, subscription, trial, or features held behind a purchase.<br>
  Open source under the <a href="LICENSE">GNU GPL v3 or later</a>.<br>
  Use it, read it, fork it, and share modified versions under the same license.
</p>

<p align="center">
  <a href="https://github.com/LMC-Karma/BetterTile/releases/latest"><strong>Download BetterTile</strong></a>
  · <a href="https://lmc-karma.github.io/BetterTile/">Explore the website</a>
</p>

## Documentation

- [Development setup](docs/DEVELOPMENT.md) — build, sign, run, and test on your Mac.
- [Contributing](CONTRIBUTING.md) — branch, test, and pull-request workflow.
- [Architecture](docs/ARCHITECTURE.md) — layers, coordinates, window mutations, and Adaptive.
- [Domain glossary](CONTEXT.md) — shared BetterTile terms.
- [Release notes](https://github.com/LMC-Karma/BetterTile/releases/latest) — what changed in the latest beta. [All release notes](docs/releases/).
- [Beta releases](docs/RELEASING.md) — version, validate, sign, and publish an update.
- [Security and privacy](SECURITY.md) — permissions, networking, and reporting policy.
- [API reference](docs/API_REFERENCE.md) — public and private interfaces, uses and fallbacks.
- [Security disclosures](docs/SECURITY_DISCLOSURES.md) — per-feature privacy and security records.
- [Third-party notices](THIRD_PARTY_NOTICES.md) — upstream code, attribution, and terms.
- [Agent instructions](AGENTS.md) — build, test, and convention rules for coding agents.

## Acknowledgements

- **[Vorssaint](https://github.com/vorssaint/vorssaint-utils)** — an inspiration
  for BetterTile's settings window, menu panel and demand-based runtime
  lifecycle.
- **[Rectangle](https://github.com/rxhanson/Rectangle)** — a reference for
  event-driven window management on macOS.

<p align="center">Made by <a href="https://github.com/LMC-Karma">@LMC-Karma</a></p>
