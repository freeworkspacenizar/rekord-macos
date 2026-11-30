# Desain Fitur Multi-Format Screenshot, Editor Anotasi, & Scrolling Capture — Rekord macOS

- **Tanggal:** 2026-11-30
- **Proyek:** Rekord macOS (`Swift 5.9` / `SwiftUI` + `AppKit` + `ScreenCaptureKit`, target minimum `macOS 14.0`)
- **Status:** Disetujui

---

## 1. Tujuan & Latar Belakang (Intent & Why)

Rekord macOS saat ini adalah aplikasi menu-bar native untuk merekam area layar dengan frame dinamis dan mengekspornya ke **Animated WebP**, **GIF 2-pass**, atau **MP4**. Pengguna ingin memperluas Rekord menjadi alat tangkap layar (*screen capture*) yang utuh dengan menambahkan fitur **Screenshot multi-format** (`JPEG/JPG`, `PNG`, `WebP`, `AVIF`, dan `PDF`), dilengkapi **Window Capture transparan dengan drop-shadow**, **Editor Anotasi non-destructive**, dan **Scrolling Screenshot**, tanpa mengorbankan prinsip inti Rekord: **ringan, 100% native/mandiri, tanpa dependensi eksternal baru**.

---

## 2. Goals, Non-Goals, & Anti-Goals

### Goals
1. Mendukung ekspor screenshot ke **5 format output**: **PNG** *(default)*, **JPEG (`.jpg`)**, **WebP**, **AVIF**, dan **PDF** (`Auto / A4 / Letter`).
2. Menyatukan alur **Screenshot**, **Scrolling Screenshot**, dan **Record** di dalam satu *Unified Selection Overlay* yang ringkas dengan 2 hotkey global (`⌘⇧6` Record, `⌘⇧7` Screenshot).
3. Mendukung 4 mode target tangkapan screenshot: **Area Bebas**, **Full Screen**, **Window Capture transparan + drop-shadow macOS**, dan **Scrolling Screenshot** (Manual Live-Stitch).
4. Menyediakan dua alur pasca-tangkap: **Quick Export Screenshot** (instan + auto-copy) dan **Studio Preview & Annotation Editor** (8 alat anotasi vector non-destructive + Undo/Redo + multi-format Re-Export).
5. Menjaga kompatibilitas paste (`⌘V`) di semua aplikasi macOS melalui **multi-representation clipboard** dan menyatukan penyimpanan ke **`~/Documents/Rekord`**.

### Non-Goals
- *Auto-scroll sintetis* berbasis event `CGEvent` (bergantung izin Accessibility & rentan macet pada halaman *infinite scroll*).
- Tombol *Capture Frame* di dalam jendela Video Preview & Export yang sudah ada.
- OCR / ekstraksi teks otomatis, cloud upload/sharing link, atau floating thumbnail corner ala macOS default.
- Dukungan true-lossless AVIF (membutuhkan penambahan binary encoder `libaom`/`libsvtav1` di luar bundel saat ini).

### Anti-Goals (Kegagalan Meski Secara Teknis Berjalan)
- Menambah dependensi eksternal (CocoaPods/SPM eksternal) atau membengkakkan ukuran `.app` dengan binary encoder baru.
- Membuat floating control pill terlalu lebar hingga terpotong di layar laptop 13".
- Hasil `⌘V` gagal ditempel sebagai gambar di Slack/WhatsApp/Notion saat user mengekspor ke AVIF atau WebP.
- Sticky header/footer website terduplikasi berulang pada hasil Scrolling Screenshot, atau aplikasi hang/OOM saat menangkap halaman sangat panjang.
- Merusak alur rekaman video (WebP/GIF/MP4) yang sudah stabil atau menimpa folder custom yang sebelumnya dipilih user.

---

## 3. Batasan & Fakta Teknis Terverifikasi

Fakta yang telah diverifikasi langsung pada codebase (`app/Package.swift`, `vendor/ffmpeg/ffmpeg`) dan lingkungan macOS target:

1. **Minimum macOS 14.0 (`Package.swift`)**: `SCScreenshotManager.captureImage(contentFilter:configuration:)` dari `ScreenCaptureKit` tersedia secara native.
2. **Native Apple `ImageIO` (`CGImageDestination`)**:
   - Mendukung encoding **`public.png`**, **`public.jpeg`**, dan **`public.avif`** (termasuk kanal alpha transparan).
   - **Batasan terverifikasi pada `public.avif`**: Encoding berhasil pada rentang `kCGImageDestinationLossyCompressionQuality` `0.01 ... 0.99`, tetapi **gagal (`false`) pada `1.0`**. Karena itu AVIF dibatasi pada slider lossy `1–99%` (*near-lossless* maks. `99%`).
   - `ImageIO` **tidak** memiliki encoder untuk WebP (`org.webmproject.webp` hanya decode).
