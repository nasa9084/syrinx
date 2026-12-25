"""The readings of a set with one mark left out of each (が typed as か, っ as つ), and those without any mark dropped:
python3 marks.py set.tsv > marks.tsv
With --swap, the mark is taken for another instead (ぱ typed as ば, っ as づ).
"""
import random, sys

plain = {c: chr(ord(c) - 1) for c in "がぎぐげござじずぜぞだぢづでどばびぶべぼ"}
plain |= {c: chr(ord(c) - 2) for c in "ぱぴぷぺぽ"} | {c: chr(ord(c) + 1) for c in "っゃゅょ"}
if "--swap" in sys.argv: plain = dict(zip("ばびぶべぼぱぴぷぺぽっづ", "ぱぴぷぺぽばびぶべぼづっ"))
random.seed(1)
for line in open(sys.argv[1], encoding="utf-8"):
    if line.startswith("#"): continue
    reading, *rest = line.rstrip("\n").split("\t")
    marked = [i for i, c in enumerate(reading) if c in plain]
    if not marked: continue
    i = random.choice(marked)
    print(reading[:i] + plain[reading[i]] + reading[i + 1:], *rest, sep="\t")
