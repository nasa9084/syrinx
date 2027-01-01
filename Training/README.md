# 学習

変換の候補は、3つのものを見て並べる。辞書にある語の使われやすさと、ここで文から作る次の2つ。

| | 中身 | 大きさ | 作り方 |
|---|---|---|---|
| 語の組み合わせの重み（`pairs.bin`） | 「雪が」の後は「振る」より「降る」、のような、隣り合う語の組み合わせ。エンジンが間違えやすいところを学ぶ | 約10MB | `prepare.py` → `syrinx-train` |
| 文の統計 | 文字の並び（6文字まで）がどれくらい続きやすいかと、2つの語が近くに出やすいか。「池」が近くにあれば「恋」より「鯉」。前の文も見る | 約130MB | `sentences.py` → `statistics.cc` |

どちらも、辞書を作るときに一緒に入れる。AI（ニューラルネットワーク）は使わず、数えた回数と重みの足し算だけで決める。

文の統計は大きいので、Gitには入れず、[Releases](https://github.com/nasa9084/syrinx/releases)に置く。`STATISTICS` に、使うもののタグとSHA-256を書く。`Training/fetch-statistics.sh` で取得する。作り直したときは、`sentences.statistics` という名前で、ライセンスの文と一緒にReleasesに置く。

## 文の統計

```sh
# FineWeb-2: https://huggingface.co/datasets/HuggingFaceFW/fineweb-2 の data/jpn_Jpan/train から、000_00000 と 000_00001 の2つ
sets="$(echo Evaluation/*.tsv .build/evaluation/ajimee.tsv)"
python3 Training/sentences.py one.txt 000_00001.parquet --without $sets
python3 Training/sentences.py other.txt 000_00000.parquet --without $sets
head -24000000 one.txt > some.txt
g++ -O3 -march=native -o statistics Training/statistics.cc -lpthread
./statistics out.stat some.txt one.txt other.txt
```

- 文字の並びは、2400万文で足りる。3倍に増やしても正解率は変わらなかった。語の近さは、文を増やすほど良くなる（今は1億4000万文）
- 文字の並びのうち、短い並びから言えることとほとんど変わらないものは残さない（`kLeastGain`）。語の組は、偶然と言えないものだけを残す（`kLeastSurprise`）。どちらも、大きくするとファイルは小さくなり、正解率は下がる
- 残したものは、ハッシュ値の一部と値だけにして詰める（binary fuse filter）。文や語は入っていない。入っていないものを、4096回（語の組は1024回）に1回ほど、あると間違える
- 数は、数える語が付いていればどれも「0」にそろえる。「2本」「三本」は、どちらも「0本」として数える
- それぞれをどれくらい重く見るか（`Statistics.Scorer`）は、採点に使わない文で決めた
- ユーザー辞書の語は、どの統計にもないので、ないことを理由に後ろへ回さない

## 語の組み合わせの重み

変換エンジンが出した候補のうち、元の文と同じものが選ばれるように、特徴ごとの重みを決める（ロジスティック回帰、L1正則化）。特徴は文字列だけから作る（`Sources/Syrinx/WordPairs.swift`）。漢字やカタカナの並びと、その後のひらがなを1組にし、前後の組とのつながりと、近くにある語との組を見る。

```sh
curl -L https://downloads.tatoeba.org/exports/per_language/jpn/jpn_sentences.tsv.bz2 | bunzip2 > jpn_sentences.tsv
# JESC: https://huggingface.co/datasets/nntsuzu/JESC の train-00000-of-00001.parquet を jesc.parquet にする
# Wikipedia: https://huggingface.co/datasets/wikimedia/wikipedia の 20231101.ja から1つ
python3 Training/prepare.py jpn_sentences.tsv jesc.parquet --without $sets | shuf -n 900000 > casual.tsv
python3 Training/prepare.py 000_00001.parquet --without $sets | shuf -n 1500000 > web.tsv
python3 Training/prepare.py train-00000-of-00015.parquet --without $sets | shuf -n 200000 > wikipedia.tsv
swift run -c release syrinx-train plain.syrinxdict Training/pairs.bin casual.tsv web.tsv wikipedia.tsv Training/phrases.tsv Training/counters.tsv
```

- 学習には、`pairs.bin` も統計も入れない辞書（`plain.syrinxdict`）を使う。統計を入れた辞書で学習し直しても、正解率は変わらなかった
- `phrases.tsv` は、集めた文にほとんど出てこない短い話し言葉の自作の例（「始めておいて」など）。`counters.tsv` は、「合」を米や酒と一緒に使う自作の例。「ファイル名*3」と書くと、3回ずつ数える
- 字幕とTatoebaの文は、「を」「が」「に」を省いた形でも学ぶ（「電源が入ってる」から「電源入ってる」）
- 特徴を変えたら、必ず学習し直す。前の重みとは合わなくなる
- スレッドが同じ重みを待たずに書き換えるので、同じ文から学習しても、結果は少しずつ違う

採点の問題と14文字以上重なる文は、どちらにも使わない（`evaluation.py`）。`tatoeba.tsv` は学習と同じTatoebaの文なので、ほかの問題より高めに出る。

## 出典とライセンス

- [FineWeb-2](https://huggingface.co/datasets/HuggingFaceFW/fineweb-2)（ODC-By 1.0。元はCommon Crawlが集めたWebページ）
- [Tatoeba](https://tatoeba.org)（CC BY 2.0 FR）
- [日本語版Wikipedia](https://ja.wikipedia.org)（CC BY-SA）
- [JESC](https://nlp.stanford.edu/projects/jesc/)（映画やテレビの字幕、CC BY-SA 4.0）