3. **Bundled FFmpeg (`vendor/ffmpeg/ffmpeg`, arm64 LGPL)**:
   - Sudah memiliki encoder statis **`libwebp`** (statis) selain `libwebp_anim` dan `png`.
   - Spesifikasi format WebP memiliki **batas keras dimensi `16.383 × 16.383 px`**.
4. **Native `CoreGraphics` (`CGPDFContext`)**:
   - Mendukung pembuatan PDF satu halaman (`Auto Fit-to-Image`) maupun multi-halaman (`A4` / `Letter`) secara langsung tanpa library eksternal.
5. **Test Runner (`app/Tests/RekordTests/RekordCoreTests.swift`)**:
   - Menggunakan executable target `@main struct RekordTestRunner` yang dijalankan via `swift run RekordTests` (dan dipanggil otomatis oleh `scripts/build-app.sh`).

---

## 4. Pendekatan yang Dipertimbangkan & Keputusan (Approaches)

### 4.1 Pipeline Encoding 5 Format
- **Alternatif A — Semua via FFmpeg**: Membutuhkan rebuild `vendor/ffmpeg/ffmpeg` dengan `libaom`/`mjpeg` + tool eksternal untuk PDF; memperbesar binary & kompleksitas lisensi.
- **Alternatif B — Tambah Library Swift/C (`libwebp`, `libavif`, `PDFKit`)**: Menambah dependensi eksternal, bertentangan dengan prinsip 100% standalone.
- **Alternatif C — Hybrid Native `ImageIO`/`CoreGraphics` + Bundled FFmpeg `libwebp` *(Dipilih)***:
  - `PNG`, `JPG`, `AVIF` → Native `ImageIO` (cepat, mendukung color profile Display P3/sRGB, nol binary baru).
  - `PDF` → Native `CoreGraphics` (`CGPDFContext`).
  - `WebP` → Bundled `vendor/ffmpeg/ffmpeg` (`-c:v libwebp`, mendukung lossy & `-lossless 1`).
  - **Alasan**: Nol dependensi baru, ukuran `.app` tetap minimal, seluruh 5 format terverifikasi bekerja native di macOS 14+.

### 4.2 Entry Point & Tata Letak Overlay
- **Alternatif A — Mode Terpisah Total (Crosshair ala `⌘⇧4`)**: Membuang keunggulan frame resizable + Snap to Window milik Rekord dan menduplikasi logika overlay.
- **Alternatif B — Semua Tombol Aksi Sekaligus di 1 Pill**: Pill membengkak ~850–900 px, terlalu lebar untuk layar 13".
- **Alternatif C — Unified Overlay dengan Mode Switcher `[ Screenshot | Scroll | Record ]` *(Dipilih)***:
  - 1 baris pill tetap ringkas (~560–640 px), kontrol tengah kontekstual mengikuti mode aktif, 1 tombol aksi utama di kanan, dan `Return`/`Space` selalu jelas mengeksekusi mode aktif.

### 4.3 Mekanisme Scrolling Screenshot
- **Alternatif A — Auto-Scroll Sintetis (`CGEvent`)**: Wajib izin Accessibility; sering gagal pada *infinite scroll*, container scroll bersarang, atau kecepatan momentum tidak konsisten.
- **Alternatif B — Manual Scroll Live-Stitch *(Dipilih)***:
  - Overlay menjadi *click-through*; user scroll sendiri dengan trackpad/mouse sampai klik **Done** (`⌘⇧7`).
  - **Alasan**: Tidak membutuhkan izin Accessibility, stabil di semua aplikasi macOS (Safari, Chrome, Electron, Slack, Xcode, PDF, Terminal), dan user memegang kendali penuh kapan berhenti.

### 4.4 Penyimpanan Output
- **Alternatif A — Folder Terpisah (`~/Pictures/Rekord` vs `~/Movies/Rekord`)**: User harus mencari file di dua folder berbeda.
- **Alternatif B — Satu Folder Bersama `~/Documents/Rekord` *(Dipilih)***:
  - Semua output terkumpul rapi di satu folder dengan pembedaan prefix nama file yang jelas (`Rekord_Video_...` vs `Rekord_Shot_...`).

---

## 5. Spesifikasi Desain Detail

### 5.1 Entry Point, Global Hotkeys, & State Machine

#### Global Hotkeys (`GlobalHotkeyManager.swift`)
Perluas `GlobalHotkeyManager` untuk mendaftarkan 2 Carbon hotkey dengan `EventHotKeyID` berbeda:
- **ID 1 — `⌘⇧6` (`kVK_ANSI_6`)**: Aksi **Record**
  - `.idle` / `.previewing` → buka overlay pada mode `.record`.
  - `.selecting` → mulai perekaman.
  - `.countdown` → batal.
  - `.recording` / `.paused` → hentikan rekaman.
