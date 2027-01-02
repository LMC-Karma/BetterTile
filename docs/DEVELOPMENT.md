# Development setup

Everything a new contributor needs to build, run, and test BetterTile on their
own Mac. Read [AGENTS.md](../AGENTS.md) for the architecture rules and
[CONTRIBUTING.md](../CONTRIBUTING.md) for the branch and pull-request workflow.
The canonical security, privacy, dependency, networking, and permissions policy
is [SECURITY.md](../SECURITY.md). Feature-by-feature disclosures are in
[SECURITY_DISCLOSURES.md](SECURITY_DISCLOSURES.md).

---

## Prerequisites

- **Apple Silicon Mac**
- **macOS 26** or later
- **Xcode 26.6** or later, with its **Metal Toolchain** component. CI builds
  with Xcode 26.6. Xcode 27 also builds the project. See
  [Swift versions](#swift-versions).
  `BetterTileMacOS` precompiles a Metal shader. If a build fails with
  "missing Metal Toolchain", run `xcodebuild -downloadComponent MetalToolchain`
  once (about 840 MB).
- A **free Apple ID** (no paid Apple Developer Program needed — see signing below)

### Swift versions

| Item | Value | Source |
| --- | --- | --- |
| Required Xcode | 26.6 or later | The version CI builds with |
| Minimum Swift compiler | 6.3 | Included in Xcode 26.6 (Swift 6.3.3) |
| Swift package tools version | 6.2 | `swift-tools-version` in `Package.swift` |
| Language mode | Swift 6 | `swiftLanguageModes: [.v6]` in `Package.swift`; `SWIFT_VERSION = 6.0` in the Xcode project, which selects Swift 6 mode |

The tools version is the oldest SwiftPM that can read `Package.swift`. It is
not a supported compiler. Complete strict concurrency checking is on in the
Xcode project.

---

## 1. Clone

```sh
git clone https://github.com/LMC-Karma/BetterTile.git
cd BetterTile
```

---

## 2. Sign the app with your own free Personal Team

BetterTile controls other windows through the Accessibility API. macOS grants
that permission to a specific **code-signing identity**, so each developer signs
the app on their own machine. You do **not** need the paid ($99/yr) Apple
Developer Program — a free **Personal Team** is enough.

**One-time setup on your Mac:**

1. **Xcode → Settings → Accounts →** add your Apple ID (the `+` button).
2. Make sure Xcode has created an Apple Development certificate for that
   account, then find its Team ID:

   ```sh
   security find-identity -v -p codesigning
   ```

   The 10-character value in parentheses after your Apple Development identity
   is the Team ID. If more than one identity is listed, choose the intended
   Personal Team.
3. Create your private signing configuration:

   ```sh
   cp Config/LocalSigning.xcconfig.example Config/LocalSigning.xcconfig
   ```

   Replace `YOUR_TEAM_ID` in the copied file with the Team ID from step 2.
4. Confirm Git will never publish it:

   ```sh
   git check-ignore Config/LocalSigning.xcconfig
   ```
5. Open `BetterTile.xcodeproj`. Do not change the Team or bundle identifiers in
   the shared project; signing is supplied by your local configuration.

The repository tracks only `Signing.xcconfig` and the example. Each contributor's
`LocalSigning.xcconfig` is gitignored, so changing signing identities never
changes `project.pbxproj`.

### Let an agent perform the setup

After cloning, give your coding agent this instruction:

> Set up BetterTile for development on this Mac. Follow `AGENTS.md` and
> `docs/DEVELOPMENT.md`. Configure the gitignored local signing file, but never
> access or export signing private keys, change the bundle identifier, or commit
> machine-specific configuration.

The agent can detect an existing Apple Development identity, create the local
configuration, validate the build, and open the Xcode project. Account login,
certificate creation, `sudo`, and the Accessibility permission remain explicit
user actions.

### Why not just "Sign to Run Locally"?

Xcode's ad-hoc *Sign to Run Locally* identity changes on **every** rebuild, so
macOS drops the Accessibility grant each time and you re-grant constantly. A
Personal Team gives you a **stable Apple Development identity**, so the grant
survives rebuilds on your machine.

### The one free-tier limitation

A free Personal Team's provisioning profile **expires after 7 days**. If you're
actively developing you rebuild from Xcode well within that, so it never bites.
If the app ever refuses to launch after a week off, just rebuild from Xcode and
it's signed fresh.

### This has nothing to do with the published beta

Three signing contexts exist and they never touch each other:

- **Your BetterTile Debug Xcode builds** use *your* Apple Development identity from your
  gitignored `Config/LocalSigning.xcconfig`. Nothing here is committed.
- **CI and `swift build` / `swift test`** build with `CODE_SIGNING_ALLOWED=NO`.
  Those are unsigned validation builds and are never distributed.
- **The published beta** uses the maintainer's Developer ID Application
  identity through `Tools/release-beta.sh` alone, and Apple notarizes it. See
  [RELEASING.md](RELEASING.md).

Nothing you do locally changes what testers download, and the release tool never
reads your signing identity.

---

## 3. Run and grant Accessibility

1. Select the shared **BetterTile** scheme and **Run** (⌘R). Xcode builds
   **BetterTile Debug** and launches it from DerivedData into the **menu bar**
   (the Dock icon is optional, off by default). Do not copy the Debug app into
   `/Applications`.
2. On first launch it explains how to grant Accessibility. Open
   **System Settings → Privacy & Security → Accessibility**, and enable
   **BetterTile Debug**.
3. That's it — the grant is stored **per machine**, so every contributor does
   this once on their own Mac. It is not shareable across machines (macOS
   security design), but thanks to Personal Team signing it survives your
   rebuilds.

If you revoke and re-grant, or switch signing identity, remove the stale
BetterTile Debug entry from the Accessibility list once, then re-add the
freshly signed build.

BetterTile Debug is intentionally separate from the public app:

- its bundle identifier is `com.lmckarma.BetterTile.debug`
- its configuration is stored under
  `~/Library/Application Support/BetterTile Debug/`
- its `UserDefaults` and Accessibility grant are separate
- Sparkle and all update controls are inactive
- its icon carries a black **DEBUG** badge at the bottom edge

Run, Test, Analyze, and Profile use the Debug identity. Archive uses the public
Release identity. If one variant is already running, the other asks to quit it
before registering shortcuts or observing windows. This permits both apps to
remain on the Mac without letting them manage the desktop at the same time.

### Preview Setup without changing permissions

In Xcode, edit the BetterTile scheme. Under Run → Arguments, add
`--preview-setup` to Arguments Passed On Launch. Run the Debug build.
Disable the argument to return to normal startup.

The preview runs in a separate window without starting the window manager.
The installed release can keep running. Choose Missing, Listed, Checking,
Denied, or Granted. In Missing, drag the app row into the sample list.
The preview accepts only its own app URL. Use Replay to repeat the three
bounces. Reduce Motion suppresses them. The system setting also takes
precedence. Choose Simulate Grant to test mode selection and the tour.
Choose Continue to see the Switching page. **Start in Manual** exits the
preview without requesting access, saving or moving windows. Choose What’s New
to see the page that opens once after an update.

This checks the guide and its drag data. Test the actual System Settings
drop, confirmation and floating panel placement separately.

### Try Desktop Workspaces with real windows

Right-click the BetterTile menu bar icon and choose **Desktop Workspaces**.
Use a normal Debug build with test windows. These commands affect real apps.

- Open **Window Switcher…**. Type a title, then press Return or Escape.
  A ↗ marks a window on another desktop. macOS can omit windows on
  other Spaces. Try two windows of the same app on separate desktops.
  Verify the chosen window again after a desktop visit. Also start BetterTile
  with five test windows already on a different desktop and two here.
  Check all seven before visiting the first desktop. Pick the last remote
  card. Verify that the exact window receives focus without a manual prompt.
  Repeat with Command-Tab. A first-visit card must not offer Close or Minimize.
- Open **Settings → Window Switcher**. Choose Option-Tab or Command-Tab.
  Tap to go back or hold to browse. Shift reverses direction. Release to
  select. Try Grid and List. Open the switcher under a parked pointer.
  Press Tab twice quickly while holding the modifier. Check that the picker
  appears on the pointer's display and advances by window. Choose Active
  Window and Main Display in turn. Confirm that a stationary pointer cannot
  change selection. Check that a repeat after release or focus loss cannot
  restart the picker.
  Move to another window and release to select it. Repeat with Tab after
  the pointer moves. Check that the search field has no caret
  at first. Navigate the grid with the arrows. Start typing with the
  shortcut held. Type several characters. Backspace must delete just one.
  Up and Down must change selection. With the modifier still down,
  press Tab again. The selection must cycle within the results and keep
  the query. Release the modifier. The results should stay open. Check
  Return and Escape separately. With no search, quickly press Tab twice
  while holding Option, then release Option. Expect one switch to the
  second selection. Repeat the search from the menu. Hold the modifier
  while cycling the results, then press Escape once. Check that the
  switcher closes and leaves focus unchanged. With disposable windows,
  hold Option and click Minimize. Press Option-Tab before releasing
  Option. The first window must stay open and unminimized.
  Check **Include windows on other desktops** in the menu and keyboard
  pickers. Turn the shortcut off.
- In List and Grid, try all three sizes. Use disposable documents. Hover
  over a different window from the keyboard selection. Check that Small
  uses the top left of the picture without a pill. Check the desktop label
  and the trailing controls on wider cards. Click the red ×.
  Check that only that window receives a close request. Repeat with the
  minus button. Verify that only the clicked window minimizes. Restore it
  from the ••• menu. Hold Option and verify each action waits for release.
  Try closing an unsaved document and cancel the save sheet in the app.
  Repeat with two documents of one app on separate desktops. Use a
  verified remote window and check that its sibling stays unchanged.
  Hidden tabs and unverified remote windows should have neither button.
- Turn on **Show Desktop Bar** without creating a workspace. Verify
  that the list and grid show each ordinary desktop by number. Name
  one desktop and check that it has one entry. Switch using a numbered
  button. Verify that no layout is applied. Click **+** in the grid and
  cancel. No desktop should be created. Repeat the numbered switch with a
  full-screen app between ordinary desktops. The app has no number of its own.
- Choose **Left of Dock**, then **Right of Dock**. Check that the bar moves to
  that end at once. Click its buttons right after an auto-hidden Dock appears.
  Every click must reach the bar, not the window below it.
- Try Numbers, Miniatures and Buttons. Verify
  a six-desktop bar beside a 72 pt Dock with 120 pt available. Check each
  row, the gap between the Dock and bar, and the list and grid buttons.
  Compare both glass edges with **Match Dock size** on. Try a manual
  size, return to matching, then check the manual choice persists.
  Compare Clear, Regular, Solid and Reduce Transparency over a patterned
  background in each appearance. Idle numbers have no fill or border.
  Check hover before and after scrolling under a stationary pointer.
  The current desktop keeps its rounded square. Test keyboard focus.
  Try a thin Dock
  on each edge and a two-digit desktop number. When the Dock fills its edge,
  check the bar moves inward and leaves the Dock clickable. Grow the Dock
  into an open preview and verify that the preview dismisses.
- Enable **Show chevron**. Fold the bar and check the freed area passes
  clicks through. Relaunch and expand the bar. Try both ends of a bottom,
  left and right Dock, with Reduce Motion on and off. Click again during a
  fold and check that it turns back from its current shape. Folding the sample
  in Settings must leave the live bar alone. Disable the setting and
  check that the full bar returns.
- Start with the Dock hidden. Move the pointer to the edge, leave before
  reveal, then repeat and stay. Reverse direction midway through a slide.
  Compare the Dock list and the bar frame at the first movement, through
  the slide and when both settle. Repeat with only the chevron visible.
  Check for stray controls on other displays and clicks during motion.
  Check that the display link stops at rest. Record the display refresh
  rate and sample interval when measuring lag.
- Check hover on a desktop and a Dock app. A native Dock click must still
  reach macOS. Confirm a disabled hover preference leaves desktop cards usable.
  Compare Side by Side and Stacked with one, two, seven and nineteen windows
  of one app. Check the window range and every card in the scrolling
  strip. Cross from a magnified icon to the last card. Test hover with
  the bar turned off. Test geometry with app hover turned off. Minimize
  one window using the app's own button. Check that **Restore & Focus**
  appears beside open windows. Click it and verify that the selected
  window gets keyboard focus after the Dock animation. Repeat on another
  desktop. Click another app during the animation. BetterTile must cancel
  its pending focus request. If macOS accepts that click, focus must stay
  with the other app. Very early clicks can be ignored even with the
  **Restore** menu item, which only restores the window.
  Check all picture sizes. Switch between Regular and Compact. Only Regular
  adds a label under a picture. Check the hover actions in both styles.
  An Option-click in a passive preview must leave all windows untouched.
  Compare a standard title bar, a custom toolbar
  and a window with a hidden title bar. Verify that the picture keeps
  content under a hidden title bar and preserves its proportions.
  Scroll to the last window, click it and verify its identity. Repeat
  with previews off, a side Dock, auto-hide and a crowded Dock.
- Check **Settings → General** with and without Screen Recording
  permission. Clicking the status opens **Window Previews**. It must not
  enable pictures or prompt. An existing opt-in must keep pictures on
  current desktops until **Pictures from other desktops** is enabled.
  With test windows on another desktop, check both switcher modes, the
  desktop diagram and both Dock preview styles. Turn off remote pictures
  while a card is open. Remote pictures must disappear. Local pictures
  and the labels for both groups must remain available.
- Skip previews in Setup. Verify icons and titles still work. In **Window
  Previews**, choose **Enable Window Previews…**, deny access and check
  again. Grant access, reopen if required, then scroll, filter and dismiss
  the list. Check that revoking access drops pictures. Test Debug and Release
  separately because macOS tracks their grants separately.
- Choose **Name This Desktop…**. Link a Saved Layout and save.
  Apply it once, visit another desktop and choose the layout in Desktop Bar.
  Verify **Go to Desktop** returns without moving windows. Verify **Apply
  Here…** shows a review before any changes. Cancel and check the old
  window positions. Repeat with two verified destinations.
- Use **Try Desktop Bar** and **Preview Size** on a narrow Settings page.
  Check light and dark appearances, Reduce Motion and Reduce Transparency.
  The sample actions must only change the sample. Open drawer search twice
  quickly. Its close animation must restore the original frame and focus.
  Confirm that Return can never apply a layout or create a desktop.
- In a test profile with disposable apps, choose **Save Current Setup**
  without naming any desktops. Include two displays, one empty desktop
  and multiple windows of one app. Check counts, diagrams, mode and icons
  on every desktop. Select a card without visiting its desktop. Give
  two desktops different default modes and link one Saved Layout to both.
  Check that Done leaves the saved positions intact. Apply uses the linked
  mode. Restore uses the saved mode. Use Now uses the workspace default.
- Move a window, minimize another one and quit two test apps. Choose **Restore
  Setup** once. Check both displays. Delay one app's first window and verify that
  Restore waits on that desktop. Click and type between two desktops. Restore
  must wait and then go on. Press Escape on another run. Check that it stops,
  names the partial result and leaves the save as it was.
- Move a saved window to another desktop, then restore. Verify that BetterTile
  brings it back, that nothing is dragged afterwards and that the pointer returns.
  Repeat with **Use desktop shortcuts** off. The window must stay, and the note
  must name the app.
- Close the last window of a test app that stays running. Restore its
  setup. Verify one background reopen request and the same process and
  launch time. Repeat with a minimized window. It must come back without an open
  request. Give the first display an extra window. It must stay in place while
  the other windows return.
- Interrupt a save, unplug a display and replace a window between samples.
  Verify that an incomplete save never overwrites a complete one. Test
  a valid save with a display absent. Reconnect it and check the retained
  records. Empty just one previously populated desktop. Confirm that
  saving asks before replacing it. Make a remote window unreadable and
  check that Save verifies its desktop or keeps the old setup.
- Remove a middle desktop in a test profile. Check that a surviving
  workspace keeps its name as it moves down one position. Restore must
  report the missing workspace and still handle the other display. Save
  again and check that the freed position no longer blocks future saves.
  Check both app exclusion rules across a save and an immediate restore.
- Save a setup. Check that **Ask to Restore on Launch** is on. Relaunch by
  hand and at sign-in with another app active. Type while desktops change.
  Check that the offer appears at once on the display under the pointer
  and stays on each desktop. Return, Space and Escape should still reach
  the other app. Try snapping, tiling, shortcuts, Desktop Bar and Window
  Switcher. Open Settings and the menu. The offer should stay open.
- Check that the first click on **Not Now** leaves windows in place.
  Wake the Mac and reopen Settings. Neither should repeat the offer.
  Relaunch and click **Restore** once. Check that a missing app opens
  and the saved positions return. Press Escape during a restore to stop it.
  Check **Don’t ask when BetterTile opens** with each answer. Verify the
  switch turns off and the next launch shows no offer. Turn it back on
  in Workspaces. Check that What’s New waits until the offer and any
  restore finish.
- Keep a missing position reserved and link the others.
  **Forget Setup…** clears the catalog after confirmation. Verify that open windows and the Saved Layout library stay intact.
  Relaunch and check that a new setup can be saved.
- Import [the example](examples/WorkspaceSetup.json) in a test profile.
  Cancel first. Confirm once, then check that a repeat import refuses the
  duplicate names. Check both default layouts. Verify no apps opened.
- Open Window Previews, Window Switcher and Desktop Bar from Settings and
  **Desktop Workspaces → Switching & Dock**. Check that all three share the
  main Settings window and history. Try a search with no results, then open
  a page from the menu. The search should clear.
- Press Command-F in Settings and type "halo". The page should move once
  you pause and start at the match, with the other groups faded. Try "gaps",
  "left half", "tranparency" and "zzzz". Press Down and Return to open a
  result, and Escape to clear. Type slowly, four keys a second: the page
  should still move once. Open a setting in **Fine-Tuning** from the
  results. Repeat in Light and Dark, with another accent color, Increase
  Contrast and Reduce Motion. Nothing should jump or blink.
- In Saved Layouts choose **Link to Workspace…**. Verify the Workspaces page
  keeps the chosen desktop and file. Edit the name, leave the page, go
  back and choose **Revert**. Verify that no window moved or layout changed.
- Open ••• without minimized windows or hidden apps. Check the three
  Settings links. Press Escape, then repeat with a minimized window.
  Choose **Restore** and verify the exact window. Check that Quit cancels
  the menu without opening a dialog or restoring a window.
- Compare the switcher, Dock, Setup and creation panels over light and dark
  backgrounds. Repeat with Reduce Motion, Reduce Transparency, Increase
  Contrast and the glass setting off.
- Choose **Add a Desktop…**, select the second display, then cancel.
  No Space should change. Confirm once and check that exactly one new
  desktop opens on that display. From another desktop, choose the empty one
  in Desktop Bar. The desktop must not change. A Result pill must say to
  switch to it manually. After a relaunch, choose **Create Desktop for…** for an unpaired
  workspace and verify its default remains available without applying it.
  With private observations disabled, check the manual Mission Control
  instructions. If interrupted, check the desktop count before retrying.
  Check that each result shows a Result pill on the chosen display.

### Check desktop visits and Restore

Use disposable test windows and existing desktops. A visit activates an app
that has a window on the destination. Check an app with all its windows on one
desktop and an app with windows on two desktops. Confirm the selected window
and the visible desktop. Type, click or scroll during a visit. BetterTile
must not ask for focus afterwards. Visits must never move the pointer or open
Mission Control.

For Restore, start with an inactive destination on each display. Check each
arrival and the return to both original desktops. Repeat with a missing app
whose desktop is empty and not on screen. Restore must stop and ask you to
switch. On two displays, test a missing app when its current desktop has focus
and when it does not.

For a live check use two desktops with different windows of the same app.
Check quick release, reverse, Escape, an app quit during browsing and
switching Spaces during Apply. Check the Dock at the bottom and both sides,
with auto-hide and magnification. Check shortcut conflicts, unlocking,
permission loss and quitting with the panel visible. Confirm the normal
macOS switcher returns when the replacement is off.

### Window motion and linked resizing

Run one focused check per test product.

```sh
Tools/test.sh /tmp/bettertile-motion-core.log --expected-runs 1 --filter 'BetterTileCoreTests.*(Motion|FocusHalo|LinkedResize)'
Tools/test.sh /tmp/bettertile-motion-macos.log --expected-runs 1 --filter 'BetterTileMacOSTests.*(Motion|WindowPictures|FocusHalo|LinkedResize|ResizePreview)'
Tools/test.sh /tmp/bettertile-motion-app.log --expected-runs 1 --filter 'BetterTileAppTests.*(Motion|FocusHalo|LinkedResize)'
```

For a manual check, use disposable windows. Start
with **Window motion → Instant** and repeat with **Glide**. Check a
vertical move, a swap, a move back before landing and an interrupted
placement. Text must keep its size during every resize. Repeat with an
app that lays out slowly. The new layout fades in during travel, and the
landing shows no jump. Verify that windows that trade places do not leave
a copy behind and that the overlay vanishes after landing or cancellation.
Check Reduce Motion and a missing grant without requesting permission in
an unattended test.
Confirm that reviewed Restore and its Undo never wait for pictures.

Compare live resize using the same display, fixture frames, gap and drag
distance on both builds. Include an immediate drag and a delayed app.
Record press delivery, first neighbour write, actual display-link samples
and final gap independently. A 120 Hz request alone says nothing about
the rate of displayed frames.

### Preview Desktop Workspaces in Debug

Pass `--preview-workspaces` to the Debug app instead of `--preview-setup`.
The preview runs before the app delegate starts. Its windows, desktop
associations and Saved Layouts are examples held in memory. It does not
install event monitors, start the updater, launch other apps or access
the user's window manager settings.

1. In Drafting, choose **Apply Default**. Notes takes more room.
2. Visit Research, then return to Drafting. Choose **Undo Apply**.
   The previous split returns. Applying another arrangement that changes
   the same display replaces the previous Undo.
3. Choose **Switch Windows** (Command-K), search for Field guide and press
   Return. Research opens and reveals the tab. The other Safari window
   stays in Drafting.
4. Choose **Simulate Reopen**. The preview gives the returning windows
   new identities and reverses the order of arrival. Check that Field guide
   stays selected. This discards the old Undo and window identities.
5. Close the workspace drawer and hover over Safari. Both Safari windows
   appear with their workspace names. Select References to return to Drafting.
6. Change the default layout without applying it. The windows stay in place.
   Choose a layout in the drawer to apply it without changing the default.

This exercises layout planning and recovery with simulated windows.
Test real Space changes, permission loss, app relaunches and monitor
reconnection separately.

---

## 4. Run the tests

Run focused checks while you work. Before opening a ready pull request, run:

```sh
swift test        # unit + fake-system integration tests
xcodebuild -project BetterTile.xcodeproj -scheme BetterTile \
  -configuration Debug CODE_SIGNING_ALLOWED=NO build
```

That validation build is also named `BetterTile Debug.app`; it is unsigned and
must not be distributed. The release script still builds and validates
`BetterTile.app` from the Release configuration.

CI first runs `changes`, which decides whether the pull request can affect a
build. For build-affecting pull requests, these jobs run in parallel:

- `guards` (Ubuntu): the timing and quarantine guard, its self-test, the Metal
  setup self-test, the runner recovery decision self-test, and nine portable
  release shell tests. These cover test completion, release test completion,
  source selection, appcast handling, signing policy, notarization helpers,
  bundled licenses, the app version reader and the Layout Wheel shader check. Appcast tests use `xmllint` from Ubuntu's
  `libxml2-utils` package; all build and signing commands in these tests are stubs.
- `unit-tests` (macOS, 30-minute limit): builds all test targets once. Then `Tools/ci/run-tests.sh`
  runs the Core, MacOS and App tests at the same time, each in its own process.
  The App tests run in two halves. Every process is one `Tools/test.sh --filter`
  call with that product's parallel width (see
  [Verify complete test runs](#verify-complete-test-runs)).
- `app` (macOS, 60-minute limit): the Debug Xcode build, the Release Xcode build,
  the release workspace cleanup, dry-run key and Dock tile plug-in tests, then
  `swift build -c release`. The Dock tile test also checks the plug-in from the
  Release build.
  The workspace test checks the macOS release tool's fixed temporary directory;
  the key test uses Swift CryptoKit and BSD `stat`. The SwiftPM Release build
  remains a separate check of the package build, including test support, rather
  than only the Xcode app target. Each existing Metal setup step remains before
  its corresponding build.

Pushes to `main` run `changes`, `guards` and `unit-tests`, and skip `app`.
The unit tests catch skew between merged pull requests even though branches need
not be up to date. Pull requests and `workflow_dispatch` keep full validation.
A nightly schedule at **07:23 UTC** runs full validation on `main`. PR runs replace
older runs on the same ref. Other runs, including scheduled runs, share a
per-commit concurrency group and do not cancel in-progress runs.

The required `test` aggregate always runs. It requires `changes` to succeed and
each downstream job to match its expected result. For docs-only pull requests,
all three downstream jobs must be skipped. For pushes, only `app` must be skipped.
For other build-affecting runs, all three must succeed. A failed or cancelled
classification, or an unexpected failed, cancelled or skipped job, fails `test`.
Add every new CI job to `test`'s `needs` list and define its expected result.

`rerun-unacquired.yml` observes completed CI failures and can rerun failed jobs
at most twice (only attempts 1 and 2 qualify). It ignores the `test` aggregate
and requires every other failed or cancelled job to have zero steps, or only
unstarted step placeholders plus a “not acquired by Runner” check annotation.
Any executed step blocks the rerun, including setup failures and real test
failures. The workflow uses only `GITHUB_TOKEN` and GitHub's API on Ubuntu; it
never checks out or runs PR code. See [the security disclosure](SECURITY_DISCLOSURES.md#ci-runner-recovery)
for its permissions and removal. The push-only rule, nightly run and automatic
rerun need verification after merge.

> **Note:** The Layout Wheel liquid tests need the compiled shader,
> `LayoutWheelLiquid.metal`. Swift 6.4's default build system (Swift Build)
> compiles it. Swift 6.3's default native build system skips Metal files.
> `Tools/test.sh` therefore compiles the shader with
> `Tools/build-test-shader.sh`, with the same flags as the app build. It names
> the folder in `BETTERTILE_TEST_SHADER_DIRECTORY`, which only test builds read.
> Use `Tools/test.sh` for these tests, as CI does. Tests that draw with the
> liquid renderer carry the `.liquidPipeline` trait. Without the shader library
> or a usable Metal device, each of them fails once and names the step that
> failed, for example "BetterTile_BetterTileMacOS.bundle with default.metallib
> is missing".

> **Note:** `swift test` needs the full Xcode toolchain. If you see
> `no such module 'Testing'`, point the command line at Xcode:
> `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer`.

> **Note:** If the checkout is in iCloud Drive or another synced folder,
> `swift test` can fail at `CodeSign` with "resource fork, Finder information,
> or similar detritus not allowed". The sync service adds extended attributes
> to the build products in `.build/`. Put SwiftPM's build output outside the
> synced folder:
>
> ```sh
> swift test --scratch-path /tmp/bettertile-build
> ```
>
> `xcodebuild` is not affected by default because it writes to
> `~/Library/Developer/Xcode/DerivedData`.

Check the command’s exit status. Piping `xcodebuild` output through `tail`
hides a failed build unless the shell preserves the pipeline’s failure status.

### Verify complete test runs

`Tools/test.sh LOG` runs `swift test`, preserves its exit status and requires three
complete passing Swift Testing summaries, one for each test product. A helper
can exit 0 before its tests finish when AppKit stops the async runner's main
run loop. Exit 0 alone does not establish a pass. Read all three summaries and
check for an unfinished `Test run started.` section. To check an existing full
log, run `Tools/check-test-log.sh LOG`. For a filter that selects one product,
use `Tools/test.sh LOG --expected-runs 1 --filter PATTERN`. A filter that selects
several products needs `--expected-runs` set to that product count. Do not accept a
missing summary or replace a failing full run with isolated passing tests.

`Tools/test.sh` also sets each product's Swift Testing parallel width: the
largest number of tests that run at the same time. Its `product_width` function
is the only definition. CI and `Tools/release-beta.sh` get the widths from it.

| Test product | Parallel width |
| --- | --- |
| `BetterTileCoreTests` | Swift Testing's default |
| `BetterTileMacOSTests` | 8 |
| `BetterTileAppTests` | 32 |

A full run calls `swift test --filter PRODUCT` once for each product, with that
product's width, as CI does, and writes all three into one log. A
failing product does not stop the run, so the log reports every product. A
product that fails before its test run starts, such as a build failure, stops
the run, because later products would fail the same way. A filter that starts
with a product name, such as `BetterTileAppTests` or
`'BetterTileMacOSTests.*NativeFocus'`, gets that product's width. Any other
filter runs in one `swift test` call with Swift Testing's default width.

Plain `swift test` can start thousands of App cases together. Their
main-actor work can exhaust a case timer before the test makes progress.
When Swift Testing has no configured width, `.appTestApplication` queues
test functions on 32 independent lanes. Each lane runs one case at a
time. A function waits for its lane before the individual case timers
start. Settings UI tests keep their own exclusive lease. A configured
width bypasses the lanes. Core and macOS tests keep their existing
scheduling.

Set `BETTERTILE_TEST_DISABLE_SAMPLING=1` in the test process environment
to keep watchdog reports without running `sample`. This covers both long
tests with no progress and delays on the main thread or task pool. It
leaves the test timeouts and pass criteria unchanged.

After `swift build --build-tests`, `Tools/ci/run-tests.sh LOG_DIRECTORY` runs
the products concurrently, as CI does. Startup is staggered because even a
prebuilt test run can open SwiftPM's build database. Each process must start
its tests or exit before the next process starts. The second App half skips the same
pattern that the first half selects, so no test is left out. Every part must
report a complete passing summary. The script prints each line at once with the
name of its part, so a part that hangs shows where it stopped. It exits with an
error when any part fails.

The runner refuses an inherited `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH`,
because one value would apply to every product and could put a release run on a
width that CI does not use. To try another width, run `swift test` directly and
check its log with `Tools/check-test-log.sh`.

Native test products bootstrap an empty application before any test body runs.
The shared `NativeApplicationTrait` applies at suite level where possible;
global `@Test` functions need `.appTestApplication` or `.macOSTestApplication`.
Swift Testing does not guarantee suite order. A shared startup task gates only
bootstrap, so test bodies retain their normal parallel execution.

The application starts with prohibited activation policy and no windows. Before
each `NSApplication.run` entry, support requires accessory policy. App tests start
their long-lived host at the outer run-loop boundary before fixtures can create
or order a window. macOS tests first enter an empty owned loop, then retain a
short owned event pump for each native interaction. A common-mode
callback can run before AppKit has finished launching.
Ordering an offscreen fixture then can bring the test process to the
foreground. Both hosts wait for `NSApplication.didFinishLaunchingNotification`
and schedule the first fixture on a subsequent run-loop turn. They check
that the host is still empty and inactive before admitting tests.

Test hosts must stay inactive and must never take focus from the user. Tests do
not need a Dock icon or regular activation policy. After each test and UI lease,
support checks process activity and policy, naming the test on failure. After
recording an activity failure, it requests deactivation of this process once and
logs the request. This does not confirm that inactivity or user focus was restored.
The recorded failure remains. Passing checks never deactivate the process. Window
fixture, ordering, launch, and loop helpers reject a missing bootstrap context.
Native interactions also require `.settingsUI` or `.macOSUI`. Once the App host
is running, `withNativeEventLoop` checks the lease and runs the operation directly.
After bootstrap, the macOS pump uses `nextEvent`, `sendEvent` and `updateWindows`
until the scheduled operation completes, with the existing ten-second ceiling.
It does not re-enter `NSApplication.run` or call `NSApp.stop`. `NSApp.isRunning`
is false inside the pump; the fixture ownership flag identifies the owned loop.
Native tracking
stays inside this owned pump instead of SwiftPM’s outer executor loop.
The operation still runs in common run-loop modes; the App host’s outer-loop
startup gate is unchanged.

Offscreen fixtures that need real key status use `makeKeyAndOrderFrontForTesting`.
The shared helper completes native ordering before making one key request.
AppKit's combined `makeKeyAndOrderFront` call makes a window key before ordering
finishes; a deactivation during ordering can clear that key state. The regression
runs after the long-lived App host has started, injects deactivation during
ordering, and requires a real key window without activating the test process.
It does not depend on which suite runs first. macOS render fixtures use the same
helper. Keep an ordered key fixture only for the step that needs it. The Space
fixture orders and makes its panel key inside the admitted native operation,
requires real key status at the press, then orders it out before the pump returns.
This reduces exposure to external activation; it does not establish that the
window server excludes every test window from fallback activation.
Key-status assertions retain their original conditions and include
process-local activation, ordering, occlusion, and loop diagnostics. Diagnostics
record only whether this process is frontmost, without another app's identity.
Set `BETTERTILE_TEST_APPLICATION_AUDIT` to a JSONL path for timestamped state checks.
Set `BETTERTILE_TEST_ACTIVATION_TRACE` to a separate JSONL path for activation
notifications, current test scopes, and owned-window state. Both are opt-in and
process-local; neither activates another application.

### Release test lane

Run the default suites with Release optimization and the same completion guard:

```sh
Tools/test.sh /tmp/bettertile-release-tests.log --release
```

`--release` passes `-c release -Xswiftc -enable-testing -Xswiftc
-DBETTERTILE_TEST_HOOKS` to SwiftPM. It does not define `DEBUG`. On a shared
machine, pass `--release` through the prescribed full-suite lock helper.
The log must contain all three complete passing product summaries. Each
product uses the parallel width in the table above. Filters
still require the matching `--expected-runs N` before `--release`.

`BETTERTILE_TEST_HOOKS` exposes instrumentation read only by tests. Never use it
for product behaviour. `Package.swift` enables it for Debug SwiftPM targets and
Xcode's Debug package targets. The Xcode app target does not inherit that define,
so App-module hooks are available in SwiftPM test builds, not in the Xcode app.
The Release test lane enables the define only on the command line. A normal
Release library or Release Xcode app has neither these hooks nor testability.
Keep Debug identity, diagnostics,
calibration and updater differences under `DEBUG`. Tests of those differences
must exercise their Release counterparts where available. Arrival-trace tests
cover Debug-only diagnostics and retain their existing Debug condition.

Optimized tests must wait for the state they assert. A fixed number of
`Task.yield()` calls does not establish that another task completed.

This lane keeps the default suite's strict inactivity guard. The native focus
lane remains separate and opt-in; do not enable it for a full Release run.
Never distribute a Release app built with the lane's compiler flags.

CI sets `BETTERTILE_LOCAL_WINDOW_TESTS=1` in its unit-test job. This disables
only TestWindowAudit’s periodic display-intersection sampler. The synchronous
offscreen-frame checks and the default inactivity guard still run. Unset it
for the periodic sampler in local full-suite runs; the name does not select the
native focus lane.

### Native focus tests

The opt-in native focus lane contains 15 macOS test functions that inspect key
state or exercised an observed activation path. App tests stay in the default
run unless they require a real key window while the process is inactive, or have
test-specific activation evidence. A negative key-state assertion alone does not
justify excluding an App test from the default run.

The 14 App exceptions are the ordering regression, the already-ordered host
check, the strip ordering/key-status check, two chooser Escape tests, seven
Settings picker tests, the Settings window title test, and the app picker's
first-key test. Six Settings picker tests call `LivePanelHarness.open`, which
requires a real key panel before native keyboard dispatch. The title test puts
the real Settings window on screen. The remaining exceptions assert positive real
key status directly. No App exception is based on a measured activation episode.

Gated suites use `.enabled(if: NativeFocusTestLane.isEnabled)` and the recursive
`.nativeFocus` marker. Every other test stays in the default run, whose activity
guard still fails if its process activates. App rendering, non-key-state and
unordered-host tests remain enabled by default.

Run native focus tests only while nobody is using the Mac, or on a spare machine.
They may take keyboard focus. Activation is recorded in this lane without failing
the support activity guard. Each run ends with an activation episode count, the
tests at the first active sample and notification delivery, and observed durations.
An episode still active at exit is marked explicitly. Notification delivery can
lag actual activation, so its current test does not identify the cause.
All test-body assertions still apply, including the ordering regression's inactive
precondition; a failure of that precondition is a lane failure.

Run only the filtered per-product lane commands, with attribution and the activity
audit enabled:

```sh
BETTERTILE_NATIVE_FOCUS_TESTS=1 \
BETTERTILE_TEST_ACTIVATION_TRACE=/tmp/bettertile-native-focus-macos.trace.jsonl \
BETTERTILE_TEST_APPLICATION_AUDIT=/tmp/bettertile-native-focus-macos.audit.jsonl \
Tools/test.sh /tmp/bettertile-native-focus-macos.log --expected-runs 1 \
  --filter 'BetterTileMacOSTests.*NativeFocus'

BETTERTILE_NATIVE_FOCUS_TESTS=1 \
BETTERTILE_TEST_ACTIVATION_TRACE=/tmp/bettertile-native-focus-app.trace.jsonl \
BETTERTILE_TEST_APPLICATION_AUDIT=/tmp/bettertile-native-focus-app.audit.jsonl \
Tools/test.sh /tmp/bettertile-native-focus-app.log --expected-runs 1 \
  --filter 'BetterTileAppTests.*NativeFocus'
```

Use fresh evidence paths for each run. Setting the flag does not permit activation
in tests outside a `.nativeFocus` suite. Startup bootstrap still requires an empty,
inactive accessory host. Only the native interaction and after-test support checks
permit activation inside the enabled lane. Do not set the flag for an unfiltered
product run: a lane activation can remain active when following default tests run.
Their strict activity guard will fail, and the process can keep the user's keyboard
focus. The filtered commands keep these two kinds of checks in separate processes.

`NativeLaneMembershipTests` pins the exact 15 macOS and 14 App function names by
reading the gated suite declarations, including tests inside nested suites. Review
any membership change and update the documented lane list together with the pin.

`NativeFocusSettingsWindowChromeTests` shows the Settings window on a real display.
It also needs `BETTERTILE_LOCAL_WINDOW_TESTS=1`, which CI sets. On a developer Mac
it runs only with `BT_SETTINGS_CHROME_SCREEN` set to the name of a display the test
may use, such as a test display. On CI it uses the main display.
With `BT_SETTINGS_CHROME_PNG` set, it also writes pictures of the window.

UI test leases are acquired in the outer function scope, before Swift Testing
starts each case's time limit. `.settingsUI` and `.macOSUI` serialize a function's
parameter cases while it owns the resource. Native application startup also
runs before case timers; per-case activity checks remain in place. Keep body
limits unchanged when adding a UI lease. Queueing has a separate ten-minute
watchdog that reports test lease starvation, and cancellation removes a queued
waiter without consuming the next ownership.

Never stop the main run loop in tests. Test bodies and fixtures must not call
`NSApp.stop` or `CFRunLoopStop` themselves. Use `withNativeEventLoop` or
`performNativeClick` under `.settingsUI` or `.macOSUI`; only the shared loop
support may stop a loop that it owns. Stopping the outer loop can make SwiftPM's
helper exit 0 before the test run finishes.

### Measure Saved Layout planning

Normal runs check all five Core workloads and the fake-window Apply, repeat
and Undo flow once. To collect medians on a quiet machine, run the same
fixtures serially with repeated measurements enabled.

```sh
BETTERTILE_PLAN_BENCH=1 Tools/test.sh /tmp/bettertile-plan-core.log --expected-runs 1 \
  --filter BetterTileCoreTests.SavedLayoutFillTests --no-parallel
BETTERTILE_PLAN_BENCH=1 Tools/test.sh /tmp/bettertile-plan-app.log --expected-runs 1 \
  --filter 'BetterTileAppTests.*sixSlotTwelveWindowApplyRepeatAndUndo' --no-parallel
```

Use the same build configuration for both versions. Add `--release` after
`--expected-runs 1` for optimized code. The App measurement covers the
planning phase only. It excludes live Accessibility and window writes.
Elapsed time is diagnostic and does not determine whether a test passes.

### Export snapshots separately

Never set `BT_SNAPSHOT_DIR` for a full product or suite run. Exporting every UI
snapshot adds main-actor work and can invalidate elapsed-time tests. `Tools/test.sh`
refuses a set `BT_SNAPSHOT_DIR` (even empty) before it builds or runs tests. Unset that
variable for suite validation. On a shared machine, use the prescribed full-suite
lock helper as usual.

Export captures in a separate focused command that selects only the intended
snapshot suite, for example:

```sh
mkdir -p /tmp/bettertile-snapshots
BT_SNAPSHOT_DIR=/tmp/bettertile-snapshots \
  swift test --filter SavedLayoutPagePlanOutcomeSnapshotTests
```

Saved Layout creation renders both layout widths in regular tests. It uses
light appearance for the narrow width and dark for the wide width. The
Saved Layout V2 and App Groups suites use one appearance each. An export
keeps every combination. To inspect the full set, use the filter
`'BetterTileAppTests\.(SavedLayoutCreationSnapshotTests|SavedLayoutV2SnapshotTests|AppGroupsSectionSnapshotTests)'`
in the command above.

Keep private captures outside tracked files.
Do not use a broad filter such as `BetterTileAppTests` for capture export.

### Testing timers without real time

Use `BetterTileClock.live` as the product default. Timer tests can import the
test-only `BetterTileTestSupport` target and inject `ManualClock().clock`.
Keep the manual clock instance so the test can advance it:

```swift
let manual = ManualClock()
let debouncer = DisplayRefreshDebouncer(clock: manual.clock)
debouncer.schedule { refreshCount += 1 }
let task = try #require(debouncer.task)
await manual.waitForSleepers(count: 1)
manual.advance(by: .milliseconds(120))
await manual.drain(task)
#expect(refreshCount == 1)
```

The task handle above is available through `@testable import BetterTileMacOS`.
Wait for sleep registration before advancing. Otherwise a new task could
start its delay after the advance. `advance(by:)` resumes due continuations
in deadline order, with registration order breaking ties. The executor
controls when their task bodies run. `drain(task)` waits for that known task
to complete; it does not guess how many executor turns are enough, advance
time, or drain the AppKit run loop. For chained delays, wait for each new
sleep registration and advance to its deadline before joining the task.
For cancellation tests, retain the task before cancelling, advance beyond
every relevant deadline, and drain it before asserting no action occurred.

`waitForSleepers(count:)` counts every registered sleeper that has not resumed,
not only new ones. `waitForSleepers` and `drain` wait until the expected sleep
or task happens. Give suites that use them a `.timeLimit`, so a missing sleep
fails the test instead of stalling the run.

For a failure-sensitive registration handshake, require
`await manual.waitForSleepers(count: 1, timeout: .seconds(45))`. This overload
returns false at its deadline or on cancellation. Its live monotonic deadline
bounds executor progress; it does not advance virtual policy time or add a
product delay. Native AppKit tests can block the main actor for several seconds,
so this handshake allows 45 seconds within the suite's one-minute backstop.
Keep the suite time limit as a backstop for joining known tasks.

The app fake drives waits with a virtual budget above 200 ms by jumping to the
next registered sleeper. At most 200 one-millisecond turns remain available for
short boundary probes. Fixtures can also explicitly request deadline driving
for shorter waits. A real executor handoff lets resumed operations register
their next wait before the driver chooses another deadline. `ManualClock` and
`BetterTileClock` sleeps, including `sleep(for:)`, take an explicit
`isolation: isolated (any Actor)? = #isolation` parameter: a main-actor task
registers its wait before it leaves the main actor, on every supported
toolchain. A generic `Clock` call and a call that names `tolerance:` without
`isolation:` use the plain `Clock` requirement and run on the global executor.
The driver also waits until each sleeper that an advance resumed has run again
in its caller's isolation (`returningSleepCount`), so a multi-step policy loop
such as settlement gets every step of the advanced interval. With no policy
sleeper, virtual time stays frozen while a separate bounded executor watchdog
observes completion. The fixture announces a queued event pass's sleep and
waits for its clock continuation to register before choosing an unrelated
deadline. A virtual budget is only a bound: when the earliest registered
sleeper lies beyond it, the driver keeps time frozen while an in-budget sleep
can still register. It does not invent a jump to the budget timestamp. The
driver also observes work resumed exactly at its virtual budget deadline.

Use `joinWindowEvent(on:)` to join one captured event pass. It observes the
model's task-handle release before joining the task with virtual time frozen.
This prevents a later backoff or recovery timer from running while completion
of the captured pass is still being delivered. `advance(by:)` likewise stops
virtual time at the requested checkpoint while observing task completion.
`joinSettlement(_:on:)` uses the same contract for one captured sampling pass,
before any replacement retry. These helpers do not spend the rest of their
budget on unrelated policy timers.

Runtime fixtures must also observe the state they are waiting for. An automatic
Saved Layout attempt held for unlock intentionally stays non-idle. Join its
scheduled forward tasks and observe the registered hold; do not spin a fixed
number of executor turns waiting for idle. Direct user actions with no runtime
task handle need an explicit outcome predicate. Advancing a ManualClock wakes
continuations; use a bounded registration handshake before asserting that a
resumed operation has reached its next wait.

The app fake's `drive` and `join` helpers record a test failure and return nil
when their virtual-time budget expires. `drive` cancels its operation task;
`join` also cancels the input task it was waiting for. Neither awaits an
unfinished task after timeout. Cancellation removes registered manual-clock
sleepers. A noncooperative operation can outlive its helper, so test cleanup
must still release any fixture resources it owns.

### Test timing and quarantine guard

Run `Tools/ci/check-test-timing.sh` to check Swift files under `Tests/` without
building them. It checks sleep calls and reads from real clocks. Use the
injected clock in new tests. When a test needs real time, put
`// real-time: <reason>` on the call line with a non-empty reason.

The baseline records unannotated call counts by file and API. It survives line
shifts, but cannot detect a removed call replaced by another call to the same
API in the same file. A count increase fails. A decrease passes with a hint.
After removing calls, run `Tools/ci/check-test-timing.sh --update-baseline` to
lower the counts. This command refuses increases unless `--allow-increase` is
also supplied. Review any increase before accepting it.

Disable a flaky test with `.disabled("quarantine: #123 <reason>")`. Use its issue
number and a non-empty reason. Other `.disabled(...)` calls fail unless already
baselined. Condition gates, `.enabled(if:)` and `.disabled(if:)`, are allowed.

The guard checks the known API spellings, including calls split across lines.
It ignores comments, string contents, fixed dates such as
`Date(timeIntervalSince1970:)`, and clock instant types. It does not resolve
aliases or calls inside string interpolation. Run its fixture tests with
`Tools/tests/check-test-timing-test.sh`.

---

## 5. Branch, commit, and open a PR

Never work on `main`. Branch from the latest `origin/main`:

```sh
git fetch origin
git switch -c feat/short-description origin/main
```

Prefixes: `feat/`, `fix/`, `docs/`, `refactor/`. Stage only the files you
changed (avoid `git add -A`), then:

```sh
git push -u origin feat/short-description
gh pr create --base main
```

This opens a ready pull request and starts CI. It does not start a review. Use
`--draft` only when you want early feedback or the maintainer asks for a draft.
When a draft is complete and locally validated, mark it **Ready for review**.

If the maintainer requests an AI review, check its comments against the code,
tests, and project rules. Resolve every review thread. Merge only after CI
passes and the maintainer approves the final pushed version.

---

## 6. Automated review on pull requests

AI review is optional. It runs only when the maintainer asks for it, and it is
never a required check.

- The maintainer requests **Claude** with the `review:claude` label or an
  `@claude` comment. Claude checks the pull request against its stated goal and
  the BetterTile repository rules, and comments inline on confirmed problems.
- The maintainer requests **Codex** with an `@codex review` comment through the
  Codex GitHub app. Codex automatic review stays off.
- Do not request a review yourself. See [CONTRIBUTING.md](../CONTRIBUTING.md)
  for the full rules.

The Claude workflow is
[.github/workflows/claude-review.yml](../.github/workflows/claude-review.yml).
It uses a repository secret that only the maintainer holds. Contributors need
no token or setup. The label review covers only pull requests from branches in
this repository, because a pull request from a fork cannot read the secret.

---

## Architecture in one minute

```
BetterTileApp  →  BetterTileMacOS  →  BetterTileCore
   (SwiftUI)       (AppKit + AX)       (pure logic)
```

`BetterTileCore` is pure, deterministic placement policy with **no** AppKit or
Accessibility imports — that's what makes it directly testable. `BetterTileMacOS`
owns window-system integration, window mutations, and coordinate conversion.
`BetterTileApp` owns application lifecycle, SwiftUI UI, AppKit UI integrations,
and Sparkle. Full detail in [docs/ARCHITECTURE.md](ARCHITECTURE.md).
