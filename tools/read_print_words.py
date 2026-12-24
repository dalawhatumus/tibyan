"""Reads a riwaya's drawn pages back against its text, letter group by
letter group and mark by mark, and gives the box of every word.

Only for checking and measuring: nothing here writes or changes text. The
pages are the drawings of the pack (tools/.cache/riwayat/<name>-kfqc-svg.zip);
the text is the KFGQPC file of the riwaya. Every place where the two are not
read alike is listed for a person to look at.

1. Every small shape is given the kind of the nearest of the kinds in
   tools/print_marks.npz (fatha/kasra stroke, damma, shadda, sukun, dots,
   hamza, madda, each waqf sign ...), learned from the al-Susi pages and named
   by eye.
2. The other shapes on a line are runs of joined letters. A verse's runs are
   put side by side with the runs its text has, in order. A run is read by
   its nearest look-alikes among all runs of the mushaf.
3. The marks of a page are matched one to one with the marks its text has, by
   kind and place.
4. A word's box holds its runs and its marks.

Left over, for a person: runs that look like other letters or too rare to
have look-alikes, runs or marks only in the print or only in the text.

Usage (numpy, scipy, opencv, uharfbuzz):
  python3 tools/read_print_words.py sousi [--pages 3-604]
Output: tools/.cache/riwayat/<riwaya>-read.pkl (build_riwaya_packs.py takes
the word boxes from it for a traced print) and the counts.
"""
import collections
import pickle
import re
import sys
import unicodedata
import zipfile
from pathlib import Path

import cv2
import numpy as np
from scipy.optimize import linear_sum_assignment

import build_riwaya_word_boxes as W
import build_word_boxes as B
import riwayat as R

MARKS = Path(__file__).with_name('print_marks.npz')

# ---------------------------------------------------------------- the text

VOWELS = '\u064e\u064f\u0650'
WASL = {'\u06ec': -13, '\u06ea': 9, '\u06df': 2}   # the dot of a joining alef, by its place
# What each sign of the KFGQPC riwaya texts is on the page: (kind, height from
# the line's middle). Learned from the pages (each sign's count of each kind
# fitted over all words) and agreeing with the riwaya's font.
SIGNS = {
    '\u064e': [('stroke', -11)], '\u0650': [('stroke', 8)], '\u064f': [('damma', -11)],
    '\u0651': [('shadda', -10)], '\u0652': [('circle', -13)], '\u0653': [('madda', -13)],
    '\u0654': [('hamza', -12)], '\u0655': [('hamza', 7)], '\u0621': [('hamza', 0)],
    '\u064b': [('stroke', -11)] * 2, '\u064d': [('stroke', 8)] * 2,
    '\u064c': [('damma', -11), ('second damma', -11)],
    '\u0656': [('stroke', 8)] * 2, '\u0657': [('stroke', -11)] * 2, '\u065e': [('damma', -11)] * 2,
    '\u0670': [('small alef', -6)],
    '\u06d6': [('sala', -17)], '\u06d7': [('qala', -17)], '\u06da': [('jeem', -17)],
    '\u06d8': [('meem', -17)], '\u06db': [('three dots', -17)], '\u06dc': [('seen', -14)],
    '\u06e0': [('box', -13)], '\u06e1': [('sukun', -10)], '\u06e2': [('meem', -9)],
    '\u06e4': [('madda', -13)], '\u06e5': [('small waw', 2)], '\u06e6': [('small yeh', 0)],
    '\u06e7': [('small yeh', -6)], '\u06e8': [('small noon', -9)], '\u06e9': [('sajda', 0)],
    '\u06ed': [('ring', 11)],
    '\u0628': [('dot', 7)], '\u062a': [('two dots', -6)], '\u062b': [('two dots', -6), ('dot', -9)],
    '\u0629': [('two dots', -6)], '\u062c': [('dot', 6)], '\u062e': [('dot', -6)],
    '\u0630': [('dot', -6)], '\u0632': [('dot', -4)], '\u0634': [('two dots', -6), ('dot', -9)],
    '\u0636': [('dot', -6)], '\u0638': [('dot', -6)], '\u063a': [('dot', -7)],
    '\u0641': [('dot', -7)], '\u0642': [('two dots', -7)], '\u0646': [('dot', -5)],
}
FOLD = str.maketrans({
    'ب': 'ٮ', 'ت': 'ٮ', 'ث': 'ٮ', 'ن': 'ں', 'ي': 'ى', 'ئ': 'ى', 'ج': 'ح', 'خ': 'ح', 'ذ': 'د',
    'ز': 'ر', 'ش': 'س', 'ض': 'ص', 'ظ': 'ط', 'غ': 'ع', 'ف': 'ڡ', 'ق': 'ٯ', 'ة': 'ه', 'أ': 'ا',
    'إ': 'ا', 'آ': 'ا', 'ٱ': 'ا', 'ؤ': 'و'})