- **ID 2 — `⌘⇧7` (`kVK_ANSI_7`)**: Aksi **Screenshot**
  - `.idle` / `.previewing` → buka overlay pada mode `.screenshot`.
  - `.selecting` → langsung eksekusi mode screenshot/scroll aktif (jika mode `.record`, ubah fokus ke `.screenshot` lalu jepret).
  - `.countdown` → batal.
  - `.scrollingCapture` → selesaikan & jahit hasil scrolling screenshot.

#### Session State (`AppSessionState` di `AppCoordinator.swift`)
Perluas enum state menjadi:
- `.idle`
- `.selecting(OverlayCaptureMode)` — di mana `OverlayCaptureMode` = `.screenshot | .scroll | .record`
- `.countdown(Int, target: OverlayCaptureMode)` — mendukung countdown `Off / 3s` untuk Screenshot, Scroll, maupun Record
- `.recording` / `.paused` / `.stopping`
- `.scrollingCapture(pixelHeight: Int, frameCount: Int, limitReached: Bool)`
- `.previewing` *(khusus Video Preview single-window eksisting; jendela Studio Screenshot bersifat multi-window independen dan tidak mengunci `AppSessionState`)*
- `.quickExporting(Double)`

> **Siklus Multi-Window Screenshot**: Setelah jendela Studio Screenshot dibuka, `AppSessionState` langsung kembali ke `.idle` sehingga user bisa memicu `⌘⇧7` / `⌘⇧6` kapan saja untuk mengambil tangkapan berikutnya tanpa menutup atau membuang anotasi di jendela sebelumnya. `AppCoordinator` mengelola registry jendela screenshot terbuka (`[UUID: ScreenshotPreviewWindowController]`) dan secara otomatis membersihkan entry saat masing-masing jendela ditutup.

---

### 5.2 Unified Overlay & Target Tangkapan (`SelectionOverlayController.swift`)

#### Floating Control Pill 1 Baris
- **Kiri**: Segmented Mode Switcher **`[ Screenshot | Scroll | Record ]`**.
- **Tengah (Kontekstual)**:
  - Preset rasio: `Free`, `16:9`, `4:3`, `1:1` (tampil di `Screenshot` & `Record`; di `Scroll` tetap tersedia atau `Free` + `Snap`).
  - Tombol cepat **`Full`** (1 klik mengatur `selectionRect` ke seluruh layar aktif & melepas ikatan `selectedWindowID`).
  - Menu **`Snap`** (`WindowSnapper`): saat user memilih jendela, `selectionRect` men-snap ke jendela tersebut **dan** `selectedWindowID` disimpan.
  - Toggle **`Shadow`** *(muncul khusus saat mode `.screenshot` + `selectedWindowID != nil`, default **ON**)*: mengontrol apakah Window Capture menyertakan drop-shadow macOS. Begitu user menyeret handle resize/move secara manual, `selectedWindowID` di-reset ke `nil` (kembali ke Area Capture).
  - Toggle bersama: **`Countdown (Off / 3s)`** dan **`Show Cursor`**.
  - Toggle khusus `Record`: **`Click Highlight`**.
- **Kanan**: 1 tombol aksi utama (`Capture` biru/putih untuk Screenshot, `Start Scroll` untuk Scroll, `Record` merah untuk Record) + tombol batal `✕` (`Esc`).
- **Keyboard**: `Return` / `Space` menjalankan aksi utama mode aktif; `Esc` membatalkan.

#### Engine Tangkap Statis (`ScreenshotCaptureEngine.swift`)
Menggunakan `ScreenCaptureKit` (`SCScreenshotManager.captureImage`):
1. **Area / Full Screen Capture**:
   - `SCContentFilter(display: scDisplay, excludingWindows: excludedOverlayWindows)`
   - `config.sourceRect = CaptureGeometry.screenCaptureSourceRect(...)`
   - `config.width`, `config.height` pada resolusi piksel native (`logicalSize * scaleFactor`)
   - `config.showsCursor = settings.showCursor`
   - `config.capturesAudio = false`
2. **Window Capture Transparan + Drop-Shadow** (saat `selectedWindowID != nil` & mode `.screenshot`):
   - Cari `SCWindow` berdasarkan `selectedWindowID`.
   - `SCContentFilter(desktopIndependentWindow: scWindow)`
   - `config.ignoreShadowsSingleWindow = !includeShadow`
   - `config.shouldBeOpaque = false` (mempertahankan sudut membulat & alpha transparan)
   - `config.showsCursor = settings.showCursor`
   - `config.width` / `config.height` mengikuti `scWindow.frame.size * scaleFactor` (atau biarkan sistem menyesuaikan frame shadow penuh via `contentRect` / `scalesToFit = false` agar drop-shadow tidak terpotong).
   - *Fallback*: jika jendela sudah tertutup saat tombol ditekan, fallback bersih ke Area Capture pada `selectionRect`.

