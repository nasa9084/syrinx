# 採点

`Evaluation/run.sh` を実行すると、辞書と問題の取得から採点まで行う。CIでも同じものを動かす。

問題は1行に「読み、正解（`|`区切り）、前の文」をタブで区切って書く。

| 問題 | 中身 | 作り方 |
|---|---|---|
| `everyday.tsv` | 普段の会話や仕事の文60問。Claudeが、変換結果を見る前に作った | そのまま使う |
| `homophones.tsv` | 同音異義語と、助詞を省いた短い話し言葉232問。Claudeが作った。`Training/phrases.tsv` と同じ種類の間違いを確かめるもので、エンジン同士の比較には使わない | そのまま使う |
| `tatoeba.tsv` | 日常文1000問。Tatoebaの文のうち、ふりがなを人が確かめたもの（CC BY 2.0 FR） | `python3 prepare_public.py tatoeba …` |
| `rohan.tsv` | 難しい語の多い書き言葉300問。ROHANコーパスの文（CC0） | `python3 prepare_public.py rohan …` |
| `imebench-easy.tsv`・`-normal`・`-hard` | 紛れの少ない文300問、同音異義語のある文298問、数字・固有名詞・専門用語の多い文298問。[IME精度測定](https://github.com/Capitata-dev/ime-benchmark-system)（Capitata、CC BY 4.0）の文で、Claudeが書いたもの。ほかのIMEの出力も公開されている | `python3 prepare.py imebench sources/c3/ja_A.jsonl`（`ja_B`・`ja_C`） |
| `imebench-posts.tsv` | SNSの投稿のような文203問。出どころは上と同じ。英単語の入る投稿は除いた | 同じ（`posts_ja.jsonl`） |
| `imebench-context.tsv` | 前の文を見ないと決まらない同音異義語200問。出どころは上と同じ。前の文をどれだけ使えているかを見る | 同じ（`ctx_ja.jsonl`） |
| `user-sentences.tsv` | ユーザー辞書の語を使う文41問。`user-words.tsv` の40語を登録して変換する。Claudeが、変換結果を見る前に作った | そのまま使う |
| `user-kinds-sentences.tsv` | 品詞を付けて登録した語を使う文59問。`user-kinds-words.tsv` の動詞・形容詞・人名・地名を登録して変換する。終わりの5問は、登録した名前と同じ読みの普通の語を使う文。Claudeが、変換結果を見る前に作った | そのまま使う |
| AJIMEE-Bench | Wikipediaの文200問（CC BY-SA 3.0なので、ここには置かない） | `python3 prepare.py ajimee evaluation_items.json` |
| Mozcの回帰テスト | Mozcの開発で直した例。Mozcの辞書に有利なので、エンジン同士の比較には使わない | `python3 prepare.py mozc evaluation.tsv` |

```sh
cut -f1 ajimee.tsv | syrinx-convert mozc.syrinxdict > own.tsv
python3 score.py ajimee.tsv own.tsv --errors --spelling
```

1位のほかに、10位までに正解がある割合（10 best）と、1つの読みに出る候補の数の平均（candidates）も出す。候補を減らしても10 bestが下がらなければ、要らない候補だけが減っている。

学習は、`tatoeba.tsv` と `rohan.tsv` で採点する。1問変換するごとに正解を覚えさせて正解率が上がることと、片方をすべて覚えさせてももう片方の正解率が大きく下がらないことを見る。

予測変換は、`tatoeba.tsv` と `rohan.tsv` の正解から取り出した1500語で採点する（`predict.py`）。読みを半分まで打ったときにその語が出る割合と、最後まで打ったときに予測に押し下げられていないことを見る。

濁点などの付け忘れは、`tatoeba.tsv` と上の1500語から印（濁点・半濁点・小さい文字）を1つずつ外した読みと、取り違えた読み（「ぱ」を「ば」、「っ」を「づ」）で採点する（`marks.py`）。補った答えが出る割合と、外していない読みの1位が変わらないことを見る。

`--spelling` を付けると、「下さい」と「ください」、「私達」と「私たち」のような表記の違い（SudachiPyの正規化を使う）と、「三十分」と「30分」のような数字の書き方の違いを正解に数える。公開データは表記が書き手によって違うので、エンジンの比較にはこちらを使う。まれに別の語（「一目」と「人目」）も同じとみなされる。

`imebench-*.tsv` の文は学習に使わない。学習や間違い探しには、同じところで公開されている古い問題（`heldout/`）を使う。

`imebench.py` は、同じところの日本語の問題2298問を、元のやり方のとおりに採点する。ローマ字のキーで入力し、キーの打ち間違いのある問題も入れる。正解は、元の一覧にある書き方だけ。一覧にない答えは、正しくても間違いに数える。

```sh
git clone https://github.com/Capitata-dev/ime-benchmark-system
python3 Evaluation/imebench.py ime-benchmark-system syrinx-convert mozc.syrinxdict
```

どれを間違えたかは出さない。間違いを見て直すと、採点にならなくなるため。

`run_mozc.py` はUbuntuのmozc_emacs_helper、`run_azookey.py` はazooKeyのCliToolで同じ問題を変換する。

azooKeyのCliToolの`evaluate`は`requestQuery = .完全一致`を指定していて、Zenzaiが選んだ候補が先頭に来ない。Zenzaiを採点するときは、この行を外してビルドする。
