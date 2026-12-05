import re
from rapidfuzz import fuzz, process, utils


def normalize(text):
    # lowercase, drop punctuation and Spanish accents
    return utils.default_process(text).translate(str.maketrans("áéíóúüñ", "aeiouun"))


class HymnSearch:
    def __init__(self, files):  # {number: filename}
        self.titles = {
            n: re.sub(r"^\d+[\s._\-)]*", "", f.rsplit(".", 1)[0]).replace("_", " ")
            for n, f in sorted(files.items()) if 1 <= n <= 191
        }
        self.choices = {n: normalize(t) for n, t in self.titles.items()}

    def search(self, query, limit=8):
        q = query.strip()
        if q.isdecimal():
            digits = q.lstrip("0")
            found = sorted((n for n in self.titles if digits and str(n).startswith(digits)),
                           key=lambda n: (len(str(n)), n))[:limit]
        elif normalize(q).strip():
            hits = process.extract(normalize(q), self.choices, scorer=fuzz.WRatio,
                                   processor=None, limit=limit, score_cutoff=60)
            found = [number for _title, _score, number in hits]
        else:
            found = []
        return [{"number": n, "title": self.titles[n]} for n in found]
