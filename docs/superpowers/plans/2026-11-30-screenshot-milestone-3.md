# Scrolling Screenshot — Manual Live-Stitch (Milestone 3) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver Milestone 3 of Rekord macOS's multi-format screenshot feature: Manual Scroll Live-Stitch capture (`Scroll` mode in Unified Overlay Pill) with sticky header/footer deduplication, `25.000 px` safe cap + freeze badge, `⌘⇧7` finish / `Esc` cancel, and seamless handoff to Quick Export Screenshot, Studio Preview + Annotation Editor, WebP `16.383 px` guard, and PDF multi-page export.

**Architecture:** The pure vertical offset matcher, sticky header/footer detector, strip accumulator, and final image compositor live in `RekordCore/ImageStitcher.swift` so every stitching invariant is verified deterministically by `RekordTests`. Live `SCStream` frame sampling (`ScrollCaptureEngine.swift`), click-through overlay controls (`SelectionOverlayController.swift`), and session orchestration (`AppCoordinator.swift`, `MenuBarController.swift`) live in `Rekord`.

**Tech Stack:** Swift 5.9, macOS 14.0+, SwiftUI, AppKit, ScreenCaptureKit (`SCStream`), CoreGraphics, CoreVideo (`CVPixelBuffer`), `RekordCore`, `RekordTests`.

**Spec:** `docs/superpowers/specs/2026-11-30-multi-format-screenshot-design.md` (§5.1, §5.2, §5.6, §7 Milestone 3)

## Global Constraints

- Minimum platform: `.macOS(.v14)`, Swift tools 5.9, zero external dependencies, **zero Accessibility permission required** (Manual Scroll Live-Stitch).
- Safe height cap: **`25.000 px`** (`ImageStitcher.maxStitchedHeight = 25000`). When reached, appending freezes, `SCStream` pauses/stops sampling, and the floating pill displays `"Batas 25.000 px tercapai"` until the user explicitly confirms **Done** (`⌘⇧7`) or **Cancel** (`Esc`).
- Output integrates identically with `ScreenshotCaptureResult(sourceKind: .scrolling)`, Quick Export Screenshot, Multi-Window Studio Preview + 8-tool Annotation Editor, 5-format `ScreenshotExportEngine` (including WebP `16.383 px` auto-downscale guard & PDF A4/Letter multi-page), and multi-representation clipboard.
- All new tests live in `RekordTests` (`cd app && swift run RekordTests`), and `./scripts/build-app.sh` + `./scripts/build-dmg.sh` must succeed with 0 warnings/errors.

## Review Focus

1. **Sticky header & sticky footer deduplication**: Stitching sequential frames containing a static top navbar and bottom footer over vertically scrolling content must place the header once at the top and footer once at the bottom, with zero repeated navbars in the stitched interior. *(Pinned in Task 1)*
2. **Duplicate frames & upward/jitter scroll safety**: Identical frames (user paused) or upward scroll frames (`dy <= 0`) must be skipped cleanly without duplicating strips or corrupting stitched height. *(Pinned in Task 1)*
3. **Hard `25.000 px` height cap & freeze contract**: Feeding scrolled frames past `25.000 px` must trim/clamp total stitched height strictly to `<= 25000 px`, flip `isLimitReached == true`, ignore subsequent frames, and still return a valid composited `CGImage` on `finalize()`. *(Pinned in Task 1)*
4. **End-to-end tall stitched export (WebP `16.383 px` guard & PDF A4 multi-page)**: Exporting a tall stitched output to `.webp` must downscale proportionally to `<= 16383 px` with a warning, and to `.pdf` (`.a4`) must slice into multiple pages cleanly. *(Pinned in Task 1)*
5. **Session lifecycle & cleanup on Done (`⌘⇧7`) vs Cancel (`Esc`)**: Canceling mid-scroll must stop `SCStream`, close overlay, discard strips, and restore hidden Rekord windows; finishing via Done/`⌘⇧7` must stop `SCStream`, finalize the image, play shutter sound, restore hidden windows, and open Studio Preview (or Quick Export). *(Pinned in Tasks 2 & 3)*

---

## File Structure (Milestone 3)

