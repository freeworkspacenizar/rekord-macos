# Multi-Format Screenshot (Milestone 1) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver Milestone 1 of Rekord macOS's multi-format screenshot feature: native Area/Full Screen/Window (transparent + drop-shadow) capture, 5-format export (`PNG`, `JPG`, `WebP`, `AVIF`, `PDF`), multi-representation clipboard, multi-window Studio Preview & Export, Unified Overlay Pill, dual global hotkeys (`⌘⇧6` & `⌘⇧7`), unified Menu Bar + Settings, and `~/Documents/Rekord` output storage.

**Architecture:** Pure domain logic, settings migration, and the hybrid 5-format encoder (`ImageIO` for PNG/JPG/AVIF, `CGPDFContext` for PDF, bundled `vendor/ffmpeg/ffmpeg` `libwebp` for WebP) live in `RekordCore` so every format and edge case is verified deterministically by `RekordTests`. AppKit/SwiftUI/ScreenCaptureKit orchestration (`SCScreenshotManager`, dual Carbon hotkeys, Unified Overlay Pill, multi-window `ScreenshotPreviewWindowController`, Menu Bar, and Settings) lives in `Rekord`.

**Tech Stack:** Swift 5.9, macOS 14.0+, SwiftUI, AppKit, ScreenCaptureKit (`SCScreenshotManager`), ImageIO (`CGImageDestination`), CoreGraphics (`CGPDFContext`), Carbon (`RegisterEventHotKey`), UniformTypeIdentifiers, AudioToolbox/NSSound, bundled `vendor/ffmpeg/ffmpeg` (`libwebp`).

**Spec:** `docs/superpowers/specs/2026-11-30-multi-format-screenshot-design.md`

## Global Constraints

- Minimum platform: `.macOS(.v14)` (`app/Package.swift`), Swift tools 5.9, zero external Swift/C dependencies, no rebuilding `vendor/ffmpeg/ffmpeg`.
- Output directory default: `~/Documents/Rekord` (one-time migration from exact legacy default `~/Movies/Rekord`; preserve any custom user folder).
- File naming: `Rekord_Video_yyyy-MM-dd_HH-mm-ss.<ext>` for recordings and `Rekord_Shot_yyyy-MM-dd_HH-mm-ss.<ext>` for screenshots (with `_2`, `_3` collision suffixes).
- 5 output formats: `PNG` (`.png`, default, lossless), `JPG` (`.jpg`, quality `1–100`, alpha flattened to solid color), `WebP` (`.webp`, quality `1–100` + lossless toggle via bundled `libwebp`, hard cap `16383 px` with proportional downscale + warning), `AVIF` (`.avif`, lossy `1–99%` via native ImageIO — never pass `1.0`), `PDF` (`.pdf`, `Auto / A4 / Letter`, lossless composite raster).
- Default screenshot settings: Format = `PNG`, Scale = `2x (Native Retina)`, Quality = `82`, Quick Export Screenshot = `OFF`, Window Shadow = `ON`, Shutter Sound = `ON`.
- Global hotkeys: `⌘⇧6` (Record) and `⌘⇧7` (Screenshot).
- Multi-window Studio Screenshot Preview: opening a screenshot preview returns `AppSessionState` to `.idle` and stores controllers in a registry so multiple screenshot windows stay open independently.
- All unit tests live in executable target `RekordTests` (`cd app && swift run RekordTests`), and `./scripts/build-app.sh` must pass end-to-end.

## Review Focus

1. **AVIF `q = 100` / `q = 0` boundary**: macOS native `ImageIO` (`public.avif`) rejects quality `1.0` (`CGImageDestinationFinalize` returns `false`). Clamping AVIF quality strictly to `0.01...0.99` must succeed for both `quality = 100` and `quality = 1`. *(Pinned in Task 2)*
2. **Alpha transparency flattening to JPEG + odd pixel dimensions**: Window capture produces RGBA with transparent corners/shadow and potentially odd pixel dimensions. Exporting to `.jpg` must composite cleanly over an opaque white (or custom) fill without black/garbage pixels and preserve non-even screenshot sizes. *(Pinned in Task 2)*
3. **WebP 16,383 px bitstream limit**: Exporting an image exceeding `16383 px` on either axis to `.webp` must proportionally downscale to `<= 16383 px`, succeed with valid `RIFF`/`WEBP` bytes, and emit a non-empty `warningMessage`; PNG/PDF must retain full dimensions. *(Pinned in Task 2)*
4. **Legacy `~/Movies/Rekord` migration vs custom user folder**: Existing installs still set to exact `~/Movies/Rekord` must migrate once to `~/Documents/Rekord`, while any custom directory previously picked by the user must remain untouched. *(Pinned in Task 1)*
5. **PDF `.autoFit` vs `.a4`/`.letter` multi-page slicing**: Tall images exported with `.autoFit` must yield exactly 1 page sized to logical points, whereas `.a4` (`595.28 × 841.89 pt`) and `.letter` (`612 × 792 pt`) must slice into multiple pages with 36 pt margins and no trailing blank page. *(Pinned in Task 2)*

---

## File Structure (Milestone 1)

