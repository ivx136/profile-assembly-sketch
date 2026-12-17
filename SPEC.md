# SPEC - Profile Assembly (Milestone 1: Single Profile Builder)

## 1. Overview & Goal
**Milestone 1 (Single Profile Builder)** membangun ekstensi SketchUp Desktop (Ruby 3.2) yang menyapu profil 2D parametrik sepanjang rangkaian `Sketchup::Edge` terpilih (open polyline maupun closed loop, 2D datar maupun jalur 3D menanjak/ramp/tangga) menggunakan **Z-up mitered sweep** tanpa `face.followme`, dalam satu operasi `Sketchup.undo` yang atomik dan bersih.

## 2. Runtime, Compliance & Guardrails
- **Runtime**: SketchUp Desktop Ruby 3.2. Dilarang memakai gem eksternal di dalam `src/`.
- **Namespace**: Seluruh kode wajib di dalam `module DevName::ProfileAssembly`. Dilarang membuat variabel/method global atau monkey-patch kelas bawaan Ruby/SketchUp.
- **Root file**: `src/dev_profile_assembly.rb` HANYA berisi registrasi `SketchupExtension` (sudah patuh, jangan diubah).
- **Load pattern**: Gunakan `Sketchup.require 'dev_profile_assembly/...'` tanpa ekstensi `.rb` agar aman saat dienkripsi `.rbe`.
- **Resource path**: Resolusi path HTML/aset/ikon wajib menggunakan `File.join(__dir__, ...)`; registrasi menu/toolbar dibungkus `unless file_loaded?(__FILE__)`.
- **Units**: Satuan internal SketchUp selalu Inci. Semua parameter JSON menggunakan akhiran eksplisit (`_mm`, `_deg`) dan dikonversi dengan `.mm` / `.degrees` / `.to_mm`.
- **Geometry & Undo**: Validasi vektor dengan `.valid?` sebelum `.normalize`/`.cross`; setiap modifikasi model wajib dibungkus `model.start_operation('Profile Assembly: Build', true)` dan `model.commit_operation` dengan blok `rescue` yang memanggil `model.abort_operation`.
- **Lint gate**: Wajib lulus `bundle exec rubocop src/` dengan `0 offenses`.

---

## 3. Directory & Module Architecture

```text
src/
├── dev_profile_assembly.rb                         # SketchupExtension registration ONLY
└── dev_profile_assembly/
    ├── main.rb                                     # Submodule loading, Extensions menu, toolbar
    ├── core/
    │   ├── builder.rb                              # DevName::ProfileAssembly::Core::Builder
    │   ├── schema/
    │   │   ├── profile_spec.rb                     # DevName::ProfileAssembly::Core::Schema::ProfileSpec
    │   │   └── attribute_store.rb                  # DevName::ProfileAssembly::Core::Schema::AttributeStore
    │   └── geometry/
    │       ├── path_extractor.rb                   # DevName::ProfileAssembly::Core::Geometry::PathExtractor
    │       └── miter_sweep.rb                      # DevName::ProfileAssembly::Core::Geometry::MiterSweep
    ├── ui/
    │   ├── dialog_controller.rb                    # DevName::ProfileAssembly::UI::DialogController
    │   └── dialog.html                             # Single HtmlDialog UI + live 2D SVG preview
    └── assets/
        └── icons/
            ├── profile_assembly.svg                # Toolbar icon (Windows)
            └── profile_assembly.pdf                # Toolbar icon (macOS)
```

---

## 4. Module Specifications

### 4.1 `Core::Schema::ProfileSpec` (`src/dev_profile_assembly/core/schema/profile_spec.rb`)
Mendefinisikan parameter profil 2D dalam satuan milimeter (mm) dan transformasinya ke koordinat lokal dalam satuan Inci.

- **Fields & Defaults**:
  - `profile_name` (`String`, default `'Rect 100x200'`)
  - `preset` (`String`, salah satu dari `'rect'`, `'l_angle'`, `'c_channel'`, `'baseboard'`, `'custom'`; default `'rect'`)
  - `width_mm` (`Float > 0`, default `100.0`)
  - `height_mm` (`Float > 0`, default `200.0`)
  - `thickness_mm` (`Float > 0`, default `10.0`, dipakai untuk `l_angle`, `c_channel`, `baseboard`)
  - `points_mm` (`Array<Array(Float, Float)>`, titik poligon 2D tertutup sederhana dalam mm; otomatis digenerasi dari preset bila preset != `'custom'`)
  - `anchor` (`String`, salah satu dari `'bottom_center'`, `'bottom_left'`, `'bottom_right'`, `'center'`, `'top_center'`, `'top_left'`, `'top_right'`, `'origin'`; default `'bottom_center'`)
  - `offset_x_mm` (`Float`, default `0.0`)
  - `offset_y_mm` (`Float`, default `0.0`)
  - `rotation_deg` (`Float`, default `0.0`)
  - `mirror_x` (`Boolean`, default `false`)
  - `material_name` (`String`, default `''`)
  - `tag_name` (`String`, default `''`)
  - `soften_angle_deg` (`Float`, default `20.0`)
  - `cap_ends` (`Boolean`, default `true`)
