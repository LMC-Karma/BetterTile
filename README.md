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
  Snap two windows side by side. Drag their shared edge to give one more room while the other makes space.
</p>

<p align="center">
  <a href="https://github.com/LMC-Karma/BetterTile/releases/latest/download/BetterTile.dmg"><strong>Download the beta for Mac</strong></a>
  · <a href="https://lmc-karma.github.io/BetterTile/">Website</a>
  · <a href="#everything-it-does">Features</a>
  · <a href="#default-shortcuts">Shortcuts</a>
  · <a href="#install">Install</a>
  · <a href="#try-two-windows">First resize</a>
  · <a href="SUPPORT.md">Help</a>
  · <a href="#troubleshooting">Troubleshooting</a>
  · <a href="#faq">FAQ</a>
  · <a href="#private-by-default">Privacy</a>
  · <a href="https://github.com/LMC-Karma/BetterTile/issues/new?template=bug.yml">Report a bug</a>
  · <a href="SECURITY.md">Security</a>
</p>

<p align="center">
  <a href="https://github.com/LMC-Karma/BetterTile/releases/latest">Release notes and checksums</a>
  <a href="https://github.com/LMC-Karma/BetterTile/actions/workflows/ci.yml"><img src="https://github.com/LMC-Karma/BetterTile/actions/workflows/ci.yml/badge.svg" alt="CI status"></a>
  <a href="#what-you-need"><img src="https://img.shields.io/badge/platform-macOS%2026%2B-lightgrey.svg" alt="macOS 26 or later"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GPL--3.0--or--later-blue.svg" alt="License: GPL v3 or later"></a>
  <a href="#bettertile-is-free"><img src="https://img.shields.io/badge/price-free-brightgreen.svg" alt="Price: free"></a>
</p>

<p align="center">
  Requires an Apple silicon Mac, macOS 26 or later, and Accessibility permission.<br>
  Signed with an Apple Developer ID and notarized by Apple.
</p>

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

