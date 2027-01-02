# Security Policy

This file states how to report a vulnerability and which rules protect users.
Feature-by-feature records are in
[docs/SECURITY_DISCLOSURES.md](docs/SECURITY_DISCLOSURES.md).

## Reporting a vulnerability

Report security or privacy concerns privately. Use
[GitHub private vulnerability reporting](https://github.com/LMC-Karma/BetterTile/security/advisories/new).
Do not open a public issue, pull request, or discussion that contains
sensitive details.

Include:

- what you observed and why it is a security or privacy problem
- the steps to reproduce it
- the BetterTile version and build, and the macOS version
- the effect: what an attacker gains, and what the attacker needs first
- a proof of concept, if you have one

Do not post exploit details, proof-of-concept code, or user data in public
before a fix is released. Do not attach personal data or window contents to a
report.

### What to expect

One maintainer runs this project, so fixes can take time. You can expect an
initial reply within a few days. For a confirmed problem, the fix ships first,
then a public GitHub security advisory that credits the reporter if the
reporter agrees.

## Supported versions

Only the latest beta release receives security fixes. Update through
**Check for Updates…** in BetterTile or from the
[Releases page](https://github.com/LMC-Karma/BetterTile/releases).

Release builds run on Apple silicon Macs with macOS 26 or later. Intel Macs
stay on 0.5.2, the last universal release. That release receives no security
fixes.

## Scope

In scope:

- the official BetterTile app, the copy published on this repository's
  [releases page](https://github.com/LMC-Karma/BetterTile/releases), and its
  update path
- BetterTile's handling of its configuration, Saved Layouts, and other local
  files
- the release and CI configuration in this repository
- a way to make BetterTile read, write, send, or keep more data than this
  policy and the disclosures state

Out of scope:

- a problem that needs an attacker who already controls the user's account or
  has administrator rights
- a flaw in macOS, in another application, or in Sparkle itself. Report these to
  Apple, to the application's maker, or to the
  [Sparkle project](https://github.com/sparkle-project/Sparkle).
- a copy of BetterTile that this project did not publish, such as a modified
  build, a fork, or a download from another site. BetterTile is open source, so
  anyone may build and share their own copy. The project is responsible only for
  the copies it publishes.
- a report with no demonstrated effect on security or privacy

## Security and privacy commitments

BetterTile is a free utility. It has no paywall, subscription, advertising,
behavioral tracking, or sale of user data. BetterTile does not monetize window,
configuration, diagnostic, or usage data. Window geometry and configuration
stay on the Mac. Update checks send no window data, configuration, analytics,
telemetry, crash reports, or system profile. Product behavior and material data
handling are disclosed in this repository.

The [API reference](docs/API_REFERENCE.md) lists the public APIs,
undocumented system interfaces and private APIs that BetterTile uses.
It explains what each one does, what it can read or change, which builds
use it, and what happens when it fails. The
[security disclosures](docs/SECURITY_DISCLOSURES.md) describe the effects
of each feature.

If an existing configuration cannot be read, BetterTile keeps the file and
stops saving for that session. See
[Configuration load failure](docs/SECURITY_DISCLOSURES.md#configuration-load-failure).

## Permissions

BetterTile needs Accessibility to move and resize windows. On macOS 27.3
or later, System Settings may offer [a choice of apps](https://support.apple.com/en-us/149699).
Select the apps whose windows you want BetterTile to manage. A grant for one
app does not guarantee access to another. You can review your selection in
Privacy & Security. BetterTile does not need Full Disk Access.

Two optional features introduced in 0.7.5 share the macOS Screen Recording grant. Each
has its own opt-in.

- **Enable Window Previews…** can request access for pictures of individual
  windows. See [Desktop Workspaces](docs/SECURITY_DISCLOSURES.md#desktop-workspaces).
- **Glide** uses temporary pictures of the area of a move, before and
  while the windows travel. They can include other apps and messages, and
  what lies behind windows that trade places. Choose **Use Glide** to confirm
  that scope. Only **Continue** in the permission sheet can request access
  for Glide. **Instant** is the default and needs no picture. See
  [Window motion and focus](docs/SECURITY_DISCLOSURES.md#window-motion-and-focus).

Neither feature requests access at launch. The Desktop Bar glass does
not use Screen Recording.

BetterTile also uses event taps for gestures, the optional Focus border, the
optional Command-Tab replacement and the optional Layout Wheel middle click. It never calls the API that asks for Input
Monitoring. **Launch at login** is off
by default.

A new permission or privileged component needs a design review, a
least-privilege justification, an update to the disclosures, and an in-product
explanation before the system prompt appears. See
[Permissions and dependencies](docs/SECURITY_DISCLOSURES.md#permissions-and-dependencies).

## Private APIs

BetterTile uses public Apple APIs by default. Two rules are permanent:

- Do not inject code into other processes.
- Do not bypass System Integrity Protection.

Code injection means placing executable code in another process by any route
other than a public, documented macOS extension point through which that process
loads the code itself. Each use of such an extension point to load a BetterTile
plug-in needs maintainer approval and a security disclosure entry.

One plug-in is approved. The Dock loads BetterTile's Dock tile plug-in through
AppKit's `NSDockTilePlugIn` extension point. Once the Dock attaches the plug-in
to BetterTile's pinned Dock tile, the plug-in can show a saved Classic or Ice
Blue icon while BetterTile is closed or runs with Show Dock icon off. For Dark,
it leaves the tile to the Dock unless `dark`, or a value that a newer version
saved, is saved. BetterTile keeps `dark` saved after another icon was shown,
until the Dock restarts, and while a custom Finder icon remains on the app or
on another copy that the Finder icon record names. It does not check a copy in
Desktop, Documents, Downloads, iCloud Drive, `~/Library/CloudStorage` or another
volume, or one reached through a symbolic link. It tells Dock sessions apart
with the `BetterTileDarkWaitsForDock` preference and the Dock's process start
time from the public `sysctl` call. See [Dark and Dock
sessions](docs/SECURITY_DISCLOSURES.md#dark-and-dock-sessions). The plug-in
reads the app's bundle identifier, the `BetterTileAppIcon` preference,
and the matching bundled icon image. The plug-in sets no preferences, opens no
network connection, and needs no permission. To turn it
off, open System Settings → General → Login Items & Extensions. Under
Extensions, select By App. Click the info button next to BetterTile, then turn
off Dock Tile. See the [Dock tile plug-in
disclosure](docs/SECURITY_DISCLOSURES.md#dock-tile-plug-in).

The [original approval](https://github.com/LMC-Karma/BetterTile/issues/32)
for read-only private observations covers macOS 26. The runtime checks also
run on later versions, including macOS 27. These observations join
Accessibility windows to window IDs, read stated minimum window sizes, and
read Spaces membership. BetterTile finds them at runtime. A missing symbol or an
invalid value uses the public fallback and never stops BetterTile from
launching. The approved list, validation, and fallbacks are in
[Private window observations](docs/SECURITY_DISCLOSURES.md#private-window-observations).

The maintainer separately approved a [Save and Restore progress panel](docs/SECURITY_DISCLOSURES.md#save-and-restore-progress-panel)
for standard builds on macOS 26 and 27. During desktop switches, BetterTile
can create a temporary WindowServer layer, attach one new BetterTile panel
and remove the layer. These private calls never target your desktops or other
windows. The progress screen uses a blurred illustration. It takes no screen
image and needs no new permission.

A macOS change could make the panel move, stay on screen or crash BetterTile.
If BetterTile cannot verify the layer, it uses a small AppKit card. To use
that card during desktop switches and keep desktop lookup available, quit
BetterTile, run this command and reopen it.

```sh
defaults write com.lmckarma.BetterTile disableSetupPanelLayer -bool true
```

To restore automatic use, run
`defaults delete com.lmckarma.BetterTile disableSetupPanelLayer` and relaunch.

The broader `disablePrivateAPIs` switch turns off both the observations
and the progress layer. Workspaces and Saved Layouts then cannot run
commands that require verified desktops.

Some public calls still use undocumented names.
For example, the Enhanced accessibility setting controls whether BetterTile
restores an app's `AXEnhancedUserInterface` attribute after moving a window.
The [API reference](docs/API_REFERENCE.md#undocumented-names-behind-public-calls)
lists these exceptions and their controls.

To disable the gated features, run this command, then quit and reopen
BetterTile. For BetterTile Debug use the domain `com.lmckarma.BetterTile.debug`.

```sh
defaults write com.lmckarma.BetterTile disablePrivateAPIs -bool true
```

To restore automatic use, run
`defaults delete com.lmckarma.BetterTile disablePrivateAPIs`.

## Network

BetterTile contacts `github.com` over HTTPS for two reasons: to fetch the public
update feed, and to download a release when the user chooses to. GitHub sees
ordinary connection data such as the IP address. Automatic checks run every four
hours and can be turned off in Settings. **Send Feedback…** opens a GitHub
issue form in the browser with only the BetterTile version and build.
**Copy Diagnostics** puts a privacy-safe report on the pasteboard only when
the user chooses it, and sends nothing; see
[Copy Diagnostics](docs/SECURITY_DISCLOSURES.md#copy-diagnostics). Debug
builds make no update requests. See
[Network disclosure](docs/SECURITY_DISCLOSURES.md#network-disclosure).

## Distribution and updates

Public beta builds are signed with the maintainer's Apple Developer ID
certificate, use the hardened runtime, and are notarized by Apple. The app and
the disk image carry stapled notarization tickets.

Sparkle checks every update archive against an EdDSA public key built into the
app. That check does not depend on the code signature. The signing credentials
and the EdDSA private key are not in the repository or in CI. CI builds are
validation builds and are never distributed. See
[Distribution](docs/SECURITY_DISCLOSURES.md#distribution) and
[docs/RELEASING.md](docs/RELEASING.md).

## Rules for changes

These rules apply to every pull request. Contributors, maintainers, and
automated reviewers use them.

- Public Apple APIs are the default. Other implementation choices may change
  when the user benefit justifies it. Changes are judged on security, privacy,
  transparency, maintainability, and user benefit. There is no blanket ban on
  a technology.
- **Consult the maintainer first.** Get written approval before adding a
  dependency, using a new private or undocumented interface, expanding its
  use, or adding a permission or privileged component. Consult the maintainer
  before changing what user data the app can access, retain or send. Give
  the user benefit, alternatives, risks and fallback. Approval to research
  an API does not authorize shipping it. An experiment needs a separate
  decision before it can enter standard builds.
- **Private API.** Open a design discussion in an issue or a draft pull request
  first. The discussion must show that the API fits BetterTile's product goals
  and that no public API gives the same user benefit. It must cover scope,
  failure and compatibility risks, security and privacy impact, distribution,
  maintenance cost, the test plan, and a safe fallback for when the API is
  missing or changes. The maintainer must approve it before implementation.
  For a local experiment the maintainer can approve a written design
  directly. Record the exact scope and build limits in the disclosures.
  Test the fallback.
- **Dependency.** Review need, maintenance, security history, license
  compatibility, update strategy, and removal cost. Pin it and record it in
  [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Sparkle is the only
  runtime dependency. Adapted code needs clear provenance, a compatible
  license, and attribution.
- **Network.** A new network feature needs a documented user-facing purpose,
  the least data, secure transport, and a record of its endpoints and payload
  purpose in the disclosures before release. Optional diagnostics also need a
  separate design decision, informed opt-in, documented retention, and an off
  switch.
- **Permission or privileged component.** See [Permissions](#permissions).
- **API reference.** When an integration changes, update the
  [API reference](docs/API_REFERENCE.md) in the same change. Include the
  purpose, data access, build or OS limits and tested fallback.
- **Disclosure.** A pull request must call out any change to networking,
  permissions, privileged components, dependencies, user-data handling,
  distribution, updates, private APIs, or architecture. An intentional
  architecture change is allowed when the pull request gives the reason, the
  documentation, the migration impact, and the tests.