- **Preset Point Generators** (dalam koordinat mm sebelum anchor alignment, orientasi CCW):
  - `rect`: `[[0, 0], [w, 0], [w, h], [0, h]]`
  - `l_angle` (t = `[thickness_mm, w*0.49, h*0.49].min`): `[[0, 0], [w, 0], [w, t], [t, t], [t, h], [0, h]]`
  - `c_channel` (t = `[thickness_mm, w*0.45, h*0.45].min`): `[[0, 0], [w, 0], [w, t], [t, t], [t, h - t], [w, h - t], [w, h], [0, h]]`
  - `baseboard` (chamfer/step atas dengan `t = [thickness_mm, w*0.6].min`, step `s = [t*1.5, h*0.4].min`): `[[0, 0], [w, 0], [w, h - s], [t, h], [0, h]]`
- **Validation (`valid?`, `validate!`)**:
  - `ValidationError < StandardError` jika tidak valid.
  - Wajib `width_mm > 0`, `height_mm > 0`, `thickness_mm > 0` (semua angka finite).
  - `points_mm.size >= 3`, setiap titik pasangan `[Float, Float]` finite, dan luas poligon bertanda `!= 0` (tidak kolinear/degenerate).
  - `anchor` wajib termasuk daftar anchor valid.
- **Coordinate Transform (`to_local_points_in`)**:
  1. Hitung bounding box `min_x, max_x, min_y, max_y` dari `points_mm`.
  2. Geser titik berdasarkan `anchor` sehingga titik anchor berada di `(0, 0)` (untuk `'origin'`, tidak digeser).
  3. Jika `mirror_x == true`, balik `x = -x`.
  4. Terapkan rotasi `rotation_deg` berlawanan arah jarum jam pada `(x, y)`.
  5. Terapkan translasi `(offset_x_mm, offset_y_mm)`.
  6. Konversi tiap koordinat mm ke inci menggunakan `.mm`.
  7. Pastikan orientasi 2D Counter-Clockwise (CCW) via shoelace signed area (`area > 0`); jika `area < 0`, balik urutan array titik.
- **Serialization**:
  - `to_h`, `to_json(*args)`, `.from_hash(hash)`, `.from_json(json_str)` menggunakan Ruby stdlib `json`.

---

### 4.2 `Core::Schema::AttributeStore` (`src/dev_profile_assembly/core/schema/attribute_store.rb`)
Menyimpan dan membaca metadata JSON profil pada root `Sketchup::Group` hasil build.

- **Constants**:
  - `DICTIONARY_NAME = 'DevName_ProfileAssembly'`
  - `SCHEMA_VERSION = '1.0'`
- **Methods**:
  - `.save(group, profile_spec, path_points_in, closed:)`:
    - Simpan ke `group.attribute_dictionary(DICTIONARY_NAME, true)`:
      - `'schema_version'` => `SCHEMA_VERSION`
      - `'profile_json'` => `profile_spec.to_json`
      - `'path_points_mm'` => JSON array `[[pt.x.to_mm, pt.y.to_mm, pt.z.to_mm], ...]`
      - `'closed'` => `closed ? true : false`
  - `.load(group)` -> `Hash` (`{ schema_version:, profile_spec:, path_points_mm:, closed: }`) atau `nil` jika dictionary tidak ada atau tidak valid.
  - `.profile_assembly?(entity)` -> `Boolean` (`entity.is_a?(Sketchup::Group)` dan memiliki `entity.attribute_dictionary(DICTIONARY_NAME)` dengan `'profile_json'`).

---

### 4.3 `Core::Geometry::PathExtractor` (`src/dev_profile_assembly/core/geometry/path_extractor.rb`)
Mengekstrak dan memvalidasi urutan titik jalur dari `Sketchup::Selection` atau koleksi entitas berisi `Sketchup::Edge`.

- **Types & Errors**:
  - `PathError < StandardError`
  - `PathData = Struct.new(:points, :closed, :segment_count, keyword_init: true)`
    - `points`: `Array<Geom::Point3d>` (dalam inci, berurutan). Untuk loop tertutup, titik awal tidak diduplikasi di akhir (`points.size == segment_count`).
    - `closed`: `Boolean`
    - `segment_count`: `Integer`