Hasil tangkapan dibungkus dalam struct `ScreenshotCaptureResult`:
- `cgImage: CGImage` (resolusi native penuh, mis. 2x Retina)
- `logicalSize: CGSize`
- `pixelSize: CGSize`
- `displayScaleFactor: CGFloat`
- `hasAlphaTransparency: Bool`
- `sourceKind: ScreenshotSourceKind` (`.area | .fullScreen | .window(withShadow: Bool) | .scrolling`)

---

### 5.3 Engine Export 5 Format (`RekordCore/ScreenshotExportEngine.swift`)

#### Model Format & Opsi
```swift
public enum ScreenshotFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case png = "PNG"
    case jpg = "JPG"
    case webp = "WebP"
    case avif = "AVIF"
    case pdf = "PDF"
}

public enum PDFPageSizePreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case autoFit = "Auto"     // 1 halaman persis dimensi gambar (72pt logical)
    case a4 = "A4"            // 595.28 × 841.89 pt, margin standar, auto multi-page
    case letter = "Letter"    // 612 × 792 pt, margin standar, auto multi-page
}
```

#### Aturan per Format
| Format | Ekstensi | Kontrol UI di Inspector | Detail Implementasi |
| :--- | :--- | :--- | :--- |
| **PNG** | `.png` | Resolusi (`1x / 2x / Custom`) | `CGImageDestination` (`public.png`), lossless, alpha utuh. |
| **JPG** | `.jpg` | Resolusi + Preset (`Compact 60 / Balanced 82 / High 92`) + Slider `1–100` | Ratakan alpha transparan ke latar solid putih (atau warna canvas background jika aktif di editor), lalu `CGImageDestination` (`public.jpeg`, quality `Double(q)/100.0`). |
| **WebP** | `.webp` | Resolusi + Preset + Slider `1–100` + Toggle **Lossless** | Tulis input sementara PNG (atau raw pipe) → jalankan bundled `vendor/ffmpeg/ffmpeg` dengan `-c:v libwebp` (`-lossless 1` jika lossless, atau `-lossless 0 -q:v <1..100>`). **Guard dimensi**: jika `width > 16383 || height > 16383`, *downscale* proporsional ke maks `16383 px` dan kembalikan metadata peringatan untuk ditampilkan di UI. |
| **AVIF** | `.avif` | Resolusi + Preset + Slider `1–99` *(tanpa toggle lossless)* | `CGImageDestination` (`public.avif`), quality `min(0.99, max(0.01, Double(q)/100.0))`, alpha utuh. |
| **PDF** | `.pdf` | Resolusi (`1x / 2x / Custom`) + **Page Size (`Auto / A4 / Letter`)** | Render komposit gambar + anotasi beresolusi target ke `CGPDFContext`. Untuk **`Auto`**: 1 halaman berukuran persis `logicalSize` dengan gambar resolusi tinggi tergambar penuh tanpa margin. Untuk **`A4` / `Letter`**: margin 36 pt (0.5 inch), gambar diskalakan fit-to-width; jika tinggi melebihi 1 area cetak halaman, otomatis dipecah (*slice*) menjadi beberapa halaman berurutan tanpa memotong secara acak. |

#### Resolusi Output (`ExportScaleMode`)
- Memakai ulang `ExportScaleMode` (`.logical1x`, `.native2x`, `.custom`), dengan **default Screenshot = `.native2x`** (berbeda dari default video `.logical1x`).
- Khusus screenshot statis, dimensi **tidak perlu** dipaksa genap (berbeda dengan H.264 video), cukup `>= 1 px` dan tidak melebihi ukuran wajar saat custom width.

---

### 5.4 Multi-Representation Clipboard (`AppCoordinator.swift`)

Agar paste (`⌘V`) selalu berhasil di aplikasi chat/dokumen (Slack, WhatsApp, Notion, Mail, Figma) sekaligus di Finder:
- **Untuk `PNG`, `JPG`, `WebP`, `AVIF`**:
  - Tulis `NSPasteboardItem` yang memuat:
    1. Data **PNG** (`public.png`) &/atau **TIFF** (`public.tiff`) hasil render gambar — sehingga app chat/dokumen langsung menempel gambarnya.
    2. **`fileURL`** menuju file hasil ekspor (`.avif`, `.webp`, `.jpg`, `.png`) jika sudah disimpan — sehingga paste di Finder / drag-upload memakai file asli berformat target.
- **Untuk `PDF`**:
  - Tulis `NSPasteboardItem` yang memuat:
    1. Data **`com.adobe.pdf`** dari file PDF.
    2. **`fileURL`** menuju file `.pdf`.
    3. Fallback bitmap `public.png` (halaman pertama) agar app yang tidak menerima PDF tetap bisa menempel gambar.

---

