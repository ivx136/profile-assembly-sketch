---
name: sketchup-interactive-tool
description: Standar wajib implementasi Sketchup::Tool interaktif, Sketchup::InputPoint, inference locking, VCB (Measurements), dan preview viewport 3D pada SketchUp Desktop Ruby 3.2.
---

# SketchUp Interactive Tool (`Sketchup::Tool`) — Profile Assembly

## Scope
Mengatur implementasi tool interaktif viewport (`UI::Tools::*`) pada SketchUp Desktop Ruby 3.2. Seluruh aturan dasar geometri, satuan inci/mm, undo atomik, dan kepatuhan Extension Warehouse merujuk ke:
- `.agents/skills/sketchup-ruby-api-guard/SKILL.md`
- `.agents/skills/sketchup-ew-compliance/SKILL.md`

## Aturan Wajib (Do)
1. **VCB (Measurements Box) & Status Bar**:
   - Wajib definisikan `def enableVCB?; true; end` agar VCB aktif menerima panjang ketikan pengguna.
   - Selalu perbarui prompt & label VCB melalui `Sketchup.set_status_text(prompt, SB_PROMPT)`, `Sketchup.set_status_text('Length', SB_VCB_LABEL)`, dan `Sketchup.set_status_text(value, SB_VCB_VALUE)` pada `activate`, `resume`, perubahan state, dan `onMouseMove`.
   - Di `onUserText(text, view)`, bungkus `text.to_l` dalam `begin ... rescue ArgumentError` (jangan crash jika input tidak valid); tolak panjang `<= 0.001` (toleransi SketchUp) dan tampilkan pesan singkat di status bar.
2. **Manajemen `Sketchup::InputPoint` & Inference Locking**:
   - Buat ulang/pakai instance `Sketchup::InputPoint.new` secara konsisten (`@ip_hover`, `@ip_anchor`) dan panggil `@ip_hover.pick(view, x, y, @ip_anchor)` di `onMouseMove` + `view.tooltip = @ip_hover.tooltip`.
   - Dukungan kunci sumbu via `view.lock_inference`:
     - Arrow keys (`VK_RIGHT` = `X_AXIS`, `VK_LEFT` = `Y_AXIS`, `VK_UP` = `Z_AXIS`) dengan toggle on/off menggunakan dua `InputPoint` pada titik terakhir & titik geser sepanjang sumbu terkait.
     - `Shift` (`CONSTRAIN_MODIFIER_KEY`): kunci inference saat ditekan (`onKeyDown`), lepaskan saat dilepas (`onKeyUp`).
   - **Pelepasan Bersih**: wajib panggil `view.lock_inference` (tanpa argumen) di **setiap** titik selesai diletakkan, saat `onCancel`, dan saat `deactivate` agar inference lock tidak pernah bocor ke tool berikutnya.
3. **Commit Jalur Terbuka & Tertutup**:
   - Jalur terbuka: dukung commit eksplisit lewat **`onReturn(view)`** (Enter) dan **`onLButtonDoubleClick(flags, x, y, view)`** (minimal 2 titik valid), tanpa menambah titik duplikat saat klik kedua double-click.
   - Jalur tertutup: deteksi snap kembali ke titik pertama (jarak `<= 0.001"` atau toleransi snap piksel layar) saat sudah ada `>= 3` titik, lalu commit dengan `closed: true` tanpa menduplikasi titik awal di akhir `PathData#points`.
   - Commit langsung memanggil `Core::Geometry::MiterSweep.build(model, path_data, spec)` atau `Core::AssemblyBuilder.build_from_path(model, path_data, spec)` tanpa membuat `Sketchup::Edge` sementara di model.
4. **Preview Viewport & `getExtents`**:
   - Seluruh pemanggilan `view.draw` / `view.draw_points` / `view.drawing_color=` / `view.line_width=` hanya boleh di dalam `draw(view)`.
   - Wajib implementasikan `getExtents` mengembalikan `Geom::BoundingBox` yang memuat seluruh titik jalur + titik hover aktif agar preview 3D tidak terpotong (clipped) kamera.
   - Panggil `view.invalidate` di akhir setiap mutasi state (`activate`, `deactivate`, `resume`, `onMouseMove`, `onLButtonDown`, `onKeyDown`, `onKeyUp`, `onUserText`, `onCancel`).

## Jebakan & Larangan (Don't)
- **Dilarang** membuat `Sketchup::Edge` atau grup sementara di `model.active_entities` selama menggambar preview (akan mengotori undo stack dan gagal bersih saat `Esc`).
- **Dilarang** melempar exception tak tertangani dari callback tool (`onMouseMove`, `onLButtonDown`, `onUserText`, `draw`), karena SketchUp akan menghentikan eksekusi tool tanpa feedback yang jelas.
- **Dilarang** memanggil `view.draw` di luar `draw(view)` atau lupa memanggil `view.lock_inference` saat reset/batal/deactivate.
- **Dilarang** membungkus panggilan `MiterSweep.build` / `AssemblyBuilder.build_from_path` dengan `model.start_operation` tambahan di dalam tool (keduanya sudah memiliki transaksi undo tunggal).

## Checklist Verifikasi
- [ ] `enableVCB?` mengembalikan `true` dan `onUserText` aman terhadap input non-length (`ArgumentError`) serta panjang `<= 0.001"`.
- [ ] `Sketchup.set_status_text` memperbarui `SB_PROMPT`, `SB_VCB_LABEL`, dan `SB_VCB_VALUE`.
- [ ] `view.lock_inference` dilepas bersih pada setiap penempatan titik, `onCancel`, dan `deactivate`.
- [ ] Jalur terbuka dapat di-commit via `onReturn` dan `onLButtonDoubleClick` tanpa titik duplikat; jalur tertutup (`>= 3` titik) snap ke titik awal tanpa duplikasi endpoint.
- [ ] `getExtents` mengembalikan `Geom::BoundingBox` mencakup semua titik jalur & hover.
- [ ] Tidak ada entitas sementara yang dibuat sebelum commit; 1x `Sketchup.undo` menghapus hasil build secara bersih.