- **Rules & Validation (`.extract(entities)`)**:
  1. Ambil semua `Sketchup::Edge` yang `edge.valid?` dan tidak berpanjang nol (`edge.start.position != edge.end.position`).
  2. Jika kosong -> raise `PathError, 'Select at least one valid non-zero edge.'`.
  3. Bangun graf adjacency berbasis `Sketchup::Vertex` (atau posisi `Point3d` dengan toleransi `Geom` bila vertex terpisah secara objek namun berhimpit). Untuk efisiensi dan akurasi SketchUp, kelompokkan berdasarkan `Sketchup::Vertex` (dan merge endpoint dengan toleransi `Point3d#==` jika perlu).
  4. Validasi derajat simpul: jika ada simpul dengan `degree > 2` -> raise `PathError, 'Branching paths are not supported. Select a single contiguous path.'`.
  5. Hitung simpul berderajat 1 (endpoints):
     - `0` endpoints -> kandidat closed loop. Mulai traversal dari edge pertama, telusuri tetangga hingga kembali ke titik awal.
     - `2` endpoints -> kandidat open polyline. Mulai traversal dari endpoint pertama (prioritaskan urutan deterministik), telusuri hingga endpoint kedua.
     - Selain `0` atau `2` -> raise `PathError, 'Disconnected or invalid path topology.'`.
  6. Pastikan seluruh edge terpilih terkunjungi (single connected component). Jika jumlah edge terkunjungi != total edge valid -> raise `PathError, 'Disconnected edges detected. Select a single contiguous path.'`.
  7. Kembalikan `PathData.new(points: ordered_points, closed: is_closed, segment_count: edge_count)`.

---

### 4.4 `Core::Geometry::MiterSweep` (`src/dev_profile_assembly/core/geometry/miter_sweep.rb`)
Menyapu profil 2D sepanjang `PathData` menggunakan Z-up mitered sweep murni (tanpa `face.followme`).

