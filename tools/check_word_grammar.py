#!/usr/bin/env python3
"""Checks assets/word_grammar/ against its source, every row of it, and lists
what a person should look at. Changes nothing.

  1. Every word of the source is accounted for: its two texts are in the app
     character for character at the right surah, verse and word, or the word
     is listed as uncertain and has none. The place is found here without the
     alignment of build_word_grammar.py: by the word's number, and in the few
     verses the source counts otherwise by the word itself.
  2. The entries describe the words they are stored at: what an i'rab says of
     its own word (the prefix or the ﴿word﴾ it names, a joined pronoun, the
     visible sign of its case, a verb) is held against the word (evidence()).
     A verse whose entries were moved by one word would break this; so each
     verse is also tried moved by one, both ways.
  3. Entries that look wrong in the source. They are shown as they are.
  4. With --riwayat, the folder test/mushaf/riwaya_every_word_test.dart wrote:
     no word of a riwaya that the app gives the Hafs grammar differs from the
     Hafs word in more than the script (script_only()).

Usage: python3 -I tools/check_word_grammar.py QURAN_DB OUT_DIR [--riwayat DIR]
"""
import argparse
import collections
import gzip
import json
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_word_grammar as g  # noqa: E402

SHORT = 'ًٌٍَُِ'
SUKUN = 'ْۡ'
SPECIAL = {
    'basmala': lambda v, w: v == (1, 1),
    'disconnected letters': lambda v, w: len(w) > 1 and '\u0653' in w and not set(w) & set(SHORT),
    'ya with its noun': lambda v, w: w.startswith('يَٰٓ') or w.startswith('يَٰ'),
}


def bare(text):
    return re.sub('[\u064b-\u0652\u0670]', '', text)


def ending(word):
    """The vowel or tanwin a word ends in, '' for a sukun."""
    w = re.sub('([\u064e\u064f\u0650])([\u06d6-\u06db]?)[\u06e2\u06ed]',
               lambda m: g.TANWIN[m[1]], word)
    w = ''.join(g.SHAPES.get(c, c) if c in '\u0657\u065e\u0656' else c for c in w)
    marks = [c for c in w if c in SHORT + SUKUN or 'ء' <= c <= 'ي']
    while marks and (marks[-1] in 'اىويـ' or marks[-1] in SUKUN and marks[-2:-1] == ['ا']):
        marks.pop()
    return marks[-1] if marks and marks[-1] in SHORT else ''


CASE = {'الضمة': 'ٌُ', 'الفتحة': 'ًَ', 'الكسرة': 'ٍِ', 'السكون': ''}
PREFIX = {'الواو': 'و', 'الفاء': 'ف', 'الباء': 'ب', 'اللام': 'ل', 'الهمزة': 'ءأإ', 'همزة': 'ءأإ',
          'الكاف': 'ك', 'السين': 'س', 'التاء': 'ت'}
PRONOUN = {'هاء الغائب': 'ه', 'هاء الغائبة': 'ه', 'كاف المخاطب': 'ك', 'واو الجماعة': 'و',
           'نون النسوة': 'ن', 'ألف الاثنين': 'ا'}


def evidence(word, irab, sarf):
    """[(what, fits)] of what the entry says that can be read off [word]."""
    said, out = bare(irab), []
    drawn = re.sub('[^ء-غف-يٱ]', '', word).replace('ٱ', 'ا')
    m = re.match(r'\((\S+?)(?: \S+)?\)', said)
    if m and m[1] in PREFIX:
        out.append(('prefix', drawn[:1] in PREFIX[m[1]] or m[1] == 'السين' and 'س' in drawn[:3]))
    m = re.match(r'(?:\([^)]*\)[^﴿(]{0,60}،? و)?﴿([^﴾]*)﴾', said)
    if m:
        out.append(('named word', bool(g.quoted_word_fits('{' + m[1] + '}', word))))
    for name, letter in PRONOUN.items():
        if f'({name})' in said:
            out.append(('joined pronoun', letter in drawn[1:]))
    joined = 'ضمير متصل' in said or any(f'({n})' in said for n in PRONOUN) or '(ياء' in said
    m = re.search(r'علامة (?:رفعه|نصبه|جره|جزمه) (الضمة|الفتحة|الكسرة|السكون) الظاهر', said)
    if m and not joined and '﴿إذ﴾' not in said:
        end = ending(word)
        out.append(('case sign', end in CASE[m[1]] if end else m[1] == 'السكون'))
    for tense in ('فعل ماض', 'فعل مضارع', 'فعل أمر'):
        if tense in bare(sarf):
            out.append(('verb', tense in said))
    return out