### 5.5 Studio Screenshot Preview & Non-Destructive Annotation Editor

Dibuka saat **Quick Export Screenshot = OFF** *(default awal)* menggunakan `ScreenshotPreviewWindowController` (gaya dark studio konsisten dengan `PreviewExportWindow.swift`). Setiap tangkapan membuka **jendela multi-window independen** (memiliki `NSWindow`, `AnnotationDocument`, dan state ekspor sendiri, serta di-cascade posisinya bila beberapa jendela terbuka bersamaan). Saat user memulai tangkapan baru, jendela screenshot yang sedang terbuka dapat diminimize/dilewati secara aman sesuai kebutuhan; window ID overlay tetap ter-eksklusi dari `SCContentFilter`.

#### Layout Jendela
- **Atas (Toolbar Editor Anotasi)**: Pemilih 8 alat, pemilih warna (palet cepat + custom), ketebalan stroke (`S / M / L`), tombol **Undo (`⌘Z`)**, **Redo (`⌘⇧Z`)**, dan **Reset Anotasi**.
- **Kiri (Interactive Canvas Preview)**:
  - Zoom (`Fit / 100% / + / -`, pinch/scroll zoom) & pan saat diperbesar.
  - Latar **checkerboard** halus di belakang area transparan.
  - Badge dimensi output & info skala.
- **Kanan (Export Inspector — 290 px)**:
  - Pemilih 5 format (`PNG | JPG | WebP | AVIF | PDF`).
  - Kontrol dinamis sesuai format (Resolusi `1x/2x/Custom`, Preset & Slider Kualitas, Lossless untuk WebP, Page Size untuk PDF).
  - Estimasi / ukuran file hasil export + peringatan jika WebP melakukan *downscale* (> 16.383 px).
  - Aksi: **Export & Save**, **Copy**, **Reveal in Finder**, **Copy Lagi**, dan kemampuan **Re-Export** ke format lain berulang kali tanpa menutup jendela (seluruh anotasi tetap utuh!).

#### Model Non-Destructive (`RekordCore/AnnotationDocument.swift`)
Seluruh anotasi disimpan sebagai dokumen vector terpisah dari `baseImage` asli:
1. **`Select`**: Klik untuk pilih, geser posisi, ubah titik ujung/handle bounding box, tekan `Delete`/`Backspace` untuk hapus.
2. **`Crop`**: Non-destructive normalized crop rect di atas gambar asli (bisa diubah ulang atau di-reset kapan saja).
3. **`Arrow`**: Garis vektor dari titik awal ke ujung dengan kepala panah proporsional.
4. **`Rectangle / Rounded Rect`**: Persegi/rounded rect dengan opsi stroke atau translucent fill.
5. **`Text`**: Label teks inline editable dengan latar pill kontras (opsional) dan ukuran font.
6. **`Blur / Pixelate`**: Region sensor yang menerapkan `CIPixellate` / `CIGaussianBlur` (CoreImage) saat komposit dirender pada area di bawahnya (tidak bisa dibalik pada output final!).
7. **`Numbered Step`**: Lencana lingkaran bernomor otomatis (`1`, `2`, `3`, …) dengan counter inkremental dan warna aksen.
8. **`Background Padding & Rounded Corners`**: Pengaturan level kanvas — padding (`0 / S / M / L`), sudut membulat pada screenshot, drop-shadow, dan pilihan latar (Transparan, Solid White/Dark, atau preset Gradient).

#### Pipeline Komposit Render (`AnnotationRenderer.swift`)
Urutan render deterministik (dipakai bersama oleh Preview, 5-Format Export, dan Clipboard):
1. Potong `baseImage` sesuai `cropRect` (jika aktif).
2. Terapkan semua layer **`Blur / Pixelate`** pada gambar terpotong.
3. Gambar layer **`Background Padding`** + rounded mask + drop-shadow (jika aktif).
4. Render semua objek vector (`Rectangle`, `Arrow`, `Numbered Step`, `Text`) di atas koordinat gambar pada resolusi target (`1x / 2x / Custom`).
5. Untuk ekspor **JPEG**, pastikan latar akhir opaque (putih jika background canvas transparan).

---

### 5.6 Scrolling Screenshot Engine (`ScrollCaptureEngine.swift` & `RekordCore/ImageStitcher.swift`)