- **Error**: `GeometryError < StandardError`
- **Entry point**: `.build(model, path_data, profile_spec)`
  1. Validasi `profile_spec.validate!`, ambil `local_pts = profile_spec.to_local_points_in` (`m = local_pts.size`, `>= 3`).
  2. Ambil `pts = path_data.points`, `closed = path_data.closed`. Validasi `pts.size >= 2` (atau `>= 3` jika `closed`).
  3. **Hitung tangen tiap segmen**:
     - Untuk segmen `i` dari `a = pts[i]` ke `b = pts[(i + 1) % pts.size]` (untuk open path `i = 0...(pts.size - 1)`):
     - `vec = b - a`; raise `GeometryError` jika `!vec.valid?`.
     - `t[i] = vec.normalize`.
  4. **Hitung frame lokal Z-up `(right, up, tangent)` per segmen**:
     - Jika `!t[i].parallel?(Z_AXIS)`:
       - `right = t[i].cross(Z_AXIS)` -> validasi `right.valid?` lalu `.normalize`
       - `up = right.cross(t[i])` -> validasi `up.valid?` lalu `.normalize`
     - Jika `t[i].parallel?(Z_AXIS)` (segmen vertikal murni):
       - Gunakan `prev_right` jika ada, `.valid?`, dan `!prev_right.parallel?(t[i])`; jika tidak, gunakan `X_AXIS`.
       - `up = prev_right.cross(t[i]).normalize` (validasi `.valid?`)
       - `right = t[i].cross(up).normalize` (validasi `.valid?`)
     - Simpan `prev_right = right`.
     - Verifikasi basis tangan-kanan: `right.cross(up)` searah dengan `t[i]`? Perhatikan: jika `right = t.cross(Z)` dan `up = right.cross(t)`, maka `right.cross(up)` searah `t`? Cek: `(t x Z) x ((t x Z) x t)`: misal `t = (1,0,0) = X`, `right = X x Z = -Y = (0,-1,0)`, `up = (-Y) x X = +Z = (0,0,1)`. Maka `right x up = (-Y) x Z = -X` (berlawanan dengan `t`)!
     - **KOREKSI ORIENTASI LOKAL**: Agar profil `(px, py)` di koordinat layar `X = kanan (+right), Y = atas (+up)` saat melihat sepanjang arah `+tangent` membentuk basis tangan-kanan yang benar (`right` ke kanan, `up` ke atas):
       - Jika `t = +X = (1,0,0)` dan `up = +Z = (0,0,1)`, saat menghadap searah `+X` dengan kepala di `+Z`, tangan kanan mengarah ke `-Y` (`t.cross(Z_AXIS)` = `(1,0,0) x (0,0,1)` = `(0,-1,0)`). Jadi `right = t.cross(Z_AXIS)` memang mengarah ke kanan pengamat! Dan `up = right.cross(t)` = `(-Y) x X = +Z` mengarah ke atas.
       - Yang terpenting untuk normal luar sisi: untuk sisi `j -> j+1` pada poligon CCW di bidang `(right, up)`, vektor tepi 2D adalah `(dx, dy) = (p_{j+1}.x - p_j.x, p_{j+1}.y - p_j.y)`. Normal luar 2D dari poligon CCW adalah `(dy, -dx)` dalam koordinat `(right, up)`, yaitu `expected_outward = Geom::Vector3d.linear_combination(dy, right, -dx, up)`.
  5. **Hitung bidang miter `[origin_pt, normal_vec]` di setiap simpul jalur**:
     - Open start (simpul `0`): `[pts[0], t[0]]`
     - Open end (simpul `n - 1`): `[pts[-1], t[-1]]`
     - Interior / closed vertex `k` antara `t_in` dan `t_out`:
       - Jika `t_in.samedirection?(t_out)` -> `[pts[k], t_in]`
       - Jika `t_in.parallel?(t_out)` (berbalik 180 derajat) -> raise `GeometryError, '180-degree reversal in path is not supported.'`
       - Else `sum = t_in + t_out`; validasi `sum.valid?` lalu `n_miter = sum.normalize`; bidang `[pts[k], n_miter]`.
  6. **Proyeksikan penampang profil per segmen ke bidang miter**:
     - Untuk setiap segmen `i`, start point `p_start = pts[i]`, start plane `pl_start`, end plane `pl_end`:
     - Untuk tiap titik profil `(px, py)`:
       - `base = p_start.offset(right, px).offset(up, py)`
       - `pt_a = Geom.intersect_line_plane([base, t[i]], pl_start) || base`
       - `pt_b = Geom.intersect_line_plane([base, t[i]], pl_end) || p_end_base`
  7. **Bangun geometri di dalam transaksi undo atomik**:
     - `model.start_operation('Profile Assembly: Build', true)`
     - Di dalam blok `begin ... rescue StandardError => e; model.abort_operation; raise e`:
       - Buat `group = model.active_entities.add_group`
       - `entities = group.entities`
       - Tambahkan setiap face sisi untuk segmen `i` dan sisi profil `j -> (j+1)%m`:
         - Keempat titik quad: `[a0, a1, b1, b0]`.
         - Cek koplanaritas (`Geom.fit_plane_to_points` atau jarak `b0` ke bidang `(a0, a1, b1) <= 0.001`).
         - Jika koplanar & semua titik unik -> `face = entities.add_face(a0, a1, b1, b0)`.
         - Jika tidak koplanar -> buat 2 segitiga `(a0, a1, b1)` dan `(a0, b1, b0)`, lalu cari edge bersama `(a0, b1)` dan set `edge.soft = true; edge.smooth = true`.
         - Cek `face.normal.dot(expected_outward) < 0` -> panggil `face.reverse!`.
       - **End caps** (jika `!closed && profile_spec.cap_ends`):
         - Start cap dari titik-titik awal segmen `0`: `face = entities.add_face(start_ring)`; jika `face.normal.dot(t[0]) > 0`, panggil `face.reverse!` (normal harus mengarah keluar/berlawanan `t[0]`).
         - End cap dari titik-titik akhir segmen terakhir: `face = entities.add_face(end_ring)`; jika `face.normal.dot(t[-1]) < 0`, panggil `face.reverse!` (normal harus mengarah searah `t[-1]`).
       - **Soften/smooth longitudinal edges**:
         - Untuk setiap edge di `entities` yang memiliki tepat 2 faces dan bukan diagonal triangulasi: hitung sudut dihedral `f1.normal.angle_between(f2.normal)`; jika `<= profile_spec.soften_angle_deg.degrees`, set `edge.soft = true; edge.smooth = true`.
       - Set `group.name = "Profile Assembly: #{profile_spec.profile_name}"`.
       - Terapkan `material_name` (jika tidak kosong & ditemukan di `model.materials`, atau buat/ambil) ke `group.material` (atau jika belum ada di model, abaikan secara aman / jangan crash).
       - Terapkan `tag_name` (jika tidak kosong, `group.layer = model.layers.add(profile_spec.tag_name)`).
       - Simpan metadata via `AttributeStore.save(group, profile_spec, pts, closed: closed)`.
     - `model.commit_operation`
     - Kembalikan `{ group: group, face_count: entities.grep(Sketchup::Face).size, edge_count: entities.grep(Sketchup::Edge).size, closed: closed }`.

---

### 4.5 `Core::Builder` (`src/dev_profile_assembly/core/builder.rb`)
Fasad orkestrasi pemanggilan dari UI maupun pengujian terprogram.

- `.build_from_selection(model, profile_spec)`
  - Memanggil `.build_from_edges(model, model.selection.to_a, profile_spec)`.
- `.build_from_edges(model, edges, profile_spec)`
  - Ekstrak jalur dengan `Core::Geometry::PathExtractor.extract(edges)`.
  - Validasi `profile_spec.validate!`.
  - Bangun geometri dengan `Core::Geometry::MiterSweep.build(model, path_data, profile_spec)`.

---

### 4.6 `UI::DialogController` & `dialog.html` (`src/dev_profile_assembly/ui/`)
Antarmuka `UI::HtmlDialog` single-instance.

- **Single Instance Rule**:
  - Menyimpan `@dialog` di level class/module. Jika `@dialog && @dialog.visible?`, hanya panggil `@dialog.bring_to_front` tanpa membuka jendela ganda.
