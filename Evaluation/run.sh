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
"$bin/syrinx-dictc" "$work/mozc/src/data" "$work/mozc.syrinxdict"
python3 "$here/prepare.py" ajimee "$work/ajimee/JWTD_v2/v1/evaluation_items.json" > "$work/ajimee.tsv"
[ -e "$work/venv" ] || { python3 -m venv "$work/venv"; "$work/venv/bin/pip" install -q sudachipy==0.7.0 sudachidict_core==20261015; }
for set in everyday tatoeba rohan; do grep -v '^#' "$here/$set.tsv" > "$work/$set.tsv"; done
for set in everyday tatoeba rohan ajimee; do
  cut -f1 "$work/$set.tsv" | "$bin/syrinx-convert" "$work/mozc.syrinxdict" > "$work/$set.out"
  echo "$set: $("$work/venv/bin/python" "$here/score.py" "$work/$set.tsv" "$work/$set.out" --spelling)"
  echo "$set: $(cut -f1 "$work/$set.tsv" | "$bin/syrinx-convert" "$work/mozc.syrinxdict" --time)"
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
