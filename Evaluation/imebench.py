"""Score the converter as IME Benchmark system (https://github.com/Capitata-dev/ime-benchmark-system) scores an IME: from the keys,
slips and all, with the table of accepted writings that comes with it.

python3 imebench.py <checkout of ime-benchmark-system> <syrinx-convert> <dictionary>

What the table does not know is wrong here ("unknown"), so this can only be lower than what people looking at it would say. Prints
the totals alone: whoever looks at single mistakes and mends them is no longer measuring.
"""
import collections, concurrent.futures, os, subprocess, sys

root, *command = sys.argv[1:]
sys.path.insert(0, os.path.join(root, "tools"))
import bench

SETS = ["c3_jaA", "c3_jaB", "c3_jaC", "c3_postsja", "c3_jactx", "c3_jaslip", "c3_postsjaslip", "ajimee", "mozc"]
GROUPS = {
    "ordinary": ["c3_jaA", "c3_jaB", "c3_postsja"], "names and numbers": ["c3_jaC"], "text before": ["c3_jactx"],
    "slips": ["c3_jaslip", "c3_postsjaslip"], "AJIMEE": ["ajimee"], "Mozc": ["mozc"], "all": SETS,
}
sets, labels = bench.load_sets("dev"), bench.load_labels("dev")
questions = []
for name in SETS:
    posts = {}
    for row in sets[name]["rows"]:
        before = row.get("context", "")
        if name.startswith("c3_posts"):
            # The sentences of a post are typed one after another
            post = row["id"].split("-")[0]
            before = posts.get(post, "")
            posts[post] = before + row["meant"]
        questions.append((name, row, before))

def convert(part):
    lines = "".join(f"{row['keys']}\t{before}\n" for _, row, before in part)
    result = subprocess.run([*command, "--keys"], input=lines, capture_output=True, text=True, check=True).stdout.split("\n")
    return [line.split("\t")[0] for line in result[:len(part)]]

jobs = os.cpu_count() or 1
answers = [None] * len(questions)
with concurrent.futures.ThreadPoolExecutor(jobs) as pool:
    for index, part in enumerate(pool.map(convert, [questions[i::jobs] for i in range(jobs)])):
        answers[index::jobs] = part

verdicts = collections.defaultdict(collections.Counter)
for (name, row, _), answer in zip(questions, answers):
    verdicts[name][bench.verdict(row, answer, labels)] += 1
for group, names in GROUPS.items():
    counts = sum((verdicts[name] for name in names), collections.Counter())
    right, total = counts["exact"] + counts["A"], sum(counts.values())
    print(f"{group}: {100 * right / total:.1f}% ({right} of {total}, {counts['?']} unknown)")