| File | Action | Responsibility |
| :--- | :--- | :--- |
| `app/Sources/RekordCore/ScreenshotTypes.swift` | Create | `ScreenshotFormat`, `PDFPageSizePreset`, `OutputMediaKind`, `ExportMediaFormat`, `ScreenshotQualityPreset`. |
| `app/Sources/RekordCore/AppSettings.swift` | Modify | Default `~/Documents/Rekord` + one-time migration, `Rekord_Video_`/`Rekord_Shot_` naming, screenshot settings. |
| `app/Sources/RekordCore/ScreenshotExportEngine.swift` | Create | `ScreenshotExportOptions`, `ScreenshotExportResult`, hybrid 5-format exporter (ImageIO + `CGPDFContext` + FFmpeg `libwebp`). |
| `app/Package.swift` | Modify | Explicit `ImageIO` / `CoreGraphics` / `AudioToolbox` framework linkage as needed. |
| `app/Sources/Rekord/Capture/ScreenshotCaptureEngine.swift` | Create | `SCScreenshotManager` wrapper for Area, Full Screen, and Window Capture (transparent + drop-shadow + fallback). |
| `app/Sources/Rekord/System/GlobalHotkeyManager.swift` | Modify | Dual Carbon hotkeys (`⌘⇧6` Record, `⌘⇧7` Screenshot). |
| `app/Sources/Rekord/Overlay/SelectionOverlayController.swift` | Modify | Compact 1-row pill with `[ Screenshot \| Scroll \| Record ]` switcher, `Full` button, `selectedWindowID` + `Shadow` toggle. |
| `app/Sources/Rekord/UI/ScreenshotPreviewWindow.swift` | Create | Multi-window Studio Screenshot Preview (checkerboard + zoom) & 5-format Export Inspector with Re-Export. |
| `app/Sources/Rekord/App/AppCoordinator.swift` | Modify | Multi-window screenshot registry, 3-mode state machine, Quick Export Screenshot, multi-representation clipboard, shutter sound. |
| `app/Sources/Rekord/UI/MenuBarController.swift` | Modify | Screenshot & Record CTAs, separate Quick Export toggles, unified `LastExportInfo` card + thumbnail. |
| `app/Sources/Rekord/UI/SettingsWindow.swift` | Modify | Dedicated Screenshot defaults section, Video defaults section, shutter toggle, dual hotkey display. |
| `app/Sources/Rekord/UI/PreviewExportWindow.swift` | Modify | Use `makeOutputFileURL(kind: .video, ...)` and unified `ExportMediaFormat` callback. |
| `scripts/build-app.sh` | Modify | Update `NSScreenCaptureUsageDescription` copy for screenshots + recordings. |
| `app/Tests/RekordTests/RekordCoreTests.swift` | Modify | Unit & end-to-end tests for Tasks 1 & 2 (all 5 Review Focus cases). |

---

### Task 1: Screenshot Types, Output Folder Migration (`~/Documents/Rekord`), & Screenshot Settings

**Files:**
- Create: `app/Sources/RekordCore/ScreenshotTypes.swift`
- Modify: `app/Sources/RekordCore/AppSettings.swift:1-148`
- Test: `app/Tests/RekordTests/RekordCoreTests.swift:245-274`

**Interfaces:**
- Consumes: Existing `ExportFormat`, `ExportScaleMode` in `app/Sources/RekordCore/ExportEngine.swift`.
- Produces:
  - `public enum ScreenshotFormat: String, CaseIterable, Identifiable, Codable, Sendable` (`png = "PNG"`, `jpg = "JPG"`, `webp = "WebP"`, `avif = "AVIF"`, `pdf = "PDF"`), with `fileExtension: String`, `supportsQualitySlider: Bool`, `maxQuality: Int` (`99` for `.avif`, `100` for `.jpg`/`.webp`), `supportsLosslessToggle: Bool` (`true` only for `.webp`).
  - `public enum PDFPageSizePreset: String, CaseIterable, Identifiable, Codable, Sendable` (`autoFit = "Auto"`, `a4 = "A4"`, `letter = "Letter"`), with `pageSizePoints: CGSize?` (`nil` for `.autoFit`, `595.28×841.89` for `.a4`, `612×792` for `.letter`).
  - `public enum OutputMediaKind: String, Sendable` (`.video`, `.screenshot`), with `filenamePrefix: String` (`"Rekord_Video"` / `"Rekord_Shot"`).
  - `public enum ExportMediaFormat: Equatable, Sendable` (`.video(ExportFormat)`, `.mp4`, `.screenshot(ScreenshotFormat)`), with `displayLabel: String`, `isImageScreenshot: Bool`.
  - `public enum ScreenshotQualityPreset: String, CaseIterable, Identifiable, Sendable` (`compact = "Compact"` → `60`, `balanced = "Balanced"` → `82`, `high = "High"` → `92`).
  - `AppSettings` additions: `quickExportScreenshotEnabled: Bool` (`false`), `defaultScreenshotFormat: ScreenshotFormat` (`.png`), `defaultScreenshotScaleMode: ExportScaleMode` (`.native2x`), `defaultScreenshotCustomWidth: Int` (`1440`), `defaultScreenshotQuality: Int` (`82`), `defaultScreenshotLosslessWebP: Bool` (`false`), `defaultPDFPageSize: PDFPageSizePreset` (`.autoFit`), `windowCaptureIncludeShadow: Bool` (`true`), `playScreenshotSound: Bool` (`true`), updated `defaultOutputDirectoryURL` (`~/Documents/Rekord`), legacy `~/Movies/Rekord` one-time migration, and `makeOutputFileURL(kind: OutputMediaKind = .video, fileExtension: String, date: Date = Date()) throws -> URL`.

- [ ] **Step 1: Write failing tests in `app/Tests/RekordTests/RekordCoreTests.swift`**

