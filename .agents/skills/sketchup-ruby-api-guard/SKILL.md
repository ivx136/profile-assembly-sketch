---
name: sketchup-ruby-api-guard
description: Aturan teknis wajib SketchUp Desktop Ruby 3.2 API untuk mencegah bug geometri 3D, salah satuan inci/mm, crash undo stack, dan kebocoran namespace pada plugin Profile Assembly.
---

# SketchUp Ruby API Guard (Profile Assembly)

- Target runtime: SketchUp Desktop Ruby 3.2. Dilarang memakai gem eksternal di `src/`.
- Semua kode wajib di dalam `module DevName::ProfileAssembly`. Dilarang membuat variabel global atau monkey-patch kelas bawaan.
- Satuan internal SketchUp selalu Inci. Beri akhiran satuan eksplisit di JSON (`offset_x_mm`, `height_mm`) dan konversi dengan `.mm` atau `.m`.
- Validasi vektor dengan `vector.valid?` sebelum `.normalize` atau `.cross`; bandingkan titik/vektor dengan toleransi bawaan `Geom`.
- Bungkus setiap modifikasi model dalam `model.start_operation('Profile Assembly: Build', true)` dan `commit_operation` dengan `rescue` yang memanggil `abort_operation`.
- Hindari `face.followme` untuk jalur 3D menanjak; gunakan Z-up mitered sweep (`Geom.intersect_line_plane`) dan pastikan normal `Face` konsisten.
- Simpan parameter JSON di AttributeDictionary `'DevName_ProfileAssembly'` pada root `Sketchup::Group` dan jaga hanya 1 instance `UI::HtmlDialog` aktif.