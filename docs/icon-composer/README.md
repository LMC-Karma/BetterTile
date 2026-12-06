# App icon variants

Dark is the default app icon in Debug and Release, including Finder and the
installed app. Debug uses the matching Dark icon with a black DEBUG badge at the
bottom edge. All three Debug icons share one badge layer, above the panes.
Classic uses the existing [AppIcon.icon](../../Resources/AppIcon.icon) document.
[Ice Blue](../../Resources/AppIconIce.icon) derives from that document. It keeps
the pane outlines, corner radii, canvas, layer order, positions, and scale.
It uses a pale ice background, blue left panes, and a mint-to-teal right pane.
Inset SVG gradient contours create the thicker glossy rims inside the original
outlines. Pane translucency and shadow strength are adjusted for these colors.
The traffic-light SVG remains an exact copy. Each Debug copy adds the existing D
badge. Ice Blue places that badge above its opaque panes so it stays visible.
[Dark](../../Resources/AppIconDark.icon) uses the same foreground as Ice Blue
with a dark background. It is a separate choice, independent of the app's
appearance setting, and has a matching Debug copy.

Open any `.icon` document in Apple's Icon Composer. When changing source
geometry, copy those changes into the other five documents. Keep appearance
changes aligned within each base/Debug pair. Edit the pane SVG gradients to
adjust the Ice rim colors; Icon Composer retains the native glass and shadow
effects. `appIconVariantsPreserveSourceGeometry` checks the outlines, canvas,
composition, and matching Debug copies.

