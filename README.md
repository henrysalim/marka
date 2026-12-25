# Marka

Reader dan editor Markdown ringan untuk macOS 14+ (Swift, AppKit, WKWebView bawaan sistem).

## Pakai

| Aksi | Cara |
|---|---|
| Preview / split / editor | `⌘1` / `⌘2` / `⌘3` |
| Sisipkan gambar | Seret ke editor atau preview, `⌘V`, atau `⇧⌘I` |
| Tebal, miring, kode, tautan | `⌘B`, `⌘I`, `⇧⌘K`, `⌘K` |
| Cari | `⌘F` |
| Export PDF / cetak | `⇧⌘E` / `⌘P` |
| Perbesar / perkecil | `⌘+` / `⌘-` |

Gambar disalin ke `assets/` di sebelah file `.md`. Gambar yang sudah ada di dalam folder dokumen dipakai langsung tanpa disalin.

## Bangun

Cukup Command Line Tools, tanpa Xcode.

```bash
scripts/build.sh --install
```

Hasilnya `build/Marka.app`, dan disalin ke `~/Applications`. `scripts/vendor.sh` mengunduh ulang library preview dari npm (versinya dikunci di dalam script).

## Uji

```bash
swift run CoreChecks
swift run AppChecks
```

`AppChecks` membuka jendela sungguhan selama beberapa detik.

## Struktur

- `Sources/MarkaCore`: logika murni (impor gambar, edit teks, baca/tulis file)
- `Sources/MarkaApp`: dokumen, jendela, editor, preview, menu
- `Resources/web`: halaman preview dan library-nya (lisensi di `vendor/licenses`)
