"""Score the output of a converter: python3 score.py set.tsv output.tsv [--errors] [--spelling]

The output has a line per reading with its candidates separated by tabs, best first.
Prints how often the 1st candidate and one of the first 10 is accepted, the character error rate of the 1st,
and how many candidates there are for a reading: the fewer for the same "10 best", the fewer of them are useless.
With --spelling, another spelling of the same words (下さい and ください) counts as accepted,
and so does a number written another way (三十分 and 30分). This needs sudachipy and sudachidict_core.
"""
import re, sys, unicodedata

def distance(a, b):
    row = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        previous, row[0] = row[0], i
        for j, y in enumerate(b, 1):
            previous, row[j] = row[j], min(row[j] + 1, row[j - 1] + 1, previous + (x != y))
    return row[-1]

def number(run):
    """三百二十 and 3百20 as 320. Digits in a row are read one by one (三〇二 is 302)."""
    total = section = 0
    digits = ""
    for c in run:
        if c in "十百千":
            section += int(digits or 1) * {"十": 10, "百": 100, "千": 1000}[c]
            digits = ""
        elif c in "万億":
            total += (section + int(digits or 0) or 1) * {"万": 10**4, "億": 10**8}[c]
            section, digits = 0, ""
        else:
            digits += str("〇一二三四五六七八九".find(c)) if c in "〇一二三四五六七八九" else c
    return digits if digits == run else str(total + section + int(digits or 0))

def numbers(text):
    return re.sub("[〇一二三四五六七八九十百千万億0-9]+", lambda m: number(m[0]), re.sub(r"(?<=\d),(?=\d{3})", "", text))

# Full-width and half-width forms count as the same
normal = lambda s: unicodedata.normalize("NFKC", s)
if "--spelling" in sys.argv:
    import sudachipy
    tokenizer = sudachipy.Dictionary().tokenizer()
    # The reading is the same on both sides, so the dictionary form is enough to tell the words apart
    forms = lambda s: "".join(m.normalized_form() for m in tokenizer.tokenize(s, sudachipy.SplitMode.A))
    # Cutting a number into words can go differently once it is rewritten, so either way of comparing is enough
    words = lambda s: {forms(s), forms(numbers(s))}
else:
    words = lambda s: {s}
items = [line.rstrip("\n").split("\t") for line in open(sys.argv[1], encoding="utf-8") if not line.startswith("#")]
outputs = [line.rstrip("\n").split("\t") for line in open(sys.argv[2], encoding="utf-8")]
assert len(items) == len(outputs), (len(items), len(outputs))
first = ten = cer = 0
for (reading, accepted, *_), candidates in zip(items, outputs):
    accepted = [normal(a) for a in accepted.split("|")]
    candidates = [normal(c) for c in candidates] or [""]
    right = set().union(*map(words, accepted))
    found = [c in accepted or bool(words(c) & right) for c in candidates[:10]]
    first += found[0]
    ten += any(found)
    cer += min(distance(candidates[0], a) / len(a) for a in accepted)
    if "--errors" in sys.argv and not found[0]:
        print(f"{'  ' if any(found) else '✗ '}{candidates[0]}  ← {accepted[0]}")
n = len(items)
print(f"{n} items  1st {first / n:.1%}  10 best {ten / n:.1%}  CER {cer / n:.2%}  {sum(map(len, outputs)) / n:.1f} candidates")