APART = 'ۥۦ'        # small letters, read as marks


def text_marks(word):
    """[(kind, height, share of the word before it, sign)] of a word."""
    if word == B.HIZB:
        return [('star', 0, .5, word)]
    t = unicodedata.normalize('NFD', word)
    letters = [i for i, c in enumerate(t) if c in B.LETTERS and c != 'ـ']
    out, k = [], 0
    for i, c in enumerate(t):
        k += i in letters
        at = (max(k, 1) - .5) / max(len(letters), 1)
        after = re.match('[\u064b-\u065f\u0670\u06d6-\u06ed]*', t[i + 1:]).group()
        if c in VOWELS and i and t[i - 1] == 'ا' and not {'\u0654', '\u0655'} & set(after):
            continue                                    # drawn on the alef: see text_runs
        if c in WASL:
            out.append(('round dot', WASL[c], at, c))
        elif c == 'ي':
            last = i == letters[-1] or t[letters[letters.index(i) + 1]] == 'ء'
            if not last and not {'\u0654', '\u0655'} & set(after):
                out.append(('two dots', 7, at, c))
        elif c == 'ك':
            if i == letters[-1]:
                out.append(('kaf', -3, at, c))
        else:
            out += [(kind, dy, at, c) for kind, dy in SIGNS.get(c, [])]
    return out


def text_runs(word):
    """The runs of joined letters of a word, without dots; the vowel of a
    joining alef is kept, since the print draws it on the alef."""
    out, cur = [], ''
    t = unicodedata.normalize('NFC', word)
    for i, c in enumerate(t):
        if c == 'ء':
            out.append(cur)
            cur = ''
        elif c in B.LETTERS and c != 'ـ' and c not in APART:
            cur += c
            if c == 'ا' and t[i + 1:i + 2] and t[i + 1] in VOWELS:
                cur += t[i + 1]
            if c in B.RIGHT_JOINING:
                out.append(cur)
                cur = ''
    out.append(cur)
    runs = []
    for r in filter(None, out):
        s = r.translate(FOLD)
        end = len(s.rstrip(VOWELS)) - 1
        runs.append(''.join('ٮ' if c in 'ںى' and i < end else 'ڡ' if c == 'ٯ' and i < end else c
                            for i, c in enumerate(s)))
    return runs

# --------------------------------------------------------------- the pages


def area(p):
    q = np.array(p)
    return abs(np.dot(q[:, 0], np.roll(q[:, 1], 1)) - np.dot(q[:, 1], np.roll(q[:, 0], 1))) / 2


def holes(cs):
    """True for each contour that is a hole in another."""
    return [sum(1 for c, q in cs if c is not b and c[0] <= b[0] and c[1] <= b[1] and c[2] >= b[2]
                and c[3] >= b[3] and c != b and B.inside(p[0], q)) % 2 == 1 for b, p in cs]


def draw(shape, inner, size, scale, centre):
    im = np.zeros(size, np.uint8)
    mid = [size[1] / 2, size[0] / 2]
    for pts, ink in [(shape, 255)] + [(q, 0) for q in inner]:
        q = (np.array(pts) - centre) * scale + mid
        cv2.fillPoly(im, [np.round(q * 16).astype(np.int32)], ink, cv2.LINE_AA, 4)
    return im


