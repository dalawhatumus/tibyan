"""Whose each mark of a page is, checked against the text and put right.

To hide a word the app must know which pieces of the page's ink are its own
(lib/features/mushaf/data/page_ink.dart). Its rules go by place alone, and a
mark can lie nearer another word's letters than its own. The text tells: it
says which letters and signs each word has. This tool
 1. has the app read every page of an edition, and give each piece of ink to
    a word by its rules (test/tools/ink_parts_test.dart);
 2. learns from the whole edition how many pieces of each kind (letters on
    the line; strokes, dots and other signs above it and below) each letter
    and sign of the text is drawn with, and so what each word must have;
 3. on each page moves marks, and letters where two words meet, between
    neighbouring words until they have it;
 4. writes what it moved to lib/features/mushaf/data/ink_fixes.dart, which
    the app applies after its rules. Other editions' entries stay as they are.
No text, artwork or word box is changed.

    python3 tools/build_ink_fixes.py <edition> <its pack: folder or zip>
    python3 tools/build_ink_fixes.py --check <edition> <pack>

--check changes nothing: it reads the shares with the fixes in, and lists the
neighbouring words of which one has a mark too many and the next that mark
too few; look at those on the page (a few are words this edition writes in
two ways). <edition> is as for tools/audit_hidden_words.sh; for a riwaya new
to the app, its pack must hold riwaya.json.xz.
--shares=<file> keeps the reading of the pages there, and takes it from there
when the file is there already (only good while the rules are the same).

Run it when an edition's pages, words or text change, or the rules in
page_ink.dart or svg_words.dart do (the app leaves the fixes of a page alone
once the shares they were made for are others), then
tools/audit_hidden_words.sh. Needs numpy; about 20 minutes an edition.
"""
import collections
import json
import lzma
import math
import os
import re
import sqlite3
import statistics
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_word_boxes as boxes  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
TABLE = ROOT / 'lib/features/mushaf/data/ink_fixes.dart'

LETTERS = {chr(c) for c in range(0x621, 0x64b)} - {'\u0640'} | {'\u0671', '\u06d2'}
JOINS_NOT = set('\u0622\u0623\u0624\u0625\u0627\u0629\u062f\u0630\u0631\u0632'
                '\u0648\u0671\u06d2\u0649')
SIGN = '\u06de'  # ۞: hidden and shown with the word after it

# The kinds of ink counted: 0 a letter on the line; 1-4 above it, 5-8 below
# it (a flat stroke, a dot, an upright stroke, any other sign); 9 the area of
# the letters.
KINDS = 10
AREA = 9
# Beside a letter is this much farther than above or below it.
ACROSS = 4.0


# -- the app's reading of the pages ------------------------------------------

def page_file(pack, page):
    for name in (f'{page:03d}.svg.xz', f'{page}.svg.xz', f'{page:03d}.svg'):
        f = pack / name
        if f.exists():
            return f
    return None


def page_count(pack):
    names = [re.fullmatch(r'p?0*(\d+)\.(svg|svg\.xz|png)', f.name)
             for f in pack.iterdir()]
    return max(int(m[1]) for m in names if m)


def read_shares(edition, pack, out):
    """The app's own reading of every page, as ink_parts_test.dart has it."""
    if out.exists():
        return [json.loads(x) for x in out.read_text().splitlines()]
    count = page_count(pack)
    for a in range(1, count + 1, 100):
        done = subprocess.run(
            ['nice', '-n', '15', 'flutter', 'test', '--no-pub', '-j', '1',
             'test/tools/ink_parts_test.dart'],
            cwd=ROOT, capture_output=True, text=True,
            env={**os.environ, 'INK_PARTS': str(out), 'HIDE_AUDIT': edition,
                 'HIDE_PACK': str(pack),
                 'HIDE_PAGES': f'{a}-{min(a + 99, count)}'})
        if done.returncode:
            sys.exit(done.stdout[-3000:])
    return [json.loads(x) for x in out.read_text().splitlines()]


# -- the words ----------------------------------------------------------------