- **Callbacks**:
  - `ready`: mengirim konfigurasi default & daftar preset/anchor serta status selection saat ini ke JS.
  - `get_selection_info`: membaca `Sketchup.active_model.selection`, menghitung jumlah edge valid dan mencoba preview ringkasan jalur (open/closed, jumlah segmen, atau pesan error).
  - `build_profile(json_payload)`: mem-parse JSON menjadi `ProfileSpec`, memanggil `Core::Builder.build_from_selection(Sketchup.active_model, spec)`, lalu mengirim hasil sukses/error ke UI via `execute_script`.
- **UI Features (`dialog.html`)**:
  - Selector preset (`Rect`, `L-Angle`, `C-Channel`, `Baseboard`, `Custom Points`).
  - Input mm (`width_mm`, `height_mm`, `thickness_mm`, `offset_x_mm`, `offset_y_mm`, `rotation_deg`, `soften_angle_deg`).
  - Anchor selector 9-titik/dropdown (`bottom_center`, `bottom_left`, `bottom_right`, `center`, `top_center`, `top_left`, `top_right`, `origin`).
  - Toggle `mirror_x`, `cap_ends`, serta field opsional `profile_name`, `material_name`, `tag_name`.
  - Live 2D SVG preview penampang lengkap dengan crosshair sumbu `(0, 0)` pada titik anchor dan indikator dimensi.
  - Status selection bar + tombol `Refresh Selection` dan `Build Profile`.

---

### 4.7 Menu, Toolbar & Icons (`src/dev_profile_assembly/main.rb` & `assets/icons/`)
- Memuat semua file via `Sketchup.require 'dev_profile_assembly/...'` tanpa `.rb`.
- Dibungkus `unless file_loaded?(__FILE__)`.
- Menu: `UI.menu('Extensions').add_submenu('Profile Assembly').add_item('Profile Builder...')`.
- Toolbar: `UI::Toolbar.new('Profile Assembly')` dengan `UI::Command` tunggal.
- Ikon: gunakan `Sketchup.platform == :platform_osx ? 'profile_assembly.pdf' : 'profile_assembly.svg'` melalui `File.join(__dir__, 'assets', 'icons', icon_name)`.

---

## 5. Verification Plan (Milestone 1 Gate)
1. **Static Lint**: `bundle exec rubocop src/` lulus dengan `0 offenses`.
2. **Code Review Audit**: Setiap perubahan `[PI-BUILDER]` dan `[AGY-UI]` diaudit via `scripts/dispatch.ps1 -Mode review` dan memperoleh verdict `APPROVED`.
3. **Live SketchUp Desktop MCP Verification (`[AGY-MCP]`)**:
   - Reload plugin di SketchUp Desktop via `eval_ruby`.
   - Uji **2D open L-path**, **3D rising ramp/stair path**, dan **closed rectangular loop**.
   - Verifikasi `group.valid?`, jumlah face > 0, `AttributeStore.load(group)` mengembalikan parameter JSON yang akurat, dan **1x `Sketchup.undo`** menghapus grup hasil build secara bersih.

---

## 6. Milestone 2: Multi-Member Parametric Assembly

### 6.1 Overview & Goal
**Milestone 2 (Multi-Member Parametric Assembly)** memperluas plugin agar mampu membangun assembly parametrik multi-anggota (profil menerus, komponen/tiang berulang, dan bentang antar-tiang) di dalam **satu root `Sketchup::Group`** yang atomik terhadap **1x `Sketchup.undo`**, sambil menjaga kompatibilitas mundur penuh 100% terhadap seluruh API dan data Milestone 1 (`v1.0`).

### 6.2 Tambahan Arsitektur Direktori & Modul
- `src/dev_profile_assembly/core/schema/assembly_spec.rb`: `Core::Schema::ProfileMemberSpec`, `Core::Schema::ComponentMemberSpec`, `Core::Schema::SpanMemberSpec`, `Core::Schema::AssemblySpec`.
- `src/dev_profile_assembly/core/schema/attribute_store.rb`: Perluasan persistensi v2.0 (`SCHEMA_VERSION_V2 = '2.0'`) berdampingan dengan v1.0 (`SCHEMA_VERSION = '1.0'`).
- `src/dev_profile_assembly/core/geometry/path_sampler.rb`: `Core::Geometry::PathSampler` untuk pemangkasan setback panjang busur, generasi stasiun penempatan, transformasi `Geom::Transformation.axes` Z-up (`upright_z` vs sloped), dan interval bentang.
- `src/dev_profile_assembly/core/geometry/miter_sweep.rb`: Penambahan `.build_into(target_entities, model, path_data, profile_spec, save_metadata: false)` tanpa mengubah kontrak `.build`.
- `src/dev_profile_assembly/core/geometry/component_placer.rb`: `Core::Geometry::ComponentPlacer` untuk penempatan `ComponentInstance` dari definisi model atau generator tiang parametrik (`parametric_box`, `parametric_cylinder`) ke `target_entities`.
- `src/dev_profile_assembly/core/geometry/span_builder.rb`: `Core::Geometry::SpanBuilder` untuk membangun panel/bentang miring atau bertingkat antar-stasiun ke `target_entities`.
- `src/dev_profile_assembly/core/assembly_builder.rb`: `Core::AssemblyBuilder` (`build_from_selection`, `build_from_edges`, `rebuild_group`) sebagai pemilik tunggal transaksi undo terluar (`model.start_operation('Profile Assembly: Build Assembly', true)`).
- `src/dev_profile_assembly/ui/dialog_controller.rb` & `dialog.html`: Perluasan UI dengan switcher mode `Single Profile` / `Assembly`, editor daftar anggota & preset assembly, pratinjau SVG gabungan multi-profil, serta aksi Build/Update Assembly.

