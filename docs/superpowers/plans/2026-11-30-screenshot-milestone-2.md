# Non-Destructive Annotation Editor (Milestone 2) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a full non-destructive 8-tool Annotation Editor (`Select`, `Crop`, `Arrow`, `Rectangle`, `Text`, `Blur/Pixelate`, `Numbered Step`, `Background Padding & Rounded Corners`) with Undo/Redo (`⌘Z` / `⌘⇧Z`) into Rekord macOS's Studio Screenshot Preview Window, seamlessly integrated with all 5 output formats (`PNG`, `JPG`, `WebP`, `AVIF`, `PDF`) and multi-representation clipboard.

**Architecture:** All non-destructive vector data models, Undo/Redo snapshot history, hit-testing (`AnnotationDocument.swift`), and deterministic CoreGraphics + CoreImage compositing (`AnnotationRenderer.swift`) live in `RekordCore` so every rendering, cropping, blur, padding, and Undo/Redo invariant is covered by unit tests in `RekordTests`. Interactive pointer drawing, selection handles, inline text editing, and the top studio toolbar (`AnnotationCanvasView.swift`) live in `Rekord` and wire into `ScreenshotPreviewWindow.swift`.

**Tech Stack:** Swift 5.9, macOS 14.0+, SwiftUI, AppKit, CoreGraphics, CoreImage (`CIPixellate`, `CIGaussianBlur`), CoreText, ImageIO, `RekordCore`, `RekordTests`.

**Spec:** `docs/superpowers/specs/2026-11-30-multi-format-screenshot-design.md` (§5.5 & §7 Milestone 2)

## Global Constraints

- Minimum platform: `.macOS(.v14)` (`app/Package.swift`), Swift tools 5.9, zero external dependencies.
- All annotations are strictly **non-destructive**: `baseImage` is never mutated; users can edit, undo/redo, reset, and re-export across `PNG / JPG / WebP / AVIF / PDF` from the same Studio Preview window.
- Deterministic composite render order (Spec §5.5): (1) Crop `baseImage` → (2) Apply `Blur / Pixelate` regions → (3) Apply `Background Padding` + rounded corners + drop-shadow → (4) Render vector items (`Rectangle`, `Arrow`, `Numbered Step`, `Text`) → (5) Flatten opaque background for JPEG export.
- All new tests live in executable target `RekordTests` (`cd app && swift run RekordTests`), and `./scripts/build-app.sh` must build release `dist/Rekord.app` with 0 errors and 0 warnings.

## Review Focus

1. **Blur/Pixelate edge bleed & genuine irreversibility**: `CIGaussianBlur` / `CIPixellate` near screenshot borders must use `clampedToExtent()` before cropping to the blur region so black/transparent halos never bleed inward, and pixels inside the blurred region must visibly destroy original high-contrast patterns. *(Pinned in Task 2)*
2. **Coordinate-space invariance across Crop, Background Padding, and `1x/2x/Custom` export**: Vector annotations stored in normalized (`0...1`) cropped-image coordinates must map onto the exact same visual coordinates whether `Background Padding` is toggled ON/OFF and across all export scales. *(Pinned in Task 2)*
3. **Undo/Redo branching & state restoration**: Editing `A → B → Undo → C` must discard stale redo history (`B`), handle empty Undo/Redo safely, and restore `items`, `cropRect`, `background`, and `nextStepNumber` atomically. *(Pinned in Task 1)*
4. **Degenerate / out-of-bounds geometry clamping**: Dragging crop handles outside `0...1` or creating tiny accidental shapes must clamp safely (`cropRect` min `0.05 × 0.05` inside `0...1`) and never cause `0 × 0` `CGContext` or `CGImage.cropping(to:)` failure. *(Pinned in Tasks 1 & 2)*
5. **JPEG export with Solid/Gradient vs Transparent Background Padding**: Solid/gradient canvas backgrounds must appear intact in JPEG output, while transparent padding or unpadded transparent Window Captures must flatten cleanly to solid white on JPEG. *(Pinned in Task 2)*

