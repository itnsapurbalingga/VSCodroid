# WORKFLOW_CI (ID) — Panduan CI/CD & Rilis Otomatis VSCodroid

Dokumen ini menjelaskan bagaimana GitHub Actions workflow di repositori VSCodroid menangani **build otomatis**, **rilis otomatis (auto release)**, dan **pembuatan tag versi**. Semua penjelasan dalam bahasa Indonesia.

---

## 1. Ringkasan Workflow yang Ada

Berikut daftar file workflow di `.github/workflows/` dan perannya:

| File | Nama Workflow | Trigger | Fungsi Utama |
|------|--------------|---------|--------------|
| `release.yml` | **Release** | Push tag `v*` + `workflow_dispatch` | Build signed APK/AAB, buat GitHub Release, upload draft ke Google Play, paket toolchain ZIP |
| `build.yml` | **Build** | Pull request & push ke `main` | Build debug APK, jalankan unit test, verifikasi aset |
| `lint.yml` | **Lint** | Pull request & push ke `main` | Android Lint, self-check skrip, verifikasi dependensi |
| `r8.yml` | **Shrinker** | Schedule (Senin 03:00 UTC), push/PR `main`, `workflow_dispatch` | R8, resource shrinking, `lintVitalRelease` pada build release |
| `build-vscode-oss.yml` | **Build Code - OSS server** | `workflow_dispatch` (manual) | Build pohon server Code - OSS dari sumber, terbitkan sebagai `server-<versi>` |
| `play-upload.yml` | **Upload ke Google Play** | `workflow_dispatch` (manual) | Re-upload AAB yang sudah ada di GitHub Release ke Play Console |

---

## 2. Cara Rilis Otomatis Berjalan (`release.yml`)

Workflow `release.yml` adalah inti dari proses rilis otomatis. Ia **tidak membuat tag sendiri**, melainkan **di-PICU** ketika seorang maintainer mem-push sebuah tag versi ke repositori.

### 2.1 Trigger

```yaml
on:
  push:
    tags:
      - "v*"
  workflow_dispatch:
```

- Hanya berjalan ketika ada **push tag** yang diawali dengan `v` (contoh: `v1.6.0`).
- `workflow_dispatch` hanya untuk dry-run dari tombol "Run workflow" di GitHub Actions UI — **tidak akan mempublikasi** apapun karena job publikasi dicegah oleh kondisi `github.event_name == 'push'`.

### 2.2 Job yang Terlibat

Ada tiga job utama yang berjalan berurutan:

#### Job 1: `build-release` — Build & Verifikasi

Berjalan pada `ubuntu-latest`, mengakses environment `release` (perlu persetujuan reviewer), timeout 90 menit.

**Langkah utama:**
1. **Validasi tag sebelum build:**
   - Tag harus cocok dengan `versionName` di `android/app/build.gradle.kts` (contoh tag `v1.6.0` harus sama dengan `versionName = "1.6.0"`).
   - `versionCode` harus lebih besar dari `versionCode` tag rilis terbaru sebelumnya (mencegah duplikasi di Play Store).
   - `CHANGELOG.md` harus sudah memiliki section `## [1.6.0]`, link `[1.6.0]: `, dan link `[Unreleased]` yang compare terhadap tag ini.
   - Tag tidak boleh di-force-push ke commit lain.
   - Tag harus berada pada branch `main` (harus di-merge ke main dulu sebelum di-tag).
   - Pohon server `server-<versi>` harus dibangun dari input yang sama (patches, branding, `VSCODE_VERSION`, `VSCODE_COMMIT`).

2. **Build release (setelah validasi lolos):**
   - Setup JDK 17, Android SDK, NDK r27, Node 24.
   - Unduh semua aset: Code - OSS server, Termux tools, npm, Python, extensions, musl loader, Node runtime, dan toolchain on-demand (Ruby, Java, C/C++, Codex, Copilot, bansos-router, Go, Kotlin, Lua, OpenCode, Perl, PowerShell, Rust).
   - Build native addons, glibc shim, termux-exec, selfexe-shim, exec-trampoline, claude-shim, move-noreplace.
   - Jalankan unit test (`testDebugUnitTest`), lint, dan banyak skrip `scripts/check-*.py` / `scripts/test-*.js`.
   - Decode keystore dari secret environment (`KEYSTORE_BASE64`, `KEYSTORE_PASSWORD`, `KEY_ALIAS`, `KEY_PASSWORD`).
   - `./gradlew assembleRelease` → signed APK.
   - `./gradlew bundleRelease` → signed AAB (untuk Google Play).
   - Buat `build-manifest.txt` (catat versi yang ter-resolve).
   - Paket native debug symbols → `app-release-symbols.zip`.
   - Paket toolchain ZIPs → `toolchain-zips/toolchain_*.zip` + tanda tangan `toolchains.sha256` dan `.sig`.
   - Upload semua artifact ke `release-artifacts`.