### 6.3 Kontrak Skema Milestone 2
- **`AssemblySpec`**:
  - `assembly_name` (`String`, default `'Simple Railing'`)
  - `profile_members` (`Array<ProfileMemberSpec>`)
  - `component_members` (`Array<ComponentMemberSpec>`)
  - `span_members` (`Array<SpanMemberSpec>`)
  - `material_name` (`String`, default `''`)
  - `tag_name` (`String`, default `''`)
  - `soften_angle_deg` (`Float`, default `20.0`)
  - Minimal memiliki 1 anggota aktif (`enabled == true`) lintas ketiga koleksi.
  - Preset bawaan via `AssemblySpec.preset(name)`: `'simple_railing'`, `'fence_panel'`, `'curb_guardrail'`.
- **`ProfileMemberSpec`**: `member_name`, `enabled`, `profile_spec` (`ProfileSpec`), `start_setback_mm`, `end_setback_mm`, `lateral_offset_mm`, `vertical_offset_mm`.
- **`ComponentMemberSpec`**: `member_name`, `enabled`, `source_type` (`'parametric_box'`, `'parametric_cylinder'`, `'definition'`), `definition_name`, `width_mm`, `depth_mm`, `height_mm`, `spacing_mm`, `spacing_mode` (`'max_spacing'`, `'fixed_spacing'`, `'corners_only'`), `place_at_start`, `place_at_end`, `place_at_corners`, `upright_z`, `lateral_offset_mm`, `vertical_offset_mm`, `rotation_deg`, `material_name`, `tag_name`.
- **`SpanMemberSpec`**: `member_name`, `enabled`, `span_type` (`'panel'`, `'picket_rail'`, `'custom_profile'`), `source_component_member`, `profile_spec` (opsional/`nil`), `width_mm`, `height_mm`, `clear_gap_mm`, `vertical_offset_mm`, `lateral_offset_mm`, `stepped_horizontal`, `material_name`, `tag_name`. Jika `source_component_member` tidak kosong, wajib merujuk ke `ComponentMemberSpec#member_name` yang ada di `AssemblySpec` yang sama.
- **`AttributeStore` v2.0**:
  - Menyimpan `'schema_version' => '2.0'`, `'kind' => 'assembly'`, `'assembly_json'`, `'path_points_mm'`, `'closed'`.
  - Seluruh metode v1.0 (`save`, `load`, `profile_assembly?`) tetap dipertahankan tanpa perubahan perilaku; ditambah `save_assembly`, `load_assembly`, `assembly_group?`, dan `load_any`.

---

## 7. Milestone 3: Interactive Path Tool, User Preset Library & Release Packaging (`.rbz`)

### 7.1 Overview & Goal
**Milestone 3** menjadikan Profile Assembly siap pakai produksi dan siap distribusi Extension Warehouse dengan menambahkan:
1. Ekstraksi profil 2D kustom langsung dari `Sketchup::Face` terpilih (`Core::Geometry::FaceProfileExtractor`),
2. Pustaka preset lokal pengguna + Import/Export bundel JSON lintas-OS (`Core::Library::PresetStore`),
3. Tool gambar jalur 3D interaktif dengan inference native, axis lock, dan VCB (`UI::Tools::PathDrawTool`),
4. Integrasi fitur M3 ke `UI::DialogController` & `dialog.html` (100% offline, kompatibel M1/M2),
5. Pengemasan rilis `.rbz` murni stdlib Ruby (`scripts/build_rbz.rb`) + verifikasi E2E live SketchUp Desktop.

### 7.2 Tambahan Arsitektur Direktori & Modul
- `src/dev_profile_assembly/core/geometry/face_profile_extractor.rb`: `Core::Geometry::FaceProfileExtractor`
- `src/dev_profile_assembly/core/library/preset_store.rb`: `Core::Library::PresetStore`
- `src/dev_profile_assembly/ui/tools/path_draw_tool.rb`: `UI::Tools::PathDrawTool`
- `src/dev_profile_assembly/ui/dialog_controller.rb` & `dialog.html`: integrasi Draw Path Tool, Pick Face Profile, dan User Preset Library
- `scripts/build_rbz.rb`: packager `.rbz` pure-Ruby berbasis stdlib `zlib` (output ke `dist/`, diabaikan oleh `.gitignore`)

