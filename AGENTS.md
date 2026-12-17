# Aturan Wajib Plugin SketchUp Profile Assembly

1. Target runtime adalah SketchUp Desktop Ruby 3.2. Dilarang memakai gem eksternal di dalam folder src/.
2. Semua kode wajib berada di dalam namespace `module DevName::ProfileAssembly`. Dilarang membuat variabel/method global atau monkey-patch kelas bawaan Ruby/SketchUp.
3. File root `src/dev_profile_assembly.rb` HANYA berisi registrasi `SketchupExtension`.
4. Gunakan `Sketchup.require 'dev_profile_assembly/...'` tanpa ekstensi `.rb` agar aman saat dienkripsi `.rbe`.
5. Setiap modifikasi geometri wajib dibungkus `model.start_operation('Nama', true)` dan `model.commit_operation` dengan blok `rescue` yang memanggil `model.abort_operation`.
6. Satuan internal SketchUp adalah Inci. Selalu lakukan konversi eksplisit (`.mm`, `.m`, `.to_mm`).
7. Tugas dianggap selesai hanya jika `bundle exec rubocop -c .rubocop.yml src/` (dan `tests/unit/*_test.rb`) lulus dengan 0 offense / 0 failure.
8. Sebelum mulai menulis atau mengaudit kode, wajib baca seluruh `SKILL.md` yang tercantum di brief tugas (atau `.tmp/handoff-<ticket>.md` / `.tmp/handoff.md`) bersama `LESSONS.md` dan `DECISIONS.md`.
9. **Orkestrasi Live Native T3 Code (`t3-code` MCP) & Isolasi Worktree**:
   - **Jalur Utama**: Gunakan MCP bawaan `t3-code` secara live (bukan membuat skrip headless baru di `scripts/`):
     - **Pola 1 (Default — Delegasi Paralel Atomik)**: `delegate_task` dengan `isolation: "worktree"`.
     - **Pola 2 (Kolaborasi 3 Thread Persisten di Sidebar)**: `t3_thread_launch` (`workspaceStrategy: { type: "worktree", ... }`) + `t3_thread_send` + `t3_thread_read` / `t3_thread_wait`.
   - **Spesifikasi Default Worker (Terkunci)**:
     - **Agy (`antigravity`, local `main`)**: satu-satunya Orchestrator dan pemegang kendali `src/dev_profile_assembly/main.rb`, `TASKS.md`, `LESSONS.md`, `DECISIONS.md`, `tests/sketchup_smoke/run_all.rb`, serta verifikasi live **SketchUp Desktop MCP**.
     - **Codex (`codex`, `gpt-6.3-astra`, worktree)**: `reasoningEffort: "xhigh"` untuk `[CODEX-3D]`, `reasoningEffort: "high"` untuk QA/Review.
     - **Pi (`pi`, `kenari/deepseek-v4-1-flash-1214`, `thinking: "max"`, worktree)**: untuk `[PI-BUILDER]`, unit test, dan revisi.
   - **Guard Anti Infinite Loop**: Komunikasi otomatis antar-thread (`Codex ↔ Pi`) dibatasi **maksimal 2x roundtrip per ticket** sebelum wajib lapor balik ke Agy.
   - **Larangan Keras Worker Worktree (`codex` & `pi`)**:
     - **DILARANG** menyentuh file berikut di dalam worktree:
       - `src/dev_profile_assembly/main.rb`
       - `TASKS.md`
       - `LESSONS.md`
       - `DECISIONS.md`
       - `tests/sketchup_smoke/run_all.rb`
     - **DILARANG KERAS** memanggil tool MCP `sketchup` (seluruh verifikasi live SketchUp Desktop hanya boleh dijalankan oleh Agy di `main`).
   - Integrasi hasil worktree ke `main` dilakukan oleh Agy melalui `t3_worktree_handoff` atau `git merge --no-ff` bersih di `main`, dilanjutkan wiring `main.rb`, verifikasi live SketchUp MCP (`tests/sketchup_smoke/run_all.rb`), pembaruan `TASKS.md`, dan fase Compound (`LESSONS.md`, `DECISIONS.md`).