def verse_words(pack):
    """(surah, ayah) -> its written words, as the app numbers them."""
    own = pack / 'riwaya.json.xz'
    if own.exists():
        rows = [(v[0], v[1], v[-1])
                for v in json.load(lzma.open(own))['verses']]
    else:
        db = sqlite3.connect(f'file:{ROOT}/assets/db/content.db?mode=ro',
                             uri=True)
        rows = list(db.execute('select surah, number, display_text from ayah'))
    out = {}
    for surah, ayah, text in rows:
        words = [x for x in re.split('[\u00a0 ]', text) if x]
        words = [(SIGN if j and words[j - 1] == SIGN else '') + x
                 for j, x in enumerate(words) if x != SIGN]
        # The verse's number, in the font's own signs or in digits.
        words[-1] = re.sub('[\ufc00-\ufdff\u0660-\u0669]+$', '', words[-1])
        if not words[-1]:
            words.pop()
        out[(surah, ayah)] = words
    return out


def features(word):
    """What is counted of a word: its signs, its letters by their joined
    form, the runs of joined letters, its lam-alifs."""
    letters = [c for c in word if c in LETTERS]
    f = collections.Counter(c for c in word if c not in LETTERS)
    f['1'] = 1
    joined = False
    for i, c in enumerate(letters):
        last = i + 1 == len(letters)
        on = (not last and c not in JOINS_NOT and c != '\u0621'
              and letters[i + 1] != '\u0621')
        if c == '\u0649' and not last:
            on = True
        form = ('m' if joined and on else 'i' if on else 'f' if joined
                else 'o')
        f[c + form] += 1
        joined = on
    f['runs'] = sum(1 for k in f.elements() if len(k) == 2 and k[-1] in 'fo')
    f['lam-alif'] = len(re.findall(
        '\u0644[^\u0621-\u064a]*[\u0627\u0623\u0625\u0622]', word))
    return f


# -- the ink ------------------------------------------------------------------

class Ink:
    """A piece of ink: its box, area, points, the piece it is a hole of, its
    line, its verse, whether it is a letter on the line."""
    __slots__ = 'box area points parent line verse core'.split()

    def __init__(self, box, area, points, parent=-1, line=None, verse=None,
                 core=False):
        self.box, self.area, self.points = box, area, points
        self.parent, self.line = parent, line
        self.verse, self.core = verse, core


def svg_ink(file):
    text = (lzma.open(file, 'rt', encoding='utf-8').read()
            if file.suffix == '.xz' else file.read_text(encoding='utf-8'))
    items, _ = boxes.read_page(text)
    at = collections.defaultdict(list)
    for n, (b, pts) in enumerate(items):
        at[(b, len(pts))].append(n)
    known = {}
    for verse, line, pieces, contours in boxes.page_segments(text):
        core = {id(b) for piece in pieces for b in piece[2]}
        for b, pts in contours:
            for n in at[(b, len(pts))]:
                known[n] = (line, verse, id(b) in core)
    out = []
    for n, (b, pts) in enumerate(items):
        q = np.array(pts, dtype=np.float32)
        x, y = q[:, 0], q[:, 1]
        area = abs(float(np.sum(x * np.roll(y, -1) - y * np.roll(x, -1)))) / 2
        out.append(Ink(b, area, q, -1, *known.get(n, (None, None, False))))
    # Holes.
    size = [(i.box[2] - i.box[0]) * (i.box[3] - i.box[1]) for i in out]
    order = sorted(range(len(out)), key=size.__getitem__)
    for i in order:
        b = out[i].box
        for j in order:
            c = out[j].box
            if (j != i and c[0] <= b[0] and c[1] <= b[1] and c[2] >= b[2]
                    and c[3] >= b[3] and out[j].area > out[i].area
                    and boxes.inside(tuple(out[i].points[0]), out[j].points)):
                out[i].parent = j
                break
    return out


