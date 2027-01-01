"""Make the examples for syrinx-train: python3 prepare.py <sentences>... --without set.tsv... > examples.tsv

The sentences are Tatoeba's jpn_sentences.tsv, parquet files with a column "text" (FineWeb-2, Wikipedia), or that of JESC
(subtitles).

Each line is the text before, a reading and how it is written. SudachiPy gives the readings, and number_readings.py those of numbers.
Most sentences are whole, and the others are cut into pieces of one to four phrases, as people type them. Sentences with a word
SudachiPy does not know, and those that share 14 characters in a row with a set of Evaluation, are left out.
"""
import multiprocessing, random, re, sys, unicodedata
import pyarrow.parquet, sudachipy
import evaluation, number_readings

PER_PAGE = 6  # sentences of each page or article
PARTICLES_LEFT_OUT = 0.4  # of the casual sentences come again without them, as people talk: 電源入ってる
BEFORE = 60  # characters

ALLOWED = re.compile("[ぁ-ゖァ-ヶー一-鿿々、。？！「」・0-9]+")
READABLE = re.compile("[ぁ-ゖー、。？！「」・]+")
TO_HALF_WIDTH = str.maketrans("０１２３４５６７８９", "0123456789")
# SudachiPy gives the formal reading of these. People type the first ones more
COMMON_READINGS = {"私": ["わたし"] * 9 + ["わたくし"], "日本": ["にほん"] * 9 + ["にっぽん"], "明日": ["あした", "あした", "あす"]}

def hiragana(text):
    return "".join(chr(ord(c) - 0x60) if "ァ" <= c <= "ヶ" else c for c in text)

def number(words, index, before, choose):
    """The number that begins at a word with what it counts, its reading and the index after it, or None"""
    digits = ""
    while index < len(words) and words[index].surface().isdigit():
        digits += words[index].surface()
        index += 1
    unit = ""
    if index < len(words) and words[index].surface() in ("万", "億"):
        unit = words[index].surface()
        index += 1
    if index == len(words):
        return None
    counter = words[index].surface()
    index += 1
    if index < len(words) and counter + words[index].surface() in number_readings.COUNTERS:
        counter += words[index].surface()
        index += 1
    value = digits + {"": "", "万": "0000", "億": "00000000"}[unit]
    reading = number_readings.read(value, counter, before, choose)
    return reading and (digits + unit + counter, reading, index)

def phrases(words, choose):
    """Lists of (how it is written, reading, part of speech) for each phrase, or None"""
    result = []
    index = 0
    while index < len(words):
        text, part = words[index].surface(), words[index].part_of_speech()
        if text.isdigit():
            found = number(words, index, result[-1][-1][0][-1] if result else "", choose)
            if not found:
                return None
            result.append([(found[0], found[1], "数")])
            index = found[2]
            continue
        if text in COMMON_READINGS:
            reading = choose.choice(COMMON_READINGS[text])
        elif re.fullmatch("[ぁ-ゖー、。？！「」・]+", text):
            reading = text
        else:
            reading = hiragana(words[index].reading_form())
        goes_on = part[0] in ("助詞", "助動詞", "補助記号", "接尾辞") or part[1] == "非自立可能" and part[0] != "名詞"
        if goes_on and result and text != "「":
            result[-1].append((text, reading, part[0]))
        else:
            result.append([(text, reading, part[0])])
        index += 1
    return result

def without_particles(parts):
    result = [list(part) for part in parts]
    for part, after in zip(result, result[1:]):
        if len(part) > 1 and part[-1][0] in ("を", "が", "に") and re.search("[一-鿿ァ-ヶー]$", part[-2][0]) and after[0][2] == "動詞":
            part.pop()
    return result if result != parts else None