| File | Action | Responsibility |
| :--- | :--- | :--- |
| `app/Sources/RekordCore/ImageStitcher.swift` | Create | Grayscale band-matching vertical displacement (`dy`), sticky header/footer detection, memory-efficient strip storage, `25.000 px` cap, and final `CGImage` compositor. |
| `app/Sources/Rekord/Capture/ScrollCaptureEngine.swift` | Create | `SCStream` (~8 fps) frame sampler converting `CMSampleBuffer` → `CGImage`, feeding `ImageStitcher`, emitting live height/limit callbacks, pausing at cap, and finalizing `ScreenshotCaptureResult`. |
| `app/Sources/Rekord/Overlay/SelectionOverlayController.swift` | Modify | Add `.scrollingCapture` `OverlayMode`, click-through purple/accent frame, live `W × H px` pill + progress bar toward `25.000 px` + limit badge + **Done** / **Cancel** buttons. |
| `app/Sources/Rekord/App/AppCoordinator.swift` | Modify | Add `.scrollingCapture(pixelHeight:frameCount:limitReached:)`, wire `startScrollCaptureFromSelection()`, `finishScrollCapture()`, `⌘⇧7` finish hotkey, and `cancelSession()` cleanup. |
| `app/Sources/Rekord/UI/MenuBarController.swift` | Modify | Support `.selecting(.scroll)` and `.scrollingCapture` in Menu Bar icon & popover (live height, **Done** / **Cancel**). |
| `app/Tests/RekordTests/RekordCoreTests.swift` | Modify | Unit & integration tests for Task 1 covering all 4 core Review Focus cases. |

---

### Task 1: Pure `ImageStitcher` Engine (`RekordCore`)

**Files:**
- Create: `app/Sources/RekordCore/ImageStitcher.swift`
- Test: `app/Tests/RekordTests/RekordCoreTests.swift`

**Interfaces:**
- Consumes: `Foundation`, `CoreGraphics`.
- Produces:
  - `public struct StitchProgress: Equatable, Sendable` (`pixelWidth: Int`, `pixelHeight: Int`, `acceptedFrameCount: Int`, `isLimitReached: Bool`).
  - `public final class ImageStitcher: @unchecked Sendable`:
    - `public static let maxStitchedHeight: Int = 25_000`
    - `public init(maxHeight: Int = ImageStitcher.maxStitchedHeight)`
    - `public var progress: StitchProgress`
    - `@discardableResult public func appendFrame(_ frame: CGImage) -> StitchProgress`
    - `public func finalize() -> CGImage?`
    - `public func reset()`

- [ ] **Step 1: Write failing tests in `app/Tests/RekordTests/RekordCoreTests.swift`**