def image_ink(record, pitch):
    """In the units of an SVG page, whose lines are 36.4 apart."""
    k = pitch / 36.4
    units = record['units']
    tops, bottoms = record['tops'], record['bottoms']

    def line_of(u):
        c = (min(u[4::4]) + max(u[6::4])) / 2
        if record['whole']:
            return round(c / k / 20)
        j = 0
        while j < len(tops) - 1 and c > bottoms[j]:
            j += 1
        return j

    lines = [line_of(u) for u in units]
    parts = []
    rows = collections.defaultdict(collections.Counter)
    for owner, runs in zip(record['owners'], record['runs']):
        a = np.array(runs, dtype=np.int32).reshape(-1, 3)
        y, x0, x1 = a.T
        points = np.concatenate([np.stack([x, y + .5], 1)
                                 for x in (x0, x1, (x0 + x1) / 2)]) / k
        box = (int(x0.min()) / k, int(y.min()) / k, int(x1.max()) / k,
               (int(y.max()) + 1) / k)
        parts.append(Ink(box, float((x1 - x0).sum()) / k / k,
                         points.astype(np.float32)))
        if owner >= 0 and box[3] - box[1] >= 8:
            for r, a0, a1 in a.tolist():
                rows[lines[owner]][r] += a1 - a0
    # The row of a line with the most ink.
    base = {j: max(c, key=lambda r: c[r]) / k for j, c in rows.items()}
    for owner, ink in zip(record['owners'], parts):
        if owner < 0:
            continue
        b, y = ink.box, base.get(lines[owner], -99)
        ink.line, ink.verse = lines[owner], tuple(units[owner][:2])
        # An alif can end well above the line.
        ink.core = (b[3] - b[1] >= 2.5 and b[1] <= y + 1 and b[3] >= y - 1
                    or b[3] - b[1] >= max(11, 2 * (b[2] - b[0]))
                    and y - 9 <= b[3] < y)
    return parts, k


class Page:
    def __init__(self, record, ink, scale, dots):
        self.ink, self.dots = ink, dots
        self.start = record['owners']
        self.words = [tuple(u[:3]) for u in record['units']]
        self.boxes = [(min(u[3::4]) / scale, min(u[4::4]) / scale,
                       max(u[5::4]) / scale, max(u[6::4]) / scale)
                      for u in record['units']]
        self.outer = [i for i, c in enumerate(ink) if c.parent < 0]
        self.own = {i: self.start[i] for i in self.outer}
        self.signs, self.sign_dots = [], set()
        tall = collections.defaultdict(list)
        for i in self.outer:
            c = ink[i]
            if c.core and c.box[3] - c.box[1] > 8:
                tall[c.line].append((c.box[1] + c.box[3]) / 2)
        self.base = {k: float(np.median(v)) + 2 for k, v in tall.items()}
        if dots is None:
            # An alif or a lam-alif drawn above the line is a letter too.
            for i in self.outer:
                c = ink[i]
                w, h = c.box[2] - c.box[0], c.box[3] - c.box[1]
                if (not c.core and h >= 12 and h > w and c.line in self.base
                        and c.box[3] >= self.base[c.line] - 3
                        and c.box[1] <= self.base[c.line] - 6):
                    c.core = True
        self.area = {i: ink[i].area for i in self.outer}
        for c in ink:
            if c.parent in self.area:
                self.area[c.parent] -= c.area
        self._dense = {}

    def kind(self, i, as_mark=False):
        z = np.zeros(KINDS)
        c = self.ink[i]
        # Outlines of a single point draw nothing.
        if (i in self.sign_dots
                or max(c.box[2] - c.box[0], c.box[3] - c.box[1]) < .2):
            return z
        if c.core and not as_mark:
            z[0], z[AREA] = 1, self.area[i]
            return z
        b = c.box
        w, h = b[2] - b[0], b[3] - b[1]
        if self.dots is None:
            t = (0 if w >= 4 and w >= 1.35 * h else 1 if w <= 3.3 and h <= 3.3
                 else 2 if h >= 5.5 and w <= 3.6 else 3)
        else:
            # The strokes of a scan are thicker, and run together.
            dot, sign = self.dots
            t = (1 if w <= dot and h <= 3.6 else 2 if w <= dot - .2 and h >= 3.7
                 else 3 if h >= sign else 0)
        above = (b[1] + b[3]) / 2 < self.base.get(c.line, 0)
        z[1 + t + (0 if above else 4)] = 1
        return z

    def outline(self, j):
        """Points of its edge, at most about a unit apart."""
        if j not in self._dense:
            q = self.ink[j].points
            if self.dots is None:
                out = []
                for a, b in zip(q, np.roll(q, -1, 0)):
                    m = max(1, math.ceil(np.hypot(*(b - a))))
                    out.append(a + (b - a) * np.arange(m)[:, None] / m)
                q = np.concatenate(out)
            self._dense[j] = q
        return self._dense[j]

    def find_signs(self, texts):
        """The dots of each ۞, which are no word's marks."""
        for w, (s, a, n) in enumerate(self.words):
            words = texts.get((s, a), [])
            if not n or n > len(words) or words[n - 1][0] != SIGN:
                continue
            small = [(i, (b[0] + b[2]) / 2, (b[1] + b[3]) / 2)
                     for i in self.outer for b in [self.ink[i].box]
                     if b[2] - b[0] < 5 and b[3] - b[1] < 5
                     and self.own[i] >= 0]
            box, best = self.boxes[w], None
            for _, x, y in small:
                group = [j for j, u, v in small
                         if (u - x) ** 2 + (v - y) ** 2 < 5.5 ** 2]
                if len(group) < 8:
                    continue
                d = abs(y - (box[1] + box[3]) / 2) * 3 + abs(x - box[2])
                if (best is None or d < best[0] - 1
                        or d < best[0] + 1 and len(group) > len(best[1])):
                    best = (d, group)
            if best and best[0] < 120:
                self.signs.append((best[1], w))
                self.sign_dots.update(best[1])


