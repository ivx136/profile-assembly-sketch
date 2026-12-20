---
name: team-orchestrator
description: Orkestrasi live native T3 Code (`t3-code` MCP) untuk plugin SketchUp Profile Assembly antara Agy (`antigravity` di `main` & SketchUp MCP), Codex (`codex_2` / `gpt-6.3-astra` di worktree untuk 3D & QA Review), dan Pi (`pi` / `kenari/deepseek-v4-1-flash-1214` `thinking: max` di worktree untuk Builder, Unit Test & Revisi).
---

# Protokol Orkestrasi Live Native T3 Code — Profile Assembly

Semua agen wajib mematuhi `AGENTS.md`, `.agents/skills/sketchup-ruby-api-guard/SKILL.md`, dan `.agents/skills/sketchup-ew-compliance/SKILL.md` (serta skill domain relevan lain di `.agents/skills/`).

## Pembagian Peran & Spesifikasi Default (Terkunci)
- **Kewajiban Skill Bersama (Agy, Codex & Pi)**:
  - Ketiga agen wajib aktif memindai & memakai skill yang relevan baik di **proyek (`.agents/skills/`)** (a.l. `sketchup-ruby-api-guard`, `sketchup-ew-compliance`, `sketchup-assembly-engine`, `sketchup-review-extension`, `code-review-and-quality`, `requesting-code-review`, `receiving-code-review`) maupun di **global (`~/.agents/skills/`)** (a.l. `find-skills`, `ai-first-engineering`).
  - Bila menemukan gap kemampuan atau domain baru, gunakan `find-skills` (`npx skills find <query>`); skill baru yang cocok wajib diinstal **lokal di proyek** (`npx skills add <pkg> -y`, **tanpa `-g`**) melalui `main` agar ikut terkelola di `.agents/skills/`.
- **Agy Orchestrator (`antigravity`, local `main`)**:
  - Satu-satunya Orchestrator, pemegang kendali `src/dev_profile_assembly/main.rb`, `TASKS.md`, `LESSONS.md`, `DECISIONS.md`, `tests/sketchup_smoke/run_all.rb`, dan satu-satunya pemegang akses **SketchUp Desktop MCP**.
  - Bertanggung jawab atas perencanaan (`SPEC.md`, `TASKS.md`), peluncuran thread live via MCP `t3-code`, integrasi ke `main`, wiring `main.rb`, verifikasi live SketchUp MCP (`[AGY-MCP]`), dan fase Compound.
- **Agy / Neon / Hydrogen Worker (`antigravity` CLI/ACP, `gemini-pro-orchestrator-neon`, worktree terisolasi)**:
  - Setiap tugas untuk **Agy**, **Neon**, atau **Hydrogen** (termasuk `[AGY-UI]` dan tugas implementasi Antigravity lainnya) **wajib langsung dibuatkan thread top-level baru di sidebar T3 Code** melalui `t3_thread_launch` dengan:
    - `modelSelection: { instanceId: "antigravity", model: "gemini-pro-orchestrator-neon" }` (**Orchestrator (Neon)**: **Planner = Gemini 4 Neon (Medium)**, **Executor = Gemini 4 Hydrogen (High)**)
    - `workspaceStrategy: { type: "worktree", branch: "worker/<ticket>", baseRef: "main", startFromOrigin: false }`
    - `notifyOnCompletion: true`
  - Tidak boleh dijalankan secara headless via CLI maupun mengedit file `src/` (selain `main.rb`) langsung di `main`; hasil worktree wajib melalui Cross-Review Codex (`reasoningEffort: "high"`) hingga `VERDICT: APPROVED` sebelum di-merge ke `main`.
- **Codex (`codex_2`, `gpt-6.3-astra`, worktree terisolasi)**:
  - `[CODEX-3D]`: implementasi modul geometri 3D presisi dengan `options: { reasoningEffort: "xhigh" }`.
  - **QA / Review**: audit diff & kode dengan `options: { reasoningEffort: "high" }`.
