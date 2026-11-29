# PhotoX: notes for agents

PhotoX is a macOS culling app for Sony A1 II shoots (ARW + HIF/JPG pairs). You point it
at a folder and rate, label and reject. There's no catalog. See `README.md` for features
and layout. This file holds the rules that aren't obvious from reading the code.

## Invariants: never break these silently

If a design needs to break one of these, raise it with the user before building it.

1. **Never modify original images.** ARW/HIF/HEIF/HEIC/JPG files stay byte-identical to
   what the camera wrote. No re-saves, metadata patches or orientation rewrites.
2. **Culling data lives only in XMP sidecars** (`<stem>.xmp` next to the original).
   That covers ratings, labels, pick/reject and keywords. Local caches are fine for speed
   but must be derivable from the sidecars.
3. **XMP must interoperate with Lightroom and PhotoCuller** (ideally Photomator too). Use
   the standard Adobe namespaces and Lightroom's vocabularies. Check a tag against
   Lightroom before relying on it.
4. **XMP write reliability is the #1 goal.** Never lose a culling decision. Every XMP
   mutation goes through the `XMPWriteCoordinator` actor: written immediately, retried,
   serialized per stem. Failures surface through the failure stream and the titlebar pill,
   never through a transient toast. No fire-and-forget `Task { try XMPSidecarWriter… }`.
5. **On memory cards the app writes only XMP sidecars; everything else is untouchable.**
   The user's working cards hold shoots that can't be recovered.
   - The app may create or update exactly one kind of file on a card: `<stem>.xmp`,
     through `XMPWriteCoordinator` (plus the transient temp file of its atomic write). It
     never renames, moves, deletes or rewrites originals, folders or any other file. This
     holds on every platform, including cards and NAS folders opened on iOS.
   - Dev/benchmark scripts and agents never write there at all: no `mv`/`cp`/`rm`/`touch`,
     no exiftool in write mode, and don't open the folder in Finder (it creates
     `.DS_Store`).
   - Any new feature that writes anything else next to the photos (index files, caches, a
     `.photox/` folder) has to prove it needs to and get the user's sign-off.

## Architecture rules

- **The indexer is the only loader of per-entry metadata.** Only its pipelines (exiftool,
  XMP, thumbnails) call `MetadataBatchLoader`, `XMPSidecarReader.read` and `ThumbnailLoader`.
  Never add per-entry on-demand loaders (`kickOff…Load`, `requestThumbnail`, …).
  - To add a metadata field: add the tag to `MetadataBatchLoader`'s exiftool argv, add an
    eager per-stem cache on `ViewerState` that is flushed by `shootGeneration`, and read it
    synchronously in `applyCurrentEntry`.
  - Navigation bumps priority through `prioritizeBatch(forStem:)`.
  - Exiftool reads each file once in total.
  - The one exception is full-image decode (its own cache with ±1 prefetch).
- **exiftool is spawned once per batch.** Never use `-stay_open` through Foundation
  `Process` + `Pipe`. Perl buffers stdout in 4 KB chunks when stdout is a pipe, so replies
  stall. The only way around it is a pty via `forkpty`, which isn't worth it.
- **The HEIF→RAW auto-swap is one-way and fires only on a crossing**
  (`ViewerState.maybeAutoSwap`). It fires only when pixel zoom crosses from `< 1.0` to
  `>= 1.0` while the HEIF variant is showing. Never auto-swap back on zoom-out, fit or
  resize; going back is always a manual user toggle.
- **Sparkle 2 quirks** (`PhotoX/Updates/UpdaterController.swift`):
  - `SUScheduledCheckInterval` is clamped to at least 1 h, so faster polling needs our own
    `Timer`.
  - `checkForUpdatesInBackground()` is silently dropped while `sessionInProgress` is true.
    Follow-up checks after a reply are only safe from
    `updater(_:willScheduleUpdateCheckAfterDelay:)`.
- **Unit tests run inside the real app process.** Gate any side-effecting boot work (card
  watcher bootstrap, modal alerts, `launchctl`) on `LaunchFlags.unitTestHost`. Don't gate
  E2E tests; they need the real boot path.

## UI conventions

- **Never write "preview" in user-facing text.** Say "HIF/JPG", or "standalone HIF/JPG"
  when there's no RAW. Internal names (`previewURL`, `PreviewDecoder`,
  `ImageVariant.preview`) are fine.