---

## File Structure (Milestone 2)

| File | Action | Responsibility |
| :--- | :--- | :--- |
| `app/Sources/RekordCore/AnnotationDocument.swift` | Create | 8-tool model (`AnnotationTool`, `AnnotationItem`, `AnnotationBackgroundConfig`, `AnnotationColor`), normalized geometry clamping, hit-testing, and snapshot Undo/Redo stack. |
| `app/Sources/RekordCore/AnnotationRenderer.swift` | Create | Deterministic 4-stage CoreGraphics + CoreImage composite renderer (`Crop → Blur/Pixelate → Background Padding + Rounded Corners + Shadow → Vector Items`). |
| `app/Package.swift` | Modify | Link `CoreImage` and `CoreText` explicitly in `RekordCore` and `Rekord`. |
| `app/Sources/Rekord/UI/AnnotationCanvasView.swift` | Create | Top annotation toolbar (8 tools, color/stroke/blur/padding popovers, Undo/Redo/Reset) and interactive drawing/selection/crop/text canvas overlay. |
| `app/Sources/Rekord/UI/ScreenshotPreviewWindow.swift` | Modify | Wire `AnnotationDocument` & `AnnotationRenderer` into preview, 5-format export, clipboard, keyboard shortcuts (`⌘Z`/`⌘⇧Z`/`Delete`), and wrap right Export Inspector in `ScrollView`. |
| `app/Tests/RekordTests/RekordCoreTests.swift` | Modify | Unit & integration tests for Tasks 1 & 2 covering all 5 Review Focus cases. |

---

### Task 1: Non-Destructive `AnnotationDocument` Model & Undo/Redo Stack (`RekordCore`)

**Files:**
- Create: `app/Sources/RekordCore/AnnotationDocument.swift`
- Test: `app/Tests/RekordTests/RekordCoreTests.swift`

**Interfaces:**
- Consumes: `Foundation`, `CoreGraphics`.
- Produces:
  - `public enum AnnotationTool: String, CaseIterable, Identifiable, Sendable` (`.select`, `.crop`, `.arrow`, `.rectangle`, `.text`, `.blur`, `.numberedStep`, `.background`)
  - `public struct AnnotationColor: Equatable, Codable, Sendable` (`red`, `green`, `blue`, `alpha: CGFloat`, plus curated presets `.red`, `.orange`, `.yellow`, `.green`, `.blue`, `.purple`, `.white`, `.black`, `palette: [AnnotationColor]`)
  - `public enum AnnotationStrokeSize: String, CaseIterable, Identifiable, Codable, Sendable` (`.small`, `.medium`, `.large` → normalized/pt multipliers `2.5`, `4.5`, `7.5`)
  - `public enum AnnotationBlurStyle: String, CaseIterable, Identifiable, Codable, Sendable` (`.pixelate`, `.gaussian`)
  - `public enum AnnotationPaddingSize: String, CaseIterable, Identifiable, Codable, Sendable` (`.none`, `.small`, `.medium`, `.large` → `0`, `24`, `48`, `72` logical pt)
  - `public enum AnnotationBackdropPreset: String, CaseIterable, Identifiable, Codable, Sendable` (`.transparent`, `.solidWhite`, `.solidDark`, `.gradientOcean`, `.gradientSunset`, `.gradientViolet`, `.gradientEmerald`)
  - `public struct AnnotationBackgroundConfig: Equatable, Codable, Sendable` (`padding: AnnotationPaddingSize`, `cornerRadius: CGFloat`, `shadowEnabled: Bool`, `backdrop: AnnotationBackdropPreset`, `var isActive: Bool`)
  - `public enum AnnotationItemKind: Equatable, Codable, Sendable`:
    - `.arrow(start: CGPoint, end: CGPoint)` *(normalized `0...1` over cropped image, top-left origin)*
    - `.rectangle(rect: CGRect, cornerRadius: CGFloat, filled: Bool)`
    - `.text(origin: CGPoint, text: String, fontSize: CGFloat, hasPillBackground: Bool)`
    - `.blur(rect: CGRect, style: AnnotationBlurStyle, intensity: CGFloat)`
    - `.numberedStep(center: CGPoint, number: Int)`
  - `public struct AnnotationItem: Identifiable, Equatable, Codable, Sendable` (`id: UUID`, `kind: AnnotationItemKind`, `color: AnnotationColor`, `strokeSize: AnnotationStrokeSize`)
  - `public struct AnnotationDocument: Equatable, Sendable`:
    - `public private(set) var items: [AnnotationItem]`
    - `public private(set) var cropRect: CGRect?` *(nil = full image; otherwise clamped to `0...1` with min `0.05 × 0.05`)*
    - `public private(set) var background: AnnotationBackgroundConfig`
    - `public private(set) var nextStepNumber: Int`
    - `public var canUndo: Bool`, `public var canRedo: Bool`, `public var hasAnnotations: Bool`
    - Mutations (all push undo snapshot & clear redo): `addItem(_:)`, `addNumberedStep(at:color:strokeSize:) -> AnnotationItem`, `updateItem(_:recordUndo: Bool)`, `commitSnapshot(_:)`, `deleteItem(id:)`, `setCropRect(_:)`, `setBackground(_:)`, `resetAll()`, `undo()`, `redo()`
    - `public static func clampNormalizedRect(_ rect: CGRect, minDimension: CGFloat = 0.05) -> CGRect`
    - `public func hitTest(normalizedPoint: CGPoint, imageLogicalSize: CGSize) -> UUID?`