Add tests inside `RekordTestRunner.main()` covering:
1. Default `outputDirectoryURL` ends with `Documents/Rekord`.
2. Legacy migration: pre-populate `UserDefaults` key `"outputDirectoryPath"` with `AppSettings.legacyDefaultOutputDirectoryURL.path` (`~/Movies/Rekord`), initialize `AppSettings(defaults:)`, assert `outputDirectoryPath == AppSettings.defaultOutputDirectoryURL.path`.
3. Custom path preservation: pre-populate `"outputDirectoryPath"` with a custom temp path, initialize `AppSettings(defaults:)`, assert custom path is preserved unchanged.
4. Naming prefixes & collision handling: `makeOutputFileURL(kind: .video, fileExtension: "webp", date:)` starts with `"Rekord_Video_"` and `makeOutputFileURL(kind: .screenshot, fileExtension: "png", date:)` starts with `"Rekord_Shot_"` with `_2.png` on collision.
5. Screenshot settings defaults & persistence round-trip (`defaultScreenshotFormat == .png`, `defaultScreenshotScaleMode == .native2x`, `quickExportScreenshotEnabled == false`, `defaultScreenshotQuality == 82`, `defaultPDFPageSize == .autoFit`, `windowCaptureIncludeShadow == true`, `playScreenshotSound == true`, plus mutating & reloading).

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd app && swift run RekordTests`
Expected: FAIL (compile error: missing `ScreenshotFormat`, `OutputMediaKind`, `legacyDefaultOutputDirectoryURL`, and new `AppSettings` properties).

- [ ] **Step 3: Implement `app/Sources/RekordCore/ScreenshotTypes.swift`**

Define `ScreenshotFormat`, `PDFPageSizePreset`, `OutputMediaKind`, `ExportMediaFormat`, and `ScreenshotQualityPreset` matching the `Produces` interface above.

- [ ] **Step 4: Update `app/Sources/RekordCore/AppSettings.swift`**

- Add `legacyDefaultOutputDirectoryURL` (`~/Movies/Rekord`) and update `defaultOutputDirectoryURL` to `~/Documents/Rekord` via `FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)`.
- Add one-time migration flag key `"hasMigratedDefaultOutputDirectoryToDocuments"`: if `!defaults.bool(forKey: ...)` and existing stored `outputDirectoryPath == Self.legacyDefaultOutputDirectoryURL.path`, update it to `Self.defaultOutputDirectoryURL.path` and set the migration flag to `true` (also set flag `true` for fresh installs or custom paths so it only runs once).
- Add all 9 published screenshot properties with UserDefaults persistence and exact defaults from `Global Constraints`.
- Update `makeOutputFileURL(kind: OutputMediaKind = .video, fileExtension: String, date: Date = Date()) throws -> URL` to use `"\(kind.filenamePrefix)_\(formatter.string(from: date))"`.

- [ ] **Step 5: Run tests to verify they pass**

Run: `cd app && swift run RekordTests`
Expected: PASS (all existing 12 tests + new Task 1 tests pass).

- [ ] **Step 6: Commit**

```bash
git add app/Sources/RekordCore/ScreenshotTypes.swift app/Sources/RekordCore/AppSettings.swift app/Tests/RekordTests/RekordCoreTests.swift
git commit -m "feat(core): add screenshot types, settings, and Documents/Rekord migration"
```

---

### Task 2: Hybrid 5-Format `ScreenshotExportEngine` (`PNG`, `JPG`, `WebP`, `AVIF`, `PDF`)

**Files:**
- Create: `app/Sources/RekordCore/ScreenshotExportEngine.swift`
- Modify: `app/Package.swift:14-38` (ensure `ImageIO` and `CoreGraphics` link cleanly for `RekordCore` and `RekordTests` if required by SwiftPM)
- Test: `app/Tests/RekordTests/RekordCoreTests.swift`

**Interfaces:**
- Consumes: `ScreenshotFormat`, `PDFPageSizePreset` (`ScreenshotTypes.swift`), `ExportScaleMode`, `ExportEngine.resolveFFmpegURL(...)` (`ExportEngine.swift`).
- Produces:
  - `public struct ScreenshotExportOptions: Equatable, Sendable` with `format: ScreenshotFormat`, `scaleMode: ExportScaleMode`, `customWidth: Int`, `logicalWidth: Int`, `nativePixelWidth: Int`, `quality: Int`, `losslessWebP: Bool`, `pdfPageSize: PDFPageSizePreset`, `jpegBackgroundColor: (r: CGFloat, g: CGFloat, b: CGFloat)` (default white `(1, 1, 1)`), plus `resolvedTargetWidth(sourcePixelWidth: Int) -> Int`.
  - `public struct ScreenshotExportResult: Equatable, Sendable` with `url: URL`, `fileSize: Int64`, `outputPixelSize: CGSize`, `warningMessage: String?`.
  - `public enum ScreenshotExportError: LocalizedError, Sendable` (`.imageEncodingFailed(String)`, `.pdfCreationFailed`, `.ffmpegFailed(Int32, String)`, `.invalidImage`).
  - `public final class ScreenshotExportEngine: @unchecked Sendable`:
    - `public static let webpMaxDimension: Int = 16383`
    - `public init(ffmpegBinaryURL: URL? = nil)`
    - `public static func buildWebPArguments(inputPNGURL: URL, outputURL: URL, quality: Int, lossless: Bool) -> [String]`
    - `public static func scaleImage(_ image: CGImage, targetWidth: Int, targetHeight: Int, opaqueBackground: (r: CGFloat, g: CGFloat, b: CGFloat)?) -> CGImage?`
    - `public func encodeImageData(_ image: CGImage, format: ScreenshotFormat, quality: Int, opaqueBackground: (r: CGFloat, g: CGFloat, b: CGFloat)) throws -> Data` (for ImageIO formats PNG/JPG/AVIF and clipboard PNG helper)
    - `public func export(image: CGImage, logicalSize: CGSize, displayScaleFactor: CGFloat, outputURL: URL, options: ScreenshotExportOptions) async throws -> ScreenshotExportResult`

- [ ] **Step 1: Write failing tests in `app/Tests/RekordTests/RekordCoreTests.swift`**

Add a helper to generate synthetic RGBA `CGImage` fixtures (including transparent border pixels + opaque colored center, odd dimensions like `321 × 203`, and tall fixtures like `400 × 2000` and `200 × 17000`), and write tests asserting:
1. **PNG**: encodes odd-dimension RGBA image → magic bytes `\x89PNG`, decoded `CGImage` preserves exact `321 × 203` dimensions and alpha channel.
2. **JPG + Alpha Flattening**: encodes transparent-border RGBA image (`321 × 203`) with white `jpegBackgroundColor` → JPEG magic bytes `0xFF 0xD8`, decoded image has `321 × 203` dimensions, and corner pixel `(0, 0)` decodes to near-white (`R > 240, G > 240, B > 240`), proving transparent pixels are flattened cleanly.
3. **AVIF + Quality Boundary (`q = 1`, `q = 82`, `q = 100`)**: all three succeed (`fileSize > 100`), output contains ISO BMFF `ftyp` / `avif` header bytes, and decodes back via `CGImageSourceCreateWithURL` without error.
4. **WebP Lossy & Lossless + `16383 px` Guard**:
   - Lossy (`q = 82`) & Lossless (`losslessWebP = true`) using `vendor/ffmpeg/ffmpeg` produce valid `RIFF....WEBP` files with `warningMessage == nil`.
   - Tall image (`200 × 17000 px`) exported to `.webp` downscales proportionally so `outputPixelSize.height == 16383` and `outputPixelSize.width <= 200`, produces valid `RIFF....WEBP`, and returns non-nil `warningMessage`.
5. **PDF (`Auto` vs `A4` vs `Letter` Multi-Page)**:
   - Tall image (`800 × 4000` logical at `1x`) exported with `.autoFit` opens with `CGPDFDocument` having `numberOfPages == 1` and page 1 mediaBox `800 × 4000 pt`.
   - Same tall image exported with `.a4` has `numberOfPages >= 4`, every page mediaBox matches `595.28 × 841.89 pt` (within `0.5 pt`), and no blank trailing page.
   - Same image with `.letter` has `numberOfPages >= 4` and mediaBox `612 × 792 pt`.

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd app && swift run RekordTests`
Expected: FAIL (compile error: `ScreenshotExportEngine` not found).

