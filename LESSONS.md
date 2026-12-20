# LESSONS - Profile Assembly

1. **SketchUp `Length` bukan subclass `Float` dan `.mm` selalu dipakai di boundary konversi**:
   Di runtime SketchUp Desktop, `100.mm` mengembalikan objek `Length`, bukan `Float`. Operasi numerik seperti `.finite?` atau `**` pada `Length` bisa gagal jika tidak dikonversi lewat `.mm.to_f` untuk perhitungan matematis internal (tetap gunakan `.mm` / `.to_mm` secara eksplisit di setiap batas konversi).

2. **`Geom::BoundingBox#height` dan `#depth` di SketchUp API berkebalikan dengan konvensi Z-up**:
   Pada SketchUp Ruby API, `bounds.width` adalah sumbu **X**, `bounds.height` adalah sumbu **Y**, dan `bounds.depth` adalah sumbu **Z**. Untuk verifikasi dimensi 3D yang bebas ambigu dalam skrip uji atau UI, hitung eksplisit `(bounds.max.x - bounds.min.x)`, `(bounds.max.y - bounds.min.y)`, dan `(bounds.max.z - bounds.min.z)`.

3. **Toleransi geometri dan triangulasi quad di belokan 3D compound harus selaras dengan toleransi `0.001"` SketchUp**:
   Menggunakan toleransi lebih kecil dari `0.001"` (~`0.0254 mm`) membuat profil/jalur lolos validasi namun kolaps saat `entities.add_face`. Selain itu, pada pertemuan jalur menanjak (ramp) dengan belokan horizontal 90°, dua penampang Z-up yang diproyeksikan ke bidang miter yang sama tidak selalu berhimpit; meratakan ring bersama (`shared_ring`) disertai triangulasi quad non-planar menghasilkan mesh `manifold? == true` tanpa retak maupun penyekat internal.

4. **Kualifikasi `::UI` dan `$LOAD_PATH` saat memuat `main.rb`**:
   Di dalam `module DevName::ProfileAssembly`, selalu gunakan `::UI` (root SketchUp `UI`) untuk `::UI::Command`, `::UI::Toolbar`, `::UI.menu`, dan `::UI.messagebox` agar tidak tertimpa ketika `DevName::ProfileAssembly::UI` didefinisikan. Selain itu, ketika me-reload modul di luar Extension Manager (mis. via MCP/Console), pastikan folder `src/` ada di `$LOAD_PATH` sebelum `Sketchup.require 'dev_profile_assembly/...'`.

5. **Unit test lintas-OS dan urutan pemuatan 1-proses CI (`tests/unit/*_test.rb`)**:
   Di Windows, flag CLI `-Ilib:src:tests` dipisahkan titik koma (`;`), sedangkan CI Linux memakai `:`. Menambahkan `File.expand_path('../../src', __dir__)` ke `$LOAD_PATH` di dalam file test menjaga eksekusi konsisten lintas OS. Selain itu, selalu jalankan seluruh `tests/unit/*_test.rb` dalam 1 proses Ruby pada urutan **ASC dan DESC** untuk menangkap benturan stub `Sketchup::Group` / `Sketchup::Model` / `Geom::Vector3d` antar-file test.

6. **Validasi reuse `ComponentDefinition` parametrik & isolasi raw edge smoke test**:
   Memeriksa metadata atau bounding box saja saat reuse definisi parametrik tidak cukup karena bentuk/taper/normal terbalik dengan bounds identik masih bisa lolos; verifikasi topologi exact, dimensi total `<= 0.001"`, orientasi normal keluar tiap face, dan sufiks kanonis `_([1-9]\d*)` sebelum reuse. Pada smoke test live (`tests/sketchup_smoke/run_all.rb`), raw edge yang diletakkan di `model.active_entities` sebaiknya di-offset dari `z = 0` agar tidak membelah edge existing di model kerja saat di-undo.

7. **Preflight kepemilikan model, return value `entities.clear!`, dan toleransi persistensi v2.0 sebelum transaksi**:
   Pada orkestrator `rebuild_group`, wajib verifikasi `group.model == model` sebelum transaksi agar tidak memodifikasi grup di luar transaksi pemiliknya, serta periksa nilai balik `entities.clear!` dan kekosongan koleksi sebelum membangun ulang agar geometri lama & baru tidak tercampur. Untuk `build_from_path`, preflight wajib menyelaraskan toleransi jarak seluruh pasangan vertex (`0.03 mm` presisi mikrometer) dengan `AttributeStore` v2.0 dan tetap memvalidasi komponen aktif walau 0 stasiun agar tidak tercipta assembly yang gagal di-reload.

8. **Target Lock `(target_entity_id, target_model_id)` & Gating Respons Asinkron pada `HtmlDialog` Bridge**:
   Pada aksi `update_assembly`, selalu wajibkan pasangan `Integer` (`target_entity_id` dan `target_model_id`) yang cocok persis di JS maupun Ruby sebelum memanggil `rebuild_group`, agar pergantian seleksi atau model tanpa Load ulang tidak menimpa grup yang salah. Selain itu, semua callback asinkron UI (`load_selected_assembly`, `load_assembly_preset`) wajib memakai monotonic `request_id` sekali pakai dan membungkus `window.sketchup[cb]` dengan `try/catch` agar respons basi/duplikat atau exception sinkron tidak merusak editor maupun mengunci tombol Build permanen.

9. **Atomic Replace Aman Windows, Validasi AST `Ripper`, & Argumen `request_id` Terpisah**:
   Jangan pernah memakai fallback `File.delete(target)` sebelum `File.rename(tmp, target)` (jika rename kedua gagal, data lama hilang); gunakan satu `File.rename` dan bersihkan temp di `ensure`. Untuk audit statis Ruby (`build_rbz.rb`), gunakan `Ripper` AST (bukan regex) agar komentar tidak false-positive, sementara bypass seperti `module ::ProfileAssembly` dan `(::Sketchup).require` tertangkap. Di bridge `HtmlDialog`, kirim `request_id` sebagai argumen terpisah dari JSON string agar error parsing JSON tetap bisa memulihkan lock UI tanpa meloloskan respons basi.
