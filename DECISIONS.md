# DECISIONS - Profile Assembly

## 1. Z-up Mitered Sweep Menggantikan `face.followme`
- **Keputusan**: Seluruh sweep profil 2D di Milestone 1 menggunakan Z-up local frames `(right, up, tangent)` dan proyeksi `Geom.intersect_line_plane` pada bidang miter tiap simpul jalur (`Core::Geometry::MiterSweep`), bukan `face.followme`.
- **Alasan**: `face.followme` memuntir profil secara aksial (Frenet-Serret twist) pada jalur 3D menanjak/ramp dan tidak konsisten pada sambungan vertikal.

## 2. Triangulasi Quad Non-Planar & Shared Miter Ring pada Compound Bend
- **Keputusan**: Jika 4 sudut quad sisi segmen melebihi `PLANAR_TOLERANCE_IN = 0.001"`, sisi dipecah menjadi 2 segitiga dengan diagonal di-soften & smooth; pada compound 3D miter di mana ring datang dan keluar berbeda karena kemiringan ramp, ring disatukan melalui `shared_ring` sebelum membangun face.
- **Alasan**: Menjamin hasil grup selalu kedap air (`group.manifold? == true`), bebas celah di sudut 3D, dan tanpa face penyekat internal pada loop tertutup.

## 3. Skema Parameter Imutabel & Validasi Ketat (`ProfileSpec` + `AttributeStore`)
- **Keputusan**: `ProfileSpec` menggunakan `attr_reader` (tanpa public setter mutasi tak tervalidasi), menuntut key dikenal pada `from_hash`, menormalisasi orientasi CCW relatif terhadap titik pertama sebelum offset besar, dan menyimpan metadata JSON versi `'1.0'` pada AttributeDictionary `'DevName_ProfileAssembly'` di dalam transaksi `model.start_operation('Profile Assembly: Build', true)` yang sama.
- **Alasan**: Mencegah kebocoran validasi, hilangnya presisi floating-point pada koordinat jauh dari origin, dan memastikan 1x `Sketchup.undo` mengembalikan model tanpa grup maupun definisi komponen yatim.

## 4. `Core::Builder` Sebagai Fasad Tanpa Transaksi Ganda & Wiring `main.rb`
- **Keputusan**: `Core::Builder` hanya memvalidasi argumen, mengekstrak `PathData` via `PathExtractor`, dan mendelegasikan transaksi undo tunggal ke `MiterSweep.build`; sementara `main.rb` memuat modul via `Sketchup.require` tanpa `.rb`, mengecek `.rb`/`.rbe` untuk `dialog_controller` agar aman sebelum UI hadir, serta menggunakan `::UI` dan satu `::UI::Command` bersama untuk menu dan toolbar.
- **Alasan**: Menghindari transaksi `start_operation` bersarang yang merusak 1x `Sketchup.undo`, menjaga kompatibilitas `.rbe`, dan mencegah konflik konstanta dengan `DevName::ProfileAssembly::UI`.