> Job ini **tidak mempublikasi** ke GitHub Release atau Google Play. Hanya menyiapkan dan menyimpan hasil build sebagai artifact.

#### Job 2: `github-release` — Publikasi ke GitHub Release

Hanya berjalan jika `github.event_name == 'push' && startsWith(github.ref, 'refs/tags/v')`. Memiliki `permissions: contents: write`.

**Langkah utama:**
1. Unduh artifact `release-artifacts`.
2. Ganti nama file download agar carries tag versi:
   - `app-release.apk` → `VSCodroid-v1.6.0-arm64.apk`
   - `app-release.aab` → `VSCodroid-v1.6.0.aab`
   - `app-release-symbols.zip` → `VSCodroid-v1.6.0-symbols.zip`
3. Generate `checksums.sha256` untuk semua file.
4. Cek apakah release notes sudah ada untuk tag ini (kalau sudah, tidak generate ulang).
5. Buat GitHub Release menggunakan `softprops/action-gh-release@v3.0.6`:
   - `generate_release_notes: true` kalau belum ada notes.
   - Rilis **tidak draft** dan **tidak prerelease** (publik langsung).
   - File yang di-upload: APK, AAB, symbols zip, toolchain ZIPs, `toolchains.sha256*`, `mapping.txt`, `checksums.sha256`, `build-manifest.txt`.

#### Job 3: `play-release` — Draft ke Google Play

Bergantung pada `build-release` dan `github-release`. Hanya pada push tag `v*`. Menggunakan `id-token: write` untuk GCP Workload Identity Federation (tidak perlu secret kunci kunci).

- Upload AAB, mapping.txt, symbols zip ke Google Play Console track `production`, status `draft`.
- Rilis namanya diambil dari tag (`${TAG#v}` = `1.6.0`).
- `whatsnew/` dari repositori digunakan untuk release notes.
- Setelah itu, maintainer secara manual memulai staged rollout di Play Console.

---

## 3. Cara Membuat Tag Versi dan Memicu Rilis

Tag versi **dibuat oleh maintainer secara manual**, bukan oleh workflow. Berikut langkah-langkahnya:

### Langkah 1: Siapkan di branch utama

```bash
# Pastikan Anda berada di main dan ter-update
git checkout main
git pull origin main
```

### Langkah 2: Bump versi

Edit `android/app/build.gradle.kts`:
- Ubah `versionName = "1.x.x"` ke versi baru (contoh: `"1.6.0"`)
- Ubah `versionCode = 1xx` ke angka yang **lebih besar** dari rilis sebelumnya

Edit `CHANGELOG.md`:
- Ganti heading `## [Unreleased]` menjadi `## [1.6.0]`
- Tambahkan link definisi `[1.6.0]: ` di bagian bawah file
- Arahkan `[Unreleased]` ke `compare/v1.6.0...HEAD`
- Buat section `## [Unreleased]` baru di atasnya

### Langkah 3: Commit dan push ke main

```bash
git add android/app/build.gradle.kts CHANGELOG.md
git commit -m "chore: prepare release v1.6.0"
git push origin main
```

### Langkah 4: Buat dan push tag

```bash
git tag v1.6.0
git push origin v1.6.0
```

### Langkah 5: GitHub Actions akan otomatis berjalan

Setelah tag di-push, workflow `release.yml` akan:
1. Memvalidasi tag (cocok dengan `versionName`, `versionCode` naik, CHANGEML lengkap, tag di `main`, dll.).
2. Build signed APK + AAB.
3. Membuat GitHub Release publik dengan semua aset.
4. Membuat draft rilis di Google Play Console.

