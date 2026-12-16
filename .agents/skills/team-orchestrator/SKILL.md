---
name: team-orchestrator
description: Orkestrasi workflow 3 tab mandiri dengan Tab 1 Agy (Plan/UI/SketchUp MCP), Tab 2 kenari pi (Builder/Fixer), dan Tab 3 codex (Geometri 3D & QA Review) untuk plugin SketchUp Profile Assembly.
---

# Protokol 3 Tab Mandiri Profile Assembly

Semua agen wajib mematuhi `AGENTS.md`, `.agents/skills/sketchup-ruby-api-guard/SKILL.md`, dan `.agents/skills/sketchup-ew-compliance/SKILL.md`.

## Pembagian Peran 3 Tab
- **Tab 1 (Agy)**: Perencanaan (`SPEC.md`, `TASKS.md`), penyusunan handoff brief (`.tmp/handoff.md`), file UI ringan (`[AGY-UI]`), validasi `bundle exec rubocop src/`, dan verifikasi live via SketchUp MCP (`[AGY-MCP]`).
- **Tab 2 (`kenari pi`)**: Implementasi dan perbaikan modul aplikasi (`[PI-BUILDER]`, fix temuan review).
- **Tab 3 (`codex`)**: Implementasi modul geometri 3D (`[CODEX-3D]`) dan QA review diff/kode.

## Aturan Ketat Eksekusi Agy
- **Dilarang** mengeksekusi `pi`, `kenari pi`, atau `codex` lewat `scripts/dispatch.ps1` dari dalam Agy.
- **Dilarang** melakukan fallback menulis kode backend/geometri di `src/` sendiri saat tugas berlabel `[PI-BUILDER]` atau `[CODEX-3D]`.
- Untuk tugas `[PI-BUILDER]` atau `[CODEX-3D]`, Agy cukup menyiapkan brief teknis singkat ke `.tmp/handoff.md`, lalu **berhenti** dan berikan **1 baris prompt siap copy-paste** ke user untuk ditempel di Tab Pi atau Tab Codex.
- Agy **hanya** boleh mengedit langsung file UI ringan (`[AGY-UI]`), menjalankan `bundle exec rubocop src/`, dan melakukan verifikasi live lewat SketchUp MCP (`[AGY-MCP]`).

## 1. Fase Plan (Tab 1 - Agy)
- Jalankan audit `.agents/skills/skill-architect/SKILL.md` terlebih dahulu (scan `.agents/skills/`, putuskan pakai/perbarui/buat skill domain baru bila masuk domain besar) sebelum menulis atau memperbarui `SPEC.md` dan `.tmp/handoff.md`.
- Baca `AGENTS.md`, kedua skill dasar SketchUp di `.agents/skills/`, `LESSONS.md`, `DECISIONS.md`, dan isi `src/`.
- Susun arsitektur di `SPEC.md` dan pecah daftar tugas atomik di `TASKS.md` dengan tag `[PI-BUILDER]`, `[CODEX-3D]`, `[AGY-UI]`, atau `[AGY-MCP]`.
- Saat menulis `.tmp/handoff.md`, wajib cantumkan path semua `SKILL.md` relevan di bagian header file.
- Berhenti setelah rencana siap jika diminta konfirmasi.

## 2. Fase Execute (Lintas 3 Tab Berurutan)
Kerjakan `TASKS.md` satu per satu secara berurutan:
- **`[PI-BUILDER]`**: Agy menulis brief teknis singkat di `.tmp/handoff.md` lalu berhenti dan memberikan 1 baris prompt copy-paste untuk dijalankan user di **Tab 2 (`kenari pi`)**.
- **`[CODEX-3D]`**: Agy menulis brief teknis singkat di `.tmp/handoff.md` lalu berhenti dan memberikan 1 baris prompt copy-paste untuk dijalankan user di **Tab 3 (`codex`)**.
- **`[AGY-UI]`**: Agy mengedit langsung file UI ringan di `src/dev_profile_assembly/ui/` (dan aset ikon UI bila perlu), lalu menjalankan `bundle exec rubocop src/` (atau `bundle exec rubocop -c .rubocop.yml src/`) hingga 0 offense.
- **QA Review**: Dilakukan user di **Tab 3 (`codex`)** terhadap perubahan di `src/`. Jika ada temuan perbaikan, delegasikan perbaikan ke **Tab 2 (`kenari pi`)** (via `.tmp/handoff.md` + 1 baris prompt) atau langsung oleh Agy khusus untuk file UI ringan (`[AGY-UI]`).
- **`[AGY-MCP]`**: Setelah lint `bundle exec rubocop src/` lulus 0 offense dan QA review selesai, Agy me-reload plugin di SketchUp Desktop via SketchUp MCP, menguji geometri dan 1x `Sketchup.undo`, lalu menandai `[x]` di `TASKS.md`.

## 3. Fase Compound (Setelah Verifikasi MCP Lulus)
- Tambahkan skenario regresi ke `tests/sketchup_smoke/run_all.rb`.
- Catat pelajaran penting ke `LESSONS.md` dan keputusan arsitektur final ke `DECISIONS.md`.
- Jalankan aturan promosi `skill-architect`: pindahkan pelajaran permanen dari `LESSONS.md` ke `SKILL.md` domain terkait, lalu pangkas `LESSONS.md` agar tetap di bawah 80 baris.
