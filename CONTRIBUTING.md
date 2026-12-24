# Contributing

Thanks for your interest in BetterTile. Issues, discussion, and pull requests
are welcome.

Read [SUPPORT.md](SUPPORT.md) for where to ask questions and what a good bug
report includes.

New here? [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) walks through building,
signing, running, and testing on your own Mac.

Using an AI coding agent? Point it at [AGENTS.md](AGENTS.md) — same rules,
written for agents.

---

## Before you start

Write down one clear goal before you change code. The goal can be in a
discussion, an issue, or the pull request. An issue is optional.

Agree on the approach first when the goal is unclear, the work needs more than
one pull request, or a project rule requires approval. Keep one topic in each
pull request. Include the tests and documentation needed to complete that goal
in the same pull request.

---

## Workflow

1. Fetch `origin/main` and branch from it:

   ```sh
   git fetch origin
   git switch -c feat/short-description origin/main
   ```

   Use `feat/`, `fix/`, `docs/`, or `refactor/`. Never work directly on `main`.

2. Make the change. Keep layout policy deterministic and free of AppKit — see
   the architecture rules below.

3. Prove the change in the pull request. Add a permanent test only when it
   catches a realistic bug that users would notice and that no other test
   catches. See [Which tests to keep](AGENTS.md#which-tests-to-keep).
   For a bug fix, record a reproduction that fails before the change and passes
   after it. For performance work, compare before and after on the same machine
   with the same configuration and workload. Distinguish measured improvement
   from a source-level explanation.

4. Run focused checks while you work. Before opening a ready pull request, run:

   ```sh
   swift test
   xcodebuild -project BetterTile.xcodeproj -scheme BetterTile \
     -configuration Debug CODE_SIGNING_ALLOWED=NO build
   ```

   Describe the problem, resulting behavior, evidence, limits, and safety impact
   in the pull-request template. Record check results, including relevant manual
   checks. Name checks that did not run and explain why. Do not present an
   untested assumption as a verified result. Live macOS checks are not a CI or
   contributor requirement. Record the ones you ran on a Mac, with its model and
   macOS version. The maintainer decides whether a remaining manual check blocks
   merge or release.

5. Stage the files you changed. Push and open a ready pull request against
   `main`:

   ```sh
   git push -u origin feat/short-description
   gh pr create --base main
   ```

   Use `--draft` only when you want early feedback or the maintainer asks for a
   draft.

6. AI review runs only when the maintainer requests it and is never a required
   check. The maintainer requests Claude with the `review:claude` label or an
   `@claude` comment, and removes and re-adds the label for another review. The
   maintainer requests Codex with an `@codex review` comment, optionally followed
   by focus text, through the Codex GitHub app. Codex automatic review stays off;
   it needs no workflow or API key. See the
   [Codex GitHub review guide](https://developers.openai.com/codex/integrations/github).

   Check any requested review's comments against the code, tests, and project
   rules. Fix confirmed faults and explain false alarms or infrastructure
   failures. Merge only after CI passes, requested reviews are answered, review
   threads are resolved, and the maintainer approves the final pushed version.

   The maintainer squash-merges each pull request. If your pull request depends
   on another open pull request, it merges only after that one is on `main`.
   Never merge a pull request into another pull request's branch. After the
   other pull request merges, rebase yours so it contains only your commits:

   ```sh
   git fetch origin
   git rebase --onto origin/main <old-parent-tip> <your-branch>
   git push --force-with-lease
   ```

   `<old-parent-tip>` is the other pull request's last commit. Its branch is
   deleted on merge, so get the commit with
   `gh pr view <other-number> --json headRefOid`.
   Your pull request merges only after its own CI passes and requested reviews
   are answered.

---

## Current architecture

The default dependency direction is:

```
BetterTileApp  →  BetterTileMacOS  →  BetterTileCore
   (SwiftUI)       (AppKit + AX)       (pure logic)
```

- **`BetterTileCore` imports no AppKit and no Accessibility.** It is pure,
  deterministic placement policy, and that is what makes it testable. It holds
  no updater API.
- **`BetterTileMacOS`** owns Accessibility, window-system integration, window
  mutations, and all coordinate conversion. Core uses top-left logical points;
  AppKit's bottom-left coordinates are converted at this boundary and never leak
  inward.
- **`BetterTileApp`** owns the application lifecycle and application-level UI
  integrations: menus, the status item, alerts, Sparkle's
  `SPUStandardUpdaterController`, and user-requested `NSWorkspace` actions.
- **All window mutations go through `WindowCoordinator`** so that multi-window
  operations can preflight and roll back.

Updates live in the app layer on purpose. The app delegate owns the Sparkle
updater controller and implements `SPUUpdaterDelegate`; please do not propose an
updater service or an updater API in `BetterTileCore`. The testable decisions
behind those integrations are extracted into
`BetterTileMacOS/ApplicationUpdatePresentation.swift`.

[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) has the full detail.

---

## Security and disclosure

Use public Apple APIs by default. Consult the maintainer before adding a
dependency, adding or extending a private or undocumented interface, adding
a permission or privileged component, or changing how the app handles user
data. Get written approval for the proposed scope as described in
[SECURITY.md](SECURITY.md). Keep the [API reference](docs/API_REFERENCE.md)
current with the purpose, access limits and fallback for each integration.

Before implementing a private API, write a
design discussion that explains why public alternatives do not work and how
the proposal fits BetterTile. Cover scope, fallback behavior, compatibility
testing, security, privacy, distribution, and maintenance. Get maintainer
approval before implementation.

BetterTile accepts no SIP workaround or code injection. A macOS process that
loads a BetterTile plug-in into itself through a public, documented macOS
extension point, such as the Dock tile plug-in, is not code injection. Each use
of such an extension point to load a BetterTile plug-in needs maintainer
approval and a security disclosure entry. Changes to dependencies, networking,
permissions, privileged components, user data, distribution, and architecture
also need the review defined in `SECURITY.md`. Record the disclosure in
`docs/SECURITY_DISCLOSURES.md`. Record compatible licensing, provenance, and
attribution for adapted code.

[SECURITY.md](SECURITY.md) is the canonical security and privacy policy.
[docs/SECURITY_DISCLOSURES.md](docs/SECURITY_DISCLOSURES.md) holds the
feature-by-feature disclosure records.

---

## License

By contributing, you agree that your contributions are licensed under the
[GNU General Public License v3.0 or later](LICENSE).
