"""Offline spell checking for sermon titles in one selected language.

Uses Hunspell dictionaries (the same engine and word lists as Chrome, Firefox
and LibreOffice) through spylls, a pure-Python Hunspell port. Hunspell knows
every conjugation and plural, so words like "controlar" are recognised.

Falls back to pyspellchecker's frequency list when no Hunspell dictionary
is available.
"""

import re
from itertools import islice
from pathlib import Path

_WORDS = re.compile(r"[^\W\d_]+(?:['’][^\W\d_]+)*", re.UNICODE)

# Dictionary files to try, in order, for each app language.
DICTIONARY_NAMES = {
    "es": ("es_CO", "es_ES", "es"),
    "en": ("en_US", "en_GB", "en"),
}


def _load_hunspell(language, folders):
    try:
        from spylls.hunspell import Dictionary
    except ImportError:
        return None
    names = DICTIONARY_NAMES.get(language, (language,))
    for folder in folders:
        for name in names:
            base = Path(folder) / name
            if base.with_suffix(".aff").is_file() and base.with_suffix(".dic").is_file():
                try:
                    return Dictionary.from_files(str(base))
                except Exception as err:
                    print(f"Could not load dictionary {base}: {err}")
    if language == "en":
        try:
            return Dictionary.from_files("en_US")  # bundled with spylls
        except Exception:
            pass
    return None


class TitleSpellchecker:
    def __init__(self, language="es", custom_words=(), dictionary_folders=()):
        self._custom = {w.strip().casefold() for w in custom_words if w.strip()}
        self._hunspell = _load_hunspell(language, dictionary_folders)
        self._spell = None
        if self._hunspell is None:
            from spellchecker import SpellChecker
            print(f"No Hunspell dictionary for '{language}'; using pyspellchecker")
            self._spell = SpellChecker(language=language, distance=1)
            self._spell.word_frequency.load_words(self._custom)
        self._cache = {}

    @property
    def engine(self):
        return "hunspell" if self._hunspell is not None else "pyspellchecker"

    @staticmethod
    def _match_case(source, suggestion):
        if source.isupper():
            return suggestion.upper()
        if source[:1].isupper():
            return suggestion[:1].upper() + suggestion[1:]
        return suggestion

    def _suggestion_for(self, word):
        """Return a correction, or None if the word is fine."""
        if word.casefold() in self._custom:
            return None
        if self._hunspell is not None:
            # Hunspell handles capitalised and all-caps forms itself.
            if self._hunspell.lookup(word) or self._hunspell.lookup(word.lower()):
                return None
            first = next(islice(self._hunspell.suggest(word), 1), None)
            return first or ""  # "" = misspelled, but no suggestion
        normalized = word.lower()
        if self._spell.word_frequency[normalized]:
            return None
        return self._spell.correction(normalized) or ""

    def check(self, text):
        issues = []
        for match in _WORDS.finditer(text):
            word = match.group(0)
            if word not in self._cache:
                self._cache[word] = self._suggestion_for(word)
            suggestion = self._cache[word]
            if not suggestion or suggestion.casefold() == word.casefold():
                continue
            issues.append({
                "start": match.start(),
                "length": len(word),
                "word": word,
                "suggestion": self._match_case(word, suggestion),
            })
        return issues

    def add_word(self, word):
        cleaned = word.strip()
        if not cleaned:
            return ""
        self._custom.add(cleaned.casefold())
        if self._spell is not None:
            self._spell.word_frequency.add(cleaned.lower())
        self._cache = {k: v for k, v in self._cache.items() if k.casefold() != cleaned.casefold()}
        return cleaned