# -- what each word must have -------------------------------------------------

def fit(x, y, rounds=20):
    """Least squares in which words shared wrongly count for little."""
    w, c = np.ones(y.shape), None
    scale = np.array([.3] * AREA + [8.])
    for _ in range(rounds):
        c = np.stack([np.linalg.solve(
            (x * w[:, [k]]).T @ x + 1e-3 * np.eye(x.shape[1]),
            (x * w[:, [k]]).T @ y[:, k]) for k in range(KINDS)], 1)
        w = 1 / np.maximum(np.abs(y - x @ c) / scale, 1) ** 1.3
    return c


class Want:
    """For each word (page, its place): what its text asks for, and has."""

    def __init__(self, pages, texts, settled):
        place, rows, self.keys, have = {}, [], [], []
        self.text = {}
        for p, page in pages.items():
            y = np.zeros((len(page.words), KINDS))
            for i, o in page.own.items():
                if o >= 0:
                    y[o] += page.kind(i)
            for w, (s, a, n) in enumerate(page.words):
                if n == 0:
                    continue  # a line of a verse without word boxes
                words = texts.get((s, a), [])
                text = words[n - 1].strip(SIGN) if n <= len(words) else ''
                rows.append({place.setdefault(k, len(place)): v
                             for k, v in features(text).items()})
                self.keys.append((p, w))
                self.text[(p, w)] = text
                have.append(y[w])
        x = np.zeros((len(rows), len(place)))
        for r, row in enumerate(rows):
            for k, v in row.items():
                x[r, k] = v
        self.have = np.array(have)
        want = x @ fit(x, self.have)
        want[:, :AREA] = np.maximum(0, np.round(want[:, :AREA]))
        if settled:
            # As most of the places where the very same word is written.
            same = collections.defaultdict(list)
            for r, key in enumerate(self.keys):
                same[self.text[key]].append(r)
            for rs in same.values():
                if len(rs) < 5:
                    continue
                most, n = collections.Counter(
                    tuple(self.have[r, :AREA]) for r in rs).most_common(1)[0]
                if n >= .6 * len(rs):
                    want[rs, :AREA] = most
        self.want = want
        off = np.median(np.abs(self.have - want), 0) * 1.48
        self.sigma = float(max(off[AREA], 7.))
        self.of = {key: want[r] for r, key in enumerate(self.keys)}

    def off_against_each_other(self):
        d = self.have - self.want
        d[:, 1:5] += d[:, 5:9]
        at = {key: r for r, key in enumerate(self.keys)}
        for (p, w), r in at.items():
            q = at.get((p, w + 1))
            if q is not None and any(d[r, k] * d[q, k] < 0 for k in range(5)):
                yield p, w


# What a letter too many or too few costs a word, and what the length of its
# letters' outlines. In the Shamarly's scans letters of two words often
# touch, so that length says less.
WEIGHTS = (.8, 1.2)
WEIGHTS_OF = {'shamarly': (1.5, .7)}


# -- sharing a page anew ------------------------------------------------------