- [ ] **Step 3: Implement `app/Sources/RekordCore/ScreenshotExportEngine.swift` (and update `app/Package.swift` if needed)**

Implementation notes pinned by spec:
- Scale calculation: `.native2x` uses `sourcePixelWidth`; `.logical1x` uses `min(logicalWidth, sourcePixelWidth)`; `.custom` uses `max(1, customWidth)`; height scales proportionally (`max(1, Int(round(Double(targetWidth) * Double(sourceH) / Double(sourceW))))`) — do **not** force even dimensions for screenshots.
- For **WebP**: if `max(targetW, targetH) > Self.webpMaxDimension`, compute ratio `Double(Self.webpMaxDimension) / Double(max(targetW, targetH))`, scale both axes down proportionally, and set `warningMessage = "WebP dibatasi maks. 16.383 px — gambar diskalakan otomatis ke \(w)×\(h) px. Gunakan PNG atau PDF untuk resolusi penuh."`. Write intermediate lossless PNG to temp file (cleaned via `defer`), invoke bundled FFmpeg (`ExportEngine(ffmpegBinaryURL:).resolveFFmpegURL()`) with `["-nostdin", "-y", "-hide_banner", "-loglevel", "error", "-i", tempPNG.path, "-c:v", "libwebp", "-lossless", lossless ? "1" : "0", "-q:v", "\(clampedQ)", "-compression_level", "4", "-frames:v", "1", outputURL.path]`.
- For **AVIF**: clamp quality strictly `min(0.99, max(0.01, Double(options.quality) / 100.0))` before calling `CGImageDestinationCreateWithURL(..., "public.avif" as CFString, 1, nil)`.
- For **JPG**: render onto opaque sRGB/source-color-space `CGContext` filled with `options.jpegBackgroundColor` using `CGImageAlphaInfo.noneSkipLast`, then write via `CGImageDestination` (`public.jpeg`).
- For **PDF**:
  - `.autoFit`: create `CGPDFContext` with `mediaBox = CGRect(origin: .zero, size: targetLogicalSize)`, draw `scaledImage` across full `mediaBox`.
  - `.a4` / `.letter`: `margin = 36.0`, `printableWidth = pageW - 72`, `printableHeight = pageH - 72`. Scale image to fit `printableWidth` (and if resulting height fits 1 page, center vertically or place top-aligned on 1 page). If `scaledHeightPt > printableHeight`, slice `scaledImage` sequentially from top (`y = 0`) downward in chunks of `slicePixelHeight = Int(floor(printableHeight / ptPerPixel))`, emitting one PDF page per non-empty slice (top-aligned within `printableRect` on the last shorter slice) so no content is clipped and no empty page is appended.

- [ ] **Step 4: Run tests to verify all pass**

Run: `cd app && swift run RekordTests`
Expected: PASS (all existing + Task 1 + Task 2 tests pass, including real AVIF, WebP via bundled FFmpeg, JPG alpha flatten, and multi-page PDF verification).

- [ ] **Step 5: Commit**

```bash
git add app/Sources/RekordCore/ScreenshotExportEngine.swift app/Package.swift app/Tests/RekordTests/RekordCoreTests.swift
git commit -m "feat(core): implement 5-format ScreenshotExportEngine (PNG, JPG, WebP, AVIF, PDF)"
```

