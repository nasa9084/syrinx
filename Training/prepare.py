"""Make the examples for syrinx-train: python3 prepare.py jpn_sentences.tsv wikipedia.parquet... --without set.tsv... > examples.tsv

Each line is the text before, a reading and how it is written. SudachiPy gives the readings. Half of the sentences are cut into
pieces of one to three phrases, as people type them, and some of them inside a phrase. Numbers are only in the text before. Sentences that share 8 characters in a row with a set of Evaluation are left out.
"""
import hashlib, random, re, sys, unicodedata
import pyarrow.parquet, sudachipy

PER_FILE = 440_000  # sentences from each file of Wikipedia
PER_ARTICLE = 12
TATOEBA_TIMES = 3  # Its sentences are closer to what people type, so they count for more
MIDDLE = 0.2  # of the sentences are cut between any words

def hiragana(text):
    return "".join(chr(ord(c) - 0x60) if "ァ" <= c <= "ヶ" else c for c in text)

def runs(text):
    text = re.sub("[^ぁ-んァ-ヶー一-鿿々a-zA-Z0-9]", "", unicodedata.normalize("NFKC", text))
    return {text[i:i + 8] for i in range(max(1, len(text) - 7))}

def sentences(tatoeba, wikipedia):
    for line in open(tatoeba, encoding="utf-8"):
        yield line.rstrip("\n").split("\t")[2], TATOEBA_TIMES
    for path in wikipedia:
        count = 0
        for batch in pyarrow.parquet.ParquetFile(path).iter_batches(batch_size=200, columns=["text"]):
            for article in batch.column(0).to_pylist():
                found = [s for line in article.split("\n") for s in re.split("(?<=。)", line) if s.endswith("。")]
                random.Random(hashlib.sha256(article.encode()).digest()).shuffle(found)
                yield from ((sentence, 1) for sentence in found[:PER_ARTICLE])
                count += len(found[:PER_ARTICLE])
            if count > PER_FILE:
                break

# SudachiPy gives the formal reading of these. People type the first ones more
COMMON_READINGS = {"私": ["わたし"] * 9 + ["わたくし"], "日本": ["にほん"] * 9 + ["にっぽん"], "明日": ["あした", "あした", "あす"]}

# After a number: usually, after 3, and after 1, 6, 8 and 0
COUNTER_READINGS = {"本": ("ほん", "ぼん", "ぽん"), "匹": ("ひき", "びき", "ぴき"), "杯": ("はい", "ばい", "ぱい"), "分": ("ふん", "ぷん", "ぷん")}
FULL_WIDTH_DIGITS = str.maketrans("０１２３４５６７８９", "0123456789")

def is_number(phrase):
    return phrase[0][0][0] in "0123456789"

def phrases(words):
    """The words of each phrase, [text, reading]: a content word with the particles and endings after it. A number is one by itself"""
    result = []
    for word in words:
        surface, pos = word.surface(), word.part_of_speech()
        if surface.isdigit() and surface.isascii():
            result.append([[surface, surface]])
            continue
        reading = surface if re.fullmatch("[、？！]", surface) else hiragana(word.reading_form())
        if surface in COMMON_READINGS:
            reading = choice.choice(COMMON_READINGS[surface])
        if result and is_number(result[-1]):
            if reading in COUNTER_READINGS.get(surface, ()):
                reading = COUNTER_READINGS[surface][{"3": 1, "1": 2, "6": 2, "8": 2, "0": 2}.get(result[-1][0][0][-1], 0)]
            result.append([[surface, reading]])
            continue
        follows = pos[0] in ("助詞", "助動詞", "補助記号", "接尾辞") or pos[1] == "非自立可能" and pos[0] != "名詞"
        if follows and result:
            result[-1].append([surface, reading])
        else:
            result.append([[surface, reading]])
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
for sentence, times in sentences(arguments[0], arguments[1:]):
    sentence = re.sub("（[^）]*）", "", sentence).strip().rstrip("。").translate(FULL_WIDTH_DIGITS)
    if (not 4 <= len(sentence) <= 60 or sentence in seen or not re.fullmatch("[ぁ-ゖァ-ヶー一-鿿々、？！0-9]+", sentence)
            or not re.search("[一-鿿]", sentence)):
        continue
    seen.add(sentence)
    if runs(sentence) & excluded:
        continue
    words = tokenizer.tokenize(sentence, sudachipy.SplitMode.C)
    if any(word.is_oov() for word in words):
        continue
    parts = phrases(words)
    # People also stop inside a phrase, and go on from there
    if choice.random() < MIDDLE:
        parts = [[word] for part in parts for word in part]
    parts = [["".join(text for text, _ in part), "".join(reading for _, reading in part)] for part in parts]
    if any(not re.fullmatch("[ぁ-ゖー、？！]+|[0-9]+", reading) for _, reading in parts) or runs("".join(r for _, r in parts)) & excluded:
        continue
    whole = len(parts) == 1 or choice.random() < 0.5
    start = 0
    while start < len(parts):
        end = len(parts) if whole else min(len(parts), start + choice.choice([1, 1, 2, 2, 3]))
        end = next((i for i in range(start, end) if parts[i][0].isdigit()), end)
        reading = "".join(r for _, r in parts[start:end])
        after_number = start > 0 and parts[start - 1][0].isdigit()
        if len(reading) >= 2 or reading and after_number:
            line = "\t".join(["".join(t for t, _ in parts[:start])[-20:], reading, "".join(t for t, _ in parts[start:end])])
            print(*[line] * times, sep="\n")
        start = max(end, start + 1)