- [ ] **Step 1: Write failing tests in `app/Tests/RekordTests/RekordCoreTests.swift`**

Add tests covering:
1. Undo/Redo branching: add Arrow (`A`) → add Numbered Step (`1`, `nextStepNumber == 2`) → `undo()` (`items.count == 1`, `nextStepNumber == 1`, `canRedo == true`) → add Rectangle (`C`) (`items.count == 2`, `canRedo == false`) → `undo()` twice → empty; extra `undo()` is safe no-op.
2. Crop clamping: `setCropRect(CGRect(x: -0.2, y: 0.99, width: 0.01, height: 0.5))` clamps cleanly inside `(0,0,1,1)` with width/height `>= 0.05`; `resetAll()` clears `items`, `cropRect`, `background`, and resets `nextStepNumber == 1`, and is itself undoable.
3. Hit-testing: `hitTest(normalizedPoint:imageLogicalSize:)` returns topmost item matching Arrow line segment, Rectangle border/fill, Blur rect, Numbered Step circle, and `nil` on empty space.

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd app && swift run RekordTests`
Expected: FAIL (compile error: `AnnotationDocument` not found).

- [ ] **Step 3: Implement `app/Sources/RekordCore/AnnotationDocument.swift`**

Implement all types, normalized coordinate clamping, top-to-bottom hit-testing, and value-snapshot Undo/Redo (capped at 50 snapshots).

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd app && swift run RekordTests`
Expected: PASS (all existing 20 tests + new Task 1 tests pass).

- [ ] **Step 5: Commit**

```bash
git add app/Sources/RekordCore/AnnotationDocument.swift app/Tests/RekordTests/RekordCoreTests.swift
git commit -m "feat(core): add non-destructive AnnotationDocument model with Undo/Redo and hit-testing"
```

---

### Task 2: Deterministic `AnnotationRenderer` (`CoreGraphics` + `CoreImage`) (`RekordCore`)

**Files:**
- Create: `app/Sources/RekordCore/AnnotationRenderer.swift`
- Modify: `app/Package.swift:14-40` (link `CoreImage` and `CoreText`)
- Test: `app/Tests/RekordTests/RekordCoreTests.swift`