def share(page, want, sigma, weights=WEIGHTS, again=2):
    """The word of each outer piece, so that the words have what they
    [want]; None in it: a unit whose text is not known."""
    ink, verses = page.ink, [w[:2] for w in page.words]
    letters_weigh, length_weighs = weights
    own = {i: o for i, o in page.own.items() if o >= 0}
    kind = {i: page.kind(i) for i in own}
    n_words = len(want)
    have = [np.zeros(KINDS) for _ in range(n_words)]
    for i, o in own.items():
        have[o] = have[o] + kind[i]
    first = list(have)

    def cost_of(w, v):
        if want[w] is None:
            # Nothing to check it by: it keeps what it has, unless another
            # word clearly asks for it.
            return min(3 * float(np.abs(v[:AREA] - first[w][:AREA]).sum()), 30)
        r = v - want[w]
        none = 20 if v[0] < 1 <= want[w][0] else 0  # a word without a letter
        both, side = r[1:5] + r[5:9], r[1:5] - r[5:9]
        return (none + letters_weigh * min(abs(r[0]) * 5, 8)
                + sum(min(abs(x) * 4, 8) for x in both.tolist())
                + .1 * sum(min(abs(x), 4) for x in side.tolist())
                + length_weighs * min(abs(r[AREA]) / sigma, 8))

    held = set()
    for group, w in page.signs:
        for i in group:
            held.add(i)
            if i in own and own[i] != w:
                have[own[i]] = have[own[i]] - kind[i]
                have[w] = have[w] + kind[i]
                own[i] = w
    cost = [cost_of(w, have[w]) for w in range(n_words)]
    letters = [i for i in own if ink[i].core and i not in held]
    marks = [i for i in own if not ink[i].core and i not in held]

    # How far each mark is from the letters near it.
    def box_far(a, c):
        w = a[2] - a[0]
        left, right = a[0] + .35 * w, a[2] - .35 * w
        dx = max(0, left - c[2], c[0] - right) * ACROSS
        return math.hypot(dx, max(0, a[1] - c[3], c[1] - a[3]))

    def far(m, c):
        a, q = ink[m].box, page.outline(c)
        w = a[2] - a[0]
        left, right = a[0] + .35 * w, a[2] - .35 * w
        x, y = q[:, 0], q[:, 1]
        dx = np.maximum(0, np.maximum(left - x, x - right)) * ACROSS
        dy = np.maximum(0, np.maximum(a[1] - y, y - a[3]))
        return float(np.sqrt((dx * dx + dy * dy).min()))

    def letters_near(m):
        least, d = 1e9, {}
        for x, c in sorted((box_far(ink[m].box, ink[c].box), c)
                           for c in letters if c != m):
            if x > least + 30:
                break
            d[c] = far(m, c)
            least = min(least, d[c])
        return least, d

    near = {m: letters_near(m) for m in marks}

    def words_for(m):
        least, d = near[m]
        out = {}
        for c, x in d.items():
            if x <= least + 30:
                out[own[c]] = min(out.get(own[c], 1e9), .2 * (x - least))
        out.setdefault(own[m], 6.)
        return out

    # A pause sign that reaches the row of the line above it looks like a
    # letter there: small ones may go to a word of another line, as signs.
    loose = {}
    for i in letters:
        b = ink[i].box
        if max(b[2] - b[0], b[3] - b[1]) >= 13:
            continue
        least, d = 1e9, {}
        for x, c in sorted((box_far(b, ink[c].box), c) for c in letters
                           if own[c] != own[i]):
            if x > min(least, 20) + 10:
                break
            d[c] = far(i, c)
            least = min(least, d[c])
        for c, x in d.items():
            w = own[c]
            if x <= 25 and ink[c].line != ink[i].line:
                loose.setdefault(i, {})[w] = min(
                    loose.get(i, {}).get(w, 99), .2 * x)
    as_mark = {i: page.kind(i, True) for i in loose}

    # The letters of each line, right to left. A line cut in two by its
    # tall and low letters is one.
    row, last = {}, None
    for line, b in sorted(page.base.items(), key=lambda x: x[1]):
        row[line] = (row[last] if last is not None
                     and b - page.base[last] < 14 else line)
        last = line
    rows = collections.defaultdict(list)
    for i in letters:
        rows[row.get(ink[i].line, ink[i].line)].append(i)
    for r in rows.values():
        r.sort(key=lambda i: -(ink[i].box[0] + ink[i].box[2]))

    def away(i, w):
        """A letter far from the box of its word. It decides between shares
        that fit alike, no more: some pages have whole rows of wrong boxes."""
        b, c = page.boxes[w], ink[i].box
        x, y = (c[0] + c[2]) / 2, (c[1] + c[3]) / 2
        return min(.06 * max(0, b[0] - x, x - b[2])
                   + .12 * max(0, b[1] - y, y - b[3]), 2.4)

    may = {m: words_for(m) for m in marks}
    for _ in range(80):
        best = (-1.5, None)
        single = []
        count = collections.Counter(own[i] for i in letters)
        # One mark to another word near it.
        for m in marks:
            a = own[m]
            for b, x in may[m].items():
                if b == a or cost[a] < .5 and cost[b] < .5:
                    continue
                out = x - may[m][a] + cost_of(a, have[a] - kind[m]) - cost[a]
                d = out + cost_of(b, have[b] + kind[m]) - cost[b]
                single.append((d, m, a, b, out))
                if d < best[0]:
                    best = (d, [(m, a, b)])
        for i, d in loose.items():
            a = own[i]
            if not ink[i].core or count[a] < 2:
                continue
            for b, x in d.items():
                if b == a:
                    continue
                t = (x + cost_of(a, have[a] - kind[i]) - cost[a]
                     + cost_of(b, have[b] + as_mark[i]) - cost[b])
                if t < best[0]:
                    best = (t, [(i, a, b)])
        # Two at once: the second from the word that the first goes to.
        leaving = collections.defaultdict(list)
        for s in single:
            leaving[s[2]].append(s)
        for d, m, a, b, out in single:
            if out > -1 and d > 4:
                continue
            for _, m2, _, c, _ in leaving.get(b, ()):
                if m2 == m:
                    continue
                if c == a:
                    t = (cost_of(a, have[a] - kind[m] + kind[m2])
                         + cost_of(b, have[b] + kind[m] - kind[m2])
                         - cost[a] - cost[b])
                else:
                    t = (cost_of(a, have[a] - kind[m])
                         + cost_of(b, have[b] + kind[m] - kind[m2])
                         + cost_of(c, have[c] + kind[m2])
                         - cost[a] - cost[b] - cost[c])
                t += may[m][b] - may[m][a] + may[m2][c] - may[m2][b]
                if t < best[0] - .3:
                    best = (t, [(m, a, b), (m2, b, c)])
        # Letters where two words meet, with the marks nearest them.
        for r in rows.values():
            for n in range(len(r) - 1):
                a, b = own[r[n]], own[r[n + 1]]
                if (a == b or cost[a] < .5 and cost[b] < .5
                        or verses[a] != verses[b]
                        and (want[a] is None or want[b] is None)):
                    continue
                left, right, k = [], [], n
                while k >= 0 and own[r[k]] == a:
                    left.append(r[k])
                    k -= 1
                k = n + 1
                while k < len(r) and own[r[k]] == b:
                    right.append(r[k])
                    k += 1
                for src, dst, run in ((a, b, left), (b, a, right)):
                    # Never the whole of a word.
                    for q in range(1, min(4, len(run)
                                          + (count[src] > len(run)))):
                        moved = run[:q]
                        moved = moved + [
                            m for m in marks if own[m] == src
                            and min(near[m][1], key=near[m][1].get) in moved]
                        v = sum(kind[i] for i in moved)
                        d = (sum(away(i, dst) - away(i, src)
                                 for i in run[:q])
                             + cost_of(src, have[src] - v)
                             + cost_of(dst, have[dst] + v)
                             - cost[src] - cost[dst])
                        if d < best[0]:
                            best = (d, [(i, src, dst) for i in moved])
        if best[1] is None:
            break
        touched, letter = set(), False
        for i, a, b in best[1]:
            have[a] = have[a] - kind[i]
            if i in loose and len(best[1]) == 1 and b in loose[i]:
                # From now on a sign.
                ink[i].core = False
                kind[i] = as_mark[i]
                letters.remove(i)
                marks.append(i)
                near = {m: letters_near(m) for m in marks}
                for r in rows.values():
                    if i in r:
                        r.remove(i)
                del loose[i]
                letter = True
            have[b] = have[b] + kind[i]
            own[i] = b
            touched |= {a, b}
            letter |= ink[i].core
        for w in touched:
            cost[w] = cost_of(w, have[w])
        if letter:
            may = {m: words_for(m) for m in marks}
        else:
            may.update({i: words_for(i) for i, _, _ in best[1]})

    def out_of_order():
        """Letters that stand between those of another word."""
        place = {w: k for k, w in enumerate(
            sorted(range(n_words), key=lambda w: (*verses[w], w)))}
        return sum(place[own[b]] < place[own[a]]
                   for r in rows.values() for a, b in zip(r, r[1:]))

    broken = out_of_order()
    if again and (max(cost) > 3 or broken):
        new = whole_page(page, want, sum(cost) + 6 * broken
                         + sum(away(i, own[i]) for i in letters), cost_of, own,
                         kind, rows, marks, near, verses, away)
        if new:
            before = page.own
            page.own = {**before, **new}
            own = share(page, want, sigma, weights, again - 1)
            page.own = before
    return own


