# BetterTile API reference

This is the inventory of external interfaces used by BetterTile, its two
libraries and the Dock tile plug-in. It groups public calls by operation.
Each private symbol, selector and undocumented convention has a named
entry. A public function can take an undocumented input. The two have
different compatibility guarantees.

Use the [security disclosures](SECURITY_DISCLOSURES.md) for the user-facing
effects of each feature. See [Security rules for changes](../SECURITY.md#rules-for-changes)
before proposing a new interface.

## Find an integration

| Task | Public API or dependency | Private or undocumented part |
| --- | --- | --- |
| Move, resize or focus a window | [Accessibility and application control](#accessibility-and-application-control) | [Window numbers and minimum sizes](#private-symbols-in-release-builds), [Enhanced accessibility and full screen](#undocumented-names-behind-public-calls) |
| Follow Spaces and display changes | [Window order, displays and desktops](#window-order-displays-and-desktops) | [Space membership and Stage Manager](#private-symbols-in-release-builds) |
| Switch windows or create a desktop | [Shortcuts and pointer input](#shortcuts-and-pointer-input) | [Mission Control identifiers, desktop shortcuts and shortcut handling](#undocumented-names-behind-public-calls) |
| Save or restore a setup | [Storage and preferences](#storage), [launching apps](#nsworkspace-and-other-applications), [progress](#panels-drawing-and-animation) | [Space membership](#private-symbols-in-release-builds), [temporary panel layer](#save-and-restore-progress-panel) |
| Show pictures or animate a snap | [Screen Recording](#still-pictures-and-screen-recording), [panels and rendering](#panels-drawing-and-animation) | [Exact identity](#private-symbols-in-release-builds) |
| Draw the Desktop Bar | [Appearance and animation](#appearance-graphics-and-motion) | [Desktop order](#private-symbols-in-release-builds), [Dock position](#undocumented-names-behind-public-calls) |
| Set the app icon | [Dock tile plug-in and Finder](#app-icon-and-dock-tile) | [Finder conventions](#other-system-conventions) |
| Manage access and privacy | [Permission flows](#permission-flows), [runtime support and diagnostics](#runtime-support-and-diagnostics) | [What the private API switch covers](#switch-for-private-capabilities) |
| Check for updates or send feedback | [URLs and network](#urls-and-network), [Sparkle](#sparkle) | No private API required |

## How to keep this current

Consult the maintainer before adding a dependency or using a new private
or undocumented interface. Get written approval for the exact scope.
An existing call is not approval for a new use. When an integration changes,
update this reference and the matching disclosure. Include the operation,
read or write access, required permission, build and OS limits, validation,
failure behavior, and a source link. Test both the available and unavailable
paths. Check that any test-only symbols are absent from standard builds.

This inventory covers runtime integration points. It excludes tools, tests,
ordinary language features and individual view modifiers that do not add
an integration. Required system frameworks ship with the minimum supported
macOS. Where an operation has no alternate implementation, the entry gives
the resulting behavior or identifies the required facility.

## Private and undocumented APIs

BetterTile uses public Apple APIs by default. This section covers runtime
lookups and undocumented system conventions. The approval rules are in
[SECURITY.md](../SECURITY.md#private-apis). The feature records are in
[SECURITY_DISCLOSURES.md](SECURITY_DISCLOSURES.md).

The entries fall into two groups.

1. **Private symbols in release builds.** BetterTile finds them at run time and
   never links them. A missing symbol never stops launch.
2. **Undocumented names behind public calls.** The call is public. Apple does
   not document the name, the value or the effect that BetterTile relies on.

These interfaces send no data off the Mac. They add no new permission.

### Switch for private capabilities

Set `disablePrivateAPIs` to turn off the gated features, then quit and
reopen BetterTile. For BetterTile Debug, use the domain
`com.lmckarma.BetterTile.debug`.

```sh
defaults write com.lmckarma.BetterTile disablePrivateAPIs -bool true
```

BetterTile reads the switch at launch for exact window identity, Space
observation, Stage Manager groups and the minimum-size attributes. Glide
and the [Save and Restore progress panel](#save-and-restore-progress-panel)
also check it during use.
**Copy Diagnostics** reports only whether the switch is set.

To restore automatic use, remove the key with
`defaults delete com.lmckarma.BetterTile disablePrivateAPIs` and relaunch.

With the switch on, BetterTile makes these changes.

- Save and Restore cannot create a temporary layer. To turn off only
  the layer, set `disableSetupPanelLayer` and relaunch. See the
  [panel switch](../SECURITY.md#private-apis).
- Windows are matched by process and frame instead of an exact number.
- Glide uses Instant.
- Tabbed shows no shared curtain. Unsafe order repairs do not run.
- Window previews keep app icons.
- Window Switcher and Desktop Bar show no verified windows on other desktops.
- Desktop Bar has no numbers or miniatures. Its Settings page says why.
- Desktop Workspaces actions that need a verified desktop do not start.
  **Add a Desktop…** also stops, because it needs the Space observation.
- Saved Layouts cannot capture, update, apply or undo an arrangement without
  a verified desktop. The saved layouts and setup remain on disk.

The switch does not cover the names in
[Undocumented names behind public calls](#undocumented-names-behind-public-calls).
Those rows state their own controls. The switch does not change any
macOS permission or public extension setting.

### Private symbols in release builds

The [progress panel](#save-and-restore-progress-panel) has separate approval
for six private calls that make changes. The following read-only
observations were approved for macOS 26 in
[issue #32](https://github.com/LMC-Karma/BetterTile/issues/32) and in
[Where the Space observation is used](SECURITY_DISCLOSURES.md#where-the-space-observation-is-used),
which lists each feature, when it reads and why.

| Name | Purpose | Gate and validation | Failure and fallback |
| --- | --- | --- | --- |
| `_AXUIElementGetWindow` in HIServices ([source](../Sources/BetterTileMacOS/WindowObservationSupport.swift)) | Joins an Accessibility window to its WindowServer number. Tabbed order, divider coverage, previews, Glide and Space membership use this number. | Found once at launch with `dlsym` on the process handle. The image is not checked. A number is used only after a WindowServer record with the same process, layer zero and the expected on-screen state confirms it. | An error or a zero number gives no identity. BetterTile logs the fallback once and matches windows by process and frame. |
| `AXMinSize`, `AXMinimumSize` ([source](../Sources/BetterTileMacOS/AccessibilityWindowSystem.swift)) | Read the minimum window size that an app states. | Requested in the same batched read as the frame. A value must be finite, positive and no larger than the display. | A missing or invalid value is ignored. The default and learned minimums apply. |
| `SLSMainConnectionID`, `SLSCopyManagedDisplaySpaces`, `SLSCopySpacesForWindows` in SkyLight ([source](../Sources/BetterTileMacOS/NativeDesktopObservationProvider.swift)) | Read the current Space on each display, the desktop order, full-screen Spaces and the Spaces of known window numbers. Bento sessions, Window Switcher, Desktop Bar, Desktop Workspaces, Glide and desktop creation use this observation. A Saved Layout or setup command also reads the Spaces of the layer-0 windows on screen, to notice that another desktop slides in. | `dlopen` of SkyLight, then `dlsym` of each name. There is no version check beyond the macOS 26 minimum. Every display and Space record must parse with typed IDs and cover every display. Membership requests use mask `0x7`. Only Space types 0 and 4 enter the desktop order, and type 4 marks a full-screen Space. | One malformed value rejects the whole observation. BetterTile then infers sessions from public data and logs the fallback once. A window without membership stays unknown to the layouts. The picker and Desktop Workspaces leave out a window that WindowServer places on no Space and that no app reported. They also leave out a window that was off screen while its Space showed, if its app answered without it. A window on several Spaces floats. |
| `AXWindowIDs` on `com.apple.WindowManager` ([source](../Sources/BetterTileMacOS/StageManagerGroupResolver.swift)) | Resolves a dragged Stage Manager thumbnail to one real window. | Reads only the group, list and button path, at most 8 groups, 4 lists and 20 buttons. Each ID must be a unique positive 32-bit number. A targeted WindowServer read must show layer zero and a known owner that is not WindowManager or BetterTile. The frontmost valid member wins. | Ordinary hit-testing applies. If the member has no Accessibility window, the thumbnail drag ends. The path follows Rectangle's `StageUtil.swift`, as recorded in [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md). |

For Saved Layouts and setup commands, [`desktopMotion(checking:)`](../Sources/BetterTileMacOS/AccessibilityWindowSystem.swift)
compares the normal-level window numbers from `CGWindowListCopyWindowInfo` with
their Space membership. It skips BetterTile overlays. When no normal window
identifies the current desktop, the same list tells whether a known window
is still on screen at another level. A minimized window can retain its Space
and does not indicate motion. When the only sign of a switch is a missing
window, the command can check the same launch's public `AXWindows` list
twice. It uses the Accessibility references and window numbers already
known for that launch. A failed read or an unknown reference cannot
explain a departure. The check reads no titles or pixels.
If the public window list is missing, a waiting command tries again.
It cannot take a failed read as proof that the desktop has stopped moving.
A missing or invalid topology prevents a command that needs a verified desktop. These checks
apply to Debug and Release on macOS 26 and later.
[Provider tests](../Tests/BetterTileMacOSTests/NativeDesktopObservationProviderTests.swift)
cover the off switch and malformed replies.
[Command tests](../Tests/BetterTileAppTests/SavedLayoutGatheringTests.swift)
cover a missing desktop observation during a user request.
[Waiting tests](../Tests/BetterTileAppTests/SavedLayoutWaitingTests.swift)
cover desktops with only minimized, always-on-top or recently closed windows.
They also check that an unreadable window list preserves the setup and Undo.

The four observations above are read only. Window numbers, Space IDs and Accessibility hashes stay
in memory with the owning process and its launch. Logs record availability
and one fallback reason. They never record titles, identifiers, desktop
topology or Stage Manager contents.

### Save and Restore progress panel

The [approved layer](SECURITY_DISCLOSURES.md#save-and-restore-progress-panel)
is available in standard Debug and Release on macOS 26 and 27. Only
**Save Current Setup** and **Restore Setup** can request it.
[SetupPanelSession](../Sources/BetterTileMacOS/SetupPanelSession.swift)
resolves all nine SkyLight symbols at runtime, including cleanup. It uses
`CGWindowListCopyWindowInfo` for just the new panel's number and owner.
It checks both off switches, the connection and the AppKit window identity
before creating the layer and before attaching. A failed check or missing
symbol selects the compact AppKit card during desktop travel. The card also
handles the result. A click, input wait or stalled step can retire a working
layer early. No screen capture or new permission is required.

| Calls | Purpose and limit |
| --- | --- |
| `SLSMainConnectionID`, `SLSCopyManagedDisplaySpaces` | Require a live connection and a readable list of managed Space IDs. Reject a layer ID in that list. |
| `SLSSpaceCreate`, `SLSSpaceSetAbsoluteLevel`, `SLSShowSpaces` | Create a type 1 non-user Space, set level 0 and show only the new layer. |
| `SLSSpaceAddWindowsAndRemoveFromSpaces` | Attach only the fresh BetterTile panel, after checking the AppKit object and process ID. The mask is `0x7`. |
| `SLSCopySpacesForWindows` | With mask `0xf`, require exactly one membership for the panel and match the new layer ID. |
| `SLSHideSpaces`, `SLSSpaceDestroy` | After ordering the panel out, retire only this layer on its original connection, including when verification fails. |

### Undocumented names behind public calls

These names ship in release builds. Each call is a public Apple API.

| Name | Purpose | Effect and control | Failure and fallback |
| --- | --- | --- | --- |
| `AXEnhancedUserInterface` on another app ([source](../Sources/BetterTileMacOS/EnhancedInterfaceLedger.swift)) | Some apps, mostly Chromium based, place a window imprecisely while this attribute is on. | **Writes.** Before a frame write, BetterTile reads the attribute. Only when it is on, BetterTile turns it off, once for each app in a write batch. **Restore After Moving**, the default, turns it on again after the batch. **Leave Disabled** keeps it off until the app relaunches. Choose in General → Compatibility → Enhanced accessibility. `disablePrivateAPIs` does not affect it. | A failed switch-off is logged. The frame write continues and nothing is restored. A switch-on that a busy app cannot answer waits. BetterTile tries it again before the next write batch or observer refresh, and once more at quit. Other switch-on failures are logged and not retried. An app that quit is dropped. |
| `AXFullScreen` ([source](../Sources/BetterTileMacOS/AccessibilityWindowSystem.swift)) | Recognizes a native full-screen window. | Read in the batched window read. `disablePrivateAPIs` does not affect it. | A normal snapshot treats a missing value as false. A type 4 Space can also identify full screen. |
| `orientation` and `autohide` in `com.apple.dock`, and the Dock's Accessibility list ([source](../Sources/BetterTileMacOS/DockSpace.swift), [source](../Sources/BetterTileMacOS/DockCompanionObserver.swift)) | Measure the Dock edge and thickness for the work area. Desktop Bar and Dock previews also read tile frames and the URL of a hovered tile. | Read only. Work-area reads of the list run at most once a second, and only when **Leave space for Dock** is on or the Dock does not hide. BetterTile reads no Dock item names. | A missing key means the bottom edge and no auto-hide. A failed list read keeps the last thickness, which BetterTile saves for each edge in its own defaults as `dockThickness.<edge>`. |
| `AppleActionOnDoubleClick`, `AppleMiniaturizeOnDoubleClick` in the global domain ([source](../Sources/BetterTileMacOS/TitleBarDoubleClickController.swift), [source](../Sources/BetterTileApp/SettingsShell.swift)) | BetterTile maximizes or restores a window on a title-bar double click only when the system action is Do Nothing. BetterTile's own windows follow the system action. | Read only. | A missing value follows the macOS default, which is Zoom, or Minimize when the older key is true. |
| `AppleInterfaceStyle` and the distributed notification `AppleInterfaceThemeChangedNotification` ([source](../Sources/BetterTileMacOS/LayoutWheelLiquidAdapter.swift), [source](../Sources/BetterTileMacOS/LayoutWheelLiquidPreview.swift)) | The Layout Wheel follows the system light or dark appearance, even when BetterTile's Settings override the app appearance. | Read and observe only. The notification only triggers a redraw. | A missing value means light. Public appearance and color notifications also refresh the wheel. |
| Mission Control identifiers `mc`, `mc.display`, `mc.spaces`, `mc.spaces.list`, `mc.spaces.add` ([source](../Sources/BetterTileMacOS/MissionControlNavigation.swift)) | **Add a Desktop…** and **Create Desktop for…** create a desktop after confirmation. | **Writes.** BetterTile opens `/System/Applications/Mission Control.app`, sends `AXPress` to Add once, then presses the new desktop's button once. It inspects only `com.apple.WindowManager` and `com.apple.dock`, each a single process under `/System/Library/CoreServices/`. It needs the Space observation, a frame match for the display, an enabled button, Accessibility access, Secure Input off and an unchanged topology before each press. It never uses a localized title or a screen coordinate. | It checks up to 45 times at 70 ms intervals. A changed or missing tree cancels the operation. A press that times out counts as sent and is never repeated, so a desktop can still appear. BetterTile never removes a desktop. |
| `x-apple.systempreferences:` pane IDs `com.apple.preference.security?Privacy_Accessibility`, `?Privacy_ScreenCapture`, `com.apple.Desktop-Settings.extension` and `com.apple.Keyboard-Settings.extension` ([source](../Sources/BetterTileApp/SetupAssistantView.swift), [source](../Sources/BetterTileApp/WindowPreviewAccess.swift), [source](../Sources/BetterTileApp/SwitchingSettings.swift)) | Open the System Settings pane that a permission, Dock setting or desktop shortcut needs. | Opens System Settings only. | If Setup cannot open the Desktop & Dock pane, it opens System Settings. The other buttons have no fallback. |
| Action numbers 79, 81 and 118 to 133 of `AppleSymbolicHotKeys` in `com.apple.symbolichotkeys` ([source](../Sources/BetterTileMacOS/DesktopShortcutTravel.swift)) | Find the keys for **Move left a space**, **Move right a space** and **Switch to Desktop 1** to **16**. The public list `CopySymbolicHotKeys` says which keys are on, but not what they do. | Read only. Before each step, and when Settings shows the missing shortcuts. BetterTile presses keys only when the preference and the public list agree and the keys are the standard ones. **Use desktop shortcuts** turns the key presses off. `disablePrivateAPIs` does not affect the read. | A missing entry means the macOS default: the two arrows on and the numbers off. An unreadable or changed value means that BetterTile presses nothing. |
| `AppleSpacesSwitchOnActivate` in the global domain, `workspaces-auto-swoosh` and `mru-spaces` in `com.apple.dock` ([source](../Sources/BetterTileMacOS/DesktopShortcutTravel.swift)) | Know whether macOS shows the desktop of an app that comes to the front, and whether it keeps the desktops in order. | Read only, before a visit. | A missing value means the macOS default, which is on for all three. When macOS does not follow apps, BetterTile activates none for a visit. |
| Command-Tab session event tap ([source](../Sources/BetterTileMacOS/CommandTabShortcut.swift)) | The optional Command-Tab replacement consumes the shortcut before the system switcher sees it. | Public `CGEvent.tapCreate` at the head of the session. Apple does not document that this order suppresses the system switcher. | When macOS disables the tap, BetterTile cancels the open gesture and enables the tap again. A check every 5 seconds finds a tap that stopped without a callback. If enabling fails, Command-Tab returns to macOS and BetterTile starts a new tap after 250 ms, with longer delays up to 30 seconds. A tap without Accessibility trust closes. |

### Other system conventions

- [App icon handling](../Sources/BetterTileApp/BetterTileApp.swift) uses the
  Finder convention of an `Icon\r` file and the `..namedfork/rsrc` path
  to recognize the custom icon it wrote. An unverifiable record cannot
  authorize removing an unrelated icon. See [App icon and Dock tile](#app-icon-and-dock-tile).
- The foreground bundle identifier `com.apple.loginwindow` indicates a
  locked or unavailable session. This observation does not unlock a Mac.
  Secure Input checks remain independent.

## Public macOS APIs in BetterTileMacOS

[WindowCoordinator](../Sources/BetterTileMacOS/WindowCoordinator.swift) owns
window mutations on the main actor. Its
[Accessibility adapter](../Sources/BetterTileMacOS/AccessibilityWindowSystem.swift)
talks to other apps. A public function can also take an undocumented attribute,
preference key or system UI identifier. The public function alone gives no
compatibility guarantee for those inputs.

### Accessibility and application control

- **Permission.** Application Services (`ApplicationServices`) provides `AXIsProcessTrusted` and
  `AXIsProcessTrustedWithOptions`. Routine checks leave
  `AXTrustedCheckOptionPrompt` off. An explicit request can turn it on.
  Losing all access stops window observation and management. On macOS
  27.3 and later, builds with the 27.3 SDK use
  `kAXTrustedCheckOptionTargetBundleIdentifier` to check a candidate bundle
  and `kAXTrustedCheckTargetAllApplications` to describe the grant in
  Settings. These checks are advisory. Builds using older SDKs show that
  access can vary by app. Every build treats `kAXErrorAPIDisabled` during
  focus lookup as a refusal, including in a multi-attribute response.
- **Find windows.** AppKit supplies `NSWorkspace.runningApplications`,
  `frontmostApplication` and `didActivateApplicationNotification`.
  [RunningApplicationLookup](../Sources/BetterTileMacOS/RunningApplicationLookup.swift)
  falls back from `NSRunningApplication(processIdentifier:)` to the running
  list. BetterTile checks the launch as well as the process ID (PID).
  `AXUIElementCreateApplication`, `AXUIElementCreateSystemWide`,
  `AXUIElementCopyElementAtPosition` and `AXUIElementGetPid` identify the
  app and the window under a drag. Hit testing follows `kAXWindowAttribute`
  or walks `kAXParentAttribute`.
- **Read state.** `AXUIElementCopyAttributeValue` and
  `AXUIElementCopyMultipleAttributeValues` read `kAXWindowsAttribute`,
  focused and main windows, geometry, title, role, subrole, modal and
  minimized state, and button availability. These distinguish ordinary
  windows, dialogs, sheets and floating windows. Titles support live labels.
  `CFEqual` and `CFHash` help match elements to observations.
  `AXValueGetType` and `AXValueGetValue` decode geometry. Malformed batch
  results can fall back to individual reads. `AXUIElementSetMessagingTimeout`
  bounds calls. Repeated stalls delay further inventories of that app.
- **Observe changes.** `AXObserverCreate`, `AXObserverAddNotification` and
  `AXObserverRemoveNotification` track window creation, focus, movement,
  resize, destruction, minimization and restoration. Core Foundation's
  `CFRunLoopAddSource` and `CFRunLoopRemoveSource` manage the source
  returned by `AXObserverGetRunLoopSource` on the main run loop.
  [Observer repair](../Sources/BetterTileMacOS/WindowObservationSupport.swift)
  and fresh inventories cover missed notifications. A failed read alone
  cannot confirm a close.
- **Move, resize and minimize.** `AXUIElementIsAttributeSettable` checks
  capabilities. `AXValueCreate` packages points and sizes.
  `AXUIElementSetAttributeValue` writes `kAXPositionAttribute`,
  `kAXSizeAttribute` or `kAXMinimizedAttribute`. A
  [minimum size probe](../Sources/BetterTileMacOS/MinimumSizeProbing.swift)
  can request 1 × 1 points, read the accepted size, then restore and check
  size and position. Failed batches attempt rollback. Incomplete recovery
  can leave the layout degraded.
- **Focus and close.** Activation can set `kAXMainAttribute`,
  `kAXFocusedWindowAttribute` and `kAXFrontmostAttribute`.
  `NSRunningApplication.activate(options:)` is a fallback request.
  `AXUIElementPerformAction` raises a window with `kAXRaiseAction` or
  presses its close button with `kAXPressAction`. A close timeout can mean
  the app is waiting for a save decision. BetterTile does not repeat it.
- **Request a window.** For a running app,
  [Add App](../Sources/BetterTileMacOS/ApplicationWindowRequest.swift) inspects
  `kAXMenuBarAttribute` and reads bounded lists of children with
  `AXUIElementCopyAttributeValues`. It checks titles, enabled state,
  `kAXMenuItemCmdCharAttribute`, `kAXMenuItemCmdModifiersAttribute` and
  `AXUIElementCopyActionNames`. It rechecks a unique recognized command
  before pressing it. It never types Command-N. A press cannot identify
  which window will arrive. On all supported builds, Restore and Apply
  recheck the active desktop and the windows before the press. If macOS
  returns no observation and the check blocks the press, they can retry
  the lookup once. A failed press never triggers a second press.
  Before confirming an app has no windows for reopen, BetterTile
  checks both `AXUIElementGetAttributeValueCount` on
  the window list and the full WindowServer list. On all supported builds,
  Restore and Apply also recognize Finder's desktop when it is the only
  entry. For the verified Finder process, `AXUIElementCopyAttributeValues`
  reads up to two entries. `AXUIElementGetPid` and `kAXRoleAttribute`
  must confirm one scroll area owned by Finder. A second count must
  still give one. This check needs no title or contents. An unreadable
  list, a different owner or role, or another entry blocks the exception.
  WindowServer can still veto the request on any desktop.
  [Window inventory tests](../Tests/BetterTileMacOSTests/AccessibilityWindowSystemTests.swift)
  cover the fallback.

### Window order, displays and desktops

- **WindowServer metadata.** Core Graphics (`CoreGraphics`) supplies
  `CGWindowListCopyWindowInfo` with `.optionAll` or `.optionOnScreenOnly`
  and `.excludeDesktopElements`. BetterTile uses
  `CGWindowListCreateDescriptionFromArray` for selected numbers. While a
  [Focus halo](../Sources/BetterTileMacOS/FocusHaloController.swift) plays,
  a public `NSView.displayLink` reads the bounds and on-screen state of that
  one window up to 60 times a second. No read runs without a halo. The
  [Focus border](../Sources/BetterTileMacOS/FocusFrameController.swift) uses
  the same read after a possible move, until its window rests for 0.4 seconds.
  When the focus moves, or the focused window can have been raised, during a
  Glide, it also asks with
  `.optionOnScreenAboveWindow` which windows are above the picture.
  [The ID array](../Sources/BetterTileMacOS/WindowObservationSupport.swift)
  uses `CFArrayCreate` with raw window IDs. The
  [stack reader](../Sources/BetterTileMacOS/WindowStackReading.swift)
  uses `kCGWindowNumber`, `kCGWindowOwnerPID`, `kCGWindowLayer`,
  `kCGWindowBounds`, `kCGWindowIsOnscreen` and `kCGWindowAlpha` to check
  presence, overlap and front-to-back order. These reads take no pictures.
  PID and frame can correlate windows when exact identity is missing.
  Operations that require an exact match can decline. A
  [Stage group](../Sources/BetterTileMacOS/StageManagerGroupResolver.swift)
  drag validates candidate owners and order or falls back to hit testing.
- **Restoring empty desktops.** On all supported builds, Restore reuses
  the last full `.optionAll` read to check where a visible app with
  unread windows can have windows. The check needs exact window identity.
  Restore groups window numbers by process and app. It can still verify
  other desktops if the app has a visible normal-layer window and no
  offscreen normal-layer window. Both checks use the minimum size of
  80 by 48 points to exclude menu bar strips.
  An offscreen window that meets that minimum still counts if its opacity
  is missing or zero. A missing row, duplicate number, unknown app or window
  without a known desktop blocks this exception. No additional lookup
  runs against WindowServer. The [window list tests](../Tests/BetterTileMacOSTests/WindowObservationSupportTests.swift)
  and [Restore tests](../Tests/BetterTileAppTests/WorkspaceRoundTripTests.swift)
  check both the exception and the fallback.
- **Display geometry.** `NSScreen.screens`, `frame`, `visibleFrame`,
  `backingScaleFactor` and `NSScreenNumber` describe the screens.
  The [coordinate converter](../Sources/BetterTileMacOS/CoordinateConverter.swift)
  maps AppKit coordinates to top-left logical points.
  `CGDisplayRegisterReconfigurationCallback` and
  `CGDisplayRemoveReconfigurationCallback` manage change notifications.
  `CGGetActiveDisplayList`, `CGDisplayBounds` and `CGDisplayCopyDisplayMode`
  refresh the arrangement. Missing modes use `CGDisplayPixelsWide` and
  `CGDisplayPixelsHigh`. A failed list read falls back to AppKit.
- **Display identity.** `CGDisplayCreateUUIDFromDisplayID` and
  `CFUUIDCreateString` associate reconnected displays and
  [desktop aliases](../Sources/BetterTileMacOS/NativeDesktopObservationProvider.swift).
  The provider imports ColorSync and makes no color profile calls. The
  [display set reader](../Sources/BetterTileMacOS/DisplayFingerprintReader.swift)
  skips mirrors and screens without UUIDs. It uses `CGDisplayMirrorsDisplay`,
  `CGDisplayVendorNumber`, `CGDisplayModelNumber`, `CGDisplaySerialNumber`,
  `CGDisplayIsBuiltin` and `NSScreen.localizedName`. Saved Layout display
  bindings keep these identifiers locally.
- **Dock.** [Dock space](../Sources/BetterTileMacOS/DockSpace.swift) reads
  the Dock list frame and can reuse a remembered thickness. It reads
  Dock orientation and auto-hide settings through `UserDefaults`.
  The preference keys are undocumented.
  [Desktop Bar and hover](../Sources/BetterTileMacOS/DockCompanionObserver.swift)
  check the list, item role, parent and frame. App hover can read
  `kAXURLAttribute` to match a running bundle without opening the URL.
  [DockSession](../Sources/BetterTileMacOS/DockSession.swift) checks the
  Dock PID and start time with Darwin `sysctl` (`CTL_KERN`, `KERN_PROC`,
  `KERN_PROC_PID`). This detects restarts. Key-value observation of
  `runningApplications` can wait for the Dock at login.
- **Create a desktop.** [Mission Control](../Sources/BetterTileMacOS/MissionControlNavigation.swift)
  uses `NSWorkspace.open` and checks Accessibility roles, identifiers,
  display bounds and enabled actions in the system UI. The hierarchy can
  change. Only creation opens the overview. BetterTile presses Add at most
  once, verifies the addition and can press the new desktop once.
- **Visit a desktop.** BetterTile has two routes to another desktop.
  [Desktop shortcuts](../Sources/BetterTileMacOS/DesktopShortcutTravel.swift)
  press a shortcut that macOS has for its desktops. `CopySymbolicHotKeys`
  lists the keys that are on. `CGEvent(keyboardEventSource:virtualKey:keyDown:)`
  and `CGEvent.post(tap:)` send one key pair per step.
  `CGPreflightPostEventAccess` checks the access, which comes with
  Accessibility. This is the only code that posts key events.
  The other route activates an app with `NSRunningApplication.activate(options:)`
  or `kAXFrontmostAttribute`, and macOS shows the app's desktop. The app needs
  a verified window there. Before each step,
  `IsSecureEventInputEnabled` and `CGEventSource.secondsSinceLastEventType`
  check for Secure Input and newer keyboard, mouse button or scroll input.
  Saved Layout and setup commands use the same elapsed times to check the
  age of the last key press when the user chooses a command. A key in the
  previous 400 ms can precede the first visible sign of a switch. Keys in
  the previous 1.5 seconds can still be queued. BetterTile skips the age
  check during Secure Input. While waiting for a switch, a layout command
  also checks for later input so it can stay on the chosen desktop.
  [Arrival tests](../Tests/BetterTileAppTests/LayoutArrivalTargetTests.swift)
  cover clicks and shortcuts before visible motion, late notices and
  Secure Input.
  `NSEvent.pressedMouseButtons` checks for held buttons.
  `CGEventSource.flagsState` checks the hardware and login session for
  modifiers. A hardware modifier always blocks travel. After one second
  without a modifier change, a session-only flag expires. A hardware flag
  on its own then allows Save Current Setup to read windows in place.
  [Input tests](../Tests/BetterTileAppTests/WorkspaceInputWaitTests.swift)
  cover release, a persistent flag, Secure Input and interrupted visits.
  `CGEventSource.counterForEventType` confirms that only the posted pair
  arrived. A visit from Desktop Bar, Window Switcher or a Dock preview
  never moves the pointer. Save Current Setup, Restore Setup, an Apply that
  prepares its desktop or brings windows, and an Undo Apply, a Save Current
  Layout or an Update from Current Desktop that goes back to its desktop put it on
  the display whose desktops must change with `CGWarpMouseCursorPosition`, and back at
  the end. If a password field has the keyboard on the way,
  [they take it](../Sources/BetterTileMacOS/PasswordFieldFocus.swift) with a key
  `NSPanel` and `NSApplication.activate(ignoringOtherApps:)`, and give it back
  with `NSRunningApplication.activate(options:)`.
- **Move a window to another desktop.** Only **Restore Setup** and an Apply that
  the user starts do this.
  macOS has no public call for it, so [the carry](../Sources/BetterTileMacOS/WindowCarry.swift)
  repeats what a person does. `CGEvent(mouseEventSource:mouseType:mouseCursorPosition:mouseButton:)`
  and `CGEvent.post(tap:)` hold the title bar of the window with the left
  button, one desktop shortcut follows for each step, and the button is
  released. The shortcuts for the next and previous desktop come first, the
  numbered ones second. `kAXCloseButtonAttribute`, `kAXMinimizeButtonAttribute` and
  `kAXZoomButtonAttribute` give the place of the title bar.
  `AXUIElementCopyElementAtPosition` checks that the window is in front there.
  `CGEventSource.counterForEventType` finds clicks and keys of the user, which
  end the carry. The events have `eventSourceUserData` set, so that BetterTile's
  own drag features ignore them. The Space observation confirms the new desktop.
  `disablePrivateAPIs` turns that observation off, and then no window moves.

### Shortcuts and pointer input

- **Registered shortcuts.** [Window actions and Saved Layouts](../Sources/BetterTileMacOS/GlobalShortcutMonitor.swift)
  use Carbon HIToolbox `InstallEventHandler`, `GetEventDispatcherTarget`,
  `RegisterEventHotKey`, `GetEventParameter` and `UnregisterEventHotKey`.
  Named bindings report registration failures. Optional
  [Option-Tab](../Sources/BetterTileMacOS/WindowSwitcherShortcut.swift)
  reserves both directions with `kEventHotKeyExclusive` or releases both.
  It reserves Escape temporarily during a gesture when available.
  `GetEventKind`, `GetEventTime`, modifier polling and AppKit repeat
  timings distinguish held keys, queued presses and release.
- **Session event taps.** `CGEvent.tapCreate` installs each tap at
  `.cgSessionEventTap`. `CFMachPortCreateRunLoopSource` delivers events on
  dedicated threads. `CGEvent.tapEnable` and `tapIsEnabled` check recovery.
  `CFMachPortInvalidate` tears down the port. BetterTile makes no Input
  Monitoring request.
  - The [shared tap](../Sources/BetterTileMacOS/SharedGestureEventMonitor.swift)
    uses `.listenOnly` for left-button down, drag and up. It forwards
    position, button, modifiers, time and event kind. Drag snapping and
    linked resizing fall back together to AppKit monitors.
    `NSWindow.windowNumber(at:belowWindowWithWindowNumber:)`
    keeps presses on BetterTile controls out of native window gestures.
    The optional Focus border also listens, and starts the tap on its own when
    both gesture features are off.
  - Optional [Middle Click](../Sources/BetterTileMacOS/LayoutWheelMiddleClickMonitor.swift)
    uses `.defaultTap` for other-button events. It suppresses button 2
    through release only when the press matches the selected plain or
    Option trigger. A failed tap leaves this trigger unavailable.
  - Optional [Command-Tab](../Sources/BetterTileMacOS/CommandTabShortcut.swift)
    uses `.defaultTap` for key and modifier events. It can consume Tab,
    reverse Tab and Escape during switching. It checks key codes and
    repeat flags without reading characters. Secure Input, a refused or
    late first press, or tap failure leaves switching to macOS.
  - Two [short taps](../Sources/BetterTileMacOS/ShortSessionTap.swift) use
    `.defaultTap` and end with their command. One sees key presses during Save
    Current Setup, Restore Setup and while Apply prepares its desktop or brings
    windows. It also sees them while a chosen command waits: for a desktop switch
    of the user to end, or for the Window Switcher or a question to close. It
    passes every key on and reports only Escape. The [other](../Sources/BetterTileMacOS/WindowCarryShield.swift)
    sees mouse buttons while BetterTile holds a window for a move to another
    desktop. It holds back the user's presses, because a second press during a
    held press leaves the window stuck.
- **AppKit monitors.** `NSEvent.addLocalMonitorForEvents`,
  `addGlobalMonitorForEvents` and `removeMonitor` support Layout Wheel,
  Tabbed Auto-hide, drag and resize cancellation, chooser dismissal and
  Escape while Apply places windows.
  Global monitors observe. Local monitors can consume navigation or Escape.
  [Right Control](../Sources/BetterTileMacOS/LayoutWheelInput.swift) checks
  IOKit.hidsystem masks including `NX_DEVICERCTLKEYMASK` and rejects
  ambiguous input.
  [Title-bar double-click](../Sources/BetterTileMacOS/TitleBarDoubleClickController.swift)
  observes global left-button release for maximize or restore only when
  the system preference explicitly says Do Nothing.
  [Drag snapping](../Sources/BetterTileMacOS/DragSnapController.swift)
  can issue alignment feedback through `NSHapticFeedbackManager`.

### Still pictures and Screen Recording

[SystemScreenCaptureAccess](../Sources/BetterTileMacOS/WindowMotionScreenCaptureAccess.swift)
uses `CGPreflightScreenCaptureAccess` without prompting. BetterTile explains
the request before a user action calls `CGRequestScreenCaptureAccess`.
Window Previews and Glide share this grant and have independent opt-ins.
Both use ScreenCaptureKit stills in memory. Neither starts a video or
audio stream. BetterTile rechecks permission and discards late results.

- [Window Previews](../Sources/BetterTileMacOS/WindowThumbnailProvider.swift)
  use `SCShareableContent.excludingDesktopWindows` and filter by window number,
  PID, bundle, layer and visibility. Only verified targets with both
  other-desktop options enabled widen enumeration. For a window
  alone, `SCContentFilter(desktopIndependentWindow:)`, `SCStreamConfiguration`
  and `SCScreenshotManager.captureImage` produce a still up to 360 × 220 pixels.
  Windows on one display that do not overlap share one still through
  `SCContentFilter(display:including:)`, which names only those windows, and
  `SCStreamConfiguration.sourceRect`. It has at most 2560 × 1600 pixels.
  `CGWindowListCreateDescriptionFromArray` then confirms that no window moved.
  BetterTile cuts the still into stills up to 360 × 220 pixels and drops it.
  If a window moved, or a cut is empty, each window gets its own still. A batch has at most 12 windows
  and three captures at a time. Dock previews can crop
  a verified title bar using the title element and close button geometry.
  Missing access or failed validation leaves the icon.
- [Glide](../Sources/BetterTileMacOS/WindowPictures.swift) looks up
  `SCDisplay` descriptions before a snap without reading pixels. Stills
  use `SCContentFilter(display:excludingApplications:exceptingWindows:)`
  without BetterTile itself. With an ordinary BetterTile window in the crop,
  such as Settings, `SCContentFilter(display:excludingWindows:)` leaves out
  only BetterTile's overlays. The still behind windows that trade places
  uses the second filter and also excludes those windows. All use `SCScreenshotConfiguration.sourceRect` and
  `SCScreenshotManager.captureScreenshot`. An SDR crop can span a display
  and include wallpaper and other apps. Checks include `kCGWindowSharingState`,
  source visibility and display bounds. `CGGetDisplaysWithPoint` and
  `CGWindowLevelForKey(.dockWindow)` help recognize the Dock surface.
  [Instant](../Sources/BetterTileMacOS/WindowMotionRouter.swift) is the
  default and the fallback for Reduce Motion, unavailable identity
  checks, denied access or capture failure.
- **Picture lifetime.** Core Video (`CoreVideo`) allocates a BGRA buffer with
  `CVPixelBufferCreate` and `kCVPixelBufferIOSurfacePropertiesKey`.
  `CGContext` draws the image between `CVPixelBufferLockBaseAddress` and
  `CVPixelBufferUnlockBaseAddress`.
  Inside the window crops, Accelerate (`vDSP`) finds one calm row and
  column that may repeat, and `memcmp` compares an old and a new layout.
  `CVPixelBufferGetIOSurface` supplies the shared surface to the
  [motion layers](../Sources/BetterTileMacOS/SpringMotionOverlay.swift).
  The pictures are discarded after landing, failure or cancellation.

### Panels, drawing and animation

- **AppKit.** BetterTile uses `NSPanel` with `.nonactivatingPanel`,
  `collectionBehavior`, `ignoresMouseEvents`, window levels and
  `order(_:relativeTo:)` for previews, dividers, the
  [Tabbed curtain and strips](../Sources/BetterTileMacOS/TabbedOverlayController.swift),
  [Focus halo](../Sources/BetterTileMacOS/FocusHaloController.swift), the
  [Focus border and dimming](../Sources/BetterTileMacOS/FocusFrameController.swift) and
  [Result pills](../Sources/BetterTileMacOS/ResultPillController.swift).
  [OverlayCapturePolicy](../Sources/BetterTileMacOS/OverlayCapturePolicy.swift)
  requests `NSWindow.sharingType` of `.none` or `.readOnly`. Glide always
  requests `.none`. Recording tools may still capture visible content.
- **Controls.** `NSMenu`, `NSMenuItem`, `NSTrackingArea` and `NSCursor`
  handle menus, hover and resize feedback. `NSWorkspace.urlForApplication`
  and `icon(forFile:)` supply app icons. `NSAccessibilityElement`,
  `NSAccessibility.post` and `NSApp.isFullKeyboardAccessEnabled` support
  accessible tabs and [keyboard controls](../Sources/BetterTileMacOS/OverlayControls.swift).
- **Effects.** [Glass](../Sources/BetterTileMacOS/OverlayGlassView.swift)
  uses `NSGlassEffectView`. `NSVisualEffectView` supplies blur.
  `NSWorkspace.accessibilityDisplayOptionsDidChangeNotification` prompts
  updates for Reduce Transparency, Increase Contrast and Reduce Motion.
  Layout Wheel also observes `NSColor.systemColorsDidChangeNotification`
  and an undocumented theme notification via `DistributedNotificationCenter`.
  [Divider lenses](../Sources/BetterTileMacOS/DividerLens.swift) apply
  Core Image (`CoreImage`) `CIFilter` effects `CIGlassLozenge` and `CIGaussianBlur` to drawn
  tracks. [Divider previews](../Sources/BetterTileMacOS/DividerDragOverlay.swift)
  fall back to frost if the filters are unavailable.
- **Drawing.** `NSGraphicsContext`, `NSBezierPath` and `CGPath` draw
  glyphs and outlines. TextKit's `NSTextStorage`, `NSLayoutManager` and
  `NSTextContainer` measure Result pill text.
- [Setup progress](../Sources/BetterTileMacOS/SetupProgressView.swift) uses
  `CAShapeLayer` and `CAKeyframeAnimation` to turn two arrows into a
  checkmark. Reduce Motion shows the final shape immediately. The view
  reads the command's current status and desktop position in memory.
  [App rows](../Sources/BetterTileMacOS/SetupApplicationStrip.swift)
  use `NSWorkspace.urlForApplication(withBundleIdentifier:)` and
  `icon(forFile:)` to resolve a bounded set of icons off the main actor.
  [SetupBackdrop](../Sources/BetterTileMacOS/SetupBackdrop.swift) draws
  an illustration in a `CGContext` and blurs it with Accelerate's
  `vImageBoxConvolve_ARGB8888`. A drawing failure leaves a solid background.
  The panel never asks for focus. A click reveals the windows underneath.
  A smaller AppKit panel shows progress during desktop travel unless the
  [progress layer](#save-and-restore-progress-panel) verifies a fixed panel.
  If [the Escape listener](../Sources/BetterTileMacOS/ShortSessionTap.swift)
  fails to start or secure input blocks Escape, Save and Restore keep
  the desktop visible. The existing **Cancel** button remains available.
  [Incomplete results](../Sources/BetterTileMacOS/SetupIssueView.swift)
  use the command's app names, icons and in-memory reasons. None of these
  views takes a screen image or changes a system animation setting.
- **QuartzCore.** `CALayer`, `CAShapeLayer`, `CAGradientLayer` and
  `CATextLayer` compose overlays. `CATransaction` and `NSAnimationContext`
  group changes. `CABasicAnimation`, `CAKeyframeAnimation` and
  `CASpringAnimation` animate them. [Motion](../Sources/BetterTileMacOS/SpringMotionOverlay.swift)
  sets `preferredFrameRateRange` on its keyframes. AppKit view and screen
  `displayLink` methods supply `CADisplayLink` ticks for
  [resize](../Sources/BetterTileMacOS/DividerOverlayController.swift)
  and the [Desktop Bar](../Sources/BetterTileApp/DesktopBarMotion.swift).
- **Layout Wheel.** The [Metal renderer](../Sources/BetterTileMacOS/LayoutWheelLiquidRenderer.swift)
  uses `MTLCreateSystemDefaultDevice`, `makeCommandQueue`,
  `makeDefaultLibrary(bundle:)` and two render pipelines. The
  [Metal shader](../Sources/BetterTileMacOS/LayoutWheelLiquid.metal)
  pairs `liquidWheelVertex` with `liquidWheelFragment` for the body and
  `liquidWheelSpriteVertex` with `liquidWheelSpriteFragment` for icons.
  The renderer uses `MTLCommandBuffer` and `MTLRenderPassDescriptor`
  to draw from `MTLBuffer` and `MTLTexture` resources.
  [CAMetalDisplayLink](../Sources/BetterTileMacOS/LayoutWheelLiquidFrameSource.swift)
  supplies drawables for `CAMetalLayer`. If preparation or opening fails,
  the [adapter](../Sources/BetterTileMacOS/LayoutWheelLiquidAdapter.swift)
  uses the AppKit panel fallback. Losing an open wheel cancels the gesture.
- **Wheel previews.** Observation's `@Observable` tracks the
  [editor body](../Sources/BetterTileMacOS/LayoutWheelEditorBody.swift)
  and [style pictures](../Sources/BetterTileMacOS/LayoutWheelStyleSnapshots.swift).
  The editor renders into an `IOSurface` tagged with sRGB through
  `IOSurfaceSetValue` and `kIOSurfaceColorSpace`. Style pictures read
  texture bytes into `CGDataProvider`, `CGImage` and `NSImage`. These
  offscreen renders require no screen capture.

### Runtime support and diagnostics

- **Scheduling.** Foundation `ProcessInfo.systemUptime`, `DispatchTime`,
  `ContinuousClock`, `clock_gettime_nsec_np(CLOCK_UPTIME_RAW)` and
  `CACurrentMediaTime` measure deadlines, input latency and animation progress.
  `DispatchQueue.concurrentPerform` can run frame writes across apps.
  Dispatch semaphores, `NSLock`, `OSAllocatedUnfairLock` and
  Synchronization's `Mutex` and `Atomic` coordinate callbacks and workers.
- **Capability checks.** Darwin `dlopen` and `dlsym` look up the
  [private symbols](#private-symbols-in-release-builds). A missing symbol
  selects the public fallback.
- [Copy Diagnostics](../Sources/BetterTileMacOS/DiagnosticsSupport.swift)
  reads `Bundle`, `ProcessInfo` and `sysctlbyname` for versions,
  `kern.osversion` and, for an x86 process, `sysctl.proc_translated`.
  The user action replaces pasteboard contents with plain text through
  `NSPasteboard.clearContents` and `setString`.
- **Instrumentation.** The os module provides `Logger`, `OSLog` and
  `OSSignposter` for failures, events and timing intervals. Optional
  [Debug arrival tracing](../Sources/BetterTileMacOS/ArrivalTrace.swift)
  uses `JSONEncoder` and `FileHandle` to append local timing, IDs,
  geometry and outcomes. It omits titles and paths. The file remains
  until removed.

## App, Core and Dock tile plug-in

This section lists the Apple frameworks, the runtime dependency, and the bundle
settings that `BetterTileApp`, `BetterTileCore` and `BetterTileDockTile` use
directly. Calls that go through `BetterTileMacOS`, such as Accessibility, event
taps, window pictures and the Dock session lookup, are named here only where
the app starts them. Their own section describes them. Private window
observations have their own section too.

### Targets and dependencies

| Target | Built as | Imports | Runtime dependency |
| --- | --- | --- | --- |
| `BetterTileCore` | Swift package library | Foundation | No third-party dependency |
| `BetterTileApp` | Xcode app target, also a package executable target for tests | AppKit, SwiftUI, Observation, Foundation, Sparkle, ServiceManagement, AVFoundation, CryptoKit, OSLog, os, QuartzCore, IOSurface, CoreServices, Darwin, UniformTypeIdentifiers, Carbon.HIToolbox, `BetterTileMacOS`, `BetterTileCore` | Sparkle 2.11.1, pinned to the exact version in [Package.swift](../Package.swift) and [Package.resolved](../Package.resolved) |
| `BetterTileDockTile` | `.docktileplugin` bundle in `Contents/PlugIns` | AppKit, Foundation | None. It compiles [AppIconStyle.swift](../Sources/BetterTileApp/AppIconStyle.swift), [DockTileRefresh.swift](../Sources/BetterTileApp/DockTileRefresh.swift) and [BetterTileDockTilePlugIn.swift](../Sources/BetterTileDockTile/BetterTileDockTilePlugIn.swift) and links no package library |

Sparkle is the only third-party runtime dependency. [Third-party notices](../THIRD_PARTY_NOTICES.md)
also credit work adapted from Rectangle and AeroSpace.

### Bundle configuration

[Info.plist](../Sources/BetterTileApp/Info.plist) and the target build settings
in [project.pbxproj](../BetterTile.xcodeproj/project.pbxproj) set these values.

| Key or setting | Value | Effect |
| --- | --- | --- |
| `PRODUCT_BUNDLE_IDENTIFIER` | `com.lmckarma.BetterTile` (Release), `com.lmckarma.BetterTile.debug` (Debug) | Separate defaults domain and Application Support folder for each variant |
| `INFOPLIST_KEY_LSUIElement` | `YES` | The app starts without a Dock icon. The Show Dock icon setting changes the activation policy at run time |
| `LSMultipleInstancesProhibited` | `true` | One copy of each variant runs. The app asks to quit the other variant at launch |
| `NSDockTilePlugIn` | `BetterTileDockTile.docktileplugin` | Names the plug-in that the Dock loads for a pinned tile |
| `SUFeedURL` | Empty in Debug. `https://github.com/LMC-Karma/BetterTile/releases/latest/download/appcast.xml` in Release | Sparkle appcast |
| `SUEnableAutomaticChecks` | `NO` in Debug, `YES` in Release | Default for automatic checks. The user can turn it off in Settings |
| `SUScheduledCheckInterval` | `14400` | Four hours between automatic checks |
| `SUPublicEDKey` | Built-in EdDSA public key | Sparkle rejects an archive without a matching signature |
| `SUAllowsAutomaticUpdates`, `SUAutomaticallyUpdate` | `false` | Sparkle never installs without the user's choice |
| `SUEnableSystemProfiling` | `false` | Update checks send no system profile |
| `SUShowReleaseNotes` | `true` | The update window shows release notes |
| `ENABLE_APP_SANDBOX` | `NO` for both targets | No sandbox. The project has no entitlements file and no `NS…UsageDescription` keys |
| `ASSETCATALOG_COMPILER_APPICON_NAME` | `AppIconDark` (Release), `AppIconDarkDebug` (Debug) | Primary icon. Alternate icon names make Classic and Ice Blue available as bundle images |
| `INFOPLIST_KEY_NSPrincipalClass` (plug-in) | `BetterTileDockTilePlugIn`, `BetterTileDebugDockTilePlugIn` | Different Objective-C class names, so one Dock helper can load both variants |
| `MACOSX_DEPLOYMENT_TARGET` | `26.0` | Release builds are `arm64` only |

Resources copied into the app are the six `.icon` files in
[Resources](../Resources), the setup clips in
[Resources/SetupClips](../Resources/SetupClips), [LICENSE](../LICENSE) and
[THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md). Settings opens the last
two with `Bundle.main.url(forResource:withExtension:)` in
[SettingsShell.swift](../Sources/BetterTileApp/SettingsShell.swift).

**Localization.** The development region is `en`. The project has no string
catalog and no `.strings` file. SwiftUI text literals are looked up as
`LocalizedStringKey` values and show the English source text.

### Storage

Files live in `~/Library/Application Support/BetterTile/`, or
`BetterTile Debug/` for Debug. BetterTile never uploads these files. The user can export a copy.

| Data | File | Calls | Failure behavior |
| --- | --- | --- | --- |
| Configuration | `configuration.json` | `ConfigurationStore` in [Configuration.swift](../Sources/BetterTileCore/Configuration.swift). `FileManager.attributesOfItem`, `Data(contentsOf:)`, `JSONEncoder` with sorted keys, `Data.write` with `.atomic` and `.completeFileProtectionUnlessOpen` | A missing file gives defaults. Any other load error reaches the model, which blocks saves for the session. See [Configuration load failure](SECURITY_DISCLOSURES.md#configuration-load-failure) |
| Layout Wheel presets, command shortcuts and menu bar panel commands | `Command Settings.json` | [CommandSettingsStore.swift](../Sources/BetterTileApp/CommandSettingsStore.swift). Coordinated atomic write after a comparison with the last-read bytes | Rejects a link, a file over 256 KiB, an unsupported version and invalid contents. BetterTile keeps the file and uses `configuration.json` alone for that session |
| Saved Layouts | `Saved Layouts/*.json` | [SavedLayoutFiles.swift](../Sources/BetterTileApp/SavedLayoutFiles.swift). New files are written to a hidden staging file, then published with `FileManager.linkItem`. Saves and deletes run inside `NSFileCoordinator.coordinate(writingItemAt:)` | Rejects a folder, a symbolic link, a file over 1 MiB, and a file that changed outside BetterTile. Nothing is overwritten |
| Saved Layout position hints | `Saved Layouts/Saved Layout Positions.cache` | [SavedLayoutPositions.swift](../Sources/BetterTileApp/SavedLayoutPositions.swift). Coordinated atomic write | A damaged or newer cache is kept and ignored |
| App Groups, Display Triggers, Saved Layout actions | `App Groups.json`, `Display Triggers.json`, `Layout Actions.json` | [AppGroupsStore.swift](../Sources/BetterTileApp/AppGroupsStore.swift), [DisplayTriggerStore.swift](../Sources/BetterTileApp/DisplayTriggerStore.swift), [SavedLayoutActions.swift](../Sources/BetterTileApp/SavedLayoutActions.swift). Coordinated atomic writes after a check that the file still matches the last read | A file changed outside BetterTile is not overwritten. Settings shows the error message |
| Desktop Workspaces and Saved setup | `Workspaces.json` | [WorkspaceStore.swift](../Sources/BetterTileApp/WorkspaceStore.swift). Darwin `open` and `openat` with `O_NOFOLLOW_ANY`, a temporary file with mode `0600`, `FileHandle.synchronize`, then `renameatx_np` (with `RENAME_EXCL` for a first save) | Refuses a path through a symbolic link, a non-regular file, an oversized file, and a file that changed since it was read |
| Change watching | The Saved Layouts folder and `Layout Actions.json` | [SavedLayoutFileWatcher.swift](../Sources/BetterTileApp/SavedLayoutFileWatcher.swift). `FSEventStreamCreate` with file events, root watching and 0.05 s latency. `DispatchSource.makeFileSystemObjectSource` on an `O_EVTONLY` descriptor. `lstat` stamps | Dropped events, a root change, or a mount change trigger a full rescan |
| Preferences | The app's defaults domain | `UserDefaults.standard` and SwiftUI `@AppStorage` | A missing or unknown value uses the default |

The following preferences are local to the app. The app can also read
older values for migration.

| Keys | Purpose | Source |
| --- | --- | --- |
| `BetterTileAppIcon`, `BetterTileDarkWaitsForDock`, `BetterTileFinderIconRecord` | App icon choice, Dock session marker, record of the Finder icon that BetterTile wrote | [AppIconStyle.swift](../Sources/BetterTileApp/AppIconStyle.swift), [BetterTileApp.swift](../Sources/BetterTileApp/BetterTileApp.swift) |
| `BetterTileAppAppearance` | System, Light or Dark for BetterTile's windows | [BetterTileApp.swift](../Sources/BetterTileApp/BetterTileApp.swift) |
| `BetterTileMenuBarIcon`, `BetterTileMenuBarUpdateMark` | Menu bar icon style and update mark | [MenuBarIcon.swift](../Sources/BetterTileApp/MenuBarIcon.swift) |
| `BetterTileAvailableUpdate` | Display version and build of a known update (Release only) | [BetterTileApp.swift](../Sources/BetterTileApp/BetterTileApp.swift) |
| `BetterTileWindowThumbnails`, `BetterTileOtherDesktopPictures` | Window Previews request and scope | [WindowPreviewAccess.swift](../Sources/BetterTileApp/WindowPreviewAccess.swift) |
| `BetterTileGlideVisibleSceneV2` | Glide approval | [BetterTileModel.swift](../Sources/BetterTileApp/BetterTileModel.swift) |
| `BetterTileRestoreOnLaunch`, `BetterTileSavedSetupApprovals`, `BetterTileSavedSetupTime` | Offer a saved setup at launch. A missing value, `ask` or `last` enables the offer. `off` disables it. Only a click starts Restore. The separate app approvals let an unchanged save reopen missing apps. The time shows how old the save is | [WorkspaceRuntime.swift](../Sources/BetterTileApp/WorkspaceRuntime.swift), [WorkspaceSetup.swift](../Sources/BetterTileApp/WorkspaceSetup.swift) |
| `disablePrivateAPIs` | [Switch for private observations and the progress layer](#switch-for-private-capabilities). Absent means use validated features when available. | [WindowObservationSupport.swift](../Sources/BetterTileMacOS/WindowObservationSupport.swift), [SetupPanelSession.swift](../Sources/BetterTileMacOS/SetupPanelSession.swift) |
| `disableSetupPanelLayer` | Use the smaller card for desktop travel without turning off desktop lookup. Absent means use the layer where supported. | [SetupPanelSession.swift](../Sources/BetterTileMacOS/SetupPanelSession.swift) |
| `BetterTileKeepWorkspaces`, `BetterTileDockCompanion` | Workspace persistence and Desktop Bar choices | [WorkspaceRuntime.swift](../Sources/BetterTileApp/WorkspaceRuntime.swift) |
| `BetterTileDesktopBarDisplay`, `BetterTileDesktopBarFinish`, `BetterTileDesktopBarOverflow`, `BetterTileDesktopBarPlacement`, `BetterTileDesktopBarSize`, `BetterTileDesktopBarStayVisible`, `BetterTileDesktopBarStyle`, `BetterTileFoldDesktopBar`, `BetterTileMatchDockSize`, `BetterTileShowBarChevron` | Desktop Bar position, material, browsing, visibility and controls | [WorkspaceRuntime.swift](../Sources/BetterTileApp/WorkspaceRuntime.swift) |
| `BetterTileShowDockWindowPreviews`, `BetterTileDockPreviewAxis`, `BetterTileDockPreviewSize`, `BetterTileDockPreviewStyle` | Dock preview behavior and presentation | [WorkspaceRuntime.swift](../Sources/BetterTileApp/WorkspaceRuntime.swift) |
| `BetterTileSwitcherOtherDesktops`, `BetterTileSwitcherShortcut`, `BetterTileWindowSwitcherDisplay`, `BetterTileWindowSwitcherSize`, `BetterTileWindowSwitcherStyle` | Window Switcher shortcut, scope and presentation | [WorkspaceRuntime.swift](../Sources/BetterTileApp/WorkspaceRuntime.swift) |
| `BetterTileLastSwitcherShortcut` | The shortcut that comes back when Window Switcher is turned on again | [WorkspaceRuntime.swift](../Sources/BetterTileApp/WorkspaceRuntime.swift) |
| `BetterTileSavedLayoutsEnabled` | Saved Layouts switch on the Features page. No value means on | [BetterTileModel.swift](../Sources/BetterTileApp/BetterTileModel.swift) |
| `disableSharedGestureEvents`, `disableLayoutWheelMiddleClick` | Turn off the shared gesture event tap or the middle-click event tap. No value means that the settings decide | [SharedGestureEventMonitor.swift](../Sources/BetterTileMacOS/SharedGestureEventMonitor.swift), [LayoutWheelMiddleClickMonitor.swift](../Sources/BetterTileMacOS/LayoutWheelMiddleClickMonitor.swift) |
| `dockThickness.<edge>` | Last measured Dock thickness for each edge | [DockSpace.swift](../Sources/BetterTileMacOS/DockSpace.swift) |
| `BetterTileMenuBarItem`, `BetterTileRepairMenuBarItem` | AppKit autosave names for the two status items | [BetterTileApp.swift](../Sources/BetterTileApp/BetterTileApp.swift) |
| `BetterTileArrivalTrace` | Optional Debug trace to `~/Library/Logs/BetterTile/arrival-trace.jsonl`. Off by default. A full write queue or an unavailable file can lose diagnostic records. | [ArrivalTrace.swift](../Sources/BetterTileMacOS/ArrivalTrace.swift) |
| `recentApplicationBundleIdentifiers` | Up to eight recently chosen bundle identifiers | [RecentApplications.swift](../Sources/BetterTileApp/RecentApplications.swift) |
| `AppGroups.suggestions.<folder path>` | App Group suggestion state | [AppGroupsStore.swift](../Sources/BetterTileApp/AppGroupsStore.swift) |
| `savedLayoutsBindingsExpanded` | Settings disclosure state | [SavedLayoutSettings.swift](../Sources/BetterTileApp/SavedLayoutSettings.swift) |

Sparkle keeps its own `SU…` keys in the same domain. The app also reads the
global `AppleActionOnDoubleClick` and `AppleMiniaturizeOnDoubleClick` values
through `UserDefaults.standard` to match the title bar double-click action in
Settings. It never writes them.

### BetterTileCore and Foundation

Core imports only Foundation. It has no AppKit, notification, defaults, or
network call.

| Calls | Use | Source |
| --- | --- | --- |
| `JSONEncoder`, `JSONDecoder` | Configuration, Saved Layout, App Group, display trigger and Saved setup documents | [Configuration.swift](../Sources/BetterTileCore/Configuration.swift), [SavedLayoutValidation.swift](../Sources/BetterTileCore/SavedLayoutValidation.swift), [AppGroups.swift](../Sources/BetterTileCore/AppGroups.swift), [DisplayTriggers.swift](../Sources/BetterTileCore/DisplayTriggers.swift), [WorkspaceSetup.swift](../Sources/BetterTileCore/WorkspaceSetup.swift) |
| `FileManager`, `Data(contentsOf:)`, `Data.write` | Configuration file only | [Configuration.swift](../Sources/BetterTileCore/Configuration.swift) |
| `UUID` | Pane, session, slot and workspace identities | [BentoLayout.swift](../Sources/BetterTileCore/BentoLayout.swift), [LayoutSessions.swift](../Sources/BetterTileCore/LayoutSessions.swift) |
| `String.folding(options:locale:)` with `en_US_POSIX` | Case- and accent-insensitive App Group names | [SavedLayoutValidation.swift](../Sources/BetterTileCore/SavedLayoutValidation.swift) |
| Swift `Clock`, `ContinuousClock` | `BetterTileClock`, the injectable time source | [BetterTileClock.swift](../Sources/BetterTileCore/BetterTileClock.swift) |

### AppKit application lifecycle

| Calls | What they do | Failure or absence |
| --- | --- | --- |
| `NSApplication.shared.run()`, `NSApplicationDelegate` | `@main enum BetterTileApplication` starts `BetterTileAppDelegate`. Debug launch arguments can start preview delegates | Required system facility |
| `URL.resourceValues(forKeys: [.volumeIsReadOnlyKey])` | Detects a launch from the disk image | Shows a Move to Applications alert, offers to open `/Applications`, then quits before Sparkle starts |
| `NSRunningApplication.runningApplications(withBundleIdentifier:)`, `terminate()` | Finds and asks to quit the other variant | After three seconds the app shows a failure alert and quits |
| `NSApp.setActivationPolicy(.regular / .accessory)` | Show Dock icon | Required system facility |
| `NSStatusBar.system.statusItem(withLength:)`, `autosaveName`, `isVisible` | BetterTile and Repair Layout menu bar items. AppKit keeps their positions | A missing status button leaves the item without an action |
| `NSMenu`, `NSMenuItem`, `applicationDockMenu(_:)` | Main menu and the Dock icon menu | Required system facility |
| `NSWindow`, `NSPanel`, `NSHostingView`, `NSHostingController` | Settings, setup assistant, menu panel, Desktop Bar, Window Switcher and other overlays | Required system facility |
| `NSWindow.isOnActiveSpace`, `windowNumber(at:belowWindowWithWindowNumber:)`, `orderFrontRegardless()` | [Settings](../Sources/BetterTileApp/SettingsShell.swift) checks the front window number after overlapping placements and on desktop return. It can order its own window without activating the app. | No late repair without the original window, display and verified Space. An unknown window number gives no evidence of overlap. |
| `NSEvent.modifierFlags`, `CGEventSource.secondsSinceLastEventType`, `IsSecureEventInputEnabled` | An app activation alone can come from macOS during a desktop switch. Settings checks for Command or Option and the age of the last key down since the switch. | Yields to keyboard selection and to Secure Input. Reads no key codes or text. |
| `NSAlert.runModal()`, `NSApp.runModal(for:)`, `NSApp.presentError` | Confirmations and errors | Required system facility |
| `NSEvent.addGlobalMonitorForEvents`, `addLocalMonitorForEvents`, `removeMonitor` | Closes the menu panel and pickers on outside clicks, watches input during Saved Layout Apply and display trigger waits, tracks the pointer for Desktop Bar hover | Global monitors only observe. macOS delivers global key events only while Accessibility is granted |
| `NSApp.nextEvent(matching:until:inMode:dequeue:)`, `NSApp.sendEvent`, `CFRunLoopAddObserver` | Services queued input before a Saved Layout Apply starts | Stops after 256 events, and the Apply deadline still applies |
| `NSAppleEventManager.shared().currentAppleEvent`, `kAEOpenApplication`, `keyAELaunchedAsLogInItem` | Detects login for earlier workspace reminders. The setup offer works on both manual and login launches | No event means an ordinary launch |

Sources are [BetterTileApp.swift](../Sources/BetterTileApp/BetterTileApp.swift),
[BetterTileModel.swift](../Sources/BetterTileApp/BetterTileModel.swift),
[SavedLayoutApplier.swift](../Sources/BetterTileApp/SavedLayoutApplier.swift),
[DisplayTriggerRuntime.swift](../Sources/BetterTileApp/DisplayTriggerRuntime.swift)
and [WorkspacePanels.swift](../Sources/BetterTileApp/WorkspacePanels.swift).

### NSWorkspace and other applications

| Calls | What they read or change | Failure or absence |
| --- | --- | --- |
| `NSWorkspace.shared.open(_:)` | Opens System Settings panes, the feedback URL, `/Applications` and `/System/Applications/Mission Control.app` | A pane URL that does not open changes nothing. The Desktop & Dock link then opens System Settings |
| `openApplication(at:configuration:)` | The pane application picker launches or reopens an app. `activates`, `addsToRecentItems`, `promptsUserIfNeeded` and running-app substitution are off | The bundle identifier and process must match, or the request fails with a Cocoa error |
| `open(_:withApplicationAt:configuration:)` | Opens a Saved Layout file in the default plain-text editor, or TextEdit | No editor means no action |
| `urlForApplication(withBundleIdentifier:)`, `urlForApplication(toOpen:)`, `icon(forFile:)` | App names and icons, the default browser for App Group suggestions, the plain-text editor | A missing app shows a placeholder or the bundle identifier |
| `activateFileViewerSelecting(_:)` | Reveal in Finder for Saved Layouts, App Groups and display triggers | Required system facility |
| `setIcon(_:forFile:options:)` | Writes or clears the custom Finder icon of the app bundle | Returns false. The record is kept so the next launch tries again |
| `runningApplications`, `frontmostApplication`, `NSRunningApplication` | Running apps for pickers, the System Settings guide, and the lock screen check (`com.apple.loginwindow` in front) | A process that ended is skipped |
| `NSRunningApplication.processIdentifier`, `launchDate`, `isFinishedLaunching` | Restore and Apply check whether a recent launch can still supply its own windows. A flag on the existing launch record remembers whether a complete inventory saw a regular window. | A missing date or changed process cannot confirm a previous window. Both the running app and public window lists must still pass the reopen checks. |
| `NSRunningApplication.isEqual(_:)`, `isTerminated`, `bundleURL` | On all supported builds, if macOS supplies no launch date, Restore and Apply keep the live instance in memory. They check its identity and installed URL before using its New Window menu command. | A missing, terminated or replaced instance blocks the request. An undated process never receives an inactive reopen. [Window request tests](../Tests/BetterTileAppTests/WorkspaceRoundTripTests.swift) cover these cases. |
| `NSRunningApplication.hide()`, `terminate()` | Hide and Quit in the menu of one window ([BetterTileModel.swift](../Sources/BetterTileApp/BetterTileModel.swift)). BetterTile first checks the window, process and bundle identifier. It offers no Quit for Finder and never forces an app to quit | A result pill says that the window or desktop changed. The app can refuse or show a save prompt |
| `notificationCenter` observers | App launch, quit, hide and activation, wake, screen sleep and wake, session change, active Space change, display options | Required system facility |
| `CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], …)` | Front-to-back owner process IDs of layer-0 windows, to order app instances in the pane picker. No titles are read | An empty list keeps the activation order |
| `CGEventSource.keyState`, `CGEventSource.buttonState`, `NSEvent.modifierFlags`, `NSEvent.pressedMouseButtons` | Read whether a key or mouse button is down now. A desktop command from the Layout Wheel or a shortcut starts when every key and button is up, or gives up after two seconds | No key or click is recorded. No event tap or permission is needed |
| `CGEventSource.secondsSinceLastEventType`, `counterForEventType` (key down) | Reads only an elapsed time or an aggregate count. A key press during a Saved Layout canvas drag cancels the drag. The pane picker restores focus only when no key went down since the user's choice. The Layout Wheel swaps presets only when no key went down while the swap modifier was held | No key code or event content is read. No permission is requested |
| `FileManager.enumerator`, `Bundle(url:).infoDictionary`, `isExecutableFile` | Lists installed apps in `/Applications`, `/System/Applications` and `~/Applications` without launching them | Bundles without an identifier or executable are skipped |

Sources are [PaneApplicationPicker.swift](../Sources/BetterTileApp/PaneApplicationPicker.swift),
[ApplicationCatalog.swift](../Sources/BetterTileApp/ApplicationCatalog.swift),
[SavedLayoutTransfer.swift](../Sources/BetterTileApp/SavedLayoutTransfer.swift),
[SavedLayoutCanvasView.swift](../Sources/BetterTileApp/SavedLayoutCanvasView.swift)
and [SetupAssistantView.swift](../Sources/BetterTileApp/SetupAssistantView.swift).

### SwiftUI and Observation

SwiftUI draws Settings, the setup assistant, the menu panel, the Desktop Bar,
the Window Switcher and the Saved Layout editor. AppKit windows host every
view, so the app declares no SwiftUI `Scene`.

- `@Observable` models and `@AppStorage` keep view state and the defaults listed above.
- `@Environment(\.colorScheme)` and `@Environment(\.colorSchemeContrast)` select colors and Increase Contrast borders.
- `.onReceive(NotificationCenter.publisher(for:))` refreshes permission and display state.
- `withAnimation`, `.animation(_:)` and `.glassEffect(_:in:)` provide motion and the macOS 26 glass material.
- `Link` opens the website, bug report and feature request pages in the browser.

### Appearance, graphics and motion

| Calls | Use | Source |
| --- | --- | --- |
| `NSApp.appearance = NSAppearance(named: .aqua / .darkAqua)` or `nil` | Applies `BetterTileAppAppearance` to BetterTile's windows | [BetterTileApp.swift](../Sources/BetterTileApp/BetterTileApp.swift) |
| `effectiveAppearance.performAsCurrentDrawingAppearance` | Resolves dynamic colors in custom drawing | [ApplicationPicker.swift](../Sources/BetterTileApp/ApplicationPicker.swift) |
| `NSImage(systemSymbolName:accessibilityDescription:)`, `NSImage(size:flipped:drawingHandler:)`, `NSBezierPath`, `NSGraphicsContext` | Template menu bar icons, update badges and glyphs | [MenuBarIcon.swift](../Sources/BetterTileApp/MenuBarIcon.swift) |
| SwiftUI `.glassEffect(_:in:)` with `.clear` or `.regular` | Desktop Bar, Dock previews, drawers and switcher. The Clear bar adds a light backing and a drawn reflection. Reduce Transparency, Increase Contrast, the Solid finish or Liquid Glass off give an opaque background | [WorkspaceSurface.swift](../Sources/BetterTileApp/WorkspaceSurface.swift) |
| `NSVisualEffectView` | Settings chrome material | [SettingsStyle.swift](../Sources/BetterTileApp/SettingsStyle.swift) |
| `NSScreen.displayLink(target:selector:)`, `NSView.displayLink(target:selector:)` | Frame callbacks for Desktop Bar motion and menu bar item dragging | [DesktopBarMotion.swift](../Sources/BetterTileApp/DesktopBarMotion.swift), [MenuBarSettings.swift](../Sources/BetterTileApp/MenuBarSettings.swift) |
| `CATransaction`, `CABasicAnimation`, `CAAnimationGroup`, `CAMediaTimingFunction` | Panel transitions and layer updates without implicit animation | [BetterTileApp.swift](../Sources/BetterTileApp/BetterTileApp.swift), [WorkspacePanels.swift](../Sources/BetterTileApp/WorkspacePanels.swift) |
| `IOSurface` as `CALayer.contents` | Shows Layout Wheel renderer stills without a bitmap copy. The layer drops the surface when its window closes | [LayoutWheelEditor.swift](../Sources/BetterTileApp/LayoutWheelEditor.swift) |
| `AVQueuePlayer`, `AVPlayerLooper`, `AVPlayerLayer`, `AVPlayerItem` | Muted setup clips from the bundle. Playback pauses while the window is hidden and shows a still frame under Reduce Motion. A missing clip shows nothing | [SetupClipPlayer.swift](../Sources/BetterTileApp/SetupClipPlayer.swift) |
| `NSWorkspace.shared.accessibilityDisplayShouldReduceMotion`, `NSApp.isFullKeyboardAccessEnabled`, `NSAccessibility.post(element:notification:userInfo:)` | Reduce Motion, keyboard navigation, and the app picker result announcement | [BetterTileApp.swift](../Sources/BetterTileApp/BetterTileApp.swift), [ApplicationPicker.swift](../Sources/BetterTileApp/ApplicationPicker.swift) |
| `NSSound.beep()` | Refused Window Switcher actions | [WorkspaceRuntime.swift](../Sources/BetterTileApp/WorkspaceRuntime.swift) |

### Permission flows

| Permission | How the app asks | Calls | Without it |
| --- | --- | --- | --- |
| Accessibility | Setup assistant and General settings | `BetterTileModel.requestAccessibilityPermission()` calls the `BetterTileMacOS` prompt once, then polls. `openAccessibilitySettings()` opens `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility`. A floating guide panel shows while System Settings is in front | No window is managed. Setup stays available |
| Screen Recording | **Enable Window Previews…**, or **Continue** in the permission sheet after **Use Glide** or **Allow Screen Recording…**. Each feature explains its own scope | `WindowPreviewAccess.enable()` calls `WindowThumbnailProvider.preflight` and `requestAccess` from `BetterTileMacOS`. The Glide sheet calls `SystemScreenCaptureAccess().request()` from `BetterTileMacOS`. Status rechecks on `didBecomeActiveNotification`. Buttons open `x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture` | Window pictures are cleared and not taken. Glide falls back to instant window motion |
| Login item | **Launch at login** switch, off by default | `SMAppService.mainApp.status`, `register()`, `unregister()`, `SMAppService.openSystemSettingsLoginItems()` | `.requiresApproval` shows Open Login Items. `.notFound` disables the switch and asks the user to run BetterTile from Applications. A thrown error becomes a status message |
| Input Monitoring | Never requested | None in these targets. Event taps live in `BetterTileMacOS` | Not applicable |
| Files and Folders | Avoided | The Finder icon check of another app copy skips Desktop, Documents, Downloads, iCloud Drive, `~/Library/CloudStorage`, `/Volumes` and paths through a symbolic link | The skipped path counts as having no custom icon |
| Automation | Never requested | BetterTile does not use Apple events to automate other apps | Not applicable |

Sources are [BetterTileModel.swift](../Sources/BetterTileApp/BetterTileModel.swift),
[SetupAssistantView.swift](../Sources/BetterTileApp/SetupAssistantView.swift),
[WindowPreviewAccess.swift](../Sources/BetterTileApp/WindowPreviewAccess.swift),
[WindowMotionSettings.swift](../Sources/BetterTileApp/WindowMotionSettings.swift),
[LaunchAtLogin.swift](../Sources/BetterTileApp/LaunchAtLogin.swift) and
[GeneralSettings.swift](../Sources/BetterTileApp/GeneralSettings.swift).

### URLs and network

These targets make no `URLSession` request. Sparkle makes the only network
requests, in Release. See [Network disclosure](SECURITY_DISCLOSURES.md#network-disclosure).

| URL | Opened by | Data sent |
| --- | --- | --- |
| Sparkle appcast and release archives on `github.com` | Sparkle, automatically or from **Check for Updates…** | Ordinary connection data. No profile |
| `https://github.com/LMC-Karma/BetterTile/issues/new?template=bug.yml&title=…` | **Send Feedback…** with `FeedbackLink` from `BetterTileMacOS` | Version and build only |
| Website, bug and feature issue forms | `Link` in the setup assistant | None beyond the request |
| `x-apple.systempreferences:` pane URLs | Permission and Desktop & Dock buttons | Local, no network |

**Copy Diagnostics** writes a report to `NSPasteboard.general` and sends
nothing. See [Copy Diagnostics](SECURITY_DISCLOSURES.md#copy-diagnostics) and
[CopyDiagnostics.swift](../Sources/BetterTileApp/CopyDiagnostics.swift).

### Sparkle

The app delegate in [BetterTileApp.swift](../Sources/BetterTileApp/BetterTileApp.swift)
owns Sparkle in Release builds. Debug embeds the framework but creates no
updater, so it makes no update request.

| Calls | Use |
| --- | --- |
| `SPUStandardUpdaterController(startingUpdater: true, updaterDelegate:userDriverDelegate:)` | Created after the status items exist, because callbacks update the menu bar mark |
| `updater.automaticallyChecksForUpdates` | Bound to the Settings switch and reported by Copy Diagnostics |
| `updaterController.checkForUpdates(_:)`, `updater.sessionInProgress`, `updater.canCheckForUpdates` | **Check for Updates…**. Settings closes first when an update is already showing |
| `SPUUpdaterDelegate` `updaterDidNotFindUpdate`, `updater(_:didFinishUpdateCycleFor:error:)`, `updater(_:userDidMake:forUpdate:state:)` | Clears, keeps or updates the update mark through `UpdateIndicator` |
| `SPUStandardUserDriverDelegate` `supportsGentleScheduledUpdateReminders`, `standardUserDriverShouldHandleShowingScheduledUpdate`, `standardUserDriverWillHandleShowingUpdate` | Scheduled updates mark the menu bar first. The update window opens only in immediate focus |
| `SUAppcastItem.displayVersionString`, `versionString` | Stored in `BetterTileAvailableUpdate` until install, skip or no update |

A failed check leaves the update mark unchanged. Signature checks, download,
install and relaunch belong to Sparkle. See [RELEASING.md](RELEASING.md).

### App icon and Dock tile

| Side | Calls | Reads or changes | Failure or absence |
| --- | --- | --- | --- |
| App | `NSApp.applicationIconImage`, `NSApp.dockTile.display()` | The running app's Dock icon. `nil` restores the bundle icon | Required system facility |
| App | `NSWorkspace.shared.setIcon(_:forFile:options:)`, `Bundle.main.image(forResource:)` | Custom Finder icon on the app bundle | A missing image never erases an existing icon. A failed write keeps the record for a later try |
| App | `lstat` on `Icon\r`, `Data(contentsOf:)` on `Icon\r/..namedfork/rsrc`, `SHA256.hash` | Whether a custom icon exists and whether BetterTile wrote it | An unreadable icon counts as present, so BetterTile changes nothing |
| App | `CFPreferencesAppSynchronize`, `DistributedNotificationCenter.postNotificationName(_:object:userInfo:deliverImmediately:)` | Flushes `BetterTileAppIcon`, then posts `<bundle identifier>.appIconChanged` with no payload | No bundle identifier means no post |
| Plug-in | `NSDockTilePlugIn.setDockTile(_:)`, `DispatchQueue.main.async` | Entry point from the Dock helper. Work moves to the main queue without an actor isolation check | A `nil` tile stops observation |
| Plug-in | `Bundle(for:)`, `Bundle(url:).bundleIdentifier`, `CFPreferencesCopyAppValue` | The app path, the app's bundle identifier, and only the `BetterTileAppIcon` value | No app or identifier gives the tile back to the Dock |
| Plug-in | `DistributedNotificationCenter.addObserver(forName:object:queue:using:)`, `removeObserver` | Rereads the choice on each change notification | No polling and no timer |
| Plug-in | `NSDockTile.contentView`, `size`, `display()`, `NSImageView`, `Bundle.image(forResource:)` | Draws the saved Classic, Ice Blue or flat Dark picture | No saved choice or a failed image load sets `contentView = nil`, and the Dock draws the bundle icon. A failed load retries on the next notification |

The plug-in sets no preferences, opens no network connection and needs no
permission. The Dock session marker uses `DockSession` and
`DockAppearanceObserver` from `BetterTileMacOS`. See
[Dock tile plug-in](SECURITY_DISCLOSURES.md#dock-tile-plug-in) and
[Dark and Dock sessions](SECURITY_DISCLOSURES.md#dark-and-dock-sessions).

### Other frameworks

| Framework | Calls | Use | Source |
| --- | --- | --- | --- |
| CryptoKit | `SHA256.hash(data:)` | Finder icon digest and approval hashes for reopening saved apps. Local only | [BetterTileApp.swift](../Sources/BetterTileApp/BetterTileApp.swift), [WorkspaceSetup.swift](../Sources/BetterTileApp/WorkspaceSetup.swift) |
| OSLog | `Logger`, `OSSignposter` with subsystem `com.lmckarma.BetterTile` | Unified log entries and signposts in the categories `ApplicationUI`, `Model`, `Bento`, `Tabbed`, `SavedLayoutTiming`, `WindowSwitcher` and `request-focus`. App identifiers in `request-focus` entries use `.private`. These targets write no log file | [BetterTileModel.swift](../Sources/BetterTileApp/BetterTileModel.swift), [SavedLayoutApplier.swift](../Sources/BetterTileApp/SavedLayoutApplier.swift), [PaneApplicationPicker.swift](../Sources/BetterTileApp/PaneApplicationPicker.swift) |
| UniformTypeIdentifiers | `UTType.json`, `.applicationBundle`, `.plainText`, `NSOpenPanel`, `NSSavePanel` | Import and export of Saved Layouts and Saved setups, choosing an app. The app reads only the file the user picks | [SavedLayoutSettings.swift](../Sources/BetterTileApp/SavedLayoutSettings.swift), [WorkspaceImport.swift](../Sources/BetterTileApp/WorkspaceImport.swift), [ApplicationPicker.swift](../Sources/BetterTileApp/ApplicationPicker.swift) |
| AppKit pasteboard | `NSPasteboard.PasteboardType("com.lmckarma.BetterTile.menu-action")`, `NSPasteboardItem` | Drag reorder of menu panel actions inside Settings | [MenuBarSettings.swift](../Sources/BetterTileApp/MenuBarSettings.swift) |
| Carbon.HIToolbox | `kVK_…` key codes, Apple event constants | Window Switcher keys and the launch at login check | [WindowSwitcherView.swift](../Sources/BetterTileApp/WindowSwitcherView.swift), [BetterTileApp.swift](../Sources/BetterTileApp/BetterTileApp.swift) |
| Dispatch | `DispatchQueue.main`, `DispatchSource` | Main-queue hops and file change sources | [DockTileRefresh.swift](../Sources/BetterTileApp/DockTileRefresh.swift), [SavedLayoutFileWatcher.swift](../Sources/BetterTileApp/SavedLayoutFileWatcher.swift) |
