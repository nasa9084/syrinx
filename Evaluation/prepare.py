"""Turn a data set into the common form: reading, tab, accepted texts separated by "|", tab, the text before.

python3 prepare.py ajimee evaluation_items.json > ajimee.tsv
python3 prepare.py mozc evaluation.tsv > mozc.tsv      (only the lines that expect a whole text)
python3 prepare.py imebench sources/c3/ja_A.jsonl > imebench-easy.tsv      (also ja_B, ja_C, posts_ja and ctx_ja)
"""
import json, re, sys

def hiragana(text):
    return "".join(chr(ord(c) - 0x60) if "ァ" <= c <= "ヶ" else c for c in text)

def sentences(text):
    return re.findall("[^。！？]+[。！？]*", text)

kind, path = sys.argv[1:]
if kind == "ajimee":
    for item in json.load(open(path, encoding="utf-8")):
        print(hiragana(item["input"]), "|".join(item["expected_output"]), item["context_text"], sep="\t")
elif kind == "imebench":
    for item in map(json.loads, open(path, encoding="utf-8")):
        reading, text, before = "".join(item["chunks"]), item["text"], item.get("context", "")
        if item.get("kind") == "mix":  # has English words
            continue
        if "kind" not in item:
            print(reading, text, before, sep="\t")
            continue
        # A post is typed one sentence at a time
        for reading, text in zip(sentences(reading), sentences(text), strict=True):
            print(reading, text, before, sep="\t")
            before += text
else:
    for line in open(path, encoding="utf-8"):
        fields = line.rstrip("\n").split("\t")
        if not line.startswith("#") and fields[3] == "Conversion Expected":
            print(fields[1], fields[4], sep="\t")
