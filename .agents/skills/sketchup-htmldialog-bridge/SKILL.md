---
name: sketchup-htmldialog-bridge
description: Standar wajib UI::HtmlDialog, bridge JSON JS<->Ruby, pratinjau SVG Z-up, dan aset ikon lintas platform untuk SketchUp Desktop Ruby 3.2.
---

# SketchUp HtmlDialog Bridge (Profile Assembly)

## Scope
Mengatur siklus hidup `::UI::HtmlDialog`, kontrak JSON JS↔Ruby, pratinjau SVG 2D, dan aset ikon lintas platform. Wajib dipakai bersama [sketchup-ruby-api-guard](../sketchup-ruby-api-guard/SKILL.md) dan [sketchup-ew-compliance](../sketchup-ew-compliance/SKILL.md).

## Aturan Wajib (Do)
1. **Kualifikasi Root `::UI`**: Selalu tulis `::UI::HtmlDialog`, `::UI::Command`, `::UI::Toolbar`, `::UI.menu`, dan `::UI.messagebox` agar tidak tertimpa oleh `DevName::ProfileAssembly::UI`.
2. **Singleton & Lifecycle Callback**: Simpan `@dialog` dan `@ready`. Jika `@dialog && @dialog.visible?`, panggil `@dialog.bring_to_front`. Karena SketchUp menghapus seluruh callback saat dialog ditutup, bersihkan `@dialog = nil` dan `@ready = false` di `set_on_closed` hanya jika `@dialog.equal?(dialog)`, lalu buat ulang dialog dan pasang ulang `ready`, `get_selection_info`, `build_profile`, serta `set_on_closed` sebelum `show`. Gunakan `preferences_key` unik dan `style: ::UI::HtmlDialog::STYLE_DIALOG`.
3. **Kontrak Bridge & Keamanan DOM**:
   - **Ruby → JS**: Batasi target ke `ALLOWED_HANDLERS = %w[onInit onSelectionInfo onBuildResult]`; tolak nama lain sebelum `execute_script`. Kirim payload lewat `JSON.generate(payload)` hanya setelah callback `'ready'` dipanggil.
   - **JS → Ruby**: Parameter pertama blok Ruby adalah `_ctx`. Pada `build_profile`, cegah double-submit di sisi server dengan flag `@building` (reset di `ensure` dan `set_on_closed`). Terima `Hash` langsung atau parse `String` via `JSON.parse`; tolak JSON rusak, Array, `nil`, atau profil invalid dengan `onBuildResult({ ok: false, ... })` tanpa membuka transaksi. `ready()` dan `get_selection_info()` tanpa payload.
   - **JS**: Definisikan `window.ProfileAssemblyUI` sebelum memanggil `ready()`, cek `typeof window.sketchup?.[cb] === 'function'`, kunci tombol Build selama request berjalan, validasi angka secara ketat (`typeof v === 'number' && Number.isFinite(v)` sehingga `null`/`""` tidak pernah menjadi `0`), isolasi validasi field yang sedang di-disable oleh preset (mis. `custom` hanya memvalidasi `points_mm`), dan tampilkan semua teks model/user via `textContent` (dilarang `innerHTML`).
4. **Konteks Aktif & Undo**: Baca ulang `Sketchup.active_model` dan `model.selection` setiap Refresh/Build. Delegasikan seluruh geometri & transaksi undo tunggal ke `Core::Builder`.
5. **Transformasi SVG Preview**: Ikuti urutan `ProfileSpec#to_local_points_in` (`anchor -> mirror_x -> rotation -> offset`). Petakan `+X` kanan dan `+Y` atas (`frame.up`) ke SVG Y-down (`svg_x = ox + x * scale`, `svg_y = oy - y * scale`) melalui DOM `createElementNS` berkoordinat finite. Sertakan origin jalur `(0, 0)` di viewBox dan bedakan crosshair jalur `(0, 0)` dari penanda anchor profil `(offset_x_mm, offset_y_mm)`.
6. **Aset & Ikon Lintas Platform**: Resolve path HTML/ikon via `File.join(__dir__, ...)` (encode UTF-8 hanya bila valid/diperlukan, jangan melabeli ulang encoding secara buta) dan muat via `#set_file`. Pilih `profile_assembly.pdf` saat `Sketchup.platform == :platform_osx` dan `profile_assembly.svg` di Windows.

## Jebakan & Larangan (Don't)
- **Dilarang** memakai `UI::WebDialog`, URL `skp:callback@`, CDN eksternal, `innerHTML` untuk data dinamis, atau interpolasi nama/nilai tak tervalidasi di `execute_script`.
- **Dilarang** membuka `start_operation` di controller UI atau membiarkan placeholder kosong pada `.svg`/`.pdf`.

## Checklist Verifikasi
- [ ] Seluruh referensi SketchUp UI memakai `::UI::...`.
- [ ] Uji buka 2x (`bring_to_front`), tutup tombol X, buka ulang, lalu jalankan ketiga callback (`1` klik = `1` build).
- [ ] Uji `onBuildResult` dengan teks seperti `<b>profil</b>`, kutip, Unicode, dan payload JSON rusak/Array/`nil`.
- [ ] Preview SVG membedakan origin jalur `(0, 0)` dan anchor `(offset_x_mm, offset_y_mm)` dengan sumbu Y terbalik.
- [ ] File `.svg`/`.pdf` valid serta `bundle exec rubocop -c .rubocop.yml src/` lulus `0 offenses`.
