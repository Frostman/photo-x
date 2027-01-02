# PhotoX: notes for agents

PhotoX is a culling app for Sony A1 II shoots (ARW + HIF/JPG pairs). You point it at a
folder and rate, label and reject. There's no catalog. The Mac app lives at the repo root.
The iPhone/iPad app is in `Apps/PhotoXMobile`, built on the shared Swift package
`Packages/PhotoXKit` that a later Mac rebuild will use too. See `README.md` for features
and layout. This file holds the rules that aren't obvious from reading the code.

**This repository is public, and every commit is pushed.** Read the whole diff before each
commit. Never commit secrets, account, team or key IDs, personal data, machine names, serial
numbers, locations, bytes from real photos, or private notes (plans, research, licensing
analysis). Agent research output never goes in the repo, not even in `reports/` or
`research_notes/` at its root. Test fixtures are synthetic. When in doubt, leave it out.

## Invariants: never break these silently

If a design needs to break one of these, raise it with the user before building it.

1. **Never modify original images or videos.** ARW/HIF/HEIF/HEIC/JPG and MP4 files, and the
   XML and thumbnail the camera writes with a clip, stay byte-identical to what the camera
   wrote. No re-saves, metadata patches or orientation rewrites.
2. **Culling data lives only in XMP sidecars** (`<stem>.xmp` next to the original).
   That covers ratings, labels, pick/reject and keywords. Local caches are fine for speed
   but must be derivable from the sidecars.
   - A device-local journal of not-yet-written score changes is allowed. It holds only
     changes waiting for their sidecar write, never lives on a card, and each entry is
     removed once the change is verified on disk or the user discards it.
3. **XMP must interoperate with Lightroom and PhotoCuller** (ideally Photomator too). Use
   the standard Adobe namespaces and Lightroom's vocabularies. Check a tag against
   Lightroom before relying on it.
   - Exception: video clips. Lightroom is reported to ignore sidecars for video; clips use
     the same fields and file name (`<stem>.xmp` next to the MP4) all the same.
4. **XMP write reliability is the #1 goal.** Never lose a culling decision. Every XMP
   mutation goes through the sidecar write queue (`XMPWriteCoordinator` on the Mac,
   `SidecarWriteQueue` in PhotoXKit): written immediately, retried, serialized per photo.
   Failures surface through the failure stream and a persistent indicator (the Mac's
   titlebar pill, the mobile banner), never through a transient toast. No fire-and-forget
   `Task { try XMPSidecarWriter… }`.
   - Not covered: the demo shoot's starting sidecars (`PhotoXDemo`). They're generated with
     the app's new-sidecar template into the app's own storage before the shoot opens; they
     aren't the user's decisions.