def app_entries():
    """{(surah, ayah, word): (irab, sarf)} as the app reads them."""
    out = {}
    for surah in range(1, 115):
        d = json.loads(gzip.decompress((g.OUT / f'{surah:03}.json.gz').read_bytes()))
        for a, row in d['verses'].items():
            for n in range(len(row) // 2):
                i, s = row[2 * n:2 * n + 2]
                out[surah, int(a), n + 1] = (d['irab'][i] if i >= 0 else None,
                                             d['sarf'][s] if s >= 0 else None)
    return out


def places(ours, text):
    """{source key: our key}, without g.align()."""
    theirs = collections.defaultdict(dict)
    for (s, a, w), t in text.items():
        theirs[s, a][w] = t
    out = {}
    for v, words in ours.items():
        source = theirs[v]
        if sorted(source) == list(range(1, len(words) + 1)):
            out |= {(*v, w): (*v, w) for w in source}
            continue
        # Another count: only words found once on both sides.
        a, b = [g.sounds(w) for w in words], {w: g.sounds(t) for w, t in source.items()}
        for w, t in b.items():
            if a.count(t) == 1 and list(b.values()).count(t) == 1:
                out[(*v, w)] = (*v, a.index(t) + 1)
    return out


SUSPICIOUS = {
    'empty': lambda t: not t.strip(),
    'odd characters': lambda t: re.search(
        '[^\u0621-\u0652\u0670\u0671 .،؛:؟!()\\[\\]{}﴿﴾«»/\\-\u2026\u06e1\\n]', t),
    'unbalanced brackets': lambda t: any(t.count(a) != t.count(b)
                                         for a, b in ('()', '[]', '{}', '﴿﴾', '«»')),
    'no full stop at the end': lambda t: not t.rstrip().endswith('.'),
    'repeated word': lambda t: re.search(r'(?<!\S)(\S{4,}) \1(?!\S)', t),
    'double space or space at an end': lambda t: '  ' in t or t != t.strip(),
    'double punctuation': lambda t: re.search(r'(?<!\.)\.\.(?!\.)|،،|::|،\.|\.،', t),
    'no space after a full stop or colon': lambda t: re.search(r'[.:](?=[ء-ي])', t),
    'nothing between brackets': lambda t: re.search(r'\(\s*\)|\{\s*\}|﴿\s*﴾', t),
    'vowel without a letter': lambda t: re.search('(^|[\\s({﴿])[\u064b-\u0652]', t),
    'slash': lambda t: '/' in t,
    'word broken by a space': lambda t: re.search(r'(?<!\S)الْ? (?=[ء-ي])', t),
    'no vowels': lambda t: not re.search('[\u064b-\u0652]', t),
}


def drawn(word):
    out = []
    for c in word:
        if 'ء' <= c <= 'غ' or 'ف' <= c <= 'ي' or c in 'ٱےـ':
            out.append((c, []))
        elif out:
            out[-1][1].append(c)
    return out


BARE_LAM = 'the doubled lam written bare'
PAUSE = set('\u06d6\u06d7\u06d8\u06d9\u06da\u06db\u06dd\u06de\u06e9')
SAME_SIGN = {'\u0657': '\u064b', '\u065e': '\u064c', '\u0656': '\u064d', '\u06ed': '\u06e2'}


def script_only(own, hafs):
    """The kinds of difference between a riwaya's word and the Hafs word when
    all are of the script; None when any is not."""
    a, b, kinds = drawn(own), drawn(hafs), set()
    if len(a) != len(b):
        return None
    for i, ((c, x), (d, y)) in enumerate(zip(a, b)):
        x, y = set(x), set(y)
        if (x | y) & PAUSE and x & PAUSE != y & PAUSE:
            kinds.add('pause signs')
        x, y = x - PAUSE, y - PAUSE
        if x & set(SUKUN) != y & set(SUKUN):
            kinds.add('shape or absence of the sukun')
        x, y = x - set(SUKUN), y - set(SUKUN)
        m = {SAME_SIGN.get(k, k) for k in x}, {SAME_SIGN.get(k, k) for k in y}
        if x != y and m[0] == m[1]:
            kinds.add('shape of the tanwin or the small mim')
        x, y = m
        if d == 'ٱ' and c in 'اٱ' and not y:
            if x or c == 'ا':
                kinds.add('the hamzat wasl')
            if len(x & set('\u064e\u064f\u0650')) > 1 or \
                    x - set('\u064e\u064f\u0650\u06ec\u06ea\u06df'):
                return None
            continue
        if c != d:
            if (c, d) != ('ے', 'ي'):
                return None
            kinds.add('the returning ya')
        # The madd sign, but on an alif after a hamza, where it may be a word
        # with two; and the shadda that joins a word to the one before.
        for sign, kind, there in (
                ('\u0653', 'the madd sign', not (c == 'ا' and i and b[i - 1][0] in 'ءأ')),
                ('\u0651', "the first letter's shadda", i == 0)):
            if there and sign in x ^ y:
                kinds.add(kind)
                x, y = x - {sign}, y - {sign}
        if x == y:
            continue
        if c == 'ل' and y - {'\u0653'} == {'\u0651', '\u064e'} and not x and i:
            kinds.add(BARE_LAM)
        elif x ^ y == {'\u064b'} and (
                c in 'اى' and '\u064b' in x and '\u064b' in {SAME_SIGN.get(k, k) for k in b[i - 1][1]}
                or i + 1 < len(b) and b[i + 1][0] in 'اى'
                and '\u064b' in {SAME_SIGN.get(k, k) for k in a[i + 1][1]}):
            kinds.add('the tanwin on its alif')
        else:
            return None
    return kinds


def check_riwayat(folder, save):
    lines, bad = ['', '## The riwayat, every word', ''], 0
    for name in ('warsh', 'qalun', 'douri', 'shubah'):
        rows = [r.split('\t') for r in
                (folder / f'riwaya-{name}.tsv').read_text(encoding='utf-8').splitlines()[1:]]
        same = [r for r in rows if r[5] == '1']
        kinds, wrong, lam = collections.Counter(), [], collections.Counter()
        for r in same:
            k = script_only(r[8], r[7])
            if k is None:
                wrong.append(r)
            else:
                kinds.update(k or {'none: the same characters'})
                if BARE_LAM in k:
                    lam[g.letters(r[7])] += 1
        bad += len(wrong)
        pairs = collections.Counter((r[7], r[8]) for r in same if r[7] != r[8])
        save(f'riwaya-{name}-shown-forms.tsv', ('times', 'hafs', name),
             [(n, *p) for p, n in pairs.most_common()])
        others = collections.Counter((r[7], r[8]) for r in rows if r[6] == '1' and r[5] == '0')
        save(f'riwaya-{name}-other-words-beside-irab.tsv', ('times', 'hafs', name),
             [(n, *p) for p, n in others.most_common()])
        lines += [
            f'- {name}: of {len(rows)} Hafs words, the study opens for '
            f'{sum(r[4] == "1" for r in rows)}, the sarf shows for {len(same)}, the i\'rab for '
            f'{sum(r[6] == "1" for r in same)}',
            f'  - shown on a word that differs in more than the script: {len(wrong)} '
            f'{[tuple(r[:3]) for r in wrong[:20]]}',
            '  - what differs in the shown words: '
            + '; '.join(f'{k} {n}' for k, n in kinds.most_common()),
            '  - the words whose doubled lam is written bare: '
            + ('، '.join(f'{w} {n}' for w, n in lam.most_common()) or 'none'),
            f'  - words read another way (pronunciation only) in verses whose i\'rab shows: '
            f'{sum(others.values())} in {len(others)} forms']
    return lines, bad


def main():
    p = argparse.ArgumentParser()
    p.add_argument('quran_db', type=Path)
    p.add_argument('out', type=Path)
    p.add_argument('--riwayat', type=Path)
    args = p.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    text, irab, sarf, _ = g.read_source(args.quran_db)
    ours, app = g.read_ours(), app_entries()
    word_at = {(*v, n): w for v, words in ours.items() for n, w in enumerate(words, 1)}
    if app.keys() != word_at.keys():
        raise SystemExit("the app's files have other words")

    def save(name, head, rows):
        (args.out / name).write_text(
            '\n'.join('\t'.join(str(c).replace('\n', '\\n') for c in r) for r in [head, *rows])
            + '\n', encoding='utf-8')

    place = places(ours, text)
    identical, wrong, uncertain, forms = 0, [], [], collections.Counter()
    for key in sorted(text):
        mine = place.get(key)
        if mine and app[mine] == (irab[key], sarf[key]) \
                and g.sounds(word_at[mine]) == g.sounds(text[key]):
            identical += 1
            forms[word_at[mine], text[key]] += 1
        elif mine is None or app[mine] == (None, None):
            uncertain.append(key)
        else:
            wrong.append((*key, text[key], mine, word_at[mine]))
    none = [k for k, e in app.items() if e == (None, None)]
    half = [k for k, e in app.items() if (e[0] is None) != (e[1] is None)]
    save('uncertain-words.tsv', ('side', 'surah', 'ayah', 'word', 'text', 'reason'), [
        *(('app', *k, word_at[k], 'same letters, other signs than the source'
           if any(g.letters(word_at[k]) == g.letters(text[u]) and u[:2] == k[:2] for u in uncertain)
           else 'the source has it as two words') for k in none),
        *(('source', *k, text[k], 'stored nowhere') for k in uncertain)])
    save('word-forms.tsv', ('times', 'app text', 'source text', 'written the same'),
         [(n, a, b, a == b) for (a, b), n in forms.most_common()])

    # What the entries say of their word.
    counts, misfits, covered, blind = collections.Counter(), [], 0, []
    for v, words in ours.items():
        entries = [app[(*v, n)] for n in range(1, len(words) + 1)]

        def misfit(shift):
            bad = 0
            for n, w in enumerate(words):
                if 0 <= n + shift < len(words) and entries[n + shift][0]:
                    bad += any(not ok for _, ok in evidence(w, *entries[n + shift])) \
                        or g.quoted_word_fits(entries[n + shift][1], w) is False
            return bad

        for n, (w, e) in enumerate(zip(words, entries), 1):
            if not e[0]:
                continue
            found = evidence(w, *e)
            covered += bool(found)
            for what, ok in found:
                counts[what] += 1
                if not ok:
                    misfits.append((what, *v, n, w, *e))
        if len(words) > 1 and not (misfit(1) and misfit(-1)):
            blind.append((*v, len(words), ' '.join(words)))
    save('evidence-misfits.tsv', ('what', 'surah', 'ayah', 'word', 'text', 'irab', 'sarf'), misfits)
    save('shift-not-seen.tsv', ('surah', 'ayah', 'words', 'text'), blind)

    odd = [(name, kind, *k, text[k], table[k])
           for name, table in (('irab', irab), ('sarf', sarf))
           for k in sorted(table) for kind, test in SUSPICIOUS.items() if test(table[k])]
    save('suspicious-entries.tsv', ('table', 'what', 'surah', 'ayah', 'word', 'text', 'entry'), odd)

    spots = [(name, *k, w, *(e or '' for e in app[k]))
             for k, w in word_at.items() for name, test in SPECIAL.items() if test(k[:2], w)]
    for (s, a, n), w in word_at.items():
        if g.letters(w).endswith('بعد') and g.letters(word_at.get((s, a, n + 1), '')) == 'ما':
            spots += [('after + ma', s, a, m, word_at[s, a, m], *(e or '' for e in app[s, a, m]))
                      for m in (n, n + 1, n + 2) if (s, a, m) in word_at]
        if w.startswith('يَٰٓ') and g.letters(w).startswith('يايها'):
            m = n + 1
            spots.append(('the word after ya ayyuha', s, a, m, word_at[s, a, m],
                          *(e or '' for e in app[s, a, m])))
    save('special-spots.tsv', ('spot', 'surah', 'ayah', 'word', 'text', 'irab', 'sarf'), spots)

    kinds = collections.Counter((t, k) for t, k, *_ in odd)
    lines = [
        '# Every row of the source against the app', '',
        f'- source words: {len(text)}; both texts in the app, character for character, at the '
        f'same place, on the same word: {identical}',
        f'- stored nowhere: {len(uncertain)}; stored but different or misplaced: {len(wrong)} {wrong}',
        f'- app words: {len(app)}; without an entry: {len(none)} {none}; with only one text: {len(half)}',
        f'- different pairs of spellings accepted as the same word: '
        f'{sum(1 for a, b in forms if a != b)} (word-forms.tsv)', '',
        '## What the entries say of their own word', '',
        f'- words whose i\'rab says something that can be read off the word: {covered}',
        *(f'- {k}: {n} checked, {sum(m[0] == k for m in misfits)} do not fit' for k, n in counts.items()),
        f'- verses of two words or more: {sum(len(w) > 1 for w in ours.values())}; moved by one '
        f'word, either way, and not noticed: {len(blind)} (shift-not-seen.tsv)', '',
        '## Entries that look wrong in the source (shown as they are)', '',
        *(f'- {t}, {k}: {n}' for (t, k), n in sorted(kinds.items())), '',
        '## Special spots', '',
        *(f'- {k}: {n} words' for k, n in collections.Counter(s[0] for s in spots).items())]
    bad = 0
    if args.riwayat:
        more, bad = check_riwayat(args.riwayat, save)
        lines += more
    (args.out / 'all-rows.md').write_text('\n'.join(lines) + '\n', encoding='utf-8')
    print('\n'.join(lines))
    if wrong or half or bad:
        raise SystemExit(1)


if __name__ == '__main__':
    main()