- **Filmstrip grouping marks (bursts, brackets) go in the 6 pt gap above the thumbnail**,
  never on top of the image.
  - The filmstrip is 108 pt tall and the thumbnail 84 pt.
  - The bar is 4 pt with 2 pt caps, drawn as an `.overlay(alignment: .top)` on the outer
    container.
  - It bleeds 3 pt past each edge so it spans the 6 pt spacing between thumbnails.

## Logging

Release builds log only `.error` (real failures), `.warning` (slow-path fallbacks,
recoverable surprises) and `.notice` for one-off lifecycle events (launch, shoot loaded,
indexer complete). Anything that logs per navigation, keystroke, image, frame or batch goes
inside `#if DEBUG`. Put the gate in the helper itself (`PerfTracker`, decoder logging) so
call sites stay clean. No `print(…)` in production code.

## Build, test, release

- Use `just` recipes, not raw `xcodebuild`. Run `just --list` to see them. Each recipe's
  comments are its documentation. Put new how-to material there too, not in `docs/`.
- **Fresh clone:** run `just bootstrap`. It builds LibRaw and fetches exiftool into
  `ThirdParty/` and `Resources/exiftool/`, then runs `xcodegen`. Vendored deps and
  `PhotoX.xcodeproj` are never committed. Add any new dependency to `scripts/bootstrap.sh`
  as an idempotent step.
- **Builds:**
  - `just build` compiles only.
  - `just dev` rebuilds and relaunches the dev app by its full DerivedData path. A copy in
    `/Applications/PhotoX.app` would otherwise win in Launch Services.
- **Tests always run in the Tart VM:** `just vm-test [filter]` for unit tests and
  `just vm-e2e [filter]` for XCUITests. Don't run `just test`, `just e2e` or
  `xcodebuild test` on the host. The app-hosted test bundle fires the real boot path and
  steals focus. Results land in `build/test-results-vm/` and `build/e2e-results/`.
  - **Exception: the iOS mobile probe** (`Probes/MobileProbe`). Its simulator tests
    (`just probe-test`) run locally and headless, only on the dedicated `PhotoXProbe …`
    simulators (`just probe-sims`).
  - **E2E tests check both the model and the visible UI.** Read model state through the
    Darwin snapshot hook *and* read the on-screen controls through stable, index-based
    accessibility ids. Change state through hooks, not by driving sheets or menus.
- **Warnings:** scan build and test output for `warning:` and fix any your change adds
  before handing off.
- **Versions come from git:** `v0.<commit-count>.0-<sha9>[-dirty]`, passed to `xcodebuild`
  as overrides. Never edit `MARKETING_VERSION` or `CURRENT_PROJECT_VERSION` in `project.yml`
  and never make a version-bump commit.
- **Releases:** `just release` needs `scripts/release.local.env` (gitignored; copy it from
  `.example`), the Developer ID certificate, a notarytool keychain profile and the Sparkle
  EdDSA key in the login keychain.
- **Scripts only write inside the repo.** No `sudo`, no changes to `/opt/homebrew`,
  `/Applications` or `~/Library`, and no verification step that temporarily breaks the dev
  environment. Scratch output goes to `build/` (gitignored).
  - **Exception: App Store Connect API-key signing** (`just probe-testflight`). Xcode's
    automatic signing keeps an API-created development certificate in the login keychain
    and caches provisioning profiles under `~/Library/Developer/Xcode/UserData/`. That is
    inherent to the flow and approved; the build itself stays in `build/`.
- `sample/` (gitignored, about 3.7 GB) is the local sample shoot used by tests and the VM.
  Never commit it.

## Reviews

Get an independent review from a separate reviewer agent before handing work over. Give
it the code, the paths and these rules, not your own conclusions.

- **Every change, however small:** `scripts/`, the `Justfile`, signing and release
  (`release.sh`, Sparkle, notarization, TestFlight), the XMP write path (invariant 4) and
  anything that could write near photos or on cards (invariant 5).
- **Everything else:** one review of the combined diff per milestone or feature, not per
  commit. Docs-only and comment-only changes don't need one.
- Fix the real findings, list the nits separately, and tell the user what the review
  changed. The repo is public: also scan every diff for secrets, account identifiers and
  private notes before committing.

## Approach

Ship the simplest correct version first. Priority queues, scheduling tweaks and caching
layers wait until a measurement on a real shoot shows they're needed. In plans, list them
under "out of scope" along with the follow-up that would address them.
