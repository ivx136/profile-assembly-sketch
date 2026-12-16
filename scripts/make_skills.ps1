$dirs = @(
  ".agents/skills/team-orchestrator",
  ".agents/skills/sketchup-ruby-api-guard",
  ".agents/skills/sketchup-ew-compliance"
)
New-Item -ItemType Directory -Force -Path $dirs | Out-Null

$orch = @'
---
name: team-orchestrator
description: Orkestrasi Full CLI dengan Agy (Neon Planner, Hydrogen Executor), Pi DeepSeek 4.1 Flash (Builder/Fixer), dan Codex GPT 6.3 Astra (3D Math & QA Reviewer) untuk plugin SketchUp Profile Assembly.
---

# Protokol Full CLI Profile Assembly

Semua agen wajib mematuhi `AGENTS.md`, `.agents/skills/sketchup-ruby-api-guard/SKILL.md`, dan `.agents/skills/sketchup-ew-compliance/SKILL.md`.

## 1. Fase Plan (Gemini 4 Neon)
- Baca `AGENTS.md`, kedua skill SketchUp di `.agents/skills/`, dan isi `src/`.
- Susun arsitektur di `SPEC.md` dan pecah daftar tugas atomik di `TASKS.md` dengan tag `[PI-BUILDER]`, `[CODEX-3D]`, `[AGY-UI]`, atau `[AGY-MCP]`.
- Berhenti setelah rencana siap jika diminta konfirmasi.

## 2. Fase Execute (Gemini 4 Hydrogen)
Kerjakan `TASKS.md` satu per satu secara berurutan (dilarang menjalankan Pi dan Codex bersamaan):
- `[PI-BUILDER]`: `powershell -ExecutionPolicy Bypass -File scripts/dispatch.ps1 -Mode build -Task "ISI_TICKET"`
- `[CODEX-3D]`: `powershell -ExecutionPolicy Bypass -File scripts/dispatch.ps1 -Mode math3d -Task "ISI_TICKET"`
- `[AGY-UI]`: Edit file di `src/dev_profile_assembly/ui/`, lalu jalankan `powershell -ExecutionPolicy Bypass -File scripts/dispatch.ps1 -Mode lint`
- Setelah `[PI-BUILDER]` atau `[AGY-UI]` selesai, WAJIB audit: `powershell -ExecutionPolicy Bypass -File scripts/dispatch.ps1 -Mode review`
- Jika `.tmp/last-review.jsonl` berisi `CHANGES_REQUESTED`, jalankan `powershell -ExecutionPolicy Bypass -File scripts/dispatch.ps1 -Mode fix` (maksimal 2x), lalu ulangi `-Mode review`.
- `[AGY-MCP]`: Reload plugin di SketchUp Desktop via SketchUp MCP, tes geometri dan 1x `Sketchup.undo`, lalu tandai `[x]` di `TASKS.md`.
'@

$guard = @'
---
name: sketchup-ruby-api-guard
description: Aturan teknis wajib SketchUp Desktop Ruby 3.2 API untuk mencegah bug geometri 3D, salah satuan inci/mm, crash undo stack, dan kebocoran namespace pada plugin Profile Assembly.
---

# SketchUp Ruby API Guard (Profile Assembly)

Wajib dibaca sebelum menulis atau mengaudit kode Ruby di `src/`.

- Target runtime: SketchUp Desktop Ruby 3.2. Dilarang memakai gem eksternal di `src/`.
- Semua kode wajib di dalam `module DevName; module ProfileAssembly`. Dilarang membuat variabel global (`$var`) atau monkey-patch kelas bawaan.
- Satuan internal SketchUp adalah Inci. Konversi eksplisit dengan `.mm` atau `.m`; pakai akhiran satuan di JSON (`offset_x_mm`, `height_mm`).
- Validasi vektor dengan `vector.valid?` sebelum `.normalize` atau `.cross`; bandingkan titik/vektor dengan toleransi bawaan `Geom`.
- Bungkus setiap modifikasi model dalam `model.start_operation('Profile Assembly: Build', true)` dan `commit_operation` dengan `rescue` yang memanggil `abort_operation`.
- Hindari `face.followme` untuk jalur 3D menanjak; gunakan Z-up mitered sweep (`Geom.intersect_line_plane`) dan pastikan normal `Face` konsisten.
- Simpan parameter JSON di AttributeDictionary `'DevName_ProfileAssembly'` pada root `Sketchup::Group` dan jaga hanya 1 instance `UI::HtmlDialog` aktif.
'@

$ew = @'
---
name: sketchup-ew-compliance
description: Standar kepatuhan Trimble Extension Warehouse dan validasi rubocop-sketchup agar plugin Profile Assembly lolos review teknis dan aman dienkripsi ke .rbe.
---

# Trimble Extension Warehouse Compliance (Profile Assembly)

Wajib diterapkan pada setiap perubahan di `src/` dan sebelum mengemas `.rbz`.

- File root `src/dev_profile_assembly.rb` HANYA berisi registrasi `SketchupExtension` dengan metadata lengkap (`description`, `version`, `copyright`, `creator`).
- Nama folder `src/dev_profile_assembly/` harus persis sama dengan nama file root `.rb`.
- Gunakan `Sketchup.require 'dev_profile_assembly/path/tanpa_ekstensi'` tanpa `.rb` agar kompatibel dengan enkripsi `.rbe`.
- Resolusi file UI/ikon wajib memakai `File.join(__dir__, ...)`; bungkus registrasi menu/toolbar dengan `unless file_loaded?(__FILE__)`.
- Ikon toolbar wajib `.svg` (Windows) dan `.pdf` (macOS) via pengecekan `Sketchup.platform == :platform_osx`.
- Kemasan `.rbz` hanya berisi `dev_profile_assembly.rb` dan folder `dev_profile_assembly/` di root arsip (tanpa folder `src/`, `.git/`, `tests/`, atau `.tmp/`).
- Wajib lulus `bundle exec rubocop src/` dengan 0 offenses dan bersih dengan 1x `Sketchup.undo`.
'@

Set-Content -Path ".agents/skills/team-orchestrator/SKILL.md" -Value $orch -Encoding Ascii
Set-Content -Path ".agents/skills/sketchup-ruby-api-guard/SKILL.md" -Value $guard -Encoding Ascii
Set-Content -Path ".agents/skills/sketchup-ew-compliance/SKILL.md" -Value $ew -Encoding Ascii