#### Alur UX
1. Di overlay mode **`Scroll`**, user memilih area seleksi atau *Snap* ke jendela aplikasi yang ingin di-scroll, lalu klik **Start Scroll** (atau `Return`).
2. Overlay berubah menjadi *click-through* (bingkai pembatas tetap terlihat, tidak ikut terekam karena excluded di `SCContentFilter`).
3. Floating pill berubah ke kontrol Scrolling Capture: indikator animasi, **tinggi piksel live** (mis. `1280 × 4.820 px` + bar progres menuju batas aman `25.000 px`), tombol **Done** (`⌘⇧7`), dan **Cancel** (`Esc`).
4. User men-scroll halaman secara alami ke bawah.
5. Jika total tinggi mencapai batas aman **`25.000 px`**, penambahan frame berhenti otomatis (*freeze*), sampling `SCStream` dijeda, dan pill menampilkan badge **"Batas 25.000 px tercapai"** — user tetap mengonfirmasi lewat **Done** (`⌘⇧7`) atau **Cancel** (`Esc`) agar Quick Export tidak berjalan mendadak di tengah scroll.
6. Ketika user klik **Done** (`⌘⇧7`), hasil jahitan diteruskan ke alur Quick Export atau Studio Preview & Editor.

#### Algoritma Stitch (`RekordCore/ImageStitcher.swift`)
- **Capture stream**: Mengambil frame periodik dari `SCStream` (~6–10 fps) pada `sourceRect` yang dipilih; melewati frame identik (tidak ada scroll).
- **Sticky Header/Footer Detection & Band Matching**:
  - Bandingkan dua frame berurutan (`prev`, `curr`) untuk mendeteksi baris atas & bawah yang persis statis (sticky header/footer).
  - Gunakan **band konten tengah** (di antara batas sticky atas & bawah, mis. 20%–80% tinggi frame) dengan *normalized cross-correlation / SAD (Sum of Absolute Differences)* pada versi grayscale ter-downsample untuk menemukan pergeseran vertikal `dy > 0` yang paling akurat.
  - Saat menggabungkan: pertahankan bagian atas (header) hanya dari frame pertama, jahit potongan baru setinggi `dy` di zona scroll, dan tempel bagian bawah (footer) dari frame terakhir saat sesi selesai.
- **Guard Memori & Dimensi**:
  - *(Keputusan builder)* Hentikan penambahan otomatis (*freeze*) saat total tinggi mencapai **`25.000 px`** dan tampilkan badge batas tercapai di pill hingga user klik **Done** atau **Cancel**.
  - Saat user mengekspor hasil > `16.383 px` ke **WebP**, `ScreenshotExportEngine` otomatis men-downscale proporsional ke `maxDimension = 16383` dan menampilkan peringatan non-blocking di inspector (*"WebP dibatasi maks. 16.383 px — gambar diskalakan otomatis. Gunakan PNG/PDF untuk resolusi penuh."*).

---

### 5.7 Penyimpanan, Penamaan, Menu Bar, & Settings

#### Folder Output & Migrasi (`AppSettings.swift`)
- **Default baru `outputDirectoryPath`**: `~/Documents/Rekord` (via `FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)`).
- **Migrasi otomatis sekali jalan**: Saat inisialisasi `AppSettings`, jika `defaults.string(forKey: "outputDirectoryPath")` persis sama dengan default lama (`~/Movies/Rekord`) dan flag migrasi belum berjalan, migrasikan otomatis ke `~/Documents/Rekord`. Jika user sebelumnya memilih folder custom, pertahankan path custom tersebut.
- **Penamaan File** (`makeOutputFileURL(kind: OutputMediaKind, fileExtension:date:)`):
  - Video (`.video`): **`Rekord_Video_yyyy-MM-dd_HH-mm-ss.<ext>`**
  - Screenshot (`.screenshot`): **`Rekord_Shot_yyyy-MM-dd_HH-mm-ss.<ext>`**
  - Tetap mempertahankan deteksi tabrakan suffix `_2`, `_3`, dst.

#### Properti Baru di `AppSettings`
- `quickExportScreenshotEnabled: Bool` *(default `false`)* — terpisah dari `quickExportEnabled` (Video).
- `defaultScreenshotFormat: ScreenshotFormat` *(default `.png`)*.
- `defaultScreenshotScaleMode: ExportScaleMode` *(default `.native2x`)*.
- `defaultScreenshotCustomWidth: Int` *(default `1440`)*.
- `defaultScreenshotQuality: Int` *(default `82`, rentang `1...100`)*.
- `defaultScreenshotLosslessWebP: Bool` *(default `false`)*.
- `defaultPDFPageSize: PDFPageSizePreset` *(default `.autoFit`)*.
- `windowCaptureIncludeShadow: Bool` *(default `true`)*.
- `playScreenshotSound: Bool` *(default `true`)*.

#### Menu Bar Popover (`MenuBarController.swift`) & Settings (`SettingsWindow.swift`)
- **Menu Bar**:
  - Dua tombol aksi utama: **Screenshot (`⌘⇧7`)** dan **Rekam Layar (`⌘⇧6`)**.
  - Quick toggles: **Quick Export Screenshot**, **Quick Export Video**, dan **Auto-Copy ke Clipboard**.
  - Kartu **"Ekspor Terakhir"** terpadu (`LastExportInfo` diperluas agar mendukung `ExportMediaFormat` untuk Video WebP/GIF/MP4 maupun Screenshot PNG/JPG/WebP/AVIF/PDF, plus thumbnail mini untuk gambar).
