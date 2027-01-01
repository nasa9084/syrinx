#!/bin/bash
# Fetch Mozc's dictionary and AJIMEE-Bench, build the dictionary, and score the converter: Evaluation/run.sh [work folder]
set -euo pipefail
AJIMEE_COMMIT=401666cd56d1a570c2021798b64b6da4396bfd45

here="$(cd "$(dirname "$0")" && pwd)"
MOZC_COMMIT="$(cat "$here/../MOZC_COMMIT")"
work="${1:-$here/../.build/evaluation}"
mkdir -p "$work/mozc" "$work/ajimee"
work="$(cd "$work" && pwd)"
[ -e "$work/mozc/src" ] ||
  curl -fsSL --retry 3 "https://codeload.github.com/google/mozc/tar.gz/$MOZC_COMMIT" | tar xz -C "$work/mozc" --strip-components 1
[ -e "$work/ajimee/README.md" ] ||
  curl -fsSL --retry 3 "https://codeload.github.com/azooKey/AJIMEE-Bench/tar.gz/$AJIMEE_COMMIT" | tar xz -C "$work/ajimee" --strip-components 1

cd "$here/.."
swift build -c release
bin="$(swift build -c release --show-bin-path)"
"$here/../Training/fetch-statistics.sh" "$work/sentences.statistics"
"$bin/syrinx-dictc" "$work/mozc/src/data" "$work/mozc.syrinxdict" "$here/../Training/pairs.bin" "$work/sentences.statistics"
python3 "$here/prepare.py" ajimee "$work/ajimee/JWTD_v2/v1/evaluation_items.json" > "$work/ajimee.tsv"
[ -e "$work/venv" ] || { python3 -m venv "$work/venv"; "$work/venv/bin/pip" install -q sudachipy==0.7.0 sudachidict_core==20261015; }
for set in everyday homophones tatoeba rohan; do grep -v '^#' "$here/$set.tsv" > "$work/$set.tsv"; done
for set in everyday homophones tatoeba rohan ajimee; do
  cut -f1 "$work/$set.tsv" | "$bin/syrinx-convert" "$work/mozc.syrinxdict" > "$work/$set.out"
  echo "$set: $("$work/venv/bin/python" "$here/score.py" "$work/$set.tsv" "$work/$set.out" --spelling)"
  echo "$set: $(cut -f1 "$work/$set.tsv" | "$bin/syrinx-convert" "$work/mozc.syrinxdict" --time)"
done

# These have the text before, as in the keyboard
for set in easy normal hard posts context; do
  grep -v '^#' "$here/imebench-$set.tsv" > "$work/imebench-$set.tsv"
  cut -f1,3 "$work/imebench-$set.tsv" | "$bin/syrinx-convert" "$work/mozc.syrinxdict" > "$work/imebench-$set.out"
  echo "imebench-$set: $("$work/venv/bin/python" "$here/score.py" "$work/imebench-$set.tsv" "$work/imebench-$set.out" --spelling)"
done

# The user's words must win in their own sentences without spoiling the others. "as nouns": without their kinds
for words in user-words user-kinds-words; do
  grep -v '^#' "$here/$words.tsv" > "$work/$words.tsv"
  cut -f1,2 "$work/$words.tsv" > "$work/$words-as-nouns.tsv"
done
for pair in user-sentences:user-words user-kinds-sentences:user-kinds-words tatoeba:user-words tatoeba:user-kinds-words; do
  set="${pair%:*}"
  grep -v '^#' "$here/$set.tsv" > "$work/$set.tsv"
  for words in "${pair#*:}" "${pair#*:}-as-nouns"; do
    cut -f1 "$work/$set.tsv" | "$bin/syrinx-convert" "$work/mozc.syrinxdict" --user "$work/$words.tsv" > "$work/$set.user.out"
    echo "$set with $words: $("$work/venv/bin/python" "$here/score.py" "$work/$set.tsv" "$work/$set.user.out" --spelling)"
  done
done

# Learning the right answers one after another must help, and must not spoil the sentences of another set
learned() { grep -v '^#' "$here/$1.tsv" | awk -F'\t' '{ split($2, answers, "|"); print $1 "\t" answers[1] }'; }
for set in tatoeba rohan; do
  learned "$set" | "$bin/syrinx-convert" "$work/mozc.syrinxdict" --learn > "$work/$set.learn.out"
  echo "$set, learning each answer: $("$work/venv/bin/python" "$here/score.py" "$work/$set.tsv" "$work/$set.learn.out" --spelling)"
done
for pair in rohan:tatoeba tatoeba:rohan; do
  set="${pair#*:}"
  { learned "${pair%:*}"; cut -f1 "$work/$set.tsv"; } | "$bin/syrinx-convert" "$work/mozc.syrinxdict" --learn |
    tail -n "$(wc -l < "$work/$set.tsv")" > "$work/$set.learn.out"
  echo "$set after learning ${pair%:*}: $("$work/venv/bin/python" "$here/score.py" "$work/$set.tsv" "$work/$set.learn.out" --spelling)"
done

# Half a reading must bring up the word, and the predictions must not push down a word typed in full
"$work/venv/bin/python" "$here/predict.py" words "$work/tatoeba.tsv" "$work/rohan.tsv" > "$work/words.tsv"
for part in full half; do
  python3 "$here/predict.py" "$part" "$work/words.tsv" | "$bin/syrinx-convert" "$work/mozc.syrinxdict" --predict > "$work/words.$part.out"
done
python3 "$here/predict.py" score "$work/words.tsv" "$work/words.full.out" "$work/words.half.out"

# A mark left out (か for が) or taken for another (ば for ぱ) must be put back, and readings typed as they should be must stay as they are
for set in tatoeba words; do
  python3 "$here/marks.py" "$work/$set.tsv" > "$work/$set.marks.tsv"
  python3 "$here/marks.py" "$work/$set.tsv" --swap > "$work/$set.swap.tsv"
  for kind in "" .marks .swap; do
    awk -F'\t' '{ print $1 "\t" $3 }' "$work/$set$kind.tsv" | "$bin/syrinx-convert" "$work/mozc.syrinxdict" --correct > "$work/$set$kind.correct.out"
  done
  echo "$set, corrected: $("$work/venv/bin/python" "$here/score.py" "$work/$set.tsv" "$work/$set.correct.out" --spelling)"
  echo "$set without a mark, corrected: $("$work/venv/bin/python" "$here/score.py" "$work/$set.marks.tsv" "$work/$set.marks.correct.out" --spelling)"
  echo "$set with another mark, corrected: $("$work/venv/bin/python" "$here/score.py" "$work/$set.swap.tsv" "$work/$set.swap.correct.out" --spelling)"
done
