# Syrinx

Swiftだけで書いた、かな漢字変換エンジン。iOSのキーボード拡張機能で使うことを想定している。

- 読みを渡すと候補を返す。前の変換との差分だけを計算する
- 書き出しを指定して変換し直せる（言語モデルと組み合わせるため）
- 辞書は1つのファイルにまとめ、メモリに割り当てて読む

## 使い方

```sh
# Mozcのソースの src/data から辞書を作る
swift run -c release syrinx-dictc <mozc>/src/data mozc.syrinxdict
echo きょうはいいてんきですね | swift run -c release syrinx-convert mozc.syrinxdict
swift test
```

```swift
let dictionary = try ConversionDictionary(contentsOf: url)
let converter = Converter(dictionary: dictionary)
converter.candidates(for: "はしをわたる")
converter.bestText(for: "はしをわたる", beginningWith: "端")
converter.userWords = [
    UserWord(reading: "かなりあ", text: "Kanaria"),
    UserWord(reading: "じゅうしょ", text: "東京都…", kind: .shortcut),  // 読み全体が一致したときだけ出す
]
```

採点のしかたは [Evaluation](Evaluation/README.md) にある。

## 辞書のライセンス

コードにMozcのデータは含まない。Mozcのデータから作った辞書を配るときは、Mozc（BSD-3-Clause）と、`src/data/dictionary_oss/README.txt` にあるIPAdicとICOTの条件文を必ず付ける。

このリポジトリのコードはMIT License。