### 7.3 Kontrak `Core::Geometry::FaceProfileExtractor` (`M3-T1`)
- **Error**: `FaceExtractionError < StandardError` (atau `GeometryError` subclass — gunakan `FaceExtractionError < GeometryError` agar konsisten dengan hierarki error geometri).
- **Entry points**:
  - `.extract_from_selection(selection)`: mencari tepat 1 `Sketchup::Face` valid di koleksi/seleksi; fail-fast jika 0 atau > 1 face terpilih.
  - `.extract(face, transformation: nil)`: menerima `Sketchup::Face` valid dan opsional `Geom::Transformation` parent (default `IDENTITY` bila `nil`).
- **Aturan Geometri & Penanganan Ketat**:
  - **Inner loop (lubang)**: fail-fast dengan `FaceExtractionError` bila `face.loops.size > 1` (face berlubang tidak didukung oleh poligon tunggal `ProfileSpec`).
  - **Parent transformation**: bila `transformation` diberikan, transformasikan seluruh posisi vertex `face.outer_loop.vertices` dengan `transformation` sebelum proyeksi (tolak transformasi degenerasi / singular `det.abs <= 1e-9`).
  - **Basis Lokal 2D Tangan-Kanan `(u_axis, v_axis, normal)`**:
    - Hitung `normal` unit dari face hasil transformasi (jika `det < 0` akibat mirror, balik `normal` agar tetap tangan-kanan; atau hitung normal konsisten dari loop 3D).
    - Untuk face **non-horizontal** (`!normal.parallel?(Z_AXIS)`): proyeksikan `Z_AXIS` ke bidang face (`v_proj = Z_AXIS - normal * Z_AXIS.dot(normal)`), normalisasi menjadi `v_axis` (sumbu +Y lokal mengarah ke atas/World +Z agar profil tidak terbalik!), lalu `u_axis = v_axis.cross(normal).normalize` (pastikan `u_axis.cross(v_axis).dot(normal) > 0`, tangan-kanan).
    - Untuk face **horizontal** (`normal.parallel?(Z_AXIS)`): gunakan `u_axis = X_AXIS`, `v_axis = Y_AXIS` (jika `normal.z < 0`, `v_axis = Y_AXIS` dan orientasi CCW tetap dinormalisasi di akhir).
  - **Normalisasi Origin & Satuan**:
    - Proyeksikan seluruh titik ke `(u, v)` dalam mm (`.to_mm`), lalu **geser origin ke `(min_u, min_v) = (0.0, 0.0)`** sehingga seluruh koordinat non-negatif dan bebas offset koordinat dunia — 100% konsisten dengan sistem anchor `ProfileSpec` (`rect`, `l_angle`, dll.).
    - Hapus titik berurutan yang berjarak `<= 0.001"` (`0.0254 mm`); tolak face dengan `< 3` titik unik atau luas/bounding box `<= 0.001"`.
    - Pastikan orientasi **CCW** (shoelace signed area `> 0`; balik urutan jika `< 0`).
  - **Return Value**: `{ points_mm:, width_mm:, height_mm:, vertex_count: }` (semua angka `Float` finite dibulatkan rapi hingga 3 desimal mm, siap langsung dipakai `ProfileSpec.new(preset: 'custom', points_mm: ..., width_mm: ..., height_mm: ...)`).

### 7.4 Kontrak `Core::Library::PresetStore` (`M3-T2`)
- **Error**: `LibraryError < StandardError`
- **Konstanta**:
  - `LIBRARY_VERSION = '1.0'`
  - `VALID_KINDS = %w[profile assembly].freeze`
  - `CONFLICT_MODES = %w[skip overwrite rename].freeze`
  - `MAX_IMPORT_BYTES = 1_048_576` (1 MiB batas ukuran file import JSON)
- **Konstruktor & Injeksi Direktori**:
  - `PresetStore.new(base_dir: nil)`: mendukung injeksi `base_dir:` secara eksplisit agar unit test memakai `Dir.mktmpdir` secara aman di Windows maupun CI Linux.
  - Default `base_dir` (jika `nil`): direktori data pengguna lintas-OS di luar folder instalasi plugin (`ENV['APPDATA']/DevName/ProfileAssembly/presets` di Windows, `~/Library/Application Support/DevName/ProfileAssembly/presets` di macOS, atau `~/.local/share/DevName/ProfileAssembly/presets` di Linux, fallback `Dir.tmpdir`).