def shapes(riwaya, pages):
    """Every ink shape of the pages: dict(page, line, verse, box, dy, small,
    pic). Lines are those of build_word_boxes.page_segments."""
    out = []
    with zipfile.ZipFile(R.RCACHE / f'{R.RIWAYAT[riwaya][0]}-kfqc-svg.zip') as z:
        for page in pages:
            segs = B.page_segments(z.read(f'svg/{page:03d}.svg').decode())
            middle = {}
            for _, li, pieces, _ in segs:
                middle.setdefault(li, []).extend((q[1] + q[3]) / 2 for p in pieces for q in p[2])
            middle = {li: float(np.median(v)) for li, v in middle.items() if v}
            for verse, li, _, cs in segs:
                inside = holes(cs)
                inner = [c for c, h in zip(cs, inside) if h]
                for (b, p), h in zip(cs, inside):
                    if h:
                        continue
                    w, ht = b[2] - b[0], b[3] - b[1]
                    mine = [q for c, q in inner if c[0] >= b[0] and c[1] >= b[1] and c[2] <= b[2] and c[3] <= b[3]]
                    centre = [(b[0] + b[2]) / 2, (b[1] + b[3]) / 2]
                    small = max(w, ht) <= 12.5
                    out.append(dict(
                        page=page, line=li, verse=verse, box=b, small=small,
                        dy=centre[1] - middle.get(li, centre[1]), mid=middle.get(li, centre[1]),
                        pic=draw(p, mine, (36, 36), 3, centre) if small else None,
                        run=draw(p, mine, (40, 64), [60 / max(w, 8), 36 / max(ht, 8)], centre)))
    return out


def small_features(rows):
    f = np.array([cv2.resize(cv2.GaussianBlur(s['pic'], (0, 0), 1.2), (18, 18),
                             interpolation=cv2.INTER_AREA).ravel() for s in rows], np.float32) / 255
    wh = np.array([[(s['box'][2] - s['box'][0]) / 4, (s['box'][3] - s['box'][1]) / 4,
                    np.clip(s['dy'] / 6, -1.5, 1.5)] for s in rows], np.float32)
    return np.c_[f, wh]


def nearest(x, c):
    lab, dist, cc = [], [], (c ** 2).sum(1)
    for i in range(0, len(x), 20000):
        d = (x[i:i + 20000] ** 2).sum(1)[:, None] + cc[None] - 2 * x[i:i + 20000] @ c.T
        lab.append(d.argmin(1))
        dist.append(np.sqrt(np.maximum(d.min(1), 0)))
    return np.concatenate(lab), np.concatenate(dist)


def name_marks(rows):
    """Gives each small shape its kind ('' for a small letter)."""
    d = np.load(MARKS)
    kinds = [str(k) for k in d['kinds']]
    small = [s for s in rows if s['small']]
    lab, dist = nearest(small_features(small), d['centres'].astype(np.float32))
    for s in rows:
        s['kind'] = ''
    for s, j, far in zip(small, lab, dist):
        s['kind'], s['far'] = kinds[j], float(far)
        s['pic'] = None
    # A dot among eight petals is the middle of a ۞.
    by_page = collections.defaultdict(list)
    for s in small:
        s['c'] = ((s['box'][0] + s['box'][2]) / 2, (s['box'][1] + s['box'][3]) / 2)
        by_page[s['page']].append(s)
    for ss in by_page.values():
        round_ = [s for s in ss if s['kind'] in ('petal', 'dot', 'star')]
        stars = [s for s in round_ if s['kind'] != 'petal' and sum(
            0 < (s['c'][0] - o['c'][0]) ** 2 + (s['c'][1] - o['c'][1]) ** 2 < 64 for o in round_) >= 6]
        for s in round_:
            near = [t for t in stars if abs(s['c'][0] - t['c'][0]) < 8 and abs(s['c'][1] - t['c'][1]) < 8]
            s['kind'] = 'star' if s in stars else 'petal' if near else 'dot'
        # The dots of the waqf signs ج and قلى belong to the sign.
        signs = [s for s in ss if s['kind'] in ('jeem', 'qala')]
        for s in ss:
            if s['kind'] in ('dot', 'two dots') and any(
                    abs(s['c'][0] - t['c'][0]) < 9 and abs(s['c'][1] - t['c'][1]) < 8 for t in signs):
                s['kind'] = 'part of a sign'

# ----------------------------------------------------- letters, in order