- **Settings Window**:
  - Seksi terpisah & rapi untuk **Pengaturan Default Screenshot** (Format 5 opsi, Resolusi, Kualitas, PDF Page Size, Window Shadow, Suara Shutter) dan **Pengaturan Default Video** (tetap utuh).
  - Tampilkan kedua Global Hotkey (`⌘⇧6` & `⌘⇧7`).
- **Build Script (`scripts/build-app.sh`)**:
  - Perbarui `NSScreenCaptureUsageDescription` di `Info.plist` agar juga menyebutkan tangkapan layar (screenshot & scrolling capture).

---

## 6. Peta Struktur File & Modul

### Modul `RekordCore` (`app/Sources/RekordCore/`)
| File | Status | Tanggung Jawab |
| :--- | :--- | :--- |
| [AppSettings.swift](file:///Users/nizaraf/Documents/Project%20Individu/Rekord%20Macos/app/Sources/RekordCore/AppSettings.swift) | Modifikasi | Default `~/Documents/Rekord` + migrasi, prefix `Rekord_Video_` / `Rekord_Shot_`, settings screenshot. |
| `ScreenshotExportEngine.swift` | **Baru (M1)** | `ScreenshotFormat`, `PDFPageSizePreset`, `ScreenshotExportOptions`, encoder 5 format (ImageIO PNG/JPG/AVIF, `CGPDFContext` PDF Auto/A4/Letter, FFmpeg `libwebp` + guard 16.383 px). |
| `AnnotationDocument.swift` | **Baru (M2)** | Model non-destructive 8 alat, Undo/Redo stack, `AnnotationRenderer` (CoreGraphics + CoreImage Blur/Pixelate). |
| `ImageStitcher.swift` | **Baru (M3)** | Deteksi sticky header/footer, pencocokan band vertikal (`dy`), penggabungan strip incremental, batas 25.000 px. |

### Modul `Rekord` (`app/Sources/Rekord/`)
| File | Status | Tanggung Jawab |
| :--- | :--- | :--- |
| [AppCoordinator.swift](file:///Users/nizaraf/Documents/Project%20Individu/Rekord%20Macos/app/Sources/Rekord/App/AppCoordinator.swift) | Modifikasi | State machine 3 mode, koordinasi screenshot/scroll/video, Quick Export Screenshot, multi-representation clipboard, suara shutter & notifikasi. |
| [GlobalHotkeyManager.swift](file:///Users/nizaraf/Documents/Project%20Individu/Rekord%20Macos/app/Sources/Rekord/System/GlobalHotkeyManager.swift) | Modifikasi | Registrasi dual Carbon hotkey (`⌘⇧6` Record & `⌘⇧7` Screenshot). |
| [SelectionOverlayController.swift](file:///Users/nizaraf/Documents/Project%20Individu/Rekord%20Macos/app/Sources/Rekord/Overlay/SelectionOverlayController.swift) | Modifikasi | Mode switcher `[ Screenshot \| Scroll \| Record ]`, tombol `Full`, ikatan `selectedWindowID` + toggle `Shadow`, pill live-height untuk Scrolling Capture. |
| `ScreenshotCaptureEngine.swift` | **Baru (M1)** | Wrapper `SCScreenshotManager` untuk Area, Full Screen, dan Window Transparan + Drop-Shadow. |
| `ScreenshotPreviewWindow.swift` | **Baru (M1, diperluas M2)** | Studio Screenshot Preview, Export Inspector 5 format, Re-Export (M1) + Interactive Annotation Canvas & Toolbar 8 alat (M2). |
| `ScrollCaptureEngine.swift` | **Baru (M3)** | `SCStream` frame sampler untuk Manual Scroll Live-Stitch yang mengalirkan frame ke `ImageStitcher`. |
| [MenuBarController.swift](file:///Users/nizaraf/Documents/Project%20Individu/Rekord%20Macos/app/Sources/Rekord/UI/MenuBarController.swift) | Modifikasi | Tombol Screenshot & Record, toggle Quick Export terpisah, kartu "Ekspor Terakhir" terpadu + thumbnail. |
| [SettingsWindow.swift](file:///Users/nizaraf/Documents/Project%20Individu/Rekord%20Macos/app/Sources/Rekord/UI/SettingsWindow.swift) | Modifikasi | Seksi pengaturan default Screenshot, suara shutter, dual hotkey. |

### Lainnya
- [Package.swift](file:///Users/nizaraf/Documents/Project%20Individu/Rekord%20Macos/app/Package.swift): Tambah linkage eksplisit `ImageIO`, `CoreImage`, `CoreGraphics` bila diperlukan.
- [RekordCoreTests.swift](file:///Users/nizaraf/Documents/Project%20Individu/Rekord%20Macos/app/Tests/RekordTests/RekordCoreTests.swift): Tambah unit test untuk setiap milestone.
- [build-app.sh](file:///Users/nizaraf/Documents/Project%20Individu/Rekord%20Macos/scripts/build-app.sh): Perbarui `NSScreenCaptureUsageDescription`.

---

## 7. Rencana Eksekusi & Verifikasi per Milestone

### Milestone 1 — Core Screenshot, 5-Format Engine, & Studio Preview
- **Cakupan**: `ScreenshotCaptureEngine` (Area, Full Screen, Window Transparan + Shadow), Unified Overlay Pill (dengan mode `Screenshot` & `Record`; tab `Scroll` disiapkan/diaktifkan di M3 atau placeholder disabled hingga M3 selesai), Dual Hotkey `⌘⇧6` & `⌘⇧7`, `AppSettings` (`~/Documents/Rekord` + migrasi + `Rekord_Video_`/`Rekord_Shot_`), `ScreenshotExportEngine` (`PNG`, `JPG`, `WebP`, `AVIF`, `PDF Auto/A4/Letter`), Multi-Representation Clipboard, Quick Export Screenshot, suara shutter & notifikasi, `ScreenshotPreviewWindow` (Preview + Export 5 Format + Re-Export), Unified Menu Bar + "Ekspor Terakhir".
- **Verifikasi**:
  - Unit test `RekordTests`: validasi magic bytes & dekode ulang ke-5 format (`PNG`, `JPG`, `WebP` lossy & lossless via `vendor/ffmpeg/ffmpeg`, `AVIF`, `PDF` single-page & multi-page), perataan alpha ke JPEG, guard WebP > 16.383 px, migrasi `~/Movies/Rekord` → `~/Documents/Rekord`, penamaan `Rekord_Video_` & `Rekord_Shot_`.
  - Build penuh `./scripts/build-app.sh` sukses tanpa warning/error.

### Milestone 2 — Non-Destructive Annotation Editor
- **Cakupan**: `AnnotationDocument` + `AnnotationRenderer` di `RekordCore` (8 alat: Select/Move/Resize/Delete, Crop, Arrow, Rectangle/Rounded Rect, Text, Blur/Pixelate, Numbered Step, Background Padding & Rounded Corners + Undo/Redo `⌘Z`/`⌘⇧Z`), integrasi kanvas & toolbar interaktif di `ScreenshotPreviewWindow`, serta koneksi komposit render ke 5-Format Export & Clipboard.
- **Verifikasi**:
  - Unit test `RekordTests`: Undo/Redo stack, normalisasi Crop, urutan render & dimensi output dengan Background Padding, validasi piksel Blur/Pixelate benar-benar mengaburkan konten asli, integrasi ekspor JPEG/PNG/PDF ber-anotasi.
  - Build penuh `./scripts/build-app.sh` sukses.

### Milestone 3 — Scrolling Screenshot
- **Cakupan**: `ImageStitcher` di `RekordCore`, `ScrollCaptureEngine` di `Rekord`, aktivasi penuh mode `Scroll` di Unified Overlay Pill (live height + progress ke 25.000 px + Done/Cancel + `⌘⇧7` stop), alur mulus ke Preview/Editor/Quick Export, integrasi dengan guard WebP 16.383 px & PDF multi-page A4/Letter.
- **Verifikasi**:
  - Unit test `RekordTests`: stitch sintetis beberapa frame bergeser vertikal menghasilkan tinggi & konten akurat, sticky header/footer tidak terduplikasi, cap 25.000 px berhenti aman, ekspor gambar tinggi ke PDF A4 menghasilkan > 1 halaman dan ke WebP otomatis *downscale* ≤ 16.383 px.
  - Build penuh `./scripts/build-app.sh` & `./scripts/build-dmg.sh` sukses.

---

## 8. Diserahkan ke Builder (What's Left to the Builder)

Keputusan detail implementasi berikut tidak perlu ditanyakan ulang ke user dan dapat ditentukan secara wajar saat implementasi:
- Palet warna default, preset gradien background, ukuran radius sudut, dan ketebalan stroke (S/M/L) pada Editor Anotasi (mengikuti estetika dark studio macOS milik Rekord).
- Suara sistem macOS yang digunakan untuk shutter (`NSSound` / `AudioServicesPlaySystemSound` bawaan macOS tanpa file audio eksternal bila tersedia, atau sound subtle bawaan sistem).
- Parameter teknis algoritma stitch (faktor downsample grayscale, threshold SAD/NCC, dan interval sampling frame `SCStream`) selama lolos uji akurasi & sticky header di `RekordCoreTests`.
- Tata letak piksel persis tombol & ikon SF Symbols di Menu Bar popover, Settings Window, dan Toolbar Editor.