**Interfaces:**
- Consumes: `AnnotationDocument`, `AnnotationItem`, `AnnotationBackgroundConfig` (`AnnotationDocument.swift`), `ScreenshotExportEngine` (`ScreenshotExportEngine.swift`).
- Produces:
  - `public struct AnnotationRenderOutput: @unchecked Sendable` (`cgImage: CGImage`, `logicalSize: CGSize`, `pixelSize: CGSize`, `hasAlphaTransparency: Bool`, `imageFrameInCanvas: CGRect` — normalized `0...1` rect where the cropped screenshot sits inside the padded canvas, used by UI canvas mapping!).
  - `public enum AnnotationRenderer`:
    - `public static func computeCanvasLayout(croppedLogicalSize: CGSize, background: AnnotationBackgroundConfig) -> (canvasLogicalSize: CGSize, imageRectInCanvasPoints: CGRect)`
    - `public static func render(baseImage: CGImage, logicalSize: CGSize, displayScaleFactor: CGFloat, document: AnnotationDocument, baseHasAlpha: Bool = false) -> AnnotationRenderOutput`

- [ ] **Step 1: Write failing tests in `app/Tests/RekordTests/RekordCoreTests.swift`**

Add tests covering all remaining Review Focus cases:
1. **Crop + No-op fast path**: Empty `AnnotationDocument` returns `baseImage` dimensions unchanged; `cropRect = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)` on `400 × 200` produces exact `200 × 100` cropped image.
2. **Blur & Pixelate irreversibility + zero edge-bleed**: Build high-contrast alternating black/white vertical stripe fixture (`200 × 100`). Apply `.blur(..., style: .pixelate)` on left half and `.blur(..., style: .gaussian)` touching right border (`x: 0.6...1.0`). Assert blurred interior variance drops dramatically compared to crisp stripes (sensitive pattern obscured) AND edge pixel at `(199, 50)` has `alpha == 255` (no transparent black halo bleed from `clampedToExtent()`).
3. **Background Padding + Vector Coordinate Invariance**: Render a `200 × 100` (`2x` Retina = `400 × 200 px`) screenshot with `Background Padding = .medium` (`48 pt` → canvas `296 × 196 pt` = `592 × 392 px`) + `.gradientOcean` + `.numberedStep(center: (0.5, 0.5), number: 1)` in red. Assert output pixel size is `592 × 392`, corner `(2, 2)` has gradient color (not white/black), and center pixel `(296, 196)` renders the red/white step badge accurately inside the padded image.
4. **End-to-end 5-Format Composite Export**: Export annotated composite with gradient background to `.jpg`, `.png`, and `.pdf` via `ScreenshotExportEngine` — verify valid headers and that JPEG preserves the gradient corner color instead of overwriting it with white.

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd app && swift run RekordTests`
Expected: FAIL (compile error: `AnnotationRenderer` not found).

- [ ] **Step 3: Implement `app/Sources/RekordCore/AnnotationRenderer.swift` and update `app/Package.swift`**

Key deterministic rendering rules:
- **Stage 1 (Crop)**: Convert normalized `cropRect` (top-left origin `0...1`) to integer pixel `CGRect` inside `(baseImage.width, baseImage.height)` and call `baseImage.cropping(to:)`.
- **Stage 2 (Blur / Pixelate)**: If `document.items` contains any `.blur` items, use a reusable `CIContext(options: [.useSoftwareRenderer: false])`. For each blur region, create `CIImage(cgImage:)`, apply `.clampedToExtent()`, run `CIPixellate` (`kCIInputScaleKey` scaled by `displayScaleFactor`) or `CIGaussianBlur` (`kCIInputRadiusKey` scaled by `displayScaleFactor`), crop back to the exact pixel region (remembering CIImage bottom-left Y flip!), and composite onto the working `CGContext`.
- **Stage 3 (Background Padding & Rounded Corners)**:
  - `paddingPt = background.padding.points`; `canvasLogicalSize = (croppedLogicalW + paddingPt * 2, croppedLogicalH + paddingPt * 2)`.
  - Draw `backdrop` (`transparent` clear, solid fill, or linear `CGGradient` diagonal).
  - If `background.shadowEnabled && paddingPt > 0`, draw rounded-rect drop shadow beneath `imageRect`.
  - Clip `imageRect` to `CGPath(roundedRect:cornerWidth:cornerHeight:)` when `cornerRadius > 0`, then draw the cropped/blurred screenshot.
- **Stage 4 (Vector Annotations in Top-Left Normalized Space)**:
  - Map normalized `(nx, ny)` in cropped-image space to `CGContext` bottom-left pixel coordinates via `x = imageRectPx.minX + nx * imageRectPx.width`, `y = imageRectPx.maxY - ny * imageRectPx.height`.
  - Draw `.rectangle` (stroke + optional 18% alpha fill), `.arrow` (line shaft + triangular filled arrowhead proportional to stroke width), `.numberedStep` (filled accent circle with white ring shadow + centered bold CoreText numeral), and `.text` (CoreText `CTLine` with optional rounded dark/accent pill backdrop).

- [ ] **Step 4: Run tests to verify all pass**

Run: `cd app && swift run RekordTests`
Expected: PASS (all existing 20 tests + Task 1 + Task 2 tests pass, 0 warnings).

- [ ] **Step 5: Commit**

```bash
git add app/Sources/RekordCore/AnnotationRenderer.swift app/Package.swift app/Tests/RekordTests/RekordCoreTests.swift
git commit -m "feat(core): implement AnnotationRenderer with CoreImage blur/pixelate and background padding"
```

---

### Task 3: Interactive Annotation Toolbar & Canvas (`Rekord`)

**Files:**
- Create: `app/Sources/Rekord/UI/AnnotationCanvasView.swift`

**Interfaces:**
- Consumes: `AnnotationTool`, `AnnotationDocument`, `AnnotationItem`, `AnnotationColor`, `AnnotationStrokeSize`, `AnnotationBlurStyle`, `AnnotationPaddingSize`, `AnnotationBackdropPreset`, `AnnotationBackgroundConfig`, `AnnotationRenderer` (`RekordCore`).
- Produces:
  - `struct AnnotationToolbarView: View` — compact dark-studio top bar with the 8 tools (`Select`, `Crop`, `Arrow`, `Rect`, `Text`, `Blur`, `Step`, `Bg`), quick color dots, stroke size (`S/M/L`), contextual tool options (Rect Fill toggle, Blur Pixel/Gaussian picker, Background Padding popover), Undo (`⌘Z`), Redo (`⌘⇧Z`), and Reset button.
  - `struct InteractiveAnnotationCanvas: View` — renders the live composited preview image (or uncropped base image + dimmed crop handles while `.crop` tool is active), rubber-band live preview while dragging new `Arrow`/`Rectangle`/`Blur`, selection bounding box & drag/resize handles in `.select` mode, single-click `Numbered Step` placement, and inline `Text` editor popover when creating or double-clicking a text label.

- [ ] **Step 1: Implement `app/Sources/Rekord/UI/AnnotationCanvasView.swift`**

Key UX details:
- All mouse drags translate view coordinates accurately into normalized `0...1` cropped-image coordinates using `GeometryReader` + `AnnotationRenderer.computeCanvasLayout(...)` (so pointer hits align pixel-for-pixel at both `Fit` and custom zoom levels, with or without Background Padding!).
- Dragging a selected item in `.select` records 1 undo snapshot at drag start (`commitSnapshot`) and updates live without spamming the undo stack on every mouse move.
- In `.crop` mode: show full uncropped `baseImage` with dimmed scrim outside the active crop box + 8 corner/edge handles + floating `Apply Crop` / `Reset Crop` pill at the bottom of the canvas.
- When placing `.text`: open an immediate focused inline input field at the clicked location (`Return` commits, `Esc` cancels); double-clicking an existing `.text` item in `.select` re-opens editing.

- [ ] **Step 2: Build target to verify compilation**

Run: `cd app && swift build`
Expected: Build completes with 0 errors and 0 warnings.

- [ ] **Step 3: Commit**

```bash
git add app/Sources/Rekord/UI/AnnotationCanvasView.swift
git commit -m "feat(ui): add interactive 8-tool AnnotationToolbarView and InteractiveAnnotationCanvas"
```

---

### Task 4: Wire Annotation Editor into `ScreenshotPreviewWindow` & Full Build Verification (`Rekord`)

**Files:**
- Modify: `app/Sources/Rekord/UI/ScreenshotPreviewWindow.swift`

**Interfaces:**
- Consumes: `AnnotationDocument`, `AnnotationRenderer`, `AnnotationToolbarView`, `InteractiveAnnotationCanvas`.
- Produces: Complete Studio Screenshot Preview & Non-Destructive Annotation Editor wired to all 5 export formats, Re-Export, multi-representation clipboard, `LastExportInfo` thumbnails, and `⌘Z` / `⌘⇧Z` / `Delete` keyboard shortcuts.

- [ ] **Step 1: Update `app/Sources/Rekord/UI/ScreenshotPreviewWindow.swift`**

- Add `@Published var annotationDocument = AnnotationDocument()`, `@Published var activeTool: AnnotationTool = .select`, `@Published var selectedItemID: UUID?`, `@Published var activeColor: AnnotationColor = .red`, `@Published var activeStrokeSize: AnnotationStrokeSize = .medium`, `@Published var activeRectFilled: Bool = false`, `@Published var activeBlurStyle: AnnotationBlurStyle = .pixelate`, and cached `@Published private(set) var renderedOutput: AnnotationRenderOutput` recomputed whenever `annotationDocument` changes.
- Update `resolvedOutputDimensionsText`, `exceedsWebPLimit`, and `currentExportOptions` to derive from `renderedOutput.cgImage` and `renderedOutput.logicalSize` (so cropping or adding Background Padding immediately updates output dimensions!).
- Update `exportScreenshot(copyToClipboard:)` to pass `renderedOutput.cgImage` and `renderedOutput.logicalSize` to `exportEngine.export(...)` and `onCopyToClipboard(...)` (and `onExportCompleted(...)` so Menu Bar thumbnail reflects annotations!).
- Embed `AnnotationToolbarView` across the top of the left studio column and replace the static `Image` with `InteractiveAnnotationCanvas`.
- Wrap the right Export Inspector body inside a `ScrollView` (fixing the M1 deferred minor so controls never clip at minimum window height).
- Add keyboard handling on the `NSWindow` (or custom `KeyablePreviewWindow` subclass / `NSEvent` local monitor scoped to key window) for `⌘Z` (Undo), `⌘⇧Z` (Redo), `Delete`/`Backspace` (delete selected annotation when not editing text), and `Esc` (deselect / return to Select).
- Increase default window content size to `1040 × 690` (`minSize: 840 × 580`).

- [ ] **Step 2: Run full test suite & release build verification**

Run: `./scripts/build-app.sh`
Expected:
- All `RekordTests` PASS (0 failures, 0 warnings).
- Release `Rekord` builds cleanly and `dist/Rekord.app` assembles & codesigns cleanly.

- [ ] **Step 3: Commit**

```bash
git add app/Sources/Rekord/UI/ScreenshotPreviewWindow.swift
git commit -m "feat(ui): integrate non-destructive Annotation Editor into Studio ScreenshotPreviewWindow"
```

---

## Self-Review Notes (Verified Against Spec)

- **Spec coverage (M2)**: All 8 tools (`Select`, `Crop`, `Arrow`, `Rectangle/Rounded Rect`, `Text`, `Blur/Pixelate`, `Numbered Step`, `Background Padding & Rounded Corners`), Undo/Redo (`⌘Z`/`⌘⇧Z`), Reset, deterministic 4-stage render pipeline, and integration with all 5 formats (`PNG/JPG/WebP/AVIF/PDF`) + clipboard are mapped cleanly across Tasks 1–4.
- **Type consistency**: All `RekordCore` types (`AnnotationTool`, `AnnotationDocument`, `AnnotationItem`, `AnnotationRenderer`, `AnnotationRenderOutput`) match identically across `Consumes` and `Produces`.
- **Review Focus**: All 5 high-risk failure modes are explicitly pinned by automated tests in Tasks 1 and 2.
