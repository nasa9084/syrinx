"""Pick the sentences of the public corpora that tatoeba.tsv and rohan.tsv hold.

python3 prepare_public.py tatoeba jpn_transcriptions.tsv jpn_sentences_detailed.tsv > tatoeba.tsv
python3 prepare_public.py rohan Rohan4600_transcript_utf8.txt > rohan.tsv

The choice depends only on the input: sentences are ordered by a hash of their id, and one is skipped when a chosen one resembles it.
The 4th column says where the sentence comes from.
"""
import collections, difflib, hashlib, re, sys

def hiragana(text):
    return "".join(chr(ord(c) - 0x60) if "ァ" <= c <= "ヶ" else c for c in text)

def tatoeba(transcriptions, sentences):
    authors = {f[0]: f[3] for f in (line.rstrip("\n").split("\t") for line in open(sentences, encoding="utf-8"))}
    for line in open(transcriptions, encoding="utf-8"):
        id, _, _, checker, text = line.rstrip("\n").split("\t")
        # Furigana without a name was made by a program and nobody has checked it
        if not checker or authors.get(id, r"\N") == r"\N":
            continue
        parts = re.sub(r"\[([^|\]]+)\|([^\]]+)\]", lambda m: "\0" + m[2].replace("|", "") + "\0", text)
        yield id, re.sub(r"\[([^|\]]+)\|[^\]]+\]", r"\1", text), parts.replace("\0", ""), f"tatoeba:{id} {authors[id]}"

def rohan(path):
    for line in open(path, encoding="utf-8"):
        id, text = line.rstrip("\n").split(":", 1)
        text = text.rsplit(",", 1)[0]
        yield id, re.sub(r"\([^)]*\)", "", text), re.sub(r"[一-鿿々ヶ〆]+\(([^)]*)\)", r"\1", text), id

def usable(kind, text, reading):
    return (6 <= len(reading) <= 40 and re.search("[一-鿿]", text)
            and re.fullmatch("[ぁ-ゖー、？！]+", reading)          # everything has a reading, and no quotes or digits
            and not re.search("[。0-9０-９]", text)                 # one sentence, and no choice between 3 and 三
            and not (kind == "rohan" and re.search("[ァ-ヶ]", text)))  # ROHAN picks its katakana words for rare sounds

kind, *paths = sys.argv[1:]
size, names = {"tatoeba": (1000, 30), "rohan": (300, 0)}[kind]
items = list({"tatoeba": tatoeba, "rohan": rohan}[kind](*paths))
items.sort(key=lambda item: hashlib.sha256(item[0].encode()).digest())
chosen, seen, named = [], collections.defaultdict(list), 0
for id, text, reading, source in items:
    text, reading = text.rstrip("。"), hiragana(reading.rstrip("。"))
    if not usable(kind, text, reading):
        continue
    # Many sentences of Tatoeba are about the same few people
    has_name = bool(re.search("トム|メアリー|サミ|ジョン|マリア|レイラ", text))
    if has_name and named >= names:
        continue
    grams = {reading[i:i + 4] for i in range(len(reading) - 3)}
    near = {other for g in grams for other in seen[g]}
    if any(difflib.SequenceMatcher(None, reading, other).ratio() > 0.7 for other in near):
        continue
    for g in grams:
        seen[g].append(reading)
    named += has_name
    chosen.append((reading, text, "", source))
    if len(chosen) == size:
        break
for item in chosen:
    print(*item, sep="\t")