---

### Task 3: Native `ScreenshotCaptureEngine` (`SCScreenshotManager`: Area, Full Screen, Window Transparan + Drop-Shadow)

**Files:**
- Create: `app/Sources/Rekord/Capture/ScreenshotCaptureEngine.swift`

**Interfaces:**
- Consumes: `CaptureGeometry.screenCaptureSourceRect(...)` (`RekordCore`), `ScreenCaptureKit` (`SCShareableContent`, `SCContentFilter`, `SCStreamConfiguration`, `SCScreenshotManager`).
- Produces:
  - `enum ScreenshotSourceKind: Equatable, Sendable` (`.area`, `.fullScreen`, `.window(withShadow: Bool)`, `.scrolling`).
  - `struct ScreenshotCaptureResult: @unchecked Sendable` (`cgImage: CGImage`, `logicalSize: CGSize`, `pixelSize: CGSize`, `displayScaleFactor: CGFloat`, `hasAlphaTransparency: Bool`, `sourceKind: ScreenshotSourceKind`, `capturedAt: Date`).
  - `enum ScreenshotCaptureError: LocalizedError` (`.displayNotFound`, `.captureFailed(String)`).
  - `final class ScreenshotCaptureEngine: Sendable`:
    - `func captureDisplayRegion(displayID: CGDirectDisplayID, appKitLocalRect: CGRect, displaySizePoints: CGSize, scaleFactor: CGFloat, showCursor: Bool, isFullScreen: Bool, excludedWindowNumbers: Set<CGWindowID>) async throws -> ScreenshotCaptureResult`
    - `func captureWindow(windowID: CGWindowID, includeShadow: Bool, showCursor: Bool, fallbackDisplayID: CGDirectDisplayID, fallbackAppKitLocalRect: CGRect, displaySizePoints: CGSize, scaleFactor: CGFloat, excludedWindowNumbers: Set<CGWindowID>) async throws -> ScreenshotCaptureResult`

- [ ] **Step 1: Implement `app/Sources/Rekord/Capture/ScreenshotCaptureEngine.swift`**

Key ScreenCaptureKit details:
- **Area / Full Screen**:
  - Fetch `SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)`.
  - Build `SCContentFilter(display: scDisplay, excludingWindows: excludedWindows)`.
  - Compute `sourceRect = CaptureGeometry.screenCaptureSourceRect(appKitLocalRect:displaySizePoints:)`.
  - Set `config.sourceRect = sourceRect`, `config.width = max(1, Int(round(sourceRect.width * scaleFactor)))`, `config.height = max(1, Int(round(sourceRect.height * scaleFactor)))`, `config.showsCursor = showCursor`, `config.capturesAudio = false`.
  - Capture via `try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)`.
- **Window Capture Transparan + Drop-Shadow**:
  - Look up `scWindow` by `windowID` in `content.windows`. If not found (e.g., closed before capture), cleanly fall back to `captureDisplayRegion(...)`.
  - Build `SCContentFilter(desktopIndependentWindow: scWindow)`.
  - Configure `config.ignoreShadowsSingleWindow = !includeShadow`, `config.shouldBeOpaque = false`, `config.showsCursor = showCursor`, `config.capturesAudio = false`, `config.scalesToFit = false`.
  - Compute `contentSize = filter.contentRect.size` (with `filter.pointPixelScale` if available, else `scaleFactor`) so shadow margins are included without clipping (`config.width = max(1, Int(round(contentSize.width * scale)))`, `config.height = max(1, Int(round(contentSize.height * scale)))`).
  - Capture via `try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)` and set `hasAlphaTransparency = true`, `logicalSize = CGSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale)`.

- [ ] **Step 2: Build target to verify compilation**

Run: `cd app && swift build`
Expected: Build completes with 0 errors.

- [ ] **Step 3: Commit**

```bash
git add app/Sources/Rekord/Capture/ScreenshotCaptureEngine.swift
git commit -m "feat(capture): add native ScreenCaptureKit ScreenshotCaptureEngine with window shadow support"
```

---

### Task 4: Dual Global Hotkeys (`⌘⇧6` & `⌘⇧7`) & Unified Overlay Pill (`[ Screenshot | Scroll | Record ]`)

**Files:**
- Modify: `app/Sources/Rekord/System/GlobalHotkeyManager.swift:1-78`
- Modify: `app/Sources/Rekord/Overlay/SelectionOverlayController.swift:1-843`
- Modify: `app/Sources/Rekord/App/AppCoordinator.swift` (minimal compilation glue for updated `GlobalHotkeyManager` init until Task 6 wires full flows)

**Interfaces:**
- Consumes: `AppSettings.windowCaptureIncludeShadow`, `WindowSnapper.fetchCandidates(on:)`, `CaptureGeometry`.
- Produces:
  - `enum GlobalHotkeyAction: Equatable, Sendable { case record, screenshot }`
  - `GlobalHotkeyManager`: `static let recordShortcutLabel = "⌘⇧6"`, `static let screenshotShortcutLabel = "⌘⇧7"`, `init(onTrigger: @escaping @MainActor (GlobalHotkeyAction) -> Void)`.
  - `enum OverlayCaptureMode: String, CaseIterable, Identifiable, Equatable { case screenshot = "Screenshot", scroll = "Scroll", record = "Record" }`
  - `SelectionOverlayController`:
    - `private(set) var activeCaptureMode: OverlayCaptureMode`
    - `private(set) var selectedWindowID: CGWindowID?`
    - `private(set) var isFullScreenSelection: Bool`
    - `var onCaptureScreenshot: (() -> Void)?`
    - `var onStartScrollCapture: (() -> Void)?`
    - `func showForSelection(initialMode: OverlayCaptureMode = .record) -> Bool`
    - `func selectFullScreen()` (sets `selectionRect` to full screen bounds, clears `selectedWindowID`, sets `isFullScreenSelection = true`)

