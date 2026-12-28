# 語の組み合わせの学習

「雪が」の後は「振る」より「降る」、のような語の組み合わせの重みを、文から学ぶ。結果の `pairs.bin` は、辞書を作るときに一緒に入れる。

変換エンジンが出した上位20個の候補のうち、元の文と同じものが選ばれるように、特徴ごとの重みを決める（ロジスティック回帰、L1正則化）。特徴は文字列だけから作る。漢字やカタカナの並びと、その後のひらがなを1組にし、前後の組とのつながりを見る（`Sources/Syrinx/WordPairs.swift`）。変換するときは、上位の候補の点数に重みを足して並べ直す。

```sh
# Evaluation/run.sh を先に動かしておく（ajimee.tsv を使う）
curl -L https://downloads.tatoeba.org/exports/per_language/jpn/jpn_sentences.tsv.bz2 | bunzip2 > jpn_sentences.tsv
# Wikipedia: https://huggingface.co/datasets/wikimedia/wikipedia の 20231101.ja から、00000、00003、00006、00009 の4つ
# JESC: https://huggingface.co/datasets/nntsuzu/JESC の train-00000-of-00001.parquet を jesc.parquet にする
sets="$(echo Evaluation/{everyday,homophones,tatoeba,rohan}.tsv .build/evaluation/ajimee.tsv)"
python3 Training/prepare.py jpn_sentences.tsv train-00000-of-00015.parquet train-00009-of-00015.parquet \
  --without $sets > examples.tsv
python3 Training/prepare.py --homophones jesc.parquet jpn_sentences.tsv train-00003-of-00015.parquet train-00006-of-00015.parquet \
  --without $sets > homophones.tsv
swift run -c release syrinx-train .build/evaluation/mozc.syrinxdict Training/pairs.bin \
  examples.tsv Training/counters.tsv{,,} Training/phrases.tsv{,,,,,} --homophones homophones.tsv
Evaluation/run.sh
```

文を少し足すだけのときは、今の重みから始める。足した文をファイルに分けて（`add.tsv`）、それだけで学習し、`phrases.tsv` にも足しておく。すべての文で学習し直すと、足した文と関係のない語の書き方も、学習のたびに少しずつ変わるため（スレッドが同じ重みを待たずに書き換えるので、同じ文からでも結果は同じにならない）。

```sh
cp Training/pairs.bin earlier.bin
swift run -c release syrinx-train .build/evaluation/mozc.syrinxdict Training/pairs.bin --from earlier.bin add.tsv{,,,,,}
```

今の `pairs.bin` は、すべての文で学習した重みに、`phrases.tsv` の終わりの方（「さっきの件は」から後ろ）をこの方法で足したもの。反対の例（「剣を抜く」「戦闘を始める」など）も一緒に入れて、片方に寄りすぎないようにする。「引き落とし額」から後ろ（「引き落とし学」になるのを直した例）は、6回では「振込額」などが直らず、15回ずつ数えた。`counters.tsv` は足すときには使わない。Wikipediaの「号」の文と釣り合わせたものなので、これだけを学ぶと「2号」が「2合」になる。

- 学習に使う辞書は、`pairs.bin` を入れたものでも入れていないものでもよい。入っている重みは使わない
- Tatoebaの文はWikipediaより日常の入力に近いので、3回ずつ数える。Wikipediaの文を増やすと、書き言葉の正解率は上がるが、日常の入力では下がった
- `--homophones` の後の文からは、同じ読みの別の語（「来て」と「着て」）の見分け方だけを学ぶ。かなと漢字のどちらで書くかの違いと、語そのものの使われやすさは学ばない。字幕やWikipediaの書き方の癖が、普段の入力に移らないようにするため
- 字幕とTatoebaの文は、「を」「が」「に」を省いた形でも学ぶ（「電源が入ってる」から「電源入ってる」）
- `phrases.tsv` は、集めた文にほとんど出てこない短い話し言葉の自作の例（「始めておいて」など）。6回ずつ数える
- 数字は、どの数でも同じ特徴として扱う。数字は読みに入れず、読みの前の文にだけ置く（「2」と打った後の「ごう」）
- `counters.tsv` は、「合」を米や酒と一緒に使う自作の例。Wikipediaには「号」が多く「合」がほとんどないので、足さないと「米を2合」が「米を2号」になる。3回ずつ数えると、前後に手がかりのない「2ごう」の順番は変わらない
- 採点の問題と8文字以上重なる文は、学習に使わない。`tatoeba.tsv` は学習と同じTatoebaの文なので、ほかの問題より高めに出る
- 特徴を変えたら、必ず学習し直す。前の重みとは合わなくなる

## 出典とライセンス

`pairs.bin` に入っているのは、特徴のハッシュ値と重みだけで、文は入っていない。学習に使った文の出典は次のとおり。

- [Tatoeba](https://tatoeba.org)（CC BY 2.0 FR）
- [日本語版Wikipedia](https://ja.wikipedia.org)（CC BY-SA）
- [JESC](https://nlp.stanford.edu/projects/jesc/)（映画やテレビの字幕、CC BY-SA 4.0）
