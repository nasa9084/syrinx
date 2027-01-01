"""Make the sentences for statistics.cc: python3 sentences.py <output> <parquet file>... --without set.tsv...

The files are those of FineWeb-2 (or any with a column "text"). Writes one sentence a line, with each number as 0, as
WordPairs.withoutNumbers does. A sentence that comes again is left out (remembering them takes about
4 GB for 60 million), and so are those that share 14 characters in a row with a set of Evaluation.
"""
import multiprocessing, re, sys
import pyarrow.parquet
import evaluation

SENTENCE = re.compile("[ぁ-ゖァ-ヶー一-鿿々、。？！「」・0a-zA-Z（）％]+")
COUNTERS = "人年月日時分階本枚個円回度歳つ秒畳泊番週点冊匹割名席軒台件位代倍号段章杯頭通着社"
# 2.5, 1,000 and 12:30 are one number. 一番 and 一部 are words of their own
NUMBER = re.compile(f"[0-9]+(?:[.,:][0-9]+)*|[一二三四五六七八九十百千万億]{{2,}}|[二三四五六七八九十百千万億](?=[{COUNTERS}])")
TO_HALF_WIDTH = str.maketrans("０１２３４５６７８９：，．", "0123456789:,.")
TO_FULL_WIDTH = str.maketrans("?!,%", "？！、％")

def sentences(job):
    path, group = job
    found = []
    for text in pyarrow.parquet.ParquetFile(path).read_row_group(group, columns=["text"]).column(0).to_pylist():
        for line in text.split("\n"):
            line = NUMBER.sub("0", line.translate(TO_HALF_WIDTH)).translate(TO_FULL_WIDTH)
            for sentence in re.findall("[^。？！]+[。？！]?", line):
                sentence = sentence.strip()
                if (6 <= len(sentence) <= 120 and SENTENCE.fullmatch(sentence) and re.search("[ぁ-ゖ]", sentence)
                        and not any(run in LEFT_OUT for run in evaluation.runs(sentence))):
                    found.append(sentence + "\n")
    return "".join(found)

if __name__ == "__main__":
    split = sys.argv.index("--without")
    output, paths = sys.argv[1], sys.argv[2:split]
    LEFT_OUT = evaluation.load(sys.argv[split + 1:])
    # Numbers are 0 in what is compared
    LEFT_OUT |= {NUMBER.sub("0", run) for run in LEFT_OUT}
    jobs = [(path, group) for path in paths for group in range(pyarrow.parquet.ParquetFile(path).num_row_groups)]
    with multiprocessing.get_context("fork").Pool() as pool, open(output, "w", encoding="utf-8") as file:
        seen = set()
        for text in pool.imap(sentences, jobs, 2):
            for line in text.splitlines(keepends=True):
                if (key := hash(line)) not in seen:
                    seen.add(key)
                    file.write(line)