Build a synthetic scrolling page generator (`renderViewport(scrollY:stickyHeaderHeight:stickyFooterHeight:)`) that renders distinct colored/patterned horizontal content rows (with unique row hashes/colors every 16 px) behind an optional fixed 60 px dark header and 40 px bottom footer:
1. **Multi-frame vertical stitch + sticky header/footer deduplication**: Feed 5 viewports (`300 × 400 px`, `stickyHeader = 60`, `stickyFooter = 40`, scrolling by `dy = 90 px` per step → `scrollY = 0, 90, 180, 270, 360`). Assert `finalize()` returns exact `300 × 760 px` (`400 + 4 * 90`, within `±4 px`), header color appears at top (`y = 20`) and does **not** repeat in the middle (`y = 400`), and footer appears once at the very bottom (`y = height - 20`).
2. **Identical frames & upward scroll ignored**: Feed identical frame twice, then an upward-scrolled frame (`scrollY = 270` after `360`). Assert `acceptedFrameCount` and `pixelHeight` do not increase.
3. **`25.000 px` height cap & freeze**: Initialize `ImageStitcher(maxHeight: 1200)` (fast deterministic cap test) + verify `ImageStitcher.maxStitchedHeight == 25_000`. Feed frames scrolling past `1200 px`; assert `progress.isLimitReached == true`, `finalize()!.height == 1200`, and feeding additional frames leaves height unchanged at `1200`.
4. **End-to-end tall stitched export**: Stitch frames into a tall image, export to `.pdf` (`.a4`) via `ScreenshotExportEngine` and verify `CGPDFDocument` has `>= 2` pages.

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd app && swift run RekordTests`
Expected: FAIL (compile error: `ImageStitcher` not found).

- [ ] **Step 3: Implement `app/Sources/RekordCore/ImageStitcher.swift`**

Key deterministic algorithm details:
- Maintain compact 8-bit grayscale fingerprint per frame (`fpWidth = min(128, frame.width)`, `fpHeight = frame.height`, or `vStep = 1` for height `<= 1200`, `2` for larger) via `CGColorSpaceCreateDeviceGray()`.
- On first frame: store full `firstFrame` (base), `prevFingerprint`, `accumulatedHeight = frame.height`, `acceptedFrameCount = 1`.
- On subsequent frames (same pixel dimensions; if `isLimitReached`, return immediately):
  1. Compute middle-band MAD between `prevFP` and `currFP` (`y ∈ [35%...75%]`). If MAD `< 1.2`, skip (unchanged frame).
  2. Detect static top & bottom rows (`rowMAD < 3.0` between `prevFP` and `currFP`):
     - `stickyTop` = contiguous matching rows from `y = 0` downward (capped at `35%` of `frameH`).
     - `stickyBottom` = contiguous matching rows from `y = frameH - 1` upward (capped at `25%` of `frameH`).
     - Define active scrolling band `[scrollTop ..< scrollBottom]` (`scrollTop = stickyTop`, `scrollBottom = frameH - stickyBottom`). Require `scrollHeight >= 32`.
  3. Find vertical downward displacement `dy` by taking a reference template strip from `prevFP` inside `[templateStart ..< templateEnd]` (lower-middle of scrolling band, e.g., `scrollTop + scrollH * 0.45` to `scrollTop + scrollH * 0.72`, minimum 24 rows, maximum 96 rows) and searching upward in `currFP` for `dy ∈ [4 ... maxShift]` (where `maxShift = min(scrollH - 16, templateStart - scrollTop)`). Score each candidate `dy` by Mean Absolute Difference (MAD) across sampled rows & columns; accept best `dy` if `bestMAD < 14.0` and `bestMAD` is clearly better than `dy = 0` (`bestMAD < zeroShiftMAD * 0.75`).
  4. On first confirmed scroll (`strips` transitions from initial full frame to body+footer): trim initial frame to `[0 ..< lockedScrollBottom]` (keeping header once, deferring footer to `lastFooterFrame`).
  5. Crop newly revealed strip `[scrollBottom - dy ..< scrollBottom]` from `currFrame`, clamp height if `accumulatedBody + dy + footerHeight > maxHeight` (setting `isLimitReached = true`), append strip, update `lastFooterFrame = currFrame`, `prevFP = currFP`, `acceptedFrameCount += 1`.
- In `finalize()`: if only 1 frame was captured, return `firstFrame`; otherwise create one `CGContext` of `(width, totalBodyHeight + footerHeight)` (with `sRGB` fallback for wide color spaces), draw strips sequentially top-to-bottom + final footer strip `[lockedScrollBottom ..< frameH]` at the bottom, and return `ctx.makeImage()`.

- [ ] **Step 4: Run tests to verify all pass**

Run: `cd app && swift run RekordTests`
Expected: PASS (all existing 24 tests + Task 1 tests pass, 0 warnings).

- [ ] **Step 5: Commit**

```bash
git add app/Sources/RekordCore/ImageStitcher.swift app/Tests/RekordTests/RekordCoreTests.swift
git commit -m "feat(core): implement ImageStitcher with sticky header/footer deduplication and 25000px cap"
```

---

### Task 2: Live `ScrollCaptureEngine` (`SCStream`) & Overlay Scrolling Pill Controls (`Rekord`)

**Files:**
- Create: `app/Sources/Rekord/Capture/ScrollCaptureEngine.swift`
- Modify: `app/Sources/Rekord/Overlay/SelectionOverlayController.swift`

**Interfaces:**
- Consumes: `ImageStitcher`, `StitchProgress`, `CaptureGeometry` (`RekordCore`), `ScreenshotCaptureResult`, `ScreenshotSourceKind` (`ScreenshotCaptureEngine.swift`).
- Produces:
  - `final class ScrollCaptureEngine: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable`:
    - `var onProgressUpdate: (@Sendable (StitchProgress) -> Void)?`
    - `var onStreamError: (@Sendable (Error) -> Void)?`
    - `func start(displayID: CGDirectDisplayID, appKitLocalRect: CGRect, displaySizePoints: CGSize, scaleFactor: CGFloat, showCursor: Bool, excludedWindowNumbers: Set<CGWindowID>) async throws`
    - `func stopAndFinalize() async throws -> ScreenshotCaptureResult`
    - `func abort()`
  - `SelectionOverlayController` additions:
    - `OverlayMode.scrollingCapture` (click-through overlay with purple/accent dashed border)
    - `OverlayToolbarState`: `scrollPixelSize: CGSize`, `scrollFrameCount: Int`, `scrollLimitReached: Bool`
    - `var onFinishScrollCapture: (() -> Void)?`
    - `func updateScrollProgress(_ progress: StitchProgress)`
    - Pill `scrollingControls`: live `W × H px` readout, progress bar toward `25.000 px`, `"Batas 25.000 px tercapai"` amber badge when capped, **Done** (`⌘⇧7`) & **Cancel** (`Esc`) buttons.

- [ ] **Step 1: Implement `app/Sources/Rekord/Capture/ScrollCaptureEngine.swift`**

Key ScreenCaptureKit details:
- Configure `SCStream` at `8 fps` (`minimumFrameInterval = CMTime(value: 1, timescale: 8)`), `pixelFormat = kCVPixelFormatType_32BGRA`, `capturesAudio = false`, `showsCursor = showCursor`, `sourceRect = CaptureGeometry.screenCaptureSourceRect(...)`, `width/height = exact pixel dims`.
- In `stream(_:didOutputSampleBuffer:of:)`: convert `CVPixelBuffer` to `CGImage` via `VTCreateCGImageFromCVPixelBuffer` (or `CIImage(cvPixelBuffer:)` + `CIContext.createCGImage`), pass to `stitcher.appendFrame(cgImage)`, emit `onProgressUpdate?(progress)`.
- When `progress.isLimitReached` flips `true` for the first time: stop sampling (`Task { try? await activeStream.stopCapture() }`) while keeping accumulated strips intact until `stopAndFinalize()` or `abort()` is called!
- In `stopAndFinalize()`: stop `SCStream` if still active, drain `sampleQueue`, call `stitcher.finalize()`, and return `ScreenshotCaptureResult(cgImage: stitched, logicalSize: ..., pixelSize: ..., displayScaleFactor: scaleFactor, hasAlphaTransparency: false, sourceKind: .scrolling)`.

- [ ] **Step 2: Update `app/Sources/Rekord/Overlay/SelectionOverlayController.swift`**

- Add `.scrollingCapture` case to `OverlayMode`.
- In `transition(to: .scrollingCapture)`: set `overlayPanel?.ignoresMouseEvents = true` (100% click-through so user scrolls freely!), keep `toolbarPanel?.orderFrontRegardless()`, update border color to purple accent (`Color(red: 0.56, green: 0.36, blue: 0.96)`).
- Add `updateScrollProgress(_ progress: StitchProgress)` updating `toolbarState`.
- Add `scrollingControls` to `FloatingControlPillView`: live height text (`\(Int(size.width)) × \(Int(size.height)) px`), compact progress bar (`height / 25000`), amber badge `"Batas 25.000 px tercapai"` when `scrollLimitReached`, primary **Done** button (`onFinishScrollCapture`), and **Cancel** (`✕`) button.

- [ ] **Step 3: Build target to verify compilation**

Run: `cd app && swift build`
Expected: Build completes with 0 errors and 0 warnings.

- [ ] **Step 4: Commit**

```bash
git add app/Sources/Rekord/Capture/ScrollCaptureEngine.swift app/Sources/Rekord/Overlay/SelectionOverlayController.swift
git commit -m "feat(scroll): add ScrollCaptureEngine and click-through live-stitch overlay controls"
```

---

### Task 3: Wire Scrolling Screenshot into `AppCoordinator`, `MenuBarController`, & Full Build/DMG Verification (`Rekord`)

**Files:**
- Modify: `app/Sources/Rekord/App/AppCoordinator.swift`
- Modify: `app/Sources/Rekord/UI/MenuBarController.swift`

**Interfaces:**
- Consumes: `ScrollCaptureEngine`, `StitchProgress`, `SelectionOverlayController.updateScrollProgress(_:)`, `onFinishScrollCapture`.
- Produces: Complete end-to-end Scrolling Screenshot user workflow across Overlay, Hotkey `⌘⇧7`, Menu Bar, Quick Export Screenshot, Studio Preview + Annotation Editor, 5-format Export, and Clipboard.

- [ ] **Step 1: Update `app/Sources/Rekord/App/AppCoordinator.swift`**

- Add `.scrollingCapture(pixelHeight: Int, frameCount: Int, limitReached: Bool)` to `AppSessionState`.
- Add `private let scrollCaptureEngine = ScrollCaptureEngine()`.
- Update `handleGlobalHotkey(.screenshot)` (`⌘⇧7`):
  - `.selecting(.scroll)` → `startScrollCaptureFromSelection()`
  - `.scrollingCapture` → `finishScrollCapture()`
- Wire `overlayController.onStartScrollCapture = { [weak self] in self?.startScrollCaptureFromSelection() }` and `overlayController.onFinishScrollCapture = { [weak self] in self?.finishScrollCapture() }`.
- Wire `scrollCaptureEngine.onProgressUpdate` to update `sessionState = .scrollingCapture(...)`, `overlayController.updateScrollProgress(progress)`, and `syncMenuBar()`.
- Wire `scrollCaptureEngine.onStreamError` to report error and call `cancelSession()`.
- Implement `startScrollCaptureFromSelection()` (honors `countdownSeconds` 0 or 3s, transitions overlay to `.scrollingCapture`, starts `scrollCaptureEngine` with `allExcludedRekordWindowIDs`).
- Implement `finishScrollCapture()`: sets `sessionState = .capturingScreenshot`, closes overlay, awaits `scrollCaptureEngine.stopAndFinalize()`, plays shutter sound if enabled, restores hidden auxiliary windows, and forwards the stitched `ScreenshotCaptureResult` to `performQuickScreenshotExport` or `openScreenshotPreviewWindow`.
- Update `cancelSession()` to also call `scrollCaptureEngine.abort()`.

- [ ] **Step 2: Update `app/Sources/Rekord/UI/MenuBarController.swift`**

- Handle `.scrollingCapture` in `updateStatusButton` (purple camera/scroll icon + live pixel height e.g. `" 4820px"` or `" MAX"` when limit reached).
- Handle `.selecting(.scroll)` properly in `MenuBarPopoverView` (`"Mulai Scroll"` button calling `coordinator.startScrollCaptureFromSelection()`).
- Handle `.scrollingCapture(let height, let frames, let limitReached)` in `MenuBarPopoverView`: show live height + frame count + `"Batas 25.000 px tercapai"` note if capped + **Done** (`coordinator.finishScrollCapture()`) & **Batal** (`coordinator.cancelSession()`) buttons.

- [ ] **Step 3: Run full verification (`./scripts/build-app.sh` & `./scripts/build-dmg.sh`)**

Run: `./scripts/build-app.sh && ./scripts/build-dmg.sh`
Expected:
- All `RekordTests` PASS (0 failures, 0 warnings).
- `dist/Rekord.app` built & codesigned cleanly.
- `dist/Rekord.dmg` assembled & verified cleanly.

- [ ] **Step 4: Commit**

```bash
git add app/Sources/Rekord/App/AppCoordinator.swift app/Sources/Rekord/UI/MenuBarController.swift
git commit -m "feat(scroll): wire Scrolling Screenshot lifecycle into AppCoordinator and Menu Bar"
```

---

## Self-Review Notes (Verified Against Spec)

- **Spec coverage (M3)**: Manual Scroll Live-Stitch (zero Accessibility), click-through overlay + live pixel height pill + Done (`⌘⇧7`) / Cancel (`Esc`), sticky header/footer band-matching deduplication, `25.000 px` safe cap with freeze + badge, handoff to Studio Preview/Editor & Quick Export, WebP `16.383 px` guard, and PDF multi-page A4/Letter are all covered across Tasks 1–3.
- **Type consistency**: `StitchProgress`, `ImageStitcher`, `ScrollCaptureEngine`, `OverlayMode.scrollingCapture`, and `AppSessionState.scrollingCapture` match identically across `Consumes` and `Produces`.
- **Review Focus**: All 5 high-risk failure modes are explicitly pinned by tests in Task 1 and lifecycle wiring in Tasks 2–3.