- **Pi (`pi`, `kenari/deepseek-v4-1-flash-1214`, worktree terisolasi)**:
  - `[PI-BUILDER]`, unit test (`tests/unit/*_test.rb`), dan revisi temuan review.
  - **Pola Kecepatan Optimal (Pecah Hingga 5 Agent Pi Paralel Bebas Konflik File)**:
    - **Pi-1 (Lead — `src/` & verifikasi akhir)**: menulis modul `src/...rb` (`options: { thinking: "high" }`, atau `"max"` hanya bila desain inti sangat kompleks), lalu setelah semua subagent selesai menjalankan RuboCop + uji gabungan 1-proses CI ASC & DESC + `git commit`.
    - **Pi-2 s.d. Pi-5 (4 Subagent Paralel via `delegate_task`, `isolation: "shared"`, `thinking: "high"`)**: tiap subagent memegang **1 file terpisah** (~200–350 baris/agent, 0 bentrok file), misalnya:
      - `Pi-2`: shared/local test helper & stub (`tests/unit/test_helper.rb` atau helper khusus)
      - `Pi-3`: unit test happy-path & preset (`tests/unit/<modul>_core_test.rb`)
      - `Pi-4`: unit test edge-case, fail-fast & rollback (`tests/unit/<modul>_edge_test.rb`)
      - `Pi-5`: unit test kompatibilitas & integrasi (`tests/unit/<modul>_compat_test.rb`)
      *(atau jika ticket memiliki beberapa file `src/` independen, distribusikan file `src/` & `tests/` di antara ke-5 agent).*
    - **Revisi temuan review**: pecah paralel antar file jika menyentuh beberapa file, gunakan `options: { thinking: "high" }`.

## Aturan Ketat Isolasi Worktree, Anti Infinite Loop & MCP SketchUp
1. **Gunakan Jalur Native MCP `t3-code` — Thread Baru Langsung di Sidebar**: Jangan membuat skrip dispatcher headless baru di `scripts/`. Gunakan **`t3_thread_launch`** (`workspaceStrategy: { type: "worktree", ... }`) untuk setiap worker & reviewer agar langsung tampil sebagai thread mandiri di sidebar T3 Code (hindari subagent child `delegate_task` tersembunyi kecuali user meminta secara khusus). Gunakan `t3_thread_send`, `t3_thread_wait`, dan `t3_thread_read` untuk koordinasi & revisi.
2. **File Terlarang Worker Worktree (`codex` & `pi`)**:
   - `src/dev_profile_assembly/main.rb`
   - `TASKS.md`
   - `LESSONS.md`
   - `DECISIONS.md`
   - `tests/sketchup_smoke/run_all.rb`
3. **Larangan Keras MCP `sketchup` bagi Worker**: Worker worktree (`codex` maupun `pi`) **DILARANG KERAS** memanggil tool MCP `sketchup` dalam kondisi apa pun. Semua pengujian live SketchUp Desktop wajib diserahkan ke Agy di `main`.
4. **Guard Anti Infinite Loop**: Komunikasi otomatis antar-thread (`Codex ↔ Pi`) dibatasi **maksimal 2x roundtrip per ticket**. Jika setelah 2x roundtrip masih belum tuntas atau muncul blocker, worker wajib berhenti dan melaporkan status + ringkasan temuan kembali ke Agy.
5. **Larangan Fallback Implementasi oleh Agy**: Agy tidak boleh menulis langsung kode backend/geometri bertag `[PI-BUILDER]` atau `[CODEX-3D]` di `main`; wajib didelegasikan ke `pi` atau `codex` melalui MCP `t3-code`.

## Dua Pola Eksekusi Live T3 Code

### Pola 1 (Default): Delegasi Paralel Atomik (`delegate_task`)
Gunakan untuk eksekusi ticket independen secara paralel agar muncul live sebagai child thread dengan worktree terkelola otomatis oleh T3 Code:
1. Panggil `orchestrator_capabilities` **sekali** di awal thread sebelum `delegate_task` pertama.
2. Delegasikan tugas atomik dengan brief self-contained (mencantumkan daftar `SKILL.md` wajib baca, lingkup file, kontrak API, kriteria penerimaan, larangan 5 file terlarang + larangan MCP `sketchup`, serta wajib lulus `bundle exec rubocop -c .rubocop.yml src/` dan `tests/unit/*_test.rb`):
   - **Pi Builder / Unit Test / Fix**:
     ```json
     {
       "target": {
         "providerInstanceId": "pi",
         "model": "kenari/deepseek-v4-1-flash-1214",
         "options": { "thinking": "max" }
       },
       "isolation": "worktree",
       "role": "implementation",
       "mode": "async",
       "title": "<ticket>: Pi Builder",
       "task": "<brief self-contained>"
     }
     ```
   - **Codex 3D**:
     ```json
     {
       "target": {
         "providerInstanceId": "codex_2",
         "model": "gpt-6.3-astra",
         "options": { "reasoningEffort": "xhigh" }
       },
       "isolation": "worktree",
       "role": "implementation",
       "mode": "async",
       "title": "<ticket>: Codex 3D",
       "task": "<brief self-contained>"
     }
     ```
   - **Codex QA Review** (setiap review/re-check baru wajib `delegate_task` baru, bukan `t3_thread_send` ke child delegate):
     ```json
     {
       "target": {
         "providerInstanceId": "codex_2",
         "model": "gpt-6.3-astra",
         "options": { "reasoningEffort": "high" }
       },
       "isolation": "worktree",
       "role": "review",
       "mode": "async",
       "title": "<ticket>: Codex Review",
       "task": "<brief audit diff + temuan>"
     }
     ```