5. **On memory cards the app writes only XMP sidecars; everything else is untouchable.**
   The user's working cards hold shoots that can't be recovered.
   - The app may create or update exactly one kind of file on a card: `<stem>.xmp`,
     through the sidecar write queue (plus the transient temp file of its atomic write). It
     never renames, moves, deletes or rewrites originals, folders or any other file. This
     holds on every platform, including cards and NAS folders opened on iOS, through Files or
     PhotoX's own SMB client.
   - One exception: **Export** copies photos and video clips, each with the files that belong
     to it (its sidecar; for a clip also the camera's XML, proxy and thumbnail), into a folder
     the user picks, which may be on another card. It never writes into the folder it exports
     from or any folder inside it. It only creates new files there, each under a temporary name
     and renamed once complete. It changes what's already there only after the user chose Replace
     and confirmed a second time. A photo and its `.xmp` are one unit: files of two photos that
     share a name are never mixed, an `.xmp` never goes without its photo, and replacing a photo
     also deletes its old `.xmp`. Export deletes nothing else. The copies may get another name,
     the same for all files of a photo; originals are never renamed.
   - One more: a saved server's **speed test** (the server's page → Test Speed…). Inside an empty folder
     the user picks on that server, never a share's top level, it may create one
     `photox-speed-<run>` folder with its own synthetic files, then delete exactly what it
     created, by recorded name, non-recursively. Anything else found there is left and reported.
   - One more: **New Folder** while browsing a saved server. It creates one empty folder, named
     by the user, in the folder they're in, and never replaces, renames or removes anything.
   - The one deletion allowed: the app's own temp file (`.<stem>.xmp.photox-next`) left by
     an interrupted write, and only after showing the user what it would have changed and
     the user chooses to discard it (or apply it). When the sidecar itself is gone and that
     temp file reads as a whole sidecar, it is the sidecar's only copy: the user may restore
     it, which renames it into place as `<stem>.xmp` only if no sidecar has appeared (never
     replacing one; checked first where the volume can't rename exclusively, as a first save
     is), and discarding it asks first, saying it's the only copy. An empty one
     (zero bytes) that the same write's own earlier attempt may have made (its create got no
     reply: a NAS timed out) holds nothing to show, so that write's retry removes it by itself.
   - Dev/benchmark scripts and agents never write there at all: no `mv`/`cp`/`rm`/`touch`,
     no exiftool in write mode, and don't open the folder in Finder (it creates
     `.DS_Store`).
   - Any new feature that writes anything else next to the photos (index files, caches, a
     `.photox/` folder) has to prove it needs to and get the user's sign-off.

## Architecture rules

- **The indexer is the only loader of per-entry metadata.** On the Mac, only its pipelines
  (exiftool, XMP, thumbnails) call `MetadataBatchLoader`, `XMPSidecarReader.read` and
  `ThumbnailLoader`.
  Never add per-entry on-demand loaders (`kickOff…Load`, `requestThumbnail`, …).
  - To add a metadata field: add the tag to `MetadataBatchLoader`'s exiftool argv, add an
    eager per-stem cache on `ViewerState` that is flushed by `shootGeneration`, and read it
    synchronously in `applyCurrentEntry`.
  - Navigation bumps priority through `prioritizeBatch(forStem:)`.
  - Exiftool reads each file once in total.
  - The one exception is full-image decode (its own cache with ±1 prefetch).
  - PhotoXKit (mobile, later the Mac): its indexer is the only loader of per-photo metadata
    and reads it natively, no exiftool. Image decodes (full images and sharper grid
    thumbnails) go through one image pipeline with its own bounded cache, the same kind of
    exception as the Mac's full-image decode.
    Two more, for video clips: the camera's focus frame is read a second at a time while a clip
    plays, and a clip without the camera's thumbnail gets one frame of its own through
    AVFoundation.
    And Export may read the capture time, or a clip's own ID, of a file already in its target, to
    tell whether it's the same photo or clip, and an `.xmp` there that differs from the one it
    would copy, to say what would change.
- **exiftool is spawned once per batch.** Never use `-stay_open` through Foundation
  `Process` + `Pipe`. Perl buffers stdout in 4 KB chunks when stdout is a pipe, so replies
  stall. The only way around it is a pty via `forkpty`, which isn't worth it.