def whole_page(page, want, now, cost_of, own, kind, rows, marks, near,
               verses, away):
    """All the letters of the page in reading order, each with its marks,
    cut into its words at the least cost; None when that is no better."""
    n_words = len(want)
    rank = sorted(range(n_words), key=lambda w: (*verses[w], w))
    place = {w: k for k, w in enumerate(rank)}
    order, breaks = [], {0}
    for line in sorted(rows, key=lambda j: page.base.get(j, 0)):
        order += rows[line]
        breaks.add(len(order))
    n = len(order)
    at = {c: k for k, c in enumerate(order)}
    gang = [[c] for c in order]
    for m in marks:
        d = ({c: x for c, x in near[m][1].items() if own[c] == own[m]}
             or near[m][1])
        gang[at[min(d, key=d.get)]].append(m)
    total = [np.zeros(KINDS)]
    for g in gang:
        total.append(total[-1] + sum(kind[x] for x in g))
    count = [0] * (n_words + 1)
    for c in order:
        count[place[own[c]] + 1] += 1
    end = np.cumsum(count).tolist()
    # Where each word may end: near where it does now.
    band = [{0}]
    for k in range(1, n_words + 1):
        unknown = want[rank[k - 1]] is None
        fixed = k == n_words or (
            (unknown or want[rank[k]] is None)
            and verses[rank[k - 1]] != verses[rank[k]])
        band.append({end[k]} if fixed or unknown else set(
            range(max(0, end[k] - 7), min(n, end[k] + 7) + 1)))

    def across(a, b):
        return 6 * sum(1 for q in breaks if a < q < b)

    best = [{} for _ in range(n_words + 1)]
    best[0][0] = (0, None)
    for k in range(1, n_words + 1):
        # What the letters it can have cost by their place.
        low, high = min(band[k - 1]), max(band[k])
        there = [0.]
        for q in range(low, high):
            there.append(there[-1] + away(order[q], rank[k - 1]))
        for j in band[k]:
            least = None
            for i, (before, _) in best[k - 1].items():
                if i > j:
                    continue
                t = (before + cost_of(rank[k - 1], total[j] - total[i])
                     + across(i, j) + there[j - low] - there[i - low])
                if least is None or t < least[0]:
                    least = (t, i)
            if least:
                best[k][j] = least
    for w in range(n_words):
        q = [at[c] for c in order if own[c] == w]
        if q:
            now += across(min(q), max(q) + 1)
    if n not in best[n_words] or best[n_words][n][0] >= now - 1.5:
        return None
    new, j = dict(own), n
    for k in range(n_words, 0, -1):
        i = best[k][j][1]
        for q in range(i, j):
            for x in gang[q]:
                new[x] = rank[k - 1]
        j = i
    return new


