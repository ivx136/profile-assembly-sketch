---
name: skill-architect
description: Meta-skill untuk mengaudit, meriset, dan menyusun skill teknis SketchUp Desktop Ruby 3.2 baru atau mempromosikan pelajaran permanen dari LESSONS.md tanpa duplikasi atau bloat.
---

# Skill Architect (Profile Assembly)

## Scope
Meta-skill ini mengatur kapan dan bagaimana Agy membuat, memperbarui, atau merujuk skill domain teknis di `.agents/skills/` saat memasuki fitur/milestone baru atau menutup fase Compound.

Skill dasar yang selalu dirujuk (jangan pernah diduplikasi isinya):
- `.agents/skills/sketchup-ruby-api-guard/SKILL.md`
- `.agents/skills/sketchup-ew-compliance/SKILL.md`

## Aturan Wajib (Do)
1. **Audit Sebelum Buat**: Sebelum menyusun `SPEC.md` atau `.tmp/handoff.md` untuk fitur/milestone baru, scan semua folder di `.agents/skills/`. Jika domain sudah tercakup, gunakan atau perbarui skill yang ada.
2. **Kriteria Skill Baru**: Hanya buat skill baru untuk domain teknis besar dan berulang (mis. `sketchup-assembly-engine`, `sketchup-interactive-tool`, `sketchup-htmldialog-bridge`, `sketchup-rbz-release`, atau QA khusus).
3. **Riset & Verifikasi Dulu**: Sebelum menulis skill baru, wajib baca `SPEC.md`, `LESSONS.md`, `DECISIONS.md`, dan struktur `src/`, serta verifikasi API resmi SketchUp Ruby API (bila tool pencarian tersedia) agar seluruh aturan faktual.
4. **Format Anti-Bloat**: Setiap `SKILL.md` baru wajib **<= 100 baris**, spesifik SketchUp Desktop Ruby 3.2, cukup merujuk `sketchup-ruby-api-guard` dan `sketchup-ew-compliance` tanpa menyalin ulang, dan wajib memuat 4 bagian: `Scope`, `Aturan Wajib (Do)`, `Jebakan & Larangan (Don't)`, dan `Checklist Verifikasi`.
5. **Wajib Masuk Handoff**: Cantumkan path semua `SKILL.md` yang relevan pada bagian header brief tugas / `.tmp/handoff.md` agar `pi` dan `codex` pasti membacanya sebelum menulis atau mengaudit kode.
6. **Promosi dari `LESSONS.md`**: Pada fase Compound, jika ada pelajaran di `LESSONS.md` yang terbukti permanen untuk suatu domain, pindahkan aturan tersebut ke `SKILL.md` domain terkait lalu pangkas dari `LESSONS.md` agar `LESSONS.md` tetap **< 80 baris**.

## Jebakan & Larangan (Don't)
- **Dilarang** membuat skill baru untuk satu ticket kecil atau tugas sekali pakai.
- **Dilarang** mengisi `SKILL.md` dengan teori umum atau mengulang aturan dari `AGENTS.md`, `sketchup-ruby-api-guard`, maupun `sketchup-ew-compliance`.
- **Dilarang** membuat skill duplikat untuk domain yang sudah ada di `.agents/skills/`.
- **Dilarang** melebihi batas **100 baris** per `SKILL.md`.

## Checklist Verifikasi
- [ ] Seluruh folder di `.agents/skills/` sudah di-scan; tidak ada duplikasi domain.
- [ ] `SPEC.md`, `LESSONS.md`, `DECISIONS.md`, struktur `src/`, dan dokumentasi resmi SketchUp Ruby API (bila tersedia) sudah dibaca sebelum menulis skill baru.
- [ ] File `.agents/skills/<domain>/SKILL.md` baru <= 100 baris dan memiliki 4 bagian wajib (`Scope`, `Aturan Wajib (Do)`, `Jebakan & Larangan (Don't)`, `Checklist Verifikasi`).
- [ ] Path seluruh `SKILL.md` relevan tercantum di header `.tmp/handoff.md`.
- [ ] Pelajaran permanen di `LESSONS.md` dipromosikan ke `SKILL.md` terkait saat Compound sehingga `LESSONS.md` < 80 baris.