- **CRUD & Validasi Ketat**:
  - `list(kind)` -> array terurut deterministik `[{ id:, name:, kind:, updated_at: }, ...]` (hanya file valid yang lolos validasi `ProfileSpec.from_hash` / `AssemblySpec.from_hash`).
  - `get(kind, name_or_id)` -> `{ id:, name:, kind:, spec:, spec_hash:, updated_at: }` atau `nil` jika tidak ada (tolak jika korup dengan `LibraryError` atau sanitasi ketat).
  - `save(kind, name, spec_or_hash)` -> validasi ketat lewat `ProfileSpec#validate!` / `AssemblySpec#validate!`, sanitasi ID aman lintas-OS (huruf/angka/`_`/`-`, cegah path traversal `..`/`/`/`\`), simpan secara **atomik** (tulis temp file di direktori yang sama lalu `File.rename` / replace).
  - `delete(kind, name_or_id)` -> `true` jika terhapus, `false` jika tidak ditemukan (anti path-traversal).
- **Import / Export JSON Bundle**:
  - `export_bundle(path, kinds: VALID_KINDS)` -> tulis file JSON `{ library_version: '1.0', exported_at:, profiles: [...], assemblies: [...] }` secara atomik.
  - `import_bundle(path, on_conflict: 'skip')` -> cek eksistensi & ukuran file `<= MAX_IMPORT_BYTES`, parse JSON, validasi `library_version == '1.0'`, validasi setiap entry lewat `ProfileSpec.from_hash` / `AssemblySpec.from_hash` sebelum menyimpan, tangani duplikat sesuai `on_conflict` (`'skip'`, `'overwrite'`, `'rename'` dengan sufiks deterministik ` (2)`, ` (3)`, ...), kembalikan ringkasan `{ imported:, skipped:, overwritten:, renamed:, errors: }`.

### 7.5 Kontrak `UI::Tools::PathDrawTool` (`M3-T3`)
- **Constructor (Terkunci untuk Wave 2 `DialogController`)**:
  ```ruby
  UI::Tools::PathDrawTool.new(
    mode:,          # :profile atau :assembly (atau String 'profile' / 'assembly')
    spec:,          # Core::Schema::ProfileSpec (untuk :profile) atau Core::Schema::AssemblySpec (untuk :assembly)
    on_complete: nil, # opsional Proc(result_hash) dipanggil setelah build sukses
    on_cancel: nil,   # opsional Proc(reason_symbol) dipanggil saat dibatalkan
    on_error: nil     # opsional Proc(error_message) dipanggil jika build/validasi gagal
  )
  ```
  - Validasi `mode` dan kecocokan tipe `spec` fail-fast di `initialize` (`ArgumentError`).
- **Build Target Langsung (Tanpa `Sketchup::Edge` Sementara)**:
  - `MiterSweep.build(model, path_data, spec)` (sudah publik!) untuk `mode == :profile`.
  - `AssemblyBuilder.build_from_path(model, path_data, spec)` (sudah publik!) untuk `mode == :assembly`.
  - `path_data = Core::Geometry::PathData.new(points: pts, closed: closed, segment_count: closed ? pts.size : pts.size - 1)`.
- **Interaksi & Lifecycle (`Sketchup::Tool`)**:
  - `enableVCB?` -> `true`.
  - `Sketchup.set_status_text` memperbarui `SB_PROMPT`, `SB_VCB_LABEL`, dan `SB_VCB_VALUE`.
  - `Sketchup::InputPoint` snapping + `view.tooltip`; kunci sumbu Arrow keys (`VK_RIGHT` X, `VK_LEFT` Y, `VK_UP` Z) & `Shift` (`CONSTRAIN_MODIFIER_KEY`); **wajib lepas `view.lock_inference` setiap selesai titik, di `onCancel`, dan di `deactivate`**.
  - `onUserText(text, view)`: parse `text.to_l` (`rescue ArgumentError`), tolak `<= 0.001"`, tempatkan titik baru sepanjang arah hover/axis lock.
  - `Backspace`: hapus titik terakhir; `Esc` / `onCancel`: bersihkan state, lepas lock, panggil `on_cancel` bila ada.
  - **Commit**: jalur terbuka via `onReturn(view)` atau `onLButtonDoubleClick` (`>= 2` titik, tanpa duplikat titik terakhir); jalur tertutup via klik snap ke titik awal (`>= 3` titik, `closed: true`, tanpa duplikat titik awal di array).
  - `draw(view)` + `getExtents`: preview polyline 3D, rubber-band segmen aktif, penanda titik & indikator snap closed loop, serta `Geom::BoundingBox` penuh di `getExtents`.

### 7.6 Kontrak `scripts/build_rbz.rb` (`M3-T5`)
- Pure-Ruby ZIP writer berbasis stdlib **`zlib`** (0 gem eksternal, tanpa PowerShell `Compress-Archive`) agar 100% identik di Windows dan GitHub Actions Ubuntu CI.
- Mengemas `src/dev_profile_assembly.rb` (di root ZIP) + seluruh isi `src/dev_profile_assembly/**` ke `dist/dev_profile_assembly-v<version>.rbz`.
- Preflight audit wajib sebelum mengemas: `SketchupExtension` di root, 0 `.rb` di `Sketchup.require`, seluruh `.pdf` bebas CRLF, 0 file dev bocor (`.git`, `tests/`, `.tmp/`, `.DS_Store`, `Thumbs.db`), dan verifikasi integritas header/entry ZIP hasil akhir.