- [ ] **Step 1: Update `app/Sources/Rekord/System/GlobalHotkeyManager.swift`**

Register two Carbon hotkeys under signature `'RKRD'` (`0x524B5244`):
- `id: 1` → `cmdKey | shiftKey` + `kVK_ANSI_6` → dispatches `.record`
- `id: 2` → `cmdKey | shiftKey` + `kVK_ANSI_7` → dispatches `.screenshot`
Read `EventHotKeyID` in the Carbon event callback via `GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), ...)` and route to `onTrigger(.record)` vs `onTrigger(.screenshot)`. Unregister both `EventHotKeyRef`s on `unregister()` / `deinit`. Keep `static let shortcutDisplayLabel = recordShortcutLabel` as compatibility alias if helpful.

- [ ] **Step 2: Update `app/Sources/Rekord/Overlay/SelectionOverlayController.swift`**

- Add `OverlayCaptureMode` and publish `captureMode: OverlayCaptureMode`, `selectedWindowID: CGWindowID?` on `OverlayToolbarState`.
- Update `showForSelection(initialMode: OverlayCaptureMode = .record) -> Bool` to set `toolbarState.captureMode = initialMode`, clear `selectedWindowID = nil` and `isFullScreenSelection = false`.
- Update `snapToWindow(_ candidate:)`: set `selectedWindowID = candidate.id`, `isFullScreenSelection = false`.
- In `canvas.onSelectionChanged`: whenever the user manually moves or resizes the selection rect, reset `selectedWindowID = nil` and `isFullScreenSelection = false` (returning cleanly to Area Capture per Spec 5.2).
- Add `selectFullScreen()`: sets `aspectRatio = .free`, `selectedWindowID = nil`, `isFullScreenSelection = true`, `selectionRect = CGRect(origin: .zero, size: targetScreen.frame.size)`, updates canvas & toolbar.
- Refactor `FloatingControlPillView.selectionControls` into the compact 1-row pill per Spec 5.2:
  - Left: segmented mode switcher `[ Screenshot | Scroll | Record ]` (in M1, clicking `Scroll` shows a subtle `"Segera hadir di M3"` tooltip / disabled primary action OR invokes `onStartScrollCapture`, keeping the switcher layout finalized for M3).
  - Center (contextual): Ratio presets (`Free / 16:9 / 4:3 / 1:1`, shown for `Screenshot` & `Record`), `Full` quick button, `Snap` popover button, `Shadow` toggle pill (shown only when `captureMode == .screenshot && selectedWindowID != nil`, bound to `settings.windowCaptureIncludeShadow`), `Countdown (Off/3s)`, `Show Cursor`, and `Click Highlight` (shown only when `captureMode == .record`).
  - Right: single primary CTA matching `captureMode` (`Capture` blue/accent for `.screenshot`, `Start Scroll` for `.scroll`, `Record` red for `.record`) + `✕` cancel button.
- Update `KeyableOverlayPanel.onReturnOrSpace` to dispatch `onCaptureScreenshot?()`, `onStartScrollCapture?()`, or `onStartRecording?()` based on `toolbarState.captureMode`.

- [ ] **Step 3: Update `AppCoordinator.swift` call site minimally for `GlobalHotkeyAction` and build**

Run: `cd app && swift build`
Expected: Build completes with 0 errors.

- [ ] **Step 4: Commit**

```bash
git add app/Sources/Rekord/System/GlobalHotkeyManager.swift app/Sources/Rekord/Overlay/SelectionOverlayController.swift app/Sources/Rekord/App/AppCoordinator.swift
git commit -m "feat(overlay): add dual hotkeys (Cmd+Shift+6/7) and unified mode-switcher pill"
```

---

### Task 5: Multi-Window Studio `ScreenshotPreviewWindow` (Preview + 5-Format Export Inspector)

**Files:**
- Create: `app/Sources/Rekord/UI/ScreenshotPreviewWindow.swift`

**Interfaces:**
- Consumes: `ScreenshotCaptureResult` (`ScreenshotCaptureEngine.swift`), `ScreenshotExportEngine`, `ScreenshotExportOptions`, `ScreenshotExportResult`, `ScreenshotFormat`, `PDFPageSizePreset`, `ScreenshotQualityPreset`, `ExportScaleMode`, `AppSettings` (`RekordCore`).
- Produces:
  - `@MainActor final class ScreenshotPreviewWindowController: NSObject, NSWindowDelegate` with:
    - `let id = UUID()`
    - `var windowNumber: Int?`
    - `func show(capture: ScreenshotCaptureResult, settings: AppSettings, exportEngine: ScreenshotExportEngine, cascadePoint: NSPoint?, onExportCompleted: @escaping (URL, Int64, ScreenshotFormat, CGImage) -> Void, onCopyToClipboard: @escaping (CGImage, URL?, ScreenshotFormat) -> Void, onWindowClosed: @escaping (UUID) -> Void)`
    - `func close()`

- [ ] **Step 1: Implement `app/Sources/Rekord/UI/ScreenshotPreviewWindow.swift`**

Build `ScreenshotPreviewWindowController`, `ScreenshotPreviewViewModel`, and `ScreenshotPreviewView` matching Rekord's dark studio aesthetic (`NSAppearance(named: .darkAqua)`, `Color(white: 0.09)` canvas + `Color(white: 0.11)` right inspector width `290 px`):
- **Left Canvas**:
  - Subtle checkerboard pattern behind the preview `NSImage` so transparent window corners & drop-shadow are clearly visible.
  - Zoom controls (`Fit`, `100%`, `-`, `+`) with scrollable viewport when zoomed > fit.
  - Top-left dimension & source badge (e.g. `1600 × 1000 px • 2x Retina • Window`).
