# LESSONS - Profile Assembly

1. **SketchUp `Length` bukan subclass `Float` dan `.mm` selalu dipakai di boundary konversi**:
   Di runtime SketchUp Desktop, `100.mm` mengembalikan objek `Length`, bukan `Float`. Operasi numerik seperti `.finite?` atau `**` pada `Length` bisa gagal jika tidak dikonversi lewat `.mm.to_f` untuk perhitungan matematis internal (tetap gunakan `.mm` / `.to_mm` secara eksplisit di setiap batas konversi).

2. **`Geom::BoundingBox#height` dan `#depth` di SketchUp API berkebalikan dengan konvensi Z-up**:
   Pada SketchUp Ruby API, `bounds.width` adalah sumbu **X**, `bounds.height` adalah sumbu **Y**, dan `bounds.depth` adalah sumbu **Z**. Untuk verifikasi dimensi 3D yang bebas ambigu dalam skrip uji atau UI, hitung eksplisit `(bounds.max.x - bounds.min.x)`, `(bounds.max.y - bounds.min.y)`, dan `(bounds.max.z - bounds.min.z)`.

3. **Toleransi geometri dan triangulasi quad di belokan 3D compound harus selaras dengan toleransi `0.001"` SketchUp**:
   Menggunakan toleransi lebih kecil dari `0.001"` (~`0.0254 mm`) membuat profil/jalur lolos validasi namun kolaps saat `entities.add_face`. Selain itu, pada pertemuan jalur menanjak (ramp) dengan belokan horizontal 90°, dua penampang Z-up yang diproyeksikan ke bidang miter yang sama tidak selalu berhimpit; meratakan ring bersama (`shared_ring`) disertai triangulasi quad non-planar menghasilkan mesh `manifold? == true` tanpa retak maupun penyekat internal.

4. **Kualifikasi `::UI` dan `$LOAD_PATH` saat memuat `main.rb`**:
   Di dalam `module DevName::ProfileAssembly`, selalu gunakan `::UI` (root SketchUp `UI`) untuk `::UI::Command`, `::UI::Toolbar`, `::UI.menu`, dan `::UI.messagebox` agar tidak tertimpa ketika `DevName::ProfileAssembly::UI` didefinisikan. Selain itu, ketika me-reload modul di luar Extension Manager (mis. via MCP/Console), pastikan folder `src/` ada di `$LOAD_PATH` sebelum `Sketchup.require 'dev_profile_assembly/...'`.

5. **Unit test lintas-OS untuk Ruby `tests/unit/*_test.rb`**:
   Di Windows, flag CLI `-Ilib:src:tests` dipisahkan titik koma (`;`), sedangkan CI Linux memakai `:`. Menambahkan `File.expand_path('../../src', __dir__)` ke `$LOAD_PATH` di dalam file test menjaga `tests/unit/*_test.rb` berjalan konsisten baik di Windows lokal maupun GitHub Actions Linux.