def examples(parts, before, choose):
    if choose.random() < 0.1:
        parts = [[word] for part in parts for word in part]
    pieces = [("".join(word[0] for word in part), "".join(word[1] for word in part)) for part in parts]
    if not all(READABLE.fullmatch(reading) for _, reading in pieces):
        return
    is_whole = choose.random() < 0.6
    start = 0
    while start < len(pieces):
        end = len(pieces) if is_whole else min(len(pieces), start + choose.choice([1, 2, 2, 3, 4]))
        text, reading = ("".join(piece[i] for piece in pieces[start:end]) for i in (0, 1))
        has_word = re.search("[一-鿿ァ-ヶ0-9]", text) and 2 <= len(reading) <= 90
        if has_word or len(reading) >= 3 and choose.random() < 0.3:
            yield f"{before[-BEFORE:]}\t{reading}\t{text}\n"
        before += text
        start = end

def read(sentence, choose):
    """The phrases of a sentence, or None if it is not one to learn from"""
    if not ALLOWED.fullmatch(sentence) or not re.search("[一-鿿]", sentence) or any(run in LEFT_OUT for run in evaluation.runs(sentence)):
        return None
    words = list(TOKENIZER.tokenize(sentence, sudachipy.SplitMode.C))
    return None if any(word.is_oov() for word in words) else phrases(words, choose)

def casual(job):
    name, sentences = job
    choose = random.Random(name)
    found = []
    for sentence in sentences:
        sentence = sentence.translate(TO_HALF_WIDTH)
        if 4 <= len(sentence) <= 70 and (parts := read(sentence, choose)):
            found += examples(parts, "", choose)
            if choose.random() < PARTICLES_LEFT_OUT and (fewer := without_particles(parts)):
                found += examples(fewer, "", choose)
    return "".join(found)

def pages(job):
    path, group = job
    choose = random.Random(f"{path}{group}")
    found = []
    for page in pyarrow.parquet.ParquetFile(path).read_row_group(group, columns=["text"]).column(0).to_pylist():
        lines = [re.findall("[^。？！]+[。？！]+", line.translate(TO_HALF_WIDTH)) for line in page.split("\n")]
        places = [(line, index) for line, sentences in enumerate(lines) for index in range(len(sentences))]
        choose.shuffle(places)
        count = 0
        for line, index in places:
            sentence = re.sub("（[^）]*）", "", lines[line][index]).strip()
            if count < PER_PAGE and 5 <= len(sentence) <= 70 and re.search("[ぁ-ゖ]", sentence) and (parts := read(sentence, choose)):
                before = lines[line][index - 1].replace("\t", " ") if index and choose.random() < 0.5 else ""
                found += examples(parts, before, choose)
                count += 1
    return "".join(found)

def subtitles(path):
    """The sentences of JESC. Spaces stand for commas and periods there"""
    for batch in pyarrow.parquet.ParquetFile(path).iter_batches(columns=["translation"]):
        for pair in batch.column(0).to_pylist():
            text = unicodedata.normalize("NFKC", pair["ja"]).translate(str.maketrans("?!,", "？！、")).strip("…. ")
            text = re.sub(r"\([^)]*\)|[「」]|\.+", "", text).strip()
            yield re.sub(" +", "、", re.sub("(?<=[。、？！]) +", "", text))

if __name__ == "__main__":
    split = sys.argv.index("--without")
    LEFT_OUT = evaluation.load(sys.argv[split + 1:])
    TOKENIZER = sudachipy.Dictionary().tokenizer()
    with multiprocessing.get_context("fork").Pool() as pool:
        for path in sys.argv[1:split]:
            if path.endswith(".tsv"):
                sentences = [line.rstrip("\n").split("\t")[2] for line in open(path, encoding="utf-8")]
            elif "translation" in pyarrow.parquet.ParquetFile(path).schema_arrow.names:
                sentences = subtitles(path)
            else:
                sys.stdout.writelines(pool.imap(pages, [(path, group) for group in range(pyarrow.parquet.ParquetFile(path).num_row_groups)]))
                continue
            sentences = list(dict.fromkeys(sentences))
            sys.stdout.writelines(pool.imap(casual, [(f"{path}{i}", sentences[i:i + 20_000]) for i in range(0, len(sentences), 20_000)]))