# -- the table ----------------------------------------------------------------

def base36(n):
    s = ''
    while True:
        s = '0123456789abcdefghijklmnopqrstuvwxyz'[n % 36] + s
        n //= 36
        if not n:
            return s


def entry(edition, p, page):
    """As `fixOwners` in page_ink.dart reads it."""
    start, moved = page.start, {}
    for i, c in enumerate(page.ink):
        j = i
        while page.ink[j].parent >= 0:
            j = page.ink[j].parent
        # The holes of a letter go with it.
        if page.own[j] >= 0 and page.own[j] != start[i]:
            moved[i] = page.own[j]
    if not moved:
        return None
    ours = [o for o in start if o > -2]  # the markers of an image come last
    mark = sum((i + 1) * (o + 3) for i, o in enumerate(ours)) % 36 ** 5
    return (f"  '{edition}/{p}':\n      '{len(ours)}/{base36(mark)} "
            + ' '.join(f'{base36(i)}:{base36(w)}'
                       for i, w in sorted(moved.items())) + "',\n")


# Looked at on the page and put right by hand, after all else: the pieces that
# go to each word (sura, verse, word). Number them anew if the artwork of the
# page changes.
BY_HAND = {
    ('douri', 379): {(27, 26, 7): [239, 240]},
    ('shubah', 81): {(4, 23, 10): [862, 865, 874],
                     (4, 23, 11): [479, 497, 1068, 1079],
                     (4, 23, 12): [975, 982]},
    ('shubah', 473): {(40, 54, 3): [604, 972]},
    ('warsh', 153): {(7, 28, 23): [105, 107], (7, 28, 24): [92]},
}