def look_alikes(runs, k=7):
    f = np.array([cv2.resize(cv2.GaussianBlur(s['run'], (0, 0), 1.5), (32, 20),
                             interpolation=cv2.INTER_AREA).ravel() for s in runs], np.float32) / 255
    f -= f.mean(0)
    take = np.random.default_rng(0).permutation(len(f))[:8000]
    v = np.linalg.svd(f[take], full_matrices=False)[2]
    wh = np.array([[s['box'][2] - s['box'][0], s['box'][3] - s['box'][1]] for s in runs], np.float32)
    x = np.c_[f @ v[:70].T, 1.5 * np.log((wh[:, 0] + 1) / (wh[:, 1] + 1)), .15 * wh[:, 1]].astype(np.float32)
    sq, n = (x ** 2).sum(1), len(x)
    near, dist = np.zeros((n, k), int), np.zeros((n, k), np.float32)
    for i in range(0, n, 2000):
        d = sq[i:i + 2000, None] + sq[None] - 2 * x[i:i + 2000] @ x.T
        d[np.arange(len(d)), np.arange(i, i + len(d))] = 1e9
        j = np.argpartition(d, k, 1)[:, :k]
        e = np.take_along_axis(d, j, 1)
        o = e.argsort(1)
        near[i:i + 2000], dist[i:i + 2000] = np.take_along_axis(j, o, 1), np.take_along_axis(e, o, 1)
    return near, dist


def side_by_side(seen, want):
    """Aligns read runs [{letters: share}] with the text's runs."""
    n, m = len(seen), len(want)
    cost = [[1.6 * (1 - o.get(e, 0)) for e in want] for o in seen]
    d = np.zeros((n + 1, m + 1))
    d[:, 0], d[0] = np.arange(n + 1), np.arange(m + 1)
    for i in range(1, n + 1):
        for j in range(1, m + 1):
            d[i, j] = min(d[i - 1, j - 1] + cost[i - 1][j - 1], d[i - 1, j] + 1, d[i, j - 1] + 1)
    out, i, j = [], n, m
    while i or j:
        if i and j and d[i, j] == d[i - 1, j - 1] + cost[i - 1][j - 1]:
            i, j = i - 1, j - 1
            out.append((i, j))
        elif i and d[i, j] == d[i - 1, j] + 1:
            i -= 1
            out.append((i, None))
        else:
            j -= 1
            out.append((None, j))
    return out[::-1]


def read_letters(rows, text):
    """[(verse, shape or None, word number or None, letters)] in order, each
    shape with its reading {letters: share} in 'read'."""
    runs = [s for s in rows if not s['kind'] and s['box'][1] < s['mid'] + 5 and s['box'][3] > s['mid'] - 5]
    by = collections.defaultdict(list)
    for i, s in enumerate(runs):
        by[s['verse']].append(i)
    for v in by.values():
        v.sort(key=lambda i: (runs[i]['page'], runs[i]['line'], -runs[i]['box'][0] - runs[i]['box'][2]))
    want = {v: [(w, r) for w, t in enumerate(text[v]) if t != B.HIZB for r in text_runs(t)] for v in by}
    near, dist = look_alikes(runs)
    # First guess: the verses whose runs count up with the text's.
    named = [None] * len(runs)
    for v, ids in by.items():
        if len(ids) == len(want[v]):
            for i, (_, r) in zip(ids, want[v]):
                named[i] = r
    for _ in range(8):
        reads = []
        for i in range(len(runs)):
            c = collections.Counter()
            for j, far in zip(near[i], dist[i]):
                if named[j]:
                    c[named[j]] += 1 / (far + .3)
            total = sum(c.values()) or 1
            reads.append({k: x / total for k, x in c.items()})
        new, steps = [None] * len(runs), []
        for v, ids in by.items():
            for a, b in side_by_side([reads[i] for i in ids], [r for _, r in want[v]]):
                if a is not None and b is not None:
                    new[ids[a]] = want[v][b][1]
                steps.append((v, None if a is None else runs[ids[a]],
                              *(want[v][b] if b is not None else (None, None))))
        changed = sum(a != b for a, b in zip(named, new))
        named = new
        print('letters read again, names changed:', changed, flush=True)
        if not changed:
            break
    for s, r in zip(runs, reads):
        s['read'] = r
    return steps

# ------------------------------------------------------------------ marks

FAR = 9.0


