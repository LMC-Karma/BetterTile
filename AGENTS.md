# AGENTS.md

Instructions for AI coding agents working in this repository. Human
contributors should read [CONTRIBUTING.md](CONTRIBUTING.md).

## Project

BetterTile is a native macOS window manager. It provides keyboard and drag
snapping, linked resizing, and Adaptive tiling. It uses Swift, SwiftUI,
AppKit, and the public Accessibility API.

Toolchain: Xcode 26.6 or later, which includes the Swift 6.3 compiler (the
minimum). `Package.swift` uses swift-tools-version 6.2. Both the package and
the Xcode project build in Swift 6 language mode. See
[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md#prerequisites).

BetterTile is free. It has no advertising, behavioral tracking, or sale of user
data.

## Read the relevant guide

- Read [CONTEXT.md](CONTEXT.md) before domain or user-behavior work. Use its
  terms. Add a term only when a distinct project concept needs one stable name.
- Read [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) before changing layers,
  coordinates, window mutations, application integrations, or updates.
- Read [SECURITY.md](SECURITY.md) before changing networking, permissions,
  dependencies, user data, privileged components, private APIs, distribution,
  or updates. Record the change in
  [docs/SECURITY_DISCLOSURES.md](docs/SECURITY_DISCLOSURES.md).
- Read [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) before setting up a machine,
  changing signing, or diagnosing the local build environment.
- Read [docs/BENTO_TESTING.md](docs/BENTO_TESTING.md) before changing Bento event
  handling, settlement, recovery, or placement transactions.
- Read [docs/RELEASING.md](docs/RELEASING.md) before changing a version, release,
  appcast, distributed signature, or update feed.

## Build and test

Run focused checks while you work. Before opening a ready pull request, run:

```sh
swift test
xcodebuild -project BetterTile.xcodeproj -scheme BetterTile \
  -configuration Debug CODE_SIGNING_ALLOWED=NO build
```

Test `BetterTileMacOS` with the fake window system in
`Tests/BetterTileMacOSTests/`, not with live Accessibility.

Keep native test hosts inactive. Use the shared bootstrap so AppKit finishes
launching before a fixture creates or orders a window. Record any test
process activation, including when a retry passes.

For a bug fix, record a reproduction that fails before the change and passes
after it. For performance work, compare before and after on the same machine
with the same configuration and workload. Distinguish measured improvement
from a source-level explanation. Do not present an untested assumption as a
verified result.

Use judgment for checks that require live macOS behavior or hardware. These
checks are not a CI or contributor requirement. Run them on a local Mac when the
change affects behavior that automated tests cannot cover. Record what was
checked or skipped. The maintainer decides whether a remaining manual check
blocks merge or release.

`Package.swift` exposes libraries only. The runnable app comes from
`BetterTile.xcodeproj`. Keep it that way.

### Which tests to keep

Every change needs proof. Most proof does not need a permanent test. Show it
in the pull request: a reproduction, a temporary test, a command result or a
picture. `Tests kept: none` is a normal answer.

Keep a permanent test only when both answers are yes:

1. Does it catch a realistic bug that a user would notice?
2. Would every other test miss that bug?

These areas always need a strong guard: window writes and rollback, choosing
the right window, layout state and geometry, display and desktop changes,
saved files and migrations, permissions, and failure paths.

Do not add tests for text, colors, spacing, constants, defaults or what the
compiler already checks. Do not repeat a case for each theme, size or input
unless the code takes a different path. Test the model when the bug does not
need a window: a test that draws one holds up every other test that does.
Extend an existing test before you add a new one. The unit-test job must stay
under its time limit. When it gets slow, remove or speed up tests. Do not
raise the limit.

## Architecture limits

Keep this dependency direction:

```
BetterTileApp  →  BetterTileMacOS  →  BetterTileCore
   (SwiftUI)       (AppKit + AX)       (pure logic)
```

- `BetterTileCore` contains deterministic policy. It imports no AppKit,
  Accessibility, or macOS UI framework.
- `BetterTileMacOS` owns Accessibility, coordinate conversion, window-system
  integration, and window mutations.
- `BetterTileApp` owns the application lifecycle, UI integrations, and Sparkle.
- Core uses top-left logical points. Convert AppKit's bottom-left coordinates at
  the `BetterTileMacOS` boundary.
- Route every window mutation through the main-actor `WindowCoordinator`.
- The app delegate owns `SPUStandardUpdaterController` and implements
  `SPUUpdaterDelegate`. Keep updater APIs out of `BetterTileCore`.

## Security limits

Use public Apple APIs by default. BetterTile accepts no SIP workaround or code
injection. A macOS process that loads a BetterTile plug-in into itself through a
public, documented macOS extension point, such as the Dock tile plug-in, is not
code injection. Each use of such an extension point to load a BetterTile plug-in
needs maintainer approval and a security disclosure entry. See `SECURITY.md`.

Consult the maintainer and obtain written approval before adding a dependency,
adding or extending a private or undocumented API, or adding a permission or
privileged component. Discuss changes in user-data access, retention or
transmission first. Follow the written design, fallback, test and disclosure
rules in `SECURITY.md`. Keep [the API reference](docs/API_REFERENCE.md) and
[the security disclosures](docs/SECURITY_DISCLOSURES.md) current.

Networking, dependencies, permissions, privileged components, user-data
handling, distribution, updates, and intentional architecture changes also
need the benefit, review, tests, and disclosure required by `SECURITY.md`. Write
the disclosure in `docs/SECURITY_DISCLOSURES.md`. New
permissions need an in-product explanation before the system prompt. Record
compatible licensing, provenance, and attribution for adapted code.

Sparkle is the only approved runtime dependency.

## Work boundaries

- Keep one clear goal in each task. The goal can come from the user request, a
  discussion, an issue, or the pull-request body. A GitHub issue is optional.
- Clarify an unclear goal before editing. Use a written design discussion when
  an approval rule requires one.
- Keep one topic in each pull request, with the tests and documentation needed
  to complete it. Report nearby problems without adding them unless they block
  safe completion.
- Use subagents only for independent work. Use separate branches and worktrees
  for parallel writers, give each writer non-overlapping files, and combine the
  work only after each part passes its checks.
- Add a repository skill only after the same manual workflow succeeds several
  times. Use real request phrases as its triggers.
- Improve these rules after a repeated failure or one serious safety failure.
  Avoid permanent rules for isolated minor corrections.

## Writing

Use plain technical English. These rules take inspiration from
[ASD-STE100 Simplified Technical English](https://www.asd-ste100.org/about_STE.html);
they do not claim formal compliance.

- Lead with the result. Add only the context needed to understand or act.
- Keep one topic in each sentence. Prefer short sentences and concrete verbs.
- Prefer active voice when it makes the responsible actor clear.
- Use one term for one concept. Use the BetterTile terms in `CONTEXT.md`.
- Name the behavior, file, command, or failure directly. Explain unavoidable
  jargon the first time it appears.
- Describe changes as the problem, behavior before and after, evidence, and
  anything not checked.
- If a reader says an explanation is unclear, rewrite it from the beginning
  with the missing context.

Apply these rules to agent replies, plans, issues, pull requests, review
comments, commit messages, and technical documentation.

## Git and pull requests

- Use local Git and `gh` for `LMC-Karma/BetterTile`. Fetch `origin/main` before
  starting.
- Branch as `feat/<short-description>`, `fix/<short-description>`,
  `docs/<short-description>`, or `refactor/<short-description>`.
- Commit and push only on a branch. Keep `main` unchanged.
- Preserve unrelated work. Stage explicit files instead of using `git add -A`.
- Ask the user for the exact action and target before force-pushing, using
  `git clean` to delete files, running `git reset --hard`, or deleting a branch.
- Open a ready pull request with `gh pr create --base main` after the change and
  local checks are complete. Use `--draft` only when the user requests a draft
  or the purpose is early feedback.
- Complete the pull-request body. Record checks that ran and checks that did not
  run.
- AI review runs only when the maintainer requests it and is never a required
  check. Do not request a review yourself. The maintainer requests Claude with
  the `review:claude` label or an `@claude` comment, and Codex with an
  `@codex review` comment through the Codex GitHub app. Codex automatic review
  stays off; it needs no workflow or API key.
- Verify any requested review's comments against the code, tests, and project
  rules. Fix confirmed faults. Explain false alarms and infrastructure failures.
- Merge only after CI passes, requested reviews are answered, review threads are
  resolved, and the maintainer approves the final pushed version.
- Merge with squash. The pull-request title becomes the commit subject on
  `main`, so write it as a summary of the change.
- Prefer independent pull requests against `main`. Stack a pull request on
  another only when it needs changes that have not merged.
- Merge a stack from the bottom up. Never merge a pull request into another
  pull request's branch. The repository deletes a branch when its pull request
  merges, so GitHub then retargets the child to `main`. Rebase the child with
  `git rebase --onto origin/main <old-parent-tip> <child>`. `<old-parent-tip>`
  is the parent pull request's last commit. Get it with
  `gh pr view <parent-number> --json headRefOid`, because the parent's branch
  no longer exists. The rebase needs a force-push, so ask first. Merge the child
  only after its own CI passes and requested reviews are answered.
- When abandoning work, close its pull request and return the workspace to
  `origin/main`. Keep the branch unless the user asks to delete it.

## Local files

`/Local/` contains private, gitignored notes and scratch work. Keep its contents
out of tracked files and public documentation.
