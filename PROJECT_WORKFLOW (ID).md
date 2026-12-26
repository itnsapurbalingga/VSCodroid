## 1. Tentang Project Ini Secara Singkat

VSCodroid adalah editor kode desktop-class yang berjalan natively di Android (bukan editor ringan, bukan cloud IDE). Arsitektur utamanya:

- **Kotlin (Android App)** — WebView, jembatan JavaScript, layanan Node.js, manajemen proses, penyimpanan SAF, dll.
- **VS Code Server (Code-OSS)** — berjalan sebagai proses Node.js ARM64 lokal di perangkat, melalui WebView.
- Semua berjalan di localhost pada perangkat sendiri, offline-first.

Aplikasi tersedia di Google Play (package ID com.vscodroid), tetapi bisa juga dibangun dari sumber.

## 2. Cara Reproduksi / Build dari Sumber

**Perlu diperhatikan: Windows tidak didukung untuk build — butuh macOS atau Linux.**

### Prasyarat

| Alat | Versi | Keterangan |
|------|-------|------------|
| macOS atau Linux | - | Windows tidak didukung |
| Android Studio | Latest stable | Dengan Android SDK API 37 |
| Android NDK | r27+ | Untuk cross-compile native module |
| CMake | 3.x atau 4.x | Builds libzmq (untuk addon zeromq) |
| JDK | 17+ | Diperlukan Gradle; unit tests butuh SecureDirectoryStream |
| Node.js | 20+ | setup.sh menolak versi lebih lama |
| Python | 3.x | Untuk node-gyp dan semua scripts/*.py |
| Git | Terbaru | - |
| GnuPG (gpg) | Terbaru | Untuk verifikasi signed index Termux |
| adb | Via platform-tools | Untuk deploy ke perangkat |
| Perangkat/emulator ARM64 | Android 10+ (API 29+) | Binary bundling adalah arm64-only; emulator x86_64 tidak akan bekerja |

### Langkah-langkah Build

```bash
# 1. Clone repositori (fork dulu di GitHub jika ingin berkontribusi)
git clone https://github.com/itnsapurbalingga/VSCodroid.git
cd VSCodroid

# Tambahkan upstream remote (opsional, untuk kontributor)
git remote add upstream https://github.com/itnsapurbalingga/VSCodroid.git

# 2. Periksa prasyarat (node, git, python3, ANDROID_NDK_HOME, CMake)
./scripts/setup.sh

# 3. Siapkan assets (urutan sangat penting - lihat bagian di bawah)
./scripts/fetch-vscode-oss.sh          # Ambil pohon Code-OSS server
./scripts/package-assets.sh            # Salin pohon server ke assets/
python3 scripts/build-nls-bundles.py   # Bundel terjemahan antarmuka editor
./scripts/download-termux-tools.sh     # bash, git, tmux, make, openssh + library
./scripts/download-npm.sh              # npm
./scripts/download-python.sh           # Python 3
./scripts/download-extensions.sh       # Pre-bundled extensions dari Open VSX
./scripts/download-musl-loader.sh      # Loader musl (untuk Claude Code CLI)
./scripts/download-node.sh             # Runtime Node.js
./scripts/build-native-addons.sh       # Native addons Bionic (butuh NDK + CMake)
./scripts/build-glibc-shim.sh          # Shim kompatibilitas glibc
./scripts/build-termux-exec.sh         # Exec interceptor terminal
./scripts/build-selfexe-shim.sh        # Shim self-exe
./scripts/build-exec-trampoline.sh     # Execution trampoline
./scripts/build-claude-shim.sh         # Claude Code launcher + seccomp shim
./scripts/build-move-noreplace.sh      # Helper move noreplace

# Alternatif: jalankan semuanya sekaligus (langkah 0-15 + build APK)
./scripts/build-all.sh

# 4. Build APK debug
cd android
./gradlew assembleDebug
```

APK hasil build berada di: \`android/app/build/outputs/apk/debug/app-debug.apk\`

### Install dan Uji

```bash
# Install ke perangkat terhubung
adb install android/app/build/outputs/apk/debug/app-debug.apk

# Jalankan unit suite JVM (tidak butuh perangkat)
cd android && ./gradlew testDebugUnitTest
```

Untuk toolchain tambahan yang diunduh on-demand, jalankan setelah langkah di atas:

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

**Catatan penting:** Pohon server/, assets/, dan jniLibs/ tidak di-check-in ke git karena ukurannya yang besar. Mereka diisi oleh skrip download di atas. Jangan menebak versi alat dengan membaca pohon assets/ — versi yang benar selalu dibaca dari skrip download-*.sh, bukan dari pohon hasil download terakhir.

## 3. Penjelasan CONTRIBUTING.md

File ini adalah panduan berkontribusi resmi untuk VSCodroid. Isinya secara garis besar:

### A. First Contribution (Quick Start)

Ringkasan cepat untuk kontribusi pertama: baca bagian yang relevan, dapatkan pohon yang bisa dibangun dengan ./scripts/build-all.sh, jalankan unit suite JVM, dan pahami apa yang dicek CI di setiap pull request.

### B. Development Setup

- **Prasyarat** — tabel alat dan versi yang dibutuhkan (lihat di atas).
- **Clone dan Initial Setup** — cara fork, clone, dan menambahkan remote upstream.
- **Preparing Assets** — 16 langkah download/build yang urutannya penting, karena setiap langkah bergantung pada output langkah sebelumnya (misalnya Node harus dipasang setelah library yang dikaitkannya ada, glibc shim setelah semua pohon ditulis, dll.). Ada juga mode offline dengan TERMUX_OFFLINE=1 dan pengganti mirror Termux dengan TERMUX_MIRROR.
- **Build the APK** — cd android && ./gradlew assembleDebug, output di app-debug.apk.

### C. Project Structure

Pohon direktori lengkap (yang paling penting):

```
android/                 # Aplikasi Android (Gradle)
  app/src/main/
    kotlin/com/vscodroid/  # Kode Kotlin (MainActivity, SplashActivity, bridge, service, setup, storage, webview, dll.)
    assets/                # vscode-reh (Code-OSS server, diundang), server.js, usr/, extensions/
    jniLibs/arm64-v8a/     # Binary native (.so): libnode.so, libpython.so, libbash.so, libgit.so, libssh.so, libclaude-launch.so, libexec-trampoline.so, dll.
    res/                   # Resource Android
scripts/                   # Skrip download dan build
toolchains/                # Working dir skrip download (gitignored, bisa dihapus)
patches/                   # Unified diffs yang diterapkan ke sumber VS Code
docs/                      # Dokumentasi project
```

Daftar file Kotlin kunci juga tertera (MainActivity untuk WebView dan JS bridge, SplashActivity untuk first-run, NodeService untuk proses Node, FirstRunSetup untuk ekstraksi aset pertama kali, dan lain-lain).

### D. Download Scripts

Tabel rinci setiap skrip di scripts/, apa yang dilakukan, dan lokasi outputnya. Ada peringatan keras: pohon assets/ adalah build output gitignored dan tidak boleh digunakan sebagai referensi versi.

### E. Bagian Lainnya

- **The on-device test suite** — uji di emulator/perangkat arm64.
- **Building** — build release dan verifikasi dependensi.
- **Continuous Integration** — sepuluh workflow CI (build.yml, lint.yml, r8.yml, dan lain-lain).
- **Testing on Device** — cara uji di perangkat.
- **How to Add A New Bundled Tool / How to Add A New Patch** — cara menambah alat atau patch baru.
- **Things that break quietly** — hal-hal yang mudah terlewat dan menyebabkan build gagal secara diam-diam.
- **Code Style, Pull Request Process, Reporting Bugs, Suggesting Features.**

## 4. Penjelasan Folder scripts/

Folder scripts/ berisi sekitar 156 berkas yang terbagi menjadi beberapa kategori berdasarkan fungsi:

### A. Pengatur Build dan Unduhan Utama

- **setup.sh** — Memeriksa prasyarat (Node, Git, Python3, ANDROID_NDK_HOME, CMake) sebelum build dimulai.
- **build-all.sh** — Menjalankan semua skrip download/build dalam satu kali panggilan (langkah 0-15).
- **build-aab.sh** — Membuat signed AAB rilis di luar CI, membaca keystore dari android/signing.properties (gitignored).
- **deploy.sh** — Build + install + launch aplikasi ke perangkat.
- **device-launch.sh** — Meluncurkan aplikasi di perangkat dan membersihkan dialog first-run (POST_NOTIFICATIONS dan toolchain picker).
- **device-test.sh** — Menjalankan uji di perangkat.

### B. Pengambilan dan Pemaketan Server VS Code

- **fetch-vscode-oss.sh** — Mengunduh pohon Code-OSS server yang sudah dibuild, memverifikasi digest, commit yang di-pin, branding/product.json, dan fingerprint patch.
- **build-vscode-oss.sh** — Membangun pohon server dari sumber MIT dengan patch dan branding (CI/Docker only, bukan untuk build biasa).
- **package-assets.sh** — Menyalin pohon server ke assets/ (tanpa ini, APK terinstal tanpa editor apa-apa).
- **build-nls-bundles.py** — Membangun bundel terjemahan antarmuka editor dari commit vscode-loc yang di-pin.

### C. Skrip Unduhan Alat (download-*.sh)

- **download-termux-tools.sh** — bash, git, tmux, make, openssh + semua shared library yang dibutuhkan binary bundling.
- **download-node.sh** — Pasang Termux nodejs-lts sebagai libnode.so (harus setelah download-termux-tools.sh).
- **download-npm.sh** — Ekstrak npm dari tarball Node.js linux-arm64.
- **download-python.sh** — Unduh Python 3 + dependensi dari Termux.
- **download-extensions.sh** — Unduh marketplace extension dari Open VSX (setiap entri dipin sebagai publisher.name@version#sha256).
- **download-musl-loader.sh** — Ekstrak loader musl dari paket Alpine (untuk Claude Code CLI yang musl-linked).
- **download-ruby.sh, download-java.sh, download-cpp.sh, download-codex.sh, download-copilot.sh, download-bansos.sh, download-go.sh, download-kotlin.sh, download-lua.sh, download-opencode.sh, download-perl.sh, download-powershell.sh, download-rust.sh** — Unduhan toolchain on-demand (Ruby, Java 25, C/C++, Codex, GitHub Copilot Chat, bansos-router, Go, Kotlin, Lua, OpenCode, Perl, PowerShell, Rust).

### D. Build Native dan Shim (build-*.sh)

- **build-native-addons.sh** — Cross-compile node-pty, @parcel/watcher, @vscode/sqlite3 untuk Bionic dengan NDK, serta zeromq statik untuk ekstensi Jupyter.
- **build-glibc-shim.sh** — Membuat stub library glibc versi agar Bionic menerima addon yang built terhadap glibc.
- **build-termux-exec.sh** — Library LD_PRELOAD termux-exec (mengubah execve() file di penyimpanan aplikasi menjadi /system/bin/linker64 <file>).
- **build-selfexe-shim.sh** — Shim yang memperbaiki jawaban /proc/self/exe dan penjalanan symlink di perangkat Android.
- **build-exec-trampoline.sh** — Trampoline untuk menjalankan perintah toolchain melalui /system/bin/linker64.
- **build-claude-shim.sh** — libseccomp-shim.so (tangkap SIGSYS untuk epoll_pwait2) dan libclaude-launch.so.
- **build-move-noreplace.sh** — Memindahkan salinan yang dipertahankan ke nama yang sedang kosong menggunakan RENAME_NOREPLACE.

### E. Patch dan Patcher (patch-*.py, patch-*.sh)

- **patch-default-shell.py** — Ganti shell default terkompilasi dari prefix Termux ke /system/bin/sh.
- **patch-js-debug-env.py, patch-language-detection.py, patch-bash-system-rc.py, patch-ssh-program.py, patch-sysroot-paths.py, patch-venv-home.py, patch-python-platform.py** — Patcher spesifik untuk berbagai binary dan berkas.
- **patches/** — Unified diffs (NNNN-<deskripsi>.patch) diterapkan ke sumber VS Code, dengan fingerprints.txt sebagai bukti patch sudah terpasang.
- **termux-exec.patch** — Patch yang diterapkan pada pohon termux-exec sebelum build.

### F. Berkas Sumber C (\*.c, \*.h)

- **claude-launch.c, cond-clockwait.c, exec-table-row.c/.h, exec-trampoline.c, glibc-shim.c, move-noreplace.c, seccomp-shim.c, selfexe-shim.c** — Sumber C untuk shim dan library native yang dicompile dengan NDK.

### G. Verifikasi dan Self-Check (check-*.py, check-*.js, verify-*.py, verify-termux-index.sh)

- **check-build-steps.py** — Memastikan urutan langkah build, build-all.sh, dan workflow CI sejalan.
- **check-patch-fingerprints.py, verify-server-tree.py** — Memverifikasi pohon server telah diterapkan patch yang benar.
- **verify-android-elf.py** — Memastikan binary bisa dimuat di Android (aarch64, tidak ada dependensi non-bundling, segmen 16 KB-aligned).
- **verify-r8-keeps.py** — Memastikan R8 tidak strip atau rename metode bridge dan class Throwable selama minifikasi rilis.
- **verify-termux-index.sh** — Memverifikasi signed index Termux dengan GPG sebelum digest dibaca.
- **check-termux-licenses.py, check-library-attribution.py, check-bundle-size.py, dan banyak lagi** — self-check yang dijalankan CI (lint.yml, release.yml).

### H. Ujian Skrip (test-*.js, test-*.py)

- Ujian untuk skrip pemeliharaan, patcher, platform-fix, DNS proxy, XDG open, server bootstrap, process monitor, keyboard guard, dll. Semuanya dijalankan oleh lint.yml dan release.yml agar tidak ada self-check yang ditambahkan tanpa dijalankan oleh siapapun.

### I. Lainnya

- **lib/** — Modul bersama yang sourced, bukan dijalankan langsung: lib/termux-packages.sh (fetch index Termux + verifikasi tanda tangan + resolusi paket), lib/bundled-extension.js, lib/apply-fixture-patch.js.
- **fixtures/** — Berkas uji untuk patcher.
- **alpine-devel-616ae350.rsa.pub, termux-repo-key.asc** — Kunci tanda tangan untuk verifikasi indeks paket.
- **generate-branding-icons.py, build-docs-site.py, publish-google-play.py, write-build-manifest.py, sign-toolchain-manifest.sh, package-toolchains.sh** — Utilitas branding, dokumentasi, rilis, dan manifes.

## 5. Ringkasan Cepat untuk Reproduksi

Jika Anda hanya ingin mencoba build terlebih dahulu:

```bash
git clone https://github.com/itnsapurbalingga/VSCodroid.git
cd VSCodroid
./scripts/setup.sh          # cek prasyarat
./scripts/build-all.sh      # unduh semua aset, build native, dan bangun APK debug
cd android && ./gradlew assembleDebug
adb install app/build/outputs/apk/debug/app-debug.apk
```

**Butuh perangkat atau emulator arm64 dengan Android 10 (API 29) ke atas. Emulator x86_64 tidak akan bekerja karena semua binary bundling adalah arm64-only.**