Settings → General → Startup has three buttons: Dark, Classic, and Ice Blue.
Each button contains its centered preview and name. A border and checkmark show
the selected choice. Tab moves between choices; Space or Return selects one.
Dark is the default. The local `BetterTileAppIcon` preference saves
Classic and Ice Blue across launches. Missing and unknown values use Dark. An
unknown value from a newer version stays saved. BetterTile saves `dark` only
while the pinned Dock tile must stay flat Dark; [Dark after the Dock
restarts](#dark-after-the-dock-restarts) has the rules. Debug and Release keep
their existing separate preferences and Debug retains its DEBUG badge.

Show Dock icon sits directly above the picker. The picker updates Finder even
when the Dock icon is hidden. Showing the Dock icon reapplies the saved choice.
Selecting an icon does not change Dock visibility.

The picker loads icons from Xcode's compiled asset catalog. The public AppKit
`NSApplication.applicationIconImage` API changes the running app's Dock icon.
The public `NSWorkspace.setIcon(_:forFile:options:)` API sets a custom Finder
icon on the running app's bundle. Selecting Dark removes the custom icon that
BetterTile wrote and restores the built-in icon in Finder and the Dock. Dock behavior follows
[Apple's documented Dock icon behavior](https://developer.apple.com/documentation/appkit/nsapplication/applicationiconimage).

An explicit or saved icon choice updates Finder. A launch without a saved
choice also runs the Finder step when a `BetterTileFinderIconRecord` exists, so
a copy of the app whose icon was recorded clears it after Dark was picked in
another copy. A fresh install leaves any custom icon set outside BetterTile
alone. After each Finder write, BetterTile saves a record in the local
`BetterTileFinderIconRecord` preference: the style, the app's build and path,
and, when it can read the written icon data, a SHA-256 digest of it. On a
launch, with Dark, and with Reset, BetterTile changes an existing
custom icon only when it can prove that it wrote it: the record's digest matches the icon in place, and for a launch
with a saved Classic or Ice Blue choice the record also names this app path. A launch with a saved Classic or Ice Blue choice writes when the bundle
has no custom icon, for example after an update replaced the app. When a custom
icon is in place, the launch keeps it, unless it is BetterTile's own icon of
another style or build. An icon of unknown ownership stays: an icon set in
Finder, an icon on a moved app, or an icon from before the record existed. An
explicit pick of Classic or Ice Blue in Settings always writes. Selecting Dark,
Reset to Default in Startup, and a launch with Dark saved remove the custom
icon only when its digest matches the record, also on a moved app. They keep
any other icon. They forget a record of this app path when the icon is not
BetterTile's, and keep the record when the icon data cannot be read now or the
record names another path, where another copy of the app may still use it. Finder updates
require a writable app bundle. A failed write keeps the saved choice and Dock
behavior; Settings shows an error after a failed selection or Reset. A failed
removal keeps the record, so the next launch tries again. It also saves `dark`
when no value is saved, so the plug-in draws flat Dark over the icon that
remains. BetterTile never requests elevated access or edits the app's signed
`Contents` directory.

On one Mac with Ice Blue saved and Show Dock icon on, the launch-time icon work
took about 197 ms on the main thread before this record (82 to 86 ms at launch
and 113 to 115 ms again 500 ms later for the Dock policy; four launches). With
the record it took about 93 ms on the first launch of a new copy and about
11 ms on later launches. The Dock policy now changes only the running app's
Dock icon.

### Pinned Dock tile

In a live check on macOS 27.0.1, a pinned Dock tile kept a picture cached in the
Dock session. It ignored later Finder icon changes,
`NSWorkspace.noteFileSystemChanged`, a new bundle modification date, and
`LSRegisterURL`. Without help, the tile showed the old icon after every quit,
at every launch until the app redrew it, and after the app was replaced, until
the next login. The app's Dock tile plug-in (`BetterTileDockTile`, public
`NSDockTilePlugIn`) draws the saved choice on the tile while BetterTile is not
running. The app posts `<bundle identifier>.appIconChanged` after each change,
and the plug-in redraws. It loads an image only when the saved choice
changes, and has no timer. The Dock connects the plug-in only after macOS
trusts the app ("trusted for binding"). A Debug build signed for development
fails the Gatekeeper assessment. It becomes trusted when it launches. After a
later Dock restart, one check found it untrusted and another found it still
trusted. In a later release check, the Dock refused the plug-in after a Dock
restart ("not trusted for binding") until BetterTile launched again. Meanwhile
the tile showed the same picture as before the restart. Without a saved
choice the plug-in leaves the Dock's own icon. With a saved choice the tile
shows a static image of that icon. For Classic and Ice Blue this matches the
running app's Dock icon. Without a saved choice, the Dock draws the pinned Dark
tile from the app bundle, and it follows the macOS icon style, including Clear
and Tinted. The plug-in draws a static Dark image while `dark` is saved, or a
value that a newer version saved. The pinned tile then shows the static image
while BetterTile is not running, and while it runs with Show Dock icon off.
That image does not follow the Clear or Tinted styles. The Dark picture in the
Settings picker stays a static image.

### Dark after the Dock restarts

A picture cached in the Dock session stays on the tile after the plug-in hands
the tile back. In Debug checks after Ice Blue → Dark and Classic → Dark, the
closed tile kept the alternate at 35 s, 2 min and 5 min, and after a launch and
quit. None of the five refresh calls tested removed it. A Dock restart cleared
it. The plug-in still responds in that state: a saved Classic drew Classic on
the closed tile. The Dock's helper processes change with every Dock restart, so
a rule keyed to the Dock session covers a picture held by the Dock or by a
helper.

So BetterTile keeps `dark` saved, and the plug-in keeps the flat Dark tile,
until the Dock has restarted. A second local preference,
`BetterTileDarkWaitsForDock`, holds `pending` or a Dock session identity: the
Dock's process identifier and its start time from `sysctl`. BetterTile compares
identities for equality only.

- Applying Classic or Ice Blue sets `pending`. While a value is saved, so does
  Dark when a custom Finder icon remains on the app (also after a failed clear),
  or when the Finder icon record names another copy that still has a custom
  icon, or whose icon BetterTile cannot look up (for example in a folder that
  BetterTile may not read). An own icon that BetterTile cannot look up counts as
  present too. The check of another copy skips the Desktop, Documents and
  Downloads folders, iCloud Drive, cloud storage folders and other volumes, so
  it does not look inside those locations. It also skips a copy reached through
  a symbolic link. A skipped copy counts as having no icon. `pending` never
  releases the flat Dark tile. Without a saved value, BetterTile writes neither
  preference, so an icon you set yourself after the release stays the Dock's
  picture.
- Clearing BetterTile's own icon, or forgetting the record of this copy with no
  icon left, sets the current session (`pending` when the Dock is not found).
  Either one writes `dark` when no value is saved, and never overwrites another
  value. Dark with `pending` saved and no custom icon sets the current session.
- A launch that finds a `dark` from an earlier version and no marker sets the
  current session. Most of those users tried another icon first, and the Dock
  may still hold it. After an update, the Dock draws Dark after the next login,
  not at the first launch.
- The first launch or Dark pick in a different Dock session removes `dark` and
  the marker, if no custom icon remains and no record names another copy with a
  custom icon. An explicit Dark pick or Reset with no marker and no custom icon
  removes `dark` at once. Reset never removes the marker by itself.

While the marker and Dark are saved, the Settings caption adds "A pinned Dock
icon follows after the Dock restarts, for example at the next login, once
BetterTile opens." A login normally starts the Dock first. When BetterTile
starts before any Dock runs, it waits for a Dock with key-value observing and
applies the icon once more. A Dock restart while BetterTile runs is seen at the
next launch or icon pick.

Three cases never release the flat Dark tile. Another copy of the app that
keeps Classic or Ice Blue at the recorded path and never opens again holds it:
open or delete that copy. A recorded path that stays unreadable holds it: open
or delete that copy, or restore access. A custom Finder icon left on the app
holds it: remove the custom icon. While `pending` is saved for one of these
reasons, the caption's Dock sentence is not true until the copy, access, or
icon is fixed. An unknown value from a newer version also keeps the flat Dark
tile. After a downgrade with such a value saved, the marker can stay and the
caption's Dock sentence can show until that newer version runs again.

A downgrade can also release the flat Dark tile early. An older version that
shows Classic or Ice Blue and then Dark leaves the marker as it was. When this
version then runs in the same Dock session, the old marker names a different
session, so it removes `dark` and the marker. The tile can then show the old
icon until the Dock restarts.

macOS lists the plug-in in System Settings → General → Login Items &
Extensions → Extensions, as "BetterTile — Dock Tile". When the Dock first loads
it, macOS shows the notification "Dock Tile Extension Added". BetterTile has no
switch of its own. With the Dock Tile switch off, the pinned tile shows the
bundle's primary icon while BetterTile is not running or runs with Show Dock
icon off; turning it on again
restores the saved choice. Observed with the Debug build on macOS 27.0.1.

Some places ignore the custom icon. On macOS 27.0.1 a Finder alias of the app
shows the bundle's primary icon; a symbolic link shows the custom icon. The
Cmd-Tab switcher and Stage Manager were not checked.

### Finder metadata and signature checks

An isolated signed test app on macOS 27.0.1 confirmed that custom Finder icons
add an `Icon` file with a trailing carriage return and Finder metadata at the
bundle root. Ordinary `codesign --verify --deep` still passes, and every file
under `Contents` remains byte-for-byte unchanged. Strict verification rejects
the Finder metadata with "resource fork, Finder information, or similar
detritus not allowed" while a custom icon is active. Clearing the icon through
`NSWorkspace.setIcon(nil, ...)` restores strict verification. Removing only the
root Finder metadata also removes the effective custom icon, so it cannot
preserve both the custom icon and strict verification.

This is a runtime customization. Release packaging and its strict signature
checks remain unchanged. BetterTile does not re-sign itself, replace icon
resources, edit Info.plist, or change Sparkle's validation. Sparkle 2.10.1's
`SUCodeSigningVerifier` uses ordinary all-architecture signature validation;
its delta hash in `SUBinaryDeltaCommon` excludes custom-icon resource data.
These source checks do not substitute for a full signed update test.
Finder custom icons are static images generated by AppKit; they do not retain
Icon Composer's live glass layers.

No new dependency, permission, networking, private API, or window mutation is
introduced. The existing local icon preference and generated Finder icon data
stay on the Mac. See [the security disclosure](../SECURITY_DISCLOSURES.md#app-icon-customization).

## Verification

The Finder integration test uses a disposable ad-hoc-signed app. It verifies
the actual icon change, unchanged signed contents, ordinary signature
validation, the expected strict-verification rejection of custom Finder
metadata, and restoration of strict validation after selecting Dark:

```sh
BETTERTILE_TEST_FINDER_ICON=1 swift test \
  --filter finderIconChangesPreserveSignedContentsAndRestoreThePrimaryIcon
```

It never launches the probe app or changes an installed app. The test is opt-in
because it uses native icon services. Unit tests inject the Finder operation
to cover missing resources, failed writes, restoration, and invalid targets.

The earlier icon-picker validation below predates Finder customization:

- Debug and Release Xcode builds with `CODE_SIGNING_ALLOWED=NO`.
- Swift tests with `--scratch-path /tmp/bettertile-picker-tests`: preference
  restoration (including Dark), fallback, geometry, and matching Debug copies.
- All three compiled icon names load in Release and Debug.
- Native picker interaction in an isolated app using the actual picker source
  and compiled icon catalog: click, Tab, Space, Return, and Dock visibility.
- The reported unchanged Dock icon was reproduced with Show Dock icon off.
  The maintainer confirmed that the running app changed to Ice Blue when the
  toggle was turned on. No Dock rendering API change was required.
- Light and dark picker captures and Apple-rendered icon previews are in
  [previews](previews). Icon exports use Icon Composer's `ictool` for macOS.
  Unsuffixed icon exports use design generation 26; `*-27.png` exports use
  generation 27. The final Ice source was also opened and checked in Icon
  Composer. These are review images, not runtime PNG resources.
- Full-app relaunch, live system appearance changes, and VoiceOver traversal
  remain manual checks. These builds are unsigned and are not distributed.
