# Aturan Wajib Plugin SketchUp Profile Assembly

1. Target runtime adalah SketchUp Desktop Ruby 3.2. Dilarang memakai gem eksternal di dalam folder src/.
2. Semua kode wajib berada di dalam namespace `module DevName::ProfileAssembly`. Dilarang membuat variabel/method global atau monkey-patch kelas bawaan Ruby/SketchUp.
3. File root `src/dev_profile_assembly.rb` HANYA berisi registrasi `SketchupExtension`.
4. Gunakan `Sketchup.require 'dev_profile_assembly/...'` tanpa ekstensi `.rb` agar aman saat dienkripsi `.rbe`.
5. Setiap modifikasi geometri wajib dibungkus `model.start_operation('Nama', true)` dan `model.commit_operation` dengan blok `rescue` yang memanggil `model.abort_operation`.
6. Satuan internal SketchUp adalah Inci. Selalu lakukan konversi eksplisit (`.mm`, `.m`, `.to_mm`).
7. Tugas dianggap selesai hanya jika `bundle exec rubocop -c .rubocop.yml src/` (dan `tests/unit/*_test.rb`) lulus dengan 0 offense / 0 failure.
8. Sebelum mulai menulis atau mengaudit kode, wajib baca seluruh `SKILL.md` yang tercantum di brief tugas (atau `.tmp/handoff-<ticket>.md` / `.tmp/handoff.md`) bersama `LESSONS.md` dan `DECISIONS.md`.
9. **Continuous Improvement & Skill Discovery (`find-skills`) untuk Agy, Codex & Pi**:
   - **Agy, Codex, dan Pi** wajib proaktif memeriksa dan **memakai** seluruh skill relevan yang tersedia baik di **proyek (`.agents/skills/`)** (termasuk `sketchup-ruby-api-guard`, `sketchup-ew-compliance`, `sketchup-assembly-engine`, `sketchup-review-extension`, `code-review-and-quality`, `requesting-code-review`, `receiving-code-review`, `sketchup-htmldialog-bridge`, `sketchup-create-toolbar-icon`) maupun di **global (`~/.agents/skills/`)** (seperti `find-skills`, `ai-first-engineering`, dll.), selama tidak bertentangan dengan aturan SketchUp Desktop Ruby 3.2.
   - **Penemuan Skill Proaktif**: Saat memasuki domain/masalah baru atau butuh peningkatan kualitas engineering/review/testing, Agy, Codex, dan Pi didorong memakai skill global `find-skills` (`~/.agents/skills/find-skills/SKILL.md` — `npx skills find <query>`) untuk menemukan skill ekosistem yang sesuai dan terkurasi (sumber tepercaya, tidak duplikat, kompatibel SketchUp Ruby 3.2).
   - **Wajib Install Lokal di Proyek (Bukan Global)**: Setiap skill baru yang cocok wajib dipasang **di proyek ini** (`npx skills add <owner/repo@skill> -y`, **TANPA flag `-g`**) agar tersimpan di `.agents/skills/` proyek (bukan global). Untuk worker worktree (`codex`/`pi`), laporkan rekomendasi skill baru ke Agy agar dipasang bersih di `main` (atau install lokal di proyek tanpa menyentuh file terlarang).
10. **Orkestrasi Live Native T3 Code (`t3-code` MCP) & Isolasi Worktree**:
   - **Jalur Utama**: Gunakan MCP bawaan `t3-code` secara live dengan **thread baru langsung di sidebar** (`t3_thread_launch` + `workspaceStrategy: { type: "worktree", ... }` + `t3_thread_send` + `t3_thread_read`/`t3_thread_wait`) agar setiap worker & reviewer tampil transparan di sidebar T3 Code (jangan membuat skrip headless baru di `scripts/`, dan hindari subagent child `delegate_task` tersembunyi kecuali diminta khusus).
   - **Spesifikasi Default Worker (Terkunci)**:
     - **Agy Orchestrator (`antigravity`, local `main`)**: satu-satunya Orchestrator dan pemegang kendali `src/dev_profile_assembly/main.rb`, `TASKS.md`, `LESSONS.md`, `DECISIONS.md`, `tests/sketchup_smoke/run_all.rb`, serta verifikasi live **SketchUp Desktop MCP**.
     - **Agy / Neon / Hydrogen Worker (`antigravity` CLI/ACP, `gemini-pro-orchestrator-neon`, worktree)**: setiap tugas implementasi untuk Agy, Neon, atau Hydrogen (termasuk `[AGY-UI]` dan tugas fitur Antigravity lainnya) **wajib langsung dibuatkan thread baru di sidebar T3 Code** (`t3_thread_launch`, `modelSelection: { instanceId: "antigravity", model: "gemini-pro-orchestrator-neon" }`, `workspaceStrategy: { type: "worktree", branch: "worker/<ticket>", baseRef: "main", startFromOrigin: false }`, `notifyOnCompletion: true`) agar berjalan memakai **Orchestrator (Neon)** dengan konfigurasi **Planner = Gemini 4 Neon (Medium)** dan **Executor = Gemini 4 Hydrogen (High)** (dilarang menjalankan `agy` secara headless maupun mengedit `src/` non-`main.rb` langsung di `main`).
     - **Codex (`codex_2`, `gpt-6.3-astra`, worktree)**: `reasoningEffort: "xhigh"` untuk `[CODEX-3D]`, `reasoningEffort: "high"` untuk QA/Review.
     - **Pi (`pi`, `kenari/deepseek-v4-1-flash-1214`, worktree)**: untuk `[PI-BUILDER]`, unit test, dan revisi. Pecah tugas Pi menjadi **hingga 5 agent Pi paralel tanpa bentrok file** (`thinking: "high"` default; `"max"` hanya bila desain inti sangat kompleks): misal 1 Lead (`src/` + integrasi akhir, RuboCop, uji ASC/DESC, commit) + 4 subagent paralel dengan file terpisah (helper/stub, unit test core/happy-path, unit test edge/fail-fast, unit test compat/integrasi; atau pecah modul `src/` independen) agar tiap agent hanya menulis ~200–350 baris dan selesai dalam hitungan menit.
   - **Guard Anti Infinite Loop**: Komunikasi otomatis antar-thread (`Codex ↔ Pi`) dibatasi **maksimal 2x roundtrip per ticket** sebelum wajib lapor balik ke Agy.
   - **Larangan Keras Worker Worktree (`antigravity` worker, `codex`, & `pi`)**:
     - **DILARANG** menyentuh file berikut di dalam worktree:
       - `src/dev_profile_assembly/main.rb`
       - `TASKS.md`
       - `LESSONS.md`
       - `DECISIONS.md`
       - `tests/sketchup_smoke/run_all.rb`
     - **DILARANG KERAS** memanggil tool MCP `sketchup` (seluruh verifikasi live SketchUp Desktop hanya boleh dijalankan oleh Agy di `main`).
   - Integrasi hasil worktree ke `main` dilakukan oleh Agy melalui `t3_worktree_handoff` atau `git merge --no-ff` bersih di `main`, dilanjutkan wiring `main.rb`, verifikasi live SketchUp MCP (`tests/sketchup_smoke/run_all.rb`), pembaruan `TASKS.md`, dan fase Compound (`LESSONS.md`, `DECISIONS.md`).
