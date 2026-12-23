"""Turn a data set into the common form: reading, tab, accepted texts separated by "|", tab, the text before.

python3 prepare.py ajimee evaluation_items.json > ajimee.tsv
python3 prepare.py mozc evaluation.tsv > mozc.tsv      (only the lines that expect a whole text)
"""
import json, sys

def hiragana(text):
    return "".join(chr(ord(c) - 0x60) if "ァ" <= c <= "ヶ" else c for c in text)

kind, path = sys.argv[1:]
if kind == "ajimee":
    for item in json.load(open(path, encoding="utf-8")):
        print(hiragana(item["input"]), "|".join(item["expected_output"]), item["context_text"], sep="\t")
else:
    for line in open(path, encoding="utf-8"):
        fields = line.rstrip("\n").split("\t")
        if not line.startswith("#") and fields[3] == "Conversion Expected":
            print(fields[1], fields[4], sep="\t")
