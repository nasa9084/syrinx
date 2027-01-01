"""What must not be learned: the sentences the converter is scored with"""
import re, unicodedata

LENGTH = 14  # characters in a row

def runs(text):
    text = re.sub("[^ぁ-んァ-ヶー一-鿿々a-zA-Z0-9]", "", unicodedata.normalize("NFKC", text))
    return [text[i:i + LENGTH] for i in range(max(1, len(text) - LENGTH + 1))]

def load(paths):
    """The runs of characters in the sets of Evaluation (a reading, the answers and the text before, separated by tabs)"""
    found = set()
    for path in paths:
        for line in open(path, encoding="utf-8"):
            if not line.startswith("#"):
                _, answers, *before = line.rstrip("\n").split("\t")
                for text in answers.split("|") + before:
                    found.update(run for run in runs(text) if len(run) >= 6)
    return found
