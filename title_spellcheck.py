"""Small, offline spell checking for sermon titles in one selected language."""

import re

from spellchecker import SpellChecker


_WORDS = re.compile(r"[^\W\d_]+(?:['’][^\W\d_]+)*", re.UNICODE)


class TitleSpellchecker:
    def __init__(self, language="es", custom_words=()):
        self._spell = SpellChecker(language=language, distance=1)
        self._spell.word_frequency.load_words(custom_words)

    @staticmethod
    def _match_case(source, suggestion):
        if source.isupper():
            return suggestion.upper()
        if source[:1].isupper():
            return suggestion.capitalize()
        return suggestion

    def check(self, text):
        issues = []
        for match in _WORDS.finditer(text):
            word = match.group(0)
            if self._spell.word_frequency[word.lower()]:
                continue

            suggestion = self._spell.correction(word.lower())
            if not suggestion or suggestion == word.lower():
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
        if cleaned:
            self._spell.word_frequency.add(cleaned)
            return cleaned
        return ""
