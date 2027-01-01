# Syrinx

Swiftだけで書いた、かな漢字変換エンジン。iOSのキーボード拡張機能で使うことを想定している。

- 読みを渡すと候補を返す。前の変換との差分だけを計算する
- 書き出しを指定して変換し直せる（言語モデルと組み合わせるため）
- 打ちかけの読みから、続きの語を予測する
- 濁点・半濁点・小さい「っ」などの付け忘れ（「かつこう」から「学校」や「格好」）と、「ば」と「ぱ」、「っ」と「づ」の取り違えを補う
- 数字と日付をほかの書き方でも出す（「25日」と「二十五日」、「くじさんじゅっぷん」から「9時30分」、「1225」から「12/25」、「きょう」から今日の日付）
- 前後の語や前の文を見て、同じ読みの語を選ぶ（「雪が降る」と「手を振る」、池の話の後の「鯉」）。AIは使わず、たくさんの文から数えた回数で決める
- ローマ字のキーの打ち間違いを直す（「hasihwowataru」から「橋を渡る」）
- 選んだ単語と、直前の単語との組を学習する
- 辞書は1つのファイルにまとめ、メモリに割り当てて読む

## 使い方

作った辞書は[Releases](https://github.com/nasa9084/syrinx/releases)にもある。`MOZC_COMMIT` の版のMozcから作っている。

```sh
# Mozcのソースの src/data から辞書を作る
Training/fetch-statistics.sh sentences.statistics
swift run -c release syrinx-dictc <mozc>/src/data mozc.syrinxdict Training/pairs.bin sentences.statistics
echo きょうはいいてんきですね | swift run -c release syrinx-convert mozc.syrinxdict
swift test
```

```swift
let dictionary = try ConversionDictionary(contentsOf: url)
dictionary.prefetch()  // 任意。最初の変換が、ストレージの読み込みを待たなくなる。メインスレッドの外で呼ぶ
let converter = Converter(dictionary: dictionary)
converter.candidates(for: "はしをわたる")
converter.candidates(for: "しか", after: "それ")  // 前にある文を渡すと、続きに合う候補を先に出す
converter.candidates(for: "ありが", predicts: true)  // 予測変換。まだ打っていない読みまで含む語（ありがとう）も出す
converter.candidates(for: "ありかとう", corrects: true)  // 濁点などの付け忘れを補ったほうが自然なら、それも出す
converter.candidates(forKeys: "hasihwowataru")  // ローマ字入力で打ったキーを渡すと、1か所までの打ち間違いも直す。直したときはkindが.correction
converter.candidates(for: "きょう", now: CalendarTime(year: 2026, month: 12, day: 25))  // 今の日時を渡すと、「12月25日」なども出す。kindが.dateの候補は学習に渡さない
converter.bestText(for: "はしをわたる", beginningWith: "端")
converter.phrases(for: "はしをわたる")  // 最初の候補を文節に分ける（橋を／渡る）。パソコンのように文節ごとに変換するときに使う
converter.userWords = [
    UserWord(reading: "かなりあ", text: "Kanaria"),
    UserWord(reading: "ぐぐる", text: "ググる", kind: .godanVerb),  // ググった、ググらない、なども出る
    UserWord(reading: "じゅうしょ", text: "東京都…", kind: .shortcut),  // 読み全体が一致したときだけ出す
    UserWord(reading: "はし", text: "箸", kind: .suppressed),  // 文の中や予測変換も含めて、候補に出さない
]

// 学習。contextは前にある文で、直前の単語との組を覚えるのに使う
converter.learn("箸", for: "はし", after: "新しい")  // 予測した候補では、読みにcandidate.readingを渡す
converter.candidates(for: "はし", after: "新しい")
converter.unlearn()  // 最後に覚えたものを忘れる。確定してすぐ消されたときに使う
converter.learnAsTyped("、")  // 変換せずに確定したとき。学習のせいで先頭でなくなっていたら（「・」など）、元に戻す
let saved = try JSONEncoder().encode(converter.history)  // 次の起動時に converter.history へ戻す。空にすると忘れる
```

採点のしかたは [Evaluation](Evaluation/README.md) にある。

## 辞書のライセンス

コードにMozcのデータは含まない。Mozcのデータから作った辞書を配るときは、Mozc（BSD-3-Clause）と、`src/data/dictionary_oss/README.txt` にあるIPAdicとICOTの条件文を必ず付ける。語の組み合わせの重みと文の統計（[Training](Training/README.md)）は、FineWeb-2（Webの文、ODC-By 1.0）、Tatoeba、Wikipedia、JESC（映画などの字幕）の文から作ったもの。Releasesの辞書には、これらの文を `LICENSE-dictionary.txt` として付けている。

このリポジトリのコードはMIT License。