- **Right Export Inspector (`290 px`)**:
  - 5-format segmented/pill picker: **`PNG | JPG | WebP | AVIF | PDF`**.
  - Resolution picker (`1x | 2x | Custom`) + live resolved output dimensions (`W × H px`), defaulted to `settings.defaultScreenshotScaleMode` (`.native2x`).
  - Dynamic format controls:
    - `JPG` / `WebP` / `AVIF`: quick preset buttons (`Compact 60% / Balanced 82% / High 92%`) + Quality slider (`1...100` for JPG/WebP, `1...99` for AVIF with caption *"Maks. 99% (near-lossless)"*).
    - `WebP`: toggle **Lossless** (`losslessWebP`) that disables quality slider when ON.
    - `PDF`: **Page Size** segmented picker (`Auto | A4 | Letter`) with helper caption (*"Auto = 1 halaman pas gambar; A4/Letter = multi-halaman otomatis"*).
    - `PNG`: concise badge *"Lossless • Mendukung transparansi"*.
  - Status / warning banners: show `warningMessage` (e.g. WebP 16,383 px auto-downscale) in amber, error in red, success banner in green with file size + **Reveal in Finder** & **Copy Lagi** buttons.
  - Actions:
    - Primary button: **Export & Save `<Format>`** (becomes **Re-Export `<Format>`** after first save — window stays open so user can re-export into other formats freely!).
    - Secondary button: **Copy `<Format>`** (exports if needed or copies rendered image + file URL via `onCopyToClipboard`).
    - Subtle button: **Close**.
- Support `cascadePoint` positioning so multiple open screenshot windows offset cleanly (`+28, -28`) instead of stacking identically.

- [ ] **Step 2: Build target to verify compilation**

Run: `cd app && swift build`
Expected: Build completes with 0 errors.

- [ ] **Step 3: Commit**

```bash
git add app/Sources/Rekord/UI/ScreenshotPreviewWindow.swift
git commit -m "feat(ui): add multi-window Studio ScreenshotPreviewWindow with 5-format export"
```

---

### Task 6: Coordinator Orchestration, Multi-Representation Clipboard, Menu Bar, Settings, & Build Script

**Files:**
- Modify: `app/Sources/Rekord/App/AppCoordinator.swift:1-407`
- Modify: `app/Sources/Rekord/UI/MenuBarController.swift:1-352`
- Modify: `app/Sources/Rekord/UI/SettingsWindow.swift:1-188`
- Modify: `app/Sources/Rekord/UI/PreviewExportWindow.swift:190-260`
- Modify: `scripts/build-app.sh:108-114`

**Interfaces:**
- Consumes: `ScreenshotCaptureEngine`, `ScreenshotExportEngine`, `ScreenshotPreviewWindowController`, `GlobalHotkeyAction`, `OverlayCaptureMode`, `ExportMediaFormat`, `OutputMediaKind`, `AppSettings` screenshot properties.
- Produces: Complete end-to-end Milestone 1 user workflow across Menu Bar, Global Hotkeys, Overlay, Quick Export Screenshot, Multi-Window Studio Preview, Multi-Representation Clipboard, Shutter Sound, Settings, and `.app` bundle build.

- [ ] **Step 1: Update `app/Sources/Rekord/App/AppCoordinator.swift`**

- Update `AppSessionState` to `.selecting(OverlayCaptureMode)` and `.countdown(Int, target: OverlayCaptureMode)`.
- Add `let screenshotExportEngine = ScreenshotExportEngine()`, `private let screenshotCaptureEngine = ScreenshotCaptureEngine()`, and multi-window registry `private var screenshotPreviewControllers: [UUID: ScreenshotPreviewWindowController] = [:]` (+ `lastScreenshotCascadePoint: NSPoint?`).
- Route `handleGlobalHotkey(_ action: GlobalHotkeyAction)`:
  - `.record`: `.idle` / `.previewing` → `beginSelection(mode: .record)`; `.selecting` → `startRecordingFromSelection()`; `.countdown` → `cancelSession()`; `.recording` / `.paused` → `stopRecording()`.
  - `.screenshot`: `.idle` / `.previewing` → `beginSelection(mode: .screenshot)`; `.selecting` → `captureScreenshotFromSelection()`; `.countdown` → `cancelSession()`.
- Wire `overlayController.onCaptureScreenshot = { [weak self] in self?.captureScreenshotFromSelection() }`, `overlayController.onStartScrollCapture = { [weak self] in self?.lastError = "Scrolling Screenshot akan tersedia pada Milestone 3." }`.
- Implement `captureScreenshotFromSelection()`:
  - Respect `settings.countdownSeconds` (`0` = immediate; `3` = run `countdownHUD`, hiding overlay toolbar during countdown).
  - Close overlay and wait brief flush (`50 ms`) so border disappears before `SCScreenshotManager.captureImage` (or rely on `excludedWindowIDs` + close overlay cleanly).
  - Dispatch to `screenshotCaptureEngine.captureWindow(...)` when `selectedWindowID != nil`, else `captureDisplayRegion(...)`.
  - Play subtle macOS shutter sound if `settings.playScreenshotSound` is `true` (via `NSSound(contentsOfFile: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif", byReference: true)?.play()` with fallback `AudioServicesPlaySystemSound(1108)`).
  - If `settings.quickExportScreenshotEnabled`: run `performQuickScreenshotExport(capture:)` (export using default screenshot settings → save to `makeOutputFileURL(kind: .screenshot, ...)` → auto-copy multi-representation clipboard if enabled → record `lastExport` with thumbnail → macOS notification → return to `.idle`).
  - Else: open new `ScreenshotPreviewWindowController` registered in `screenshotPreviewControllers[id]`, cascade position, set `sessionState = .idle`, `syncMenuBar()`.
