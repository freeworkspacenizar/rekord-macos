# Rekord (macOS)

Aplikasi native macOS (**Swift / SwiftUI + AppKit + ScreenCaptureKit**) untuk merekam area layar dengan ukuran dinamis dan mengekspornya ke **Animated WebP** (default, *5–10× smaller size*), **GIF 2-pass**, atau **MP4**.

Folder ini **100% mandiri** — tidak bergantung pada folder lain di luar `Rekord Macos/`.

## Struktur Folder

- `app/` — Source code Swift Package Manager (`Package.swift`, `Sources/RekordCore`, `Sources/Rekord`, `Tests/RekordTests`).
- `vendor/ffmpeg/` — Binary engine `ffmpeg` minimal LGPL v2.1+ (`arm64`, VideoToolbox + `libwebp_anim` statis, nol dependensi luar) + dokumen lisensi LGPL.
- `scripts/` — Skrip otomatisasi build:
  - `build-app.sh` — Menjalankan 12 tes `RekordTests`, build release Swift, generate `AppIcon.icns`, bundle `vendor/ffmpeg/ffmpeg`, dan codesign `dist/Rekord.app`.
  - `build-dmg.sh` — Mengemas & memverifikasi installer `dist/Rekord.dmg`.
  - `generate-icon.swift` — Generator aset ikon macOS.
- `dist/` — Hasil build siap pakai (`Rekord.app` & `Rekord.dmg`).

## Cara Menjalankan

1. Buka `dist/Rekord.dmg` lalu seret `Rekord.app` ke `Applications` (atau salin langsung `dist/Rekord.app` ke `/Applications`).
2. Buka **Rekord** dari Finder (`/Applications/Rekord.app`).
3. Pada peluncuran pertama, izinkan **Screen Recording** dan **Accessibility** (untuk Highlight Klik Mouse).
4. Klik ikon **Rekord** di Menu Bar atas atau tekan shortcut global **`⌘⇧6`**.

## Cara Build Ulang dari Source

Pastikan macOS Command Line Tools (atau Xcode) terpasang, lalu jalankan dari root folder ini:

```bash
# Build Rekord.app (otomatis menjalankan 12 tes)
./scripts/build-app.sh

# Buat installer DMG
./scripts/build-dmg.sh
```

> **Tip Code Signing:** Untuk mencegah izin macOS reset setiap kali rebuild, buat 1 sertifikat *Code Signing* lokal bernama **`Rekord Local`** di **Keychain Access → Certificate Assistant → Create a Certificate…**. Skrip `build-app.sh` akan otomatis mendeteksinya.