1. [Download BetterTile.dmg](https://github.com/LMC-Karma/BetterTile/releases/latest/download/BetterTile.dmg).
   Open the disk image, drag BetterTile to **Applications** and launch it from
   there. You can [verify the download](#how-do-i-verify-the-download) first.
2. In Setup, choose **Open Accessibility Settings**. In **System Settings →
   Privacy & Security**, look for **Accessibility** on macOS 26 or **Device
   Control and Data Access** on macOS 27.0–27.2. On macOS 27.3 or later, check
   **Accessibility** or **System & App Protection Override**. Follow the pane
   macOS opens for BetterTile.
3. Turn on BetterTile. If macOS offers **Choose Apps**, select the apps you
   want to manage. If BetterTile is missing, drag it from the guide into the
   list or use **+** to choose it from Applications. Return to Setup and choose
   **Check Again** if the page still asks for access.
4. Choose **Manual** to place windows yourself, **Adaptive** to tile them
   automatically or **Tabbed** to group them in panes. The tour is optional.
   To return later, right-click the BetterTile menu bar icon and choose
   **Setup Assistant…**. You can also go to **Settings → General → Open
   Setup Assistant…**.

### Try two windows

1. Start in **Manual**. Open two resizable windows on the same desktop.
2. Focus the first and press **Control–Option–Left Arrow**. Focus the second
   and press **Control–Option–Right Arrow**. You can also drag each title bar
   to the middle of the corresponding screen edge and release at the preview.
3. Drag the edge between the windows. **Resize Preview** shows the proposed
   sizes. Release to resize both windows, or press **Escape** to cancel.

Those are the defaults. Check **Settings → Shortcuts** for your keys and
**Settings → Features** for Linked Resizing. [Get help](SUPPORT.md) or
[troubleshoot a shortcut or missing permission](#troubleshooting).

<p align="center">
  <a href="https://lmc-karma.github.io/BetterTile/#linked">
    <img src="https://lmc-karma.github.io/BetterTile/assets/media/resize.jpg" alt="Two windows side by side with a shared edge. Watch linked resizing." width="800">
  </a><br>
  <a href="https://lmc-karma.github.io/BetterTile/#linked">Watch linked resizing</a>
  · <a href="https://lmc-karma.github.io/BetterTile/#overview">Watch the overview</a>
</p>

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

<h2 id="everything-it-does">Everything it does</h2>

<h3 id="resize-neighbours-together">Resize neighbours together</h3>

Use [Linked Resizing](https://lmc-karma.github.io/BetterTile/#linked) to move
a shared edge. **Resize Preview** applies the change on release.
**Live Resize** changes the windows during the drag.

<h3 id="adaptive-tiling">Adaptive tiling</h3>

[Adaptive](https://lmc-karma.github.io/BetterTile/#bento) makes room as you
open windows. It tiles up to six windows. A seventh floats. You can swap
windows, adjust the layout or float a window yourself.

<h3 id="tabbed-panes">Tabbed panes</h3>

Group windows in [Tabbed panes](https://lmc-karma.github.io/BetterTile/#tabbed).
Drag a tab between panes, drag a floating window onto a tab bar, or use
**+** to open an app in a pane. **Layout Gallery** applies a pane layout to
the display. Turn off Stage Manager first. Tab groups last until you quit.
You cannot drag tabs between displays.

<h3 id="saved-layouts">Workspaces and Saved Layouts</h3>

- **[Workspaces](docs/SAVED_LAYOUTS.md#desktop-workspaces)** remembers apps,
  window positions and modes across desktops. **Restore Setup** reopens
  available apps. Each app decides which documents to open. Two documents
  from the same app can trade places when their windows reopen. After a
  restart, BetterTile matches desktops by position on each display. Press
  **Escape** or choose **Cancel** in Workspaces to stop. Completed changes
  stay in place.
- **[Saved Layouts](https://lmc-karma.github.io/BetterTile/#saved-layouts)**
  keeps an arrangement for one desktop. **Apply** can open apps or bring
  windows from other desktops. [**Undo Apply**](docs/SAVED_LAYOUTS.md#apply)
  can reverse eligible moves,
  including a direct move between displays. Apps stay open. Windows brought
  from other desktops can stay on the destination desktop.

<h3 id="layout-wheel">Layout Wheel</h3>

Hold **Control–Option–Shift**, point to an action on the
[Layout Wheel](https://lmc-karma.github.io/BetterTile/#wheel) and release.
Return to the center or press **Escape** to cancel. In **Settings → Layout
Wheel**, change the trigger, size, style and commands. The optional middle
click trigger reserves unmodified middle clicks system-wide until disabled.

<h3 id="more-ways-to-arrange-your-windows">More ways to arrange your windows</h3>

- [Drag a title bar](https://lmc-karma.github.io/BetterTile/#snapping) to a screen
  edge or corner. Use [shortcuts](#default-shortcuts) to place a window or undo a placement.
- [Repair Layout](https://lmc-karma.github.io/BetterTile/#more) rebuilds the current
  desktop’s layout from visible windows. In Manual with several eligible
  windows, it switches that desktop to Adaptive. **Next Display** and
  **Previous Display** move a window between displays.
- **Window Switcher** switches individual windows. Choose Option–Tab or
  Command–Tab to enable it. **Desktop Bar** shows desktops near the Dock or
  a screen edge. Point at a Dock icon to see the app's windows.
- Use a halo, border or dimming to mark the focused window. Choose which
  features run in **Settings → Features**.

[Watch more demos](https://lmc-karma.github.io/BetterTile/#features) ·
[See shortcuts and Undo](https://lmc-karma.github.io/BetterTile/#keyboard)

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
input scope, network disclosure, private APIs and fallback behavior.

## Known limits

- **Moving windows between desktops needs desktop shortcuts.** Restore Setup
  and Apply use your macOS Mission Control shortcuts. With **Use desktop
  shortcuts** off, BetterTile leaves windows on their current desktop.
- **Tabbed needs Stage Manager off.** With Stage Manager on, dragging a group
  moves only its front window.
- **Tab groups last until you quit.** Pane assignments, followed Saved Layouts
  and undo history belong to the current app session. You cannot drag a tab to
  another display.
- **Apps decide their smallest size.** Some windows have a minimum or fixed size,
  and BetterTile cannot make them smaller.

## Troubleshooting

### Known problems, not fixed yet

- **The pinned icon still shows the old style after I choose Dark.** The Dock
  keeps the old picture until it restarts. Log out and in, then open BetterTile
  once. If the icon stays, remove a custom icon that you set in Finder, and open
  or delete other copies of BetterTile. Details are in the [Dock tile plug-in
  disclosure](docs/SECURITY_DISCLOSURES.md#dock-tile-plug-in).
- **A quick second click on the Desktop Bar does nothing.** While
  macOS slides to the new desktop, the bar moves away with the old one. Click
  again when the slide ends.
- **BetterTile does not switch to another desktop.** It presses the
  macOS shortcuts **Move left a space** and **Move right a space** for you. If they
  are off, the message has a button that opens Keyboard Settings. Turn them on
  under **Keyboard Shortcuts › Mission Control**. With several displays, keep the
  pointer on the display that you want to switch. A remote-desktop or
  virtual-machine app in front can take these keys for itself. Click another app
  first.
- **The switch passes other desktops.** With one display, turn on
  **Switch to Desktop 1** and the others in the same list. BetterTile then goes
  there directly.
- **A shortcut stops before the window moves.** With Glide on, the
  action stops if the window changes size just as you press the shortcut. Press it
  again.

### Permission

- **Windows do not move.** In **System Settings → Privacy & Security**,
  [open the pane for your macOS version](#install). Turn on BetterTile.
  If you chose individual apps, include both apps you want to resize.
  In **BetterTile → Settings → General**, use **Review Access…** and
  **Check Again** if available. If Setup still asks for access, choose
  **Check Again** there. Test a regular, resizable window in each app.
  Check **Settings → Per-App Rules** for exclusions. If the grant still
  has no effect, quit BetterTile and
  [reset only its Accessibility permission](#reset-access) before trying again.
  If you updated from an early self-signed beta, you may need to
  [replace its old permission entry](#is-bettertile-notarized).
- **I want to try linked resizing again.** Follow [Try two windows](#try-two-windows)
  on a Manual desktop. Allow both apps if macOS offers individual access.
- **I see icons but no window pictures.** Pictures need Screen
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
  rebuilds the desktop from the windows you see. In Manual with several
  eligible windows, it changes this desktop to **Adaptive**.
- **A double-click on a title bar does not maximize.** BetterTile does this only
  when the double-click action in System Settings → Desktop & Dock is
  **Do Nothing**. Otherwise macOS handles it.
- **A glow appears around a window after I move it.** This is the
  focus halo. Change it in Settings → Window Layout → Focus effects.
- **My other displays turn dark.** Turn off **Dim other displays**
  in the same place.
- **Windows jump instead of gliding.** **Instant** is the default.
  Glide needs Screen Recording access.

### Shortcuts and mouse

- **All BetterTile shortcuts stopped working.** They pause while a shortcut field
  waits for keys. Open Settings → Shortcuts and press Escape. Then check that
  BetterTile keyboard shortcuts are on.
- **One shortcut does nothing.** macOS or another app uses the same keys.
  BetterTile cannot see every other app's shortcuts. Choose different keys.
- **Middle-click stopped working in other apps.** The **Middle click** trigger of
  the Layout Wheel reserves that button. Turn the trigger off.
- **⌘ Tab opens the macOS switcher.** macOS keeps the keys in a
  password field, while you hold a window by its title bar, and while a desktop
  takes more than two seconds to settle.

### Desktops

- **Saved Layouts or Workspaces?** **Save Current Layout** keeps
  an arrangement you can apply on another desktop. **Save Current Setup**
  records several desktops across displays. Check desktop order before
  restoring after a restart. [See what Restore and Undo can change](#saved-layouts).
- **Restore Setup or a layout did not bring everything back.** Check the result
  for completed steps and any problems BetterTile could identify. Apps decide
  which documents they reopen. To move a window to another desktop, BetterTile
  needs **Use desktop shortcuts** in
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
  that you script. BetterTile works with native Spaces and lets you manage
  desktops from the menu bar and Settings.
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

Betas 0.4.1 to 0.6.3 were self-signed. If you updated from one of them
and the old entry still blocks access, [open the permission list](#install).
Remove the old **BetterTile** entry with **−** and allow the copy in
Applications. You can request access again in Setup.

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
5. To remove its Accessibility permission, use the command below.

<h4 id="reset-access">Reset only BetterTile’s Accessibility permission</h4>

Quit BetterTile and run this command in Terminal.

```sh
tccutil reset Accessibility com.lmckarma.BetterTile
```

If you kept the app, open BetterTile and grant access again. This step keeps
your BetterTile settings and saved layouts.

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

## Build from source

Follow [Development setup](docs/DEVELOPMENT.md) to configure your free Personal
Team, open `BetterTile.xcodeproj`, and run the shared **BetterTile** scheme.
The Debug app has its own configuration and Accessibility grant, separate from
the public beta. `Package.swift` exposes supporting libraries only. Build the
app with the Xcode project.

### Keeping Accessibility permission across rebuilds

Use your Personal Team in the gitignored `Config/LocalSigning.xcconfig` and keep
the bundle identifier unchanged. Ad-hoc signing changes the app's identity on
each rebuild. See [the signing guide](docs/DEVELOPMENT.md#2-sign-the-app-with-your-own-free-personal-team)
for setup and the one-time permission reset.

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
