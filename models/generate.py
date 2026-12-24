"""Rebuild with: uv run --no-project --with wordfreq==3.1.1 models/generate.py"""
from collections import Counter
from math import log10
from pathlib import Path
from struct import pack

from wordfreq import get_frequency_dict

ROOT = Path(__file__).parent
ALPHABETS = {
    "en": "abcdefghijklmnopqrstuvwxyz",
    "ru": "абвгдеёжзийклмнопрстуфхцчшщъыьэюя",
    "uk": "абвгґдеєжзиіїйклмнопрстуфхцчшщьюя",
}


def fingerprint(word):
    value = 14695981039346656037
    for byte in word.encode():
        value = ((value ^ byte) * 1099511628211) & 0xFFFFFFFFFFFFFFFF
    return value & ~255


for lang, alphabet in ALPHABETS.items():
    letters = set(alphabet)
    entries = {}
    pairs, triples = Counter(), Counter()
    for word, freq in get_frequency_dict(lang).items():
        if not (1 <= len(word) <= 36 and letters.issuperset(word)):
            continue
        key = fingerprint(word)
        assert key not in entries
        entries[key] = round((9 + log10(freq)) * 25)
        padded = "^^" + word + "^"
        weight = (freq * 1e9) ** 0.4
        for i in range(len(word) + 1):
            pairs[padded[i:i+2]] += weight
            triples[padded[i:i+3]] += weight
        if len(entries) == 220_000:
            break
    # 0 is the word boundary. Store -log10 P(c | ab) with additive smoothing.
    symbols = "^" + alphabet
    with (ROOT / f"{lang}.bin").open("wb") as out:
        out.write(b"Keyloom v1 | wordfreq 3.1.1, Robyn Speer et al. | CC BY-SA 4.0 | See NOTICE.md\n")
        for a in symbols:
            for b in symbols:
                for c in symbols:
                    p = (triples[a+b+c] + 0.1) / (pairs[a+b] + 0.1 * len(symbols))
                    out.write(bytes([min(255, round(-log10(p) * 32))]))
        for key, score in sorted(entries.items()):
            out.write(pack("<Q", key | score))
    print(lang, len(entries))
