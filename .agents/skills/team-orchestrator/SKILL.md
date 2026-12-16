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
