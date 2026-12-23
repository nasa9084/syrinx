"""Make the examples for syrinx-train: python3 prepare.py jpn_sentences.tsv wikipedia.parquet... --without set.tsv... > examples.tsv

Each line is the text before, a reading and how it is written. SudachiPy gives the readings. Half of the sentences are cut into
pieces of one to three phrases, as people type them. Sentences that share 8 characters in a row with a set of Evaluation are left out.
"""
import hashlib, random, re, sys, unicodedata
import pyarrow.parquet, sudachipy

PER_FILE = 440_000  # sentences from each file of Wikipedia
PER_ARTICLE = 12

def hiragana(text):
    return "".join(chr(ord(c) - 0x60) if "ァ" <= c <= "ヶ" else c for c in text)

def runs(text):
    text = re.sub("[^ぁ-んァ-ヶー一-鿿々a-zA-Z0-9]", "", unicodedata.normalize("NFKC", text))
    return {text[i:i + 8] for i in range(max(1, len(text) - 7))}

def sentences(tatoeba, wikipedia):
    for line in open(tatoeba, encoding="utf-8"):
        yield line.rstrip("\n").split("\t")[2]
    for path in wikipedia:
        count = 0
        for batch in pyarrow.parquet.ParquetFile(path).iter_batches(batch_size=200, columns=["text"]):
            for article in batch.column(0).to_pylist():
                found = [s for line in article.split("\n") for s in re.split("(?<=。)", line) if s.endswith("。")]
                random.Random(hashlib.sha256(article.encode()).digest()).shuffle(found)
                yield from found[:PER_ARTICLE]
                count += len(found[:PER_ARTICLE])
            if count > PER_FILE:
                break

def phrases(words):
    """[text, reading] of each phrase: a content word with the particles and endings after it"""
    result = []
    for word in words:
        surface, pos = word.surface(), word.part_of_speech()
        reading = surface if re.fullmatch("[、？！]", surface) else hiragana(word.reading_form())
        follows = pos[0] in ("助詞", "助動詞", "補助記号", "接尾辞") or pos[1] == "非自立可能" and pos[0] != "名詞"
        if follows and result:
            result[-1][0] += surface
            result[-1][1] += reading
        else:
            result.append([surface, reading])
    return result

arguments, held = sys.argv[1:], []
if "--without" in arguments:
    index = arguments.index("--without")
    arguments, held = arguments[:index], arguments[index + 1:]
excluded = set()
for path in held:
    for line in open(path, encoding="utf-8"):
        if line.startswith("#"):
            continue
        reading, accepted, *_ = line.rstrip("\n").split("\t")
        for text in accepted.split("|") + [hiragana(reading)]:
            excluded |= runs(text)

tokenizer = sudachipy.Dictionary().tokenizer()
choice, seen = random.Random(0), set()
for sentence in sentences(arguments[0], arguments[1:]):
    sentence = re.sub("（[^）]*）", "", sentence).strip().rstrip("。")
    if (not 4 <= len(sentence) <= 60 or sentence in seen or not re.fullmatch("[ぁ-ゖァ-ヶー一-鿿々、？！]+", sentence)
            or not re.search("[一-鿿]", sentence)):
        continue
    seen.add(sentence)
    if runs(sentence) & excluded:
        continue
    words = tokenizer.tokenize(sentence, sudachipy.SplitMode.C)
    if any(word.is_oov() for word in words):
        continue
    parts = phrases(words)
    if any(not re.fullmatch("[ぁ-ゖー、？！]+", reading) for _, reading in parts) or runs("".join(r for _, r in parts)) & excluded:
        continue
    whole = len(parts) == 1 or choice.random() < 0.5
    start = 0
    while start < len(parts):
        end = len(parts) if whole else min(len(parts), start + choice.choice([1, 1, 2, 2, 3]))
        reading = "".join(r for _, r in parts[start:end])
        if len(reading) >= 2:
            print("".join(t for t, _ in parts[:start])[-20:], reading, "".join(t for t, _ in parts[start:end]), sep="\t")
        start = end
