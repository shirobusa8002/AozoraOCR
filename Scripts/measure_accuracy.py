#!/usr/bin/env python3
"""Measure OCR text against a UTF-8 reference: measure_accuracy.py reference.txt actual.txt."""
import re
import sys
from pathlib import Path


def distance(a, b):
    row = list(range(len(b) + 1))
    for i, char in enumerate(a, 1):
        next_row = [i]
        for j, other in enumerate(b, 1):
            next_row.append(min(next_row[-1] + 1, row[j] + 1, row[j - 1] + (char != other)))
        row = next_row
    return row[-1]


def ruby(text):
    return re.findall(r'｜([^《｜\n]+)《([^》\n]+)》', text)


def main():
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    expected, actual = [Path(p).read_text(encoding='utf-8') for p in sys.argv[1:]]
    plain = lambda s: re.sub(r'｜([^《｜\n]+)《[^》\n]+》', r'\1', s).replace('\n', '')
    reference, result = plain(expected), plain(actual)
    print(f'CER: {distance(reference, result) / max(len(reference), 1):.4f} ({len(reference)} reference characters)')
    expected_ruby, actual_ruby = ruby(expected), ruby(actual)
    matched = sum(1 for pair in expected_ruby if pair in actual_ruby)
    print(f'Ruby recall: {matched}/{len(expected_ruby)}')


if __name__ == '__main__':
    main()
