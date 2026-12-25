---
title: Demo Marka
tags: [markdown, demo]
---

# Demo Marka

Teks **tebal**, *miring*, ~~coret~~, `kode`, dan [tautan](https://commonmark.org). Lompat ke [bagian rumus](#rumus).

![Ikon Marka](assets/ikon%20marka.png)

## Daftar dan tabel

- [x] Render langsung dari Finder
- [x] Seret gambar ke dokumen
- [ ] Tugas yang belum selesai

| Fitur | Shortcut | Jumlah |
|:--|:-:|--:|
| Preview | ⌘1 | 1 |
| Split | ⌘2 | 2 |
| Editor | ⌘3 | 3 |

> [!TIP]
> Seret gambar dari Finder ke editor atau langsung ke preview.

> Kutipan biasa, dengan catatan kaki.[^1]

[^1]: Isi catatan kaki.

## Kode

```swift
struct Salam {
    let nama: String
    func ucapkan() -> String { "Halo, \(nama)!" }  // komentar
}
```

## Rumus

Rumus dalam baris: $e^{i\pi} + 1 = 0$. Harga $5 dan $10 tetap teks biasa.

$$
\int_{-\infty}^{\infty} e^{-x^2}\,dx = \sqrt{\pi}
$$

## Diagram

```mermaid
flowchart LR
    A[File .md] --> B{Dibuka dari}
    B -->|Finder| C[Preview]
    B -->|New| D[Split]
    C <--> D
```

<details>
<summary>Bagian lipat</summary>

Isi **Markdown** di dalam HTML.

</details>
