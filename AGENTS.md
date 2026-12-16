# Aturan Wajib Plugin SketchUp Profile Assembly

1. Target runtime adalah SketchUp Desktop Ruby 3.2. Dilarang memakai gem eksternal di dalam folder src/.
2. Semua kode wajib berada di dalam namespace `module DevName::ProfileAssembly`. Dilarang membuat variabel/method global atau monkey-patch kelas bawaan Ruby/SketchUp.
3. File root `src/dev_profile_assembly.rb` HANYA berisi registrasi `SketchupExtension`.
4. Gunakan `Sketchup.require 'dev_profile_assembly/...'` tanpa ekstensi `.rb` agar aman saat dienkripsi `.rbe`.
5. Setiap modifikasi geometri wajib dibungkus `model.start_operation('Nama', true)` dan `model.commit_operation` dengan blok `rescue` yang memanggil `model.abort_operation`.
6. Satuan internal SketchUp adalah Inci. Selalu lakukan konversi eksplisit (`.mm`, `.m`, `.to_mm`).
7. Tugas dianggap selesai hanya jika `bundle exec rubocop src/` lulus dengan 0 offense.
8. Sebelum mulai menulis atau mengaudit kode, wajib baca seluruh `SKILL.md` yang tercantum di header `.tmp/handoff.md` bersama `LESSONS.md` dan `DECISIONS.md`.
