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

## 5. `UI::DialogController` Singleton, Preview SVG DOM & Ikon PDF Biner
- **Keputusan**: `UI::DialogController` mengelola satu instance `::UI::HtmlDialog` dengan guard `@ready`/`@building` dan allowlist `ALLOWED_HANDLERS`; `dialog.html` bekerja 100% offline dengan DOM SVG Y-down dan `textContent`; ikon `profile_assembly.pdf` dilindungi dengan `.gitattributes` (`*.pdf binary`).
- **Alasan**: Mencegah callback hilang setelah jendela ditutup, mencegah double-submit atau XSS di DOM, serta menjaga offset `xref` PDF macOS agar tidak rusak oleh konversi CRLF Git di Windows.

## 6. Skema Multi-Member v2.0 (`AssemblySpec`) & Coexistence `AttributeStore`
- **Keputusan**: Menambahkan `AssemblySpec` (`ProfileMemberSpec`, `ComponentMemberSpec`, `SpanMemberSpec`, dengan 3 preset bawaan `simple_railing`, `fence_panel`, `curb_guardrail`) memakai `AssemblySpec::Coercion` ketat (tolak key tak dikenal/duplikat, boolean non-eksplisit, angka non-finite, UTF-8/JSON escape rusak, serta referensi `source_component_member` mati), dan memperluas `AttributeStore` dengan `SCHEMA_VERSION_V2 = '2.0'` (`kind: 'assembly'`, pengecekan jarak titik presisi mikrometer `V2_COORD_SCALE` + toleransi `0.03 mm`, serta `load_any`) tanpa mengubah kontrak `'1.0'` milik M1.
- **Alasan**: Menjaga data M1 tetap 100% dapat dibaca berdampingan dengan assembly M2, mencegah korupsi data saat round-trip JSON, dan memastikan kegagalan baca pada metadata korup mengembalikan `nil` secara aman.

## 7. `PathSampler`, Shared `PathGeometry` & `MiterSweep.build_into`
- **Keputusan**: Menyatukan perhitungan frame Z-up dan validasi spasi vertex bersama ke modul internal `Core::Geometry::PathGeometry` (dibagikan antara `MiterSweep` dan `PathSampler`); `PathSampler` membentuk transformasi `Geom::Transformation.axes` tangan-kanan ketat (`x_axis = right`, `y_axis = forward`, `z_axis = up`, `det > 0`) dan memotong `SpanInterval` secara geometris per segmen agar aman pada jalur yang dipangkas; `MiterSweep.build_into` membangun grup ke `target_entities` tanpa transaksi undo internal sementara `MiterSweep.build` membuka transaksi M1 tunggal hanya setelah `prepare_mesh` lulus preflight.
- **Alasan**: Menjamin keselarasan frame segmen vertikal murni antara sweep dan tiang, mencegah instance komponen ter-mirror, mendukung sub-interval bentang pada jalur setback, serta memusatkan kepemilikan transaksi 1x `Sketchup.undo` di pemanggil terluar.

## 8. `ComponentPlacer`, `SpanBuilder` & Validasi Reuse Definisi Parametrik
- **Keputusan**: Mengimplementasikan `Core::Geometry::ComponentPlacer` dan `Core::Geometry::SpanBuilder` dengan pola `build_into` murni (0 panggilan `start_operation`/`commit_operation`/`abort_operation`/`purge_unused`), preflight fail-fast (`det > 0`, koordinat finite, toleransi dimensi & chord `> 0.001"`, definisi `definition` hilang/invalid, dan validasi `interval.right` finite sebelum mutasi), reuse definisi parametrik deterministik (`PA_Box_*` / `PA_Cyl_*` + sufiks kanonis `_([1-9]\d*)`) yang memverifikasi metadata + topologi exact + dimensi total + orientasi normal keluar tiap face, sub-group manifold per prisma pada `'panel'` & `'picket_rail'`, delegasi `'custom_profile'` ke `MiterSweep.build_into(..., save_metadata: false)` via salinan `ProfileSpec`, serta wiring `Sketchup.require` tanpa `.rb` di `main.rb`.
- **Alasan**: Mencegah definisi/grup yatim saat kegagalan atau `1x Sketchup.undo`, menjaga seluruh geometri 3D tetap `manifold? == true` pada L-path, 3D ramp (sloped/stepped), dan closed loop, serta menjaga kompatibilitas penuh `.rbe`.

## 9. `Core::AssemblyBuilder` Sebagai Pemilik Transaksi Tunggal M2
- **Keputusan**: Mengimplementasikan `Core::AssemblyBuilder` (`build_from_selection`, `build_from_edges`, `build_from_path`, `rebuild_group`) sebagai satu-satunya pemilik transaksi undo terluar untuk Milestone 2 (`1x start_operation`, cek return `start_operation`/`commit_operation`, `abort_operation` di `rescue`, tanpa `purge_unused`). Seluruh validasi dijalankan sebelum transaksi: kepemilikan `group.model == model`, metadata v2.0, toleransi penyimpanan `AttributeStore` v2.0 (`0.03 mm`, semua pasangan vertex), trimming setback, validasi semua member aktif (termasuk komponen ber-0 stasiun), dan pemeriksaan return value `entities.clear!` + kekosongan entitas saat rebuild. Geometri didelegasikan murni lewat `MiterSweep.build_into`, `ComponentPlacer.build_into`, dan `SpanBuilder.build_into`, lalu di-wire via `Sketchup.require 'dev_profile_assembly/core/assembly_builder'` di `main.rb`.
- **Alasan**: Menjamin 1x `Sketchup.undo` menghapus atau memulihkan seluruh assembly beserta definisi parametriknya tanpa menyisakan entitas/definisi yatim, mempertahankan objek & transformasi root group saat rebuild, serta menjaga kompatibilitas 100% dengan M1 (`Core::Builder` & metadata v1.0).

## 10. Perluasan `UI::DialogController` & `dialog.html` Mode Ganda M1/M2
- **Keputusan**: Memperluas `UI::DialogController` dan `dialog.html` dengan mode switcher `Single Profile` | `Assembly`, preset assembly (`simple_railing`, `fence_panel`, `curb_guardrail`), editor dinamis 3 kategori member (profile, component, span termasuk preservasi `profile_spec` opsional pada span non-custom), combined 2D Z-up SVG preview (proyeksi 24-titik ring untuk silinder terotasi), koleksi JS aman-prototype (`Set`/`Map`), target lock ketat `{ target_entity_id, target_model_id }` (keduanya wajib `Integer` dan cocok eksplisit) untuk `update_assembly`, serta gating `request_id` sekali pakai + `try/catch` bridge untuk mencegah stale response dan stuck lock.
- **Alasan**: Menjaga 100% kompatibilitas mundur M1, bekerja 100% offline tanpa DOM injection sink, mencegah penimpaan grup/model yang salah saat Update Assembly, dan menjaga pengalaman UI tetap responsif & deterministik di SketchUp Desktop.