Maintainer kemudian masuk ke [Google Play Console](https://play.google.com/console) untuk memulai staged rollout dari draft yang dibuat.

---

## 4. Aturan Penting Untuk Tag & Rilis

| Atribut | Aturan |
|---------|--------|
| Format tag | `v<semver>` (contoh: `v1.6.0`) |
| `versionName` | Harus sama persis dengan tag (tanpa awalan `v`) |
| `versionCode` | Harus **lebih besar** dari semua tag rilis sebelumnya |
| Force-push tag | **DILARANG** — workflow akan gagal |
| Tag tidak di-`main` | **DILARANG** — harus di-merge ke `main` dulu |
| Rilis dari branch lain | Tidak diizinkan (tag harus ancestral dari `origin/main`) |
| Server `server-<versi>` | Harus dibangun dari input yang sama sebelum tag di-push |

---

## 5. Workflow Lainnya yang Terkait

### `build.yml` — Build Debug (PR & Push ke main)
- Terpicu pada pull request dan push ke branch `main`.
- Build debug APK (`assembleDebug`).
- Jalankan unit test JVM (`testDebugUnitTest`).
- Tidak mempublikasi rilis apapun.

### `lint.yml` — Android Lint (PR & Push ke main)
- Terpicu pada pull request dan push ke branch `main`.
- Jalankan Android Lint.
- Jalankan self-check skrip (`scripts/check-*.py`, `scripts/test-*.js`).
- Tidak mempublikasi rilis apapun.

### `r8.yml` — Shrinker (Schedule + Push/PR main)
- Terpicu setiap Senin pukul 03:00 UTC, serta push/PR ke `main` yang mengubah file konfigurasi build.
- Memeriksa R8, resource shrinking, dan `lintVitalRelease` pada build type release.
- Tidak mempublikasi rilis apapun.

### `build-vscode-oss.yml` — Build Server Code - OSS (Manual)
- Terpicu secara manual melalui `workflow_dispatch`.
- Dijalankan sekali per versi VS Code (bukan per rilis app).
- Membangun pohon server dari sumber MIT dengan patches dan branding.
- Menerbitkan sebagai GitHub Release dengan tag `server-<versi>` (tidak diawali `v`).
- Output: `SERVER_SHA256` yang dicommit sebagai pin.

### `play-upload.yml` — Upload Manual ke Google Play
- Terpicu secara manual melalui `workflow_dispatch`.
- Memerlukan input `tag` (contoh: `v1.14.1`) dan `track` (production/beta/alpha/internal).
- Re-upload AAB yang sudah ada di GitHub Release ke Play Console (tidak rebuild).

---

## 6. Secrets & Environment yang Diperlukan

Untuk menjalankan rilis otomatis, berikut ini harus dikonfigurasi di repositori GitHub (Settings → Secrets and variables → Actions, serta Environment `release`):

### Environment `release` (dengan proteksi reviewer)
| Secret | Keterangan |
|--------|------------|
| `KEYSTORE_BASE64` | Keystore signing dalam format base64 |
| `KEYSTORE_PASSWORD` | Password keystore |
| `KEY_ALIAS` | Alias kunci signing |
| `KEY_PASSWORD` | Password kunci signing |
| `TOOLCHAIN_SIGNING_KEY_PEM` | Kunci untuk menandatangani manifest toolchain |

### Repository Secrets
| Secret | Keterangan |
|--------|------------|
| `GCP_WIF_PROVIDER` | Provider GCP Workload Identity Federation |
| `GCP_PLAY_SERVICE_ACCOUNT` | Service account untuk Google Play |
| `GH_TOKEN` | Token GitHub (otomatis disediakan oleh Actions) |

---

## 7. Contoh Alur Lengkap Dari Awal sampai Akhir

```
1. Maintainer mengedit android/app/build.gradle.kts
     → versionName = "1.6.0", versionCode = 1600
  
2. Maintainer mengedit CHANGELOG.md
     → Membuat section ## [1.6.0], link definisi, dan [Unreleased] baru
  
3. git commit -m "chore: prepare release v1.6.0"
   git push origin main
  
4. git tag v1.6.0
   git push origin v1.6.0
  
5. GitHub Actions release.yml terpicu otomatis
  
6. Job build-release berjalan:
     - Validasi tag ✅
   - Download semua aset dan build native ✅
   - assembleRelease (APK ter-sign) ✅
   - bundleRelease (AAB ter-sign) ✅
   - Upload artifact "release-artifacts" ✅
  
7. Job github-release berjalan:
   - Buat GitHub Release publik di https://github.com/itnsapurbalingga/VSCodroid/releases/tag/v1.6.0
   - Upload APK, AAB, symbols, toolchain ZIPs, checksums, manifest ✅
  
8. Job play-release berjalan:
   - Upload AAB ke Google Play Console sebagai draft production ✅
  
9. Maintainer masuk ke Play Console, mulai staged rollout secara manual
```

---

## 8. Menjalankan Build Secara Lokal (Tanpa GitHub Actions)

Jika ingin mereproduksi proses rilis secara lokal tanpa mencetak tag:

```bash
# Clone repositori
git clone https://github.com/itnsapurbalingga/VSCodroid.git
cd VSCodroid

# Periksa prasyarat
./scripts/setup.sh

# Siapkan semua aset dan build APK debug (langkah 0-15)
./scripts/build-all.sh

# Build APK debug
cd android && ./gradlew assembleDebug

# Install ke perangkat terhubung
adb install app/build/outputs/apk/debug/app-debug.apk

# Jalankan unit test (tidak butuh perangkat)
./gradlew testDebugUnitTest
```

Untuk toolchain tambahan (Ruby, Java, C/C++, Codex, Copilot, bansos-router, Go, Kotlin, Lua, OpenCode, Perl, PowerShell, Rust) yang diunduh on-demand, jalankan setelah langkah di atas:

```bash
./scripts/download-ruby.sh
./scripts/download-java.sh
./scripts/download-cpp.sh
./scripts/download-codex.sh
./scripts/download-copilot.sh
./scripts/download-bansos.sh
./scripts/download-go.sh
./scripts/download-kotlin.sh
./scripts/download-lua.sh
./scripts/download-opencode.sh
./scripts/download-perl.sh
./scripts/download-powershell.sh
./scripts/download-rust.sh
```

Untuk build release sepenuhnya (signed APK/AAB), Anda memerlukan keystore signing dan harus menjalankan skrip yang sama dengan environment yang sesuai, tetapi proses otomatis penamaan file dan publikasi hanya terjadi melalui GitHub Actions saat tag `v*` di-push.

---

## 9. Referensi Berkas Penting

- `CONTRIBUTING.md` — Panduan berkontribusi lengkap termasuk setup development dan build.
- `README.md` — Ringkasan project, fitur, dan cara build dari sumber.
- `android/app/build.gradle.kts` — Konfigurasi `versionName` dan `versionCode`.
- `CHANGELOG.md` — Catatan rilis yang harus diupdate sebelum tagging.
- `.github/workflows/release.yml` — Workflow rilis otomatis utama.
- `.github/workflows/build.yml` — Workflow build debug untuk PR dan push.
- `.github/workflows/lint.yml` — Workflow lint dan self-check.
- `.github/workflows/r8.yml` — Workflow pemeriksaan R8/shrinker.
- `.github/workflows/build-vscode-oss.yml` — Workflow build server Code - OSS (manual).
- `.github/workflows/play-upload.yml` — Workflow upload manual ke Google Play.
- `scripts/build-all.sh` — Skrip untuk menjalankan semua download dan build aset secara lokal.
- `scripts/deploy.sh` — Skrip build + install + launch ke perangkat.
- `scripts/download-bansos.sh` — Unduh bansos-router (npm package, butuh Node.js runtime).
- `scripts/download-go.sh` — Unduh Go toolchain dari Termux APT.
- `scripts/download-kotlin.sh` — Unduh Kotlin toolchain dari Termux APT.
- `scripts/download-lua.sh` — Unduh Lua toolchain dari Termux APT.
- `scripts/download-opencode.sh` — Unduh OpenCode toolchain dari Termux APT.
- `scripts/download-perl.sh` — Unduh Perl toolchain dari Termux APT.
- `scripts/download-powershell.sh` — Unduh PowerShell toolchain dari Termux APT.
- `scripts/download-rust.sh` — Unduh Rust toolchain dari Termux APT.
- `scripts/package-toolchains.sh` — Paket asset pack menjadi ZIP untuk sideload distribution.

---

*Dokumen ini adalah terjemahan/adaptasi dalam bahasa Indonesia dari struktur workflow GitHub Actions yang ada di repositori VSCodroid. Untuk informasi terbaru, selalu merujuk ke berkas sumber di `.github/workflows/` dan `CONTRIBUTING.md`.*