3. Jangan polling (`task_status`/`sleep`) saat delegate berjalan; tunggu notifikasi selesai sesuai `next`.

### Pola 2: Kolaborasi 3 Thread Persisten di Sidebar (`t3_thread_launch` + `t3_thread_send`)
Gunakan ketika user meminta kolaborasi interaktif 3 thread persisten yang saling memanggil secara live di sidebar T3 Code:
1. Agy (`main`) meluncurkan thread top-level **Codex** dan **Pi** melalui `t3_thread_launch` dengan `workspaceStrategy: { type: "worktree", branch: "worker/<ticket>", baseRef: "main", startFromOrigin: false }` dan `modelSelection` sesuai spesifikasi terkunci di atas.
2. Agy menyertakan `threadId` ketiga thread (Agy, Codex, Pi) di pesan pembuka agar ketiganya bisa saling berkomunikasi via `t3_thread_send`, menunggu via `t3_thread_wait`, dan membaca respons via `t3_thread_read`.
3. Terapkan **guard anti infinite loop (maksimal 2x roundtrip `Codex ↔ Pi` per ticket)**:
   - Roundtrip 1: `Pi -> Codex` (minta review/bantuan 3D) -> `Codex -> Pi` (temuan/solusi).
   - Roundtrip 2: `Pi -> Codex` (re-check setelah revisi) -> `Codex -> Pi` (verdict final).
   - Setelah verdict `APPROVED` atau mencapai batas 2x roundtrip, lapor balik ke thread Agy (`main`).
4. Selalu sebutkan thread lain dengan `link` verbatim dari hasil tool T3 Code.

## Alur Kerja Lengkap per Fitur

### 1. Fase Plan (Agy di `main`)
- Jalankan audit `.agents/skills/skill-architect/SKILL.md` terlebih dahulu (termasuk cek skill global `~/.agents/skills/` dan gunakan `find-skills` via `npx skills find` bila masuk domain baru yang bisa meningkatkan kualitas tim) sebelum memperbarui `SPEC.md` atau brief tugas.
- Baca `AGENTS.md`, skill SketchUp relevan, `LESSONS.md`, `DECISIONS.md`, dan isi `src/`.
- Susun arsitektur di `SPEC.md` dan pecah daftar tugas atomik di `TASKS.md` dengan tag `[PI-BUILDER]`, `[CODEX-3D]`, `[AGY-UI]`, atau `[AGY-MCP]`.

### 2. Fase Execute & Review (Live di Worktree)
- Jalankan ticket independen secara paralel memakai Pola 1 (`delegate_task`, `isolation: "worktree"`) atau Pola 2 (`t3_thread_launch` + `t3_thread_send`).
- Setiap worker wajib memastikan `bundle exec rubocop -c .rubocop.yml src/` (0 offense) dan seluruh `tests/unit/*_test.rb` (0 failure) lulus di worktree-nya, tanpa menyentuh 5 file terlarang maupun memanggil MCP `sketchup`.
- Untuk perubahan kritikal / geometri 3D, jalankan review silang (`Codex` mereview `Pi`, atau `Pi` mereview `Codex`) dengan batas maksimal 2x roundtrip revisi.

### 3. Fase Integrasi, Wiring & Verifikasi Live SketchUp MCP (Agy di `main`)
- Gabungkan branch worktree ke `main` menggunakan `t3_worktree_handoff` atau `git merge --no-ff` bersih di `main`, lalu bersihkan worktree dan branch sementara.
- Lakukan wiring `src/dev_profile_assembly/main.rb` dan tugas `[AGY-UI]` ringan bila ada.
- Jalankan ulang `bundle exec rubocop -c .rubocop.yml src/` dan seluruh `tests/unit/*_test.rb` di `main` hingga 0 offense / 0 failure.
- **`[AGY-MCP]`**: Reload plugin di SketchUp Desktop via SketchUp MCP, jalankan `tests/sketchup_smoke/run_all.rb`, uji geometri 3D dan 1x `Sketchup.undo`, lalu tandai `[x]` di `TASKS.md`.

### 4. Fase Compound (Setelah Verifikasi MCP Lulus — Agy di `main`)
- Tambahkan skenario regresi baru ke `tests/sketchup_smoke/run_all.rb`.
- Catat pelajaran penting ke `LESSONS.md` dan keputusan arsitektur final ke `DECISIONS.md`.
- Jalankan aturan promosi `skill-architect`: pindahkan pelajaran permanen dari `LESSONS.md` ke `SKILL.md` domain terkait, lalu pangkas `LESSONS.md` agar tetap di bawah 80 baris.
