---
name: sketchup-assembly-engine
description: Standar arsitektur multi-member parametric assembly (profile, component, span), sampling jalur 3D, hierarki grup, skema v2, dan undo atomik pada SketchUp Desktop Ruby 3.2.
---

# SketchUp Assembly Engine (Profile Assembly)

## Scope
Mengatur pembangun assembly multi-anggota (profil menerus, komponen/tiang berulang, dan bentang antar-tiang), sampling jalur 3D, pemakaian ulang `ComponentDefinition`, serta skema AttributeStore v2.0. Wajib dipakai bersama [sketchup-ruby-api-guard](../sketchup-ruby-api-guard/SKILL.md) dan [sketchup-ew-compliance](../sketchup-ew-compliance/SKILL.md).

## Aturan Wajib (Do)
1. **Satu Transaksi Undo Terluar**: Hanya orkestrator teratas (`Core::AssemblyBuilder`) yang memanggil `model.start_operation(..., true)`, `commit_operation`, dan `rescue` -> `abort_operation`. Sub-builder (`MiterSweep.build_into`, `ComponentPlacer`, `SpanBuilder`) menerima target `Sketchup::Entities` dan dilarang membuka `start_operation` bersarang.
2. **Hierarki & Koordinat Konsisten**: Buat satu root `Sketchup::Group` bertransformasi identitas di `model.active_entities`. Bangun child group profil, `ComponentInstance`, dan span langsung di `root_group.entities` dengan koordinat model yang konsisten agar transformasi tidak tergandakan.
3. **ComponentDefinition & Zero-Orphan Undo**: Untuk `source_type == 'definition'`, validasi `model.definitions[name]` sebelum memodifikasi entitas (tolak bila `nil`, `!valid?`, `group?`, atau `image?` dengan `GeometryError`). Untuk tiang parametrik (`parametric_box`, `parametric_cylinder`), buat/pakai definisi deterministik bergeometri manifold berpusat di XY (`[-w/2..+w/2, -d/2..+d/2, 0..h]`, normal keluar) di dalam transaksi aktif sehingga `1x Sketchup.undo` menghapus instance sekaligus definisi barunya.
4. **Sampling Jalur, Setback & Transformasi Z-up**: Pangkas jalur terbuka dengan `start_setback_mm.mm.to_f` dan `end_setback_mm.mm.to_f` sepanjang panjang busur (tolak jika sisa <= `0.001"` atau jika jalur tertutup diberi setback). Pada segmen vertikal murni `tangent.parallel?(Z_AXIS)`, gunakan fallback `previous_right` / `X_AXIS`. Bentuk transformasi penempatan tangan-kanan ketat via `Geom::Transformation.axes(origin, x_axis, y_axis, z_axis)` (`x_axis = right`, `y_axis = forward/tangent`, `z_axis = up`, verifikasi `x_axis.cross(y_axis).dot(z_axis) > 0` agar instance tidak ter-mirror): `upright_z == true` menjaga `z_axis = Z_AXIS` dan proyeksi maju horizontal; `upright_z == false` memakai `(right, tangent, up)`. Pada closed loop, jangan duplikasi stasiun awal/akhir.
5. **Skema v2.0 & Kompatibilitas M1**: Simpan assembly di `AttributeStore` dengan `SCHEMA_VERSION_V2 = '2.0'`, `'kind' => 'assembly'`, dan `'assembly_json'`, sambil mempertahankan v1.0 (`save`, `load`, `profile_assembly?`) utuh. Pada `rebuild_group`, bersihkan dan bangun ulang isi `group.entities` dalam satu operasi atomik tanpa menghilangkan transformasi root group.
6. **Material & Tag Aman**: Cari `model.materials[name]` secara aman (abaikan jika nil/kosong) dan tetapkan tag via `model.layers.add(tag_name)` di dalam transaksi aktif agar ikut terbatal saat undo.
7. **Span Miring vs Bertingkat & Anti-Degenerat**: Lewati interval span berpanjang efektif `<= 0.001"` (serta interval vertikal murni untuk panel/stepped). Panel miring (`stepped_horizontal == false`) menjaga sisi vertikal sejajar `Z_AXIS` mengikuti slope ramp; span bertingkat (`stepped_horizontal == true`) mendatar di `z_min`; `custom_profile` mendelegasikan ke `MiterSweep.build_into`.

## Jebakan & Larangan (Don't)
- **Dilarang** memanggil `start_operation` di dalam sub-builder atau `model.definitions.purge_unused` saat build berjalan.
- **Dilarang** menyusun triple sumbu tangan-kiri (seperti `(tangent, right, up)`) yang memicu skala negatif/mirroring pada `ComponentInstance`.
- **Dilarang** menggandakan transformasi root pada anak atau mengubah skema JSON `'1.0'` milik M1.
- **Dilarang** membiarkan `Length` mentah dari `.mm` dipakai di aritmetika `**`/`.finite?` tanpa `.to_f`.

## Checklist Verifikasi
- [ ] Uji jalur terbuka, belokan 90°, jalur ramp 3D (`upright_z: true` dan `false`), dan closed loop.
- [ ] Uji `rebuild_group` mempertahankan identitas & transformasi root group serta metadata v2.0 valid.
- [ ] Uji `1x Sketchup.undo` mengembalikan jumlah entitas dan `model.definitions.size` persis seperti semula.
- [ ] Pastikan M1 (`ProfileSpec`, `Builder`, `AttributeStore.load`) tetap lulus regresi dan RuboCop `0 offenses`.