- Implement `copyScreenshotToClipboard(image: CGImage, url: URL?, format: ScreenshotFormat)`:
  - For `.png`, `.jpg`, `.webp`, `.avif`: encode PNG data (`screenshotExportEngine.encodeImageData(...)`) and write `public.png` + `public.tiff` (via `NSBitmapImageRep`) AND `fileURL` (if `url != nil`) to `NSPasteboardItem`.
  - For `.pdf`: write `com.adobe.pdf` file data (if `url != nil`) + `fileURL` + `public.png` fallback bitmap so apps that only accept images still paste cleanly.
- Update video Quick Export (`performQuickExport`) to call `settings.makeOutputFileURL(kind: .video, fileExtension: format.fileExtension)` and record `LastExportInfo` using `ExportMediaFormat.video(format)`.

- [ ] **Step 2: Update `app/Sources/Rekord/UI/PreviewExportWindow.swift`**

- Update `makeOutputFileURL` calls for animated export and MP4 export to pass `kind: .video`.
- Update `onExportCompleted` (or MP4 export completion) so `LastExportInfo` also reflects MP4 exports cleanly.

- [ ] **Step 3: Update `app/Sources/Rekord/UI/MenuBarController.swift`**

- Generalize `LastExportInfo` to hold `format: ExportMediaFormat` and optional `thumbnail: NSImage?`.
- In `MenuBarPopoverView`:
  - Show two clean primary action buttons side-by-side (or stacked): **Screenshot (`⌘⇧7`)** and **Rekam (`⌘⇧6`)**.
  - Show separate switches: **Quick Export Screenshot (`<Format>`)**, **Quick Export Video (`<Format>`)**, and **Auto-Copy ke Clipboard**.
  - Update **Ekspor Terakhir** card to display `last.format.displayLabel`, optional 36×36 rounded thumbnail when `last.thumbnail != nil`, Copy button (routing to screenshot vs video clipboard copy), and Reveal in Finder button.
  - Update header shortcut pill to show `⌘⇧7 / ⌘⇧6` (or per-button badges).

- [ ] **Step 4: Update `app/Sources/Rekord/UI/SettingsWindow.swift`**

- Add **Pengaturan Default Screenshot** section:
  - Default Format (`PNG / JPG / WebP / AVIF / PDF`)
  - Resolusi Default (`1x / 2x Retina / Custom Width` + stepper)
  - Kualitas Default (`Compact 60% / Balanced 82% / High 92%` + slider `1–100`, capped note for AVIF)
  - Toggle Lossless WebP (when WebP selected)
  - PDF Page Size (`Auto / A4 / Letter`, when PDF selected)
  - Toggle Window Capture Drop-Shadow (`windowCaptureIncludeShadow`)
  - Toggle Suara Shutter Screenshot (`playScreenshotSound`)
- Update **Alur Export & Penyimpanan** section to show both `Quick Export Screenshot` and `Quick Export Video`, shared `Auto-Copy`, and shared folder (`~/Documents/Rekord`).
- Display both Global Hotkeys (`⌘⇧7` Screenshot & `⌘⇧6` Record).

- [ ] **Step 5: Update `scripts/build-app.sh`**

Update `NSScreenCaptureUsageDescription` in `Info.plist` to:
`"Rekord membutuhkan izin Screen Recording untuk menangkap screenshot (PNG, JPG, WebP, AVIF, PDF) dan merekam area layar ke WebP, GIF, atau MP4."`

- [ ] **Step 6: Run full test suite and release bundle build**

Run: `./scripts/build-app.sh`
Expected:
- All `RekordTests` PASS (0 failures).
- `swift build -c release --product Rekord` succeeds with 0 errors.
- `dist/Rekord.app` assembled and codesigned cleanly.

- [ ] **Step 7: Commit**

```bash
git add app/Sources/Rekord/App/AppCoordinator.swift app/Sources/Rekord/UI/MenuBarController.swift app/Sources/Rekord/UI/SettingsWindow.swift app/Sources/Rekord/UI/PreviewExportWindow.swift scripts/build-app.sh
git commit -m "feat(app): wire Milestone 1 screenshot workflow, clipboard, Menu Bar, and Settings"
```

---

## Self-Review Notes (Verified Against Spec)

- **Spec coverage (M1)**: All M1 items covered — Area/Full Screen/Window Transparan+Shadow (`Task 3`), Unified Overlay Pill & Dual Hotkeys (`Task 4`), `~/Documents/Rekord` migration & `Rekord_Video_`/`Rekord_Shot_` naming (`Task 1`), 5-format `ScreenshotExportEngine` (`Task 2`), Multi-Window Studio Preview (`Task 5`), Multi-Representation Clipboard, Quick Export, Shutter Sound, Unified Menu Bar & "Ekspor Terakhir", Settings, and `build-app.sh` (`Task 6`).
- **Type consistency**: `ScreenshotFormat`, `PDFPageSizePreset`, `OutputMediaKind`, `ExportMediaFormat`, `ScreenshotExportOptions`, `ScreenshotExportResult`, `ScreenshotCaptureResult`, `OverlayCaptureMode`, and `GlobalHotkeyAction` signatures match identically across all `Consumes`/`Produces` blocks.
- **Review Focus**: All 5 high-risk failure modes are explicitly pinned by automated tests in Tasks 1 and 2.