def match_marks(rows, text, cores):
    """Matches the marks of every page with the text's, by kind. cores:
    {(verse, word): [page, box, middle of its line]}. Returns (pairs, only in
    the text, only in the print)."""
    want, have = collections.defaultdict(list), collections.defaultdict(list)
    for (v, w), (page, b, mid) in cores.items():
        for kind, dy, at, sign in text_marks(text[v][w]):
            want[(page, kind)].append(((v, w), b[0], b[2], b[2] - (b[2] - b[0]) * at, mid + dy, sign))
    for s in rows:
        if s['kind'] not in ('', 'petal', 'part of a sign'):
            have[(s['page'], s['kind'])].append(s)
    pairs, text_only, print_only = [], [], []
    for key in sorted(set(want) | set(have)):
        e, g = want[key], have[key]
        if not e or not g:
            text_only += [(key, x) for x in e]
            print_only += g
            continue
        a = np.array([x[1:5] for x in e])
        c = np.array([s['c'] for s in g])
        beside = np.maximum(np.maximum(a[:, None, 0] - c[None, :, 0], c[None, :, 0] - a[:, None, 1]), 0)
        above = np.maximum(np.abs(a[:, None, 3] - c[None, :, 1]) - 4, 0)
        cost = beside + above + .05 * np.abs(a[:, None, 2] - c[None, :, 0])
        n, m = cost.shape
        whole = np.zeros((n + m, n + m))
        whole[:n, :m], whole[:n, m:], whole[n:, :m] = cost, FAR, FAR
        for i, j in zip(*linear_sum_assignment(whole)):
            if i < n and j < m:
                pairs.append((e[i], g[j]))
            elif i < n:
                text_only.append((key, e[i]))
            elif j < m:
                print_only.append(g[j])
    return pairs, text_only, print_only


def join(a, b):
    return b if a is None else (min(a[0], b[0]), min(a[1], b[1]), max(a[2], b[2]), max(a[3], b[3]))


def read(riwaya, pages=range(1, 605)):
    text = {k: W.verse_tokens(t) for k, t in R.kfgqpc_text(riwaya).items()}
    rows = shapes(riwaya, pages)
    name_marks(rows)
    steps = read_letters(rows, text)
    cores = {}
    for v, s, w, _ in steps:
        if s is not None and w is not None:
            page, b, mid = cores.get((v, w), (s['page'], None, s['mid']))
            if (page, mid) == (s['page'], s['mid']):
                cores[(v, w)] = (page, join(b, s['box']), mid)
                s['word'] = (v, w)
    for s in rows:                    # the ۞ of a verse
        if s['kind'] == 'star':
            for w, t in enumerate(text[s['verse']]):
                if t == B.HIZB and (s['verse'], w) not in cores:
                    cores[(s['verse'], w)] = (s['page'], s['box'], s['mid'])
                    break
    pairs, text_only, print_only = match_marks(rows, text, cores)
    for e, s in pairs:
        s['word'] = e[0]
    return dict(text=text, rows=rows, steps=steps, cores=cores, pairs=pairs,
                text_only=text_only, print_only=print_only)


def main(argv):
    riwaya, pages = argv[0], range(1, 605)
    if '--pages' in argv:
        pages = W.parse_pages(argv[argv.index('--pages') + 1])
    d = read(riwaya, pages)
    for s in d['rows']:
        s.pop('pic'), s.pop('run')
    count = collections.Counter(r for *_, r in d['steps'])
    alone = [x for x in d['steps'] if x[1] is None]
    extra = [x for x in d['steps'] if x[3] is None]
    other = [x for x in d['steps'] if x[1] is not None and x[3] is not None and x[1]['read'].get(x[3], 0) < .5]
    words = sum(1 for v in {x[0] for x in d['steps']} for t in d['text'][v] if t != B.HIZB)
    print(f"{riwaya}: {words} words; letter runs {len(d['steps'])}: only in the text {len(alone)}, "
          f"only in the print {len(extra)}, not read as the text's {len(other)} "
          f"({sum(count[x[3]] < 4 for x in other)} of them seen under 4 times)")
    print(f"marks: matched {len(d['pairs'])}, only in the text {len(d['text_only'])}, "
          f"only in the print {len(d['print_only'])}")
    print('  only in the text', collections.Counter(k[1] for k, _ in d['text_only']).most_common())
    print('  only in the print', collections.Counter(s['kind'] for s in d['print_only']).most_common())
    print('words without a run of their own', words - sum(
        1 for v, w in d['cores'] if d['text'][v][w] != B.HIZB))
    with open(R.RCACHE / f'{riwaya}-read.pkl', 'wb') as f:
        pickle.dump(d, f)
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
