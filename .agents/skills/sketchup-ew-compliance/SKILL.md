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
- Pastikan `.gitattributes` menetapkan `*.pdf binary` dan `*.rbz binary` agar Git Windows (CRLF) tidak merusak offset byte `xref` pada ikon PDF vektor.
- Kemasan `.rbz` hanya berisi `dev_profile_assembly.rb` dan folder `dev_profile_assembly/` di root arsip (tanpa folder `src/`, `.git/`, `tests/`, atau `.tmp/`).
- Wajib lulus `bundle exec rubocop src/` dengan 0 offenses dan bersih dengan 1x `Sketchup.undo`.