- **The HEIF→RAW auto-swap is one-way and fires only on a crossing**
  (`ViewerState.maybeAutoSwap`). It fires only when pixel zoom crosses from `< 1.0` to
  `>= 1.0` while the HEIF variant is showing. Never auto-swap back on zoom-out, fit or
  resize; going back is always a manual user toggle. On mobile, "Switch to RAW above 100%"
  (off by default) follows the same rule when on.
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
  - Exception: on the mobile grid and the mobile viewer's filmstrip, the burst bar is drawn
    over the top of its photos (system accent blue; 4 pt in the grid, 3 pt on the strip), so
    it clearly belongs to them, with the frame count at each burst's start.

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
  the generated `.xcodeproj` files are never committed. Add any new dependency to
  `scripts/bootstrap.sh` as an idempotent step.
  - **One exception: libsmb2** (LGPL-2.1, the mobile app's SMB client) is committed in
    its own folder, `Packages/PhotoXSMB/Sources/CSMB2/libsmb2`, with its licence, so the
    repo at every build's commit holds the library's complete source. It's the pinned
    upstream commit with `Packages/PhotoXSMB/patches` applied. Never edit it by hand:
    change a patch, run `scripts/fetch-libsmb2.sh` and commit both (`just smb-check`
    verifies it).
- **Builds:**
  - `just build` compiles only.
  - `just dev` rebuilds and relaunches the dev app by its full DerivedData path. A copy in
    `/Applications/PhotoX.app` would otherwise win in Launch Services.
- **Mac app tests always run in the Tart VM:** `just vm-test [filter]` for unit tests and
  `just vm-e2e [filter]` for XCUITests. Don't run `just test`, `just e2e` or
  `xcodebuild test` on the host. The app-hosted test bundle fires the real boot path and
  steals focus. Results land in `build/test-results-vm/` and `build/e2e-results/`.
  - **Exception: iOS code.** The mobile app and `Packages/` run unit and UI tests locally
    on dedicated, headless iOS simulators (`just mobile-test`, simulators from
    `just mobile-sims`); the package's unit tests also run on macOS with `swift test`
    (`just kit-test`), which launches nothing. Only those dedicated simulators are ever
    booted or erased. These tests may create scratch folders in the system temp directory (or the
    simulator app's own), or on the throwaway local SMB server the recipes start
    (`scripts/smb-test-server.sh`, serving `build/smb/share-<pid>`), never anywhere else.
  - **One run with simulators or a VM at a time on the machine**, other projects included.
    Several agent sessions may share this checkout and the simulators: before a test run or a
    TestFlight build, check what's going
    (`pgrep -fl "xcodebuild|/swift-test |smb-test-server|just (kit|smb|mobile|vm)-"`). What starts neither
    (`just kit-test`, `just mobile-build`, a TestFlight build) waits only for other PhotoX runs, not
    for other projects'. While a suite runs, don't edit the
    source it builds from (each phase rebuilds from the working tree).
  - **E2E tests check both the model and the visible UI.** Read model state through a
    test-only snapshot hook (the Mac's Darwin hook; on mobile a Debug-only hook) *and* read
    the on-screen controls through stable, index-based accessibility ids. Change state
    through hooks, not by driving sheets or menus.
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
  - **Exception: App Store Connect API-key signing** (`just mobile-testflight`).
    Xcode's automatic signing keeps an API-created development certificate in the login
    keychain and caches provisioning profiles under `~/Library/Developer/Xcode/UserData/`.
    That is inherent to the flow and approved; the build itself stays in `build/`.
  - **Exception: trimming the test simulators** (`scripts/mobile-sim.sh`). It may
    `xcrun simctl erase` a dedicated, shut-down PhotoX simulator before booting it, when
    the simulator's own wallpaper store (`PRBPosterExtensionDataStore`) has grown past
    4 GB; test runs reinstall the app anyway.
- `sample/` (gitignored, about 3.7 GB) is the local sample shoot used by tests and the VM.
  Never commit it.

## Reviews

Get an independent review from a separate reviewer agent before handing work over. Give
it the code, the paths and these rules, not your own conclusions.

- **Every change, however small:** `scripts/`, the `Justfile`, signing and release
  (`release.sh`, Sparkle, notarization, TestFlight), the XMP write path (invariant 4;
  `PhotoXSidecar` in PhotoXKit) and anything that could write near photos or on cards
  (invariant 5; `PhotoXFiles`).
- **Everything else:** one review of the combined diff per milestone or feature, not per
  commit. Docs-only and comment-only changes don't need one.
- Fix the real findings, list the nits separately, and tell the user what the review
  changed. The repo is public: also scan every diff for secrets, account identifiers and
  private notes before committing.

## Approach

Ship the simplest correct version first. Priority queues, scheduling tweaks and caching
layers wait until a measurement on a real shoot shows they're needed. In plans, list them
under "out of scope" along with the follow-up that would address them.
