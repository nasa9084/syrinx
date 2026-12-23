"""Words for scoring predictions, taken from the answers of the sets: python3 predict.py words set.tsv... > words.tsv
The candidates for them typed in full and in half: python3 predict.py score words.tsv full.tsv half.tsv
The readings to convert: python3 predict.py full|half words.tsv
"""
import random, sys

mode, *files = sys.argv[1:]
half = lambda reading: reading[:max(2, (len(reading) + 1) // 2)]
rows = lambda path: [line.rstrip("\n").split("\t") for line in open(path, encoding="utf-8") if not line.startswith("#")]
if mode == "words":
    import sudachipy
    tokenizer = sudachipy.Dictionary().tokenizer()
    hiragana = lambda s: "".join(chr(ord(c) - 0x60) if "ァ" <= c <= "ヶ" else c for c in s)
    words = set()
    for path in files:
        for _, accepted, *_ in rows(path):
            for word in tokenizer.tokenize(accepted.split("|")[0], sudachipy.SplitMode.C):
                kind, detail, _, _, _, form = word.part_of_speech()
                reading = hiragana(word.reading_form())
                if kind not in ("名詞", "動詞", "形容詞", "形状詞", "副詞") or detail in ("数詞", "非自立可能"): continue
                if kind in ("動詞", "形容詞") and not form.startswith("終止形"): continue
                if len(reading) >= 3 and all("ぁ" <= c <= "ゖ" or c == "ー" for c in reading): words.add((reading, word.surface()))
    words = sorted(words)
    random.seed(1)
    random.shuffle(words)
    for word in words[:1500]: print(*word, sep="\t")
elif mode in ("full", "half"):
    for reading, _ in rows(files[0]): print(reading if mode == "full" else half(reading))
else:
    words = rows(files[0])
    for name, path in zip(("typed in full", "typed in half"), files[1:]):
        found = list(zip(words, rows(path)))
        print(f"{name}: {len(words)} words", *(f"in the first {k} {sum(w[1] in c[:k] for w, c in found) / len(words):.1%}" for k in (1, 3, 5, 8)), sep="  ")