HEAD = """// Generated by tools/build_ink_fixes.py: do not edit.
// dart format off

/// The ink the rules of `page_ink.dart` and `svg_words.dart` give to a wrong
/// word, page by page (edition/page): the mark of the shares it was made for
/// (`ownersMark`), then piece:word for each, in base 36. Found by counting
/// the marks that each word's spelling asks for.
const inkFixes = <String, String>{
"""


def write_table(edition, entries):
    old = re.findall(r"  '([^'/]+)/(\d+)':\n      '[^']*',\n",
                     TABLE.read_text()) if TABLE.exists() else []
    kept = {}
    if old:
        for m in re.finditer(r"  '([^'/]+)/(\d+)':\n      '[^']*',\n",
                             TABLE.read_text()):
            if m[1] != edition:
                kept.setdefault(m[1], []).append(m[0])
    if entries:
        kept[edition] = entries
    TABLE.write_text(
        HEAD + ''.join(x for e in sorted(kept) for x in kept[e]) + '};\n')


def main():
    args = [a for a in sys.argv[1:] if not a.startswith('--')]
    if len(args) != 2:
        sys.exit(__doc__)
    check = '--check' in sys.argv
    edition, pack = args[0], Path(args[1]).resolve()
    kept = next((Path(a[9:]).resolve() for a in sys.argv
                 if a.startswith('--shares=')), None)
    work = Path(tempfile.mkdtemp())
    if pack.is_file():
        # In the system's temporary folder, which it cleans itself.
        with zipfile.ZipFile(pack) as z:
            for name in z.namelist():
                if not name.endswith('/'):
                    (work / Path(name).name).write_bytes(z.read(name))
        pack = work
    texts = verse_words(pack)
    before = TABLE.read_text() if TABLE.exists() else None
    if not check:
        write_table(edition, [])  # read by the rules alone
    try:
        records = read_shares(edition, pack, kept or work / 'shares.jsonl')
        pages, pitch = {}, 91.0
        for r in records:
            if r['runs']:
                gaps = [b - a for a, b in zip(r['tops'], r['tops'][1:])]
                if not r['whole'] and len(gaps) > 1:
                    pitch = statistics.median(gaps)
                ink, scale = image_ink(r, pitch)
                dots = (4.1, 6.5) if edition == 'shamarly' else (3.4, 5.6)
            else:
                ink, scale, dots = svg_ink(page_file(pack, r['p'])), 1.0, None
            assert len(ink) == len(r['owners']), r['p']
            pages[r['p']] = Page(r, ink, scale, dots)
            if dots is None:
                pages[r['p']].find_signs(texts)
        print(len(pages), 'pages read', flush=True)

        def report():
            want = Want(pages, texts, True)
            off = list(want.off_against_each_other())
            print(len(want.keys), 'words;', len(off),
                  'off against the next one:')
            print(' '.join(f'{p}:' + ':'.join(map(str, pages[p].words[w]))
                           for p, w in off))

        report()
        if check:
            return
        for turn in range(6):
            want = Want(pages, texts, turn > 0)
            new, n = {}, 0
            for p, page in pages.items():
                got = share(page, [want.of.get((p, w))
                                   for w in range(len(page.words))],
                            want.sigma, WEIGHTS_OF.get(edition, WEIGHTS))
                n += sum(page.own[i] != o for i, o in got.items())
                new[p] = got
            for p, got in new.items():
                pages[p].own.update(got)
            print('  moved', n, flush=True)
            if turn and n < 25:
                break
        for (e, p), moves in BY_HAND.items():
            if e == edition and p in pages:
                for word, pieces in moves.items():
                    w = pages[p].words.index(word)
                    pages[p].own.update(dict.fromkeys(pieces, w))
        report()
        entries = [x for p in sorted(pages)
                   if (x := entry(edition, p, pages[p]))]
        write_table(edition, entries)
        print(len(entries), 'pages put right;', TABLE.stat().st_size,
              'bytes in all')
        before = None
    finally:
        if before is not None and not check:
            TABLE.write_text(before)


if __name__ == '__main__':
    main()
