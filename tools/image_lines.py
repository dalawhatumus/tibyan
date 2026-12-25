"""The line of every piece of ink on a page of the image editions (1405 and
Shamarly), and the rectangles that give a piece to its line where the cuts
between the lines do not.

The rule is that of the outlined editions (build_line_cuts._item_lines): a
piece belongs to a row by how far it is between two rows, not by the band it
happens to lie in. Marks the rule cannot place are in
tools/riwaya_line_fixes.json, by the piece's number on the page.

The images are never modified. Used by build_shamarly.py, build_line_cuts.py
and reline_content_db.py.
"""
import numpy as np

import build_line_cuts as C

STRIP = 8                       # width of overflow rectangles


def _shamarly_border(height):
    """As build_line_cuts._border: this print's marks all hang lower."""
    return 0.6 if height < 5 else 0.575


def piece_lines(boxes, first, pitch, skip=(), fixes=None, border=C._border):
    """The line of each piece, from its box ([boxes], (x0, y0, x1, y1), the
    first unused as in shamarly_image.label), on a page whose first row is
    centred at [first]. Pieces in [skip] get -1."""
    f = C.PITCH / pitch
    ks = [k for k in range(1, len(boxes)) if k not in skip]
    items = [(tuple(float(v) * f for v in boxes[k]), None) for k in ks]
    lines = C._item_lines(items, first * f, C.PITCH, border=border)
    out = [-1] * len(boxes)
    for k, line in zip(ks, lines):
        out[k] = line
    for k, line in (fixes or {}).items():
        out[k] = line
    return out


def shamarly_lines(boxes, grid_top, pitch, skip, fixes=None):
    """[piece_lines] of a Shamarly page, from its baseline grid."""
    return piece_lines(boxes, grid_top - 0.14 * pitch, pitch, skip, fixes, _shamarly_border)


def old_lines(boxes, top, pitch, fixes=None):
    """[piece_lines] of a 1405 page, whose grid of rows starts at [top]. A
    surah's frame and all in it are one line's: the one it is centred on."""
    frame = [k for k in range(1, len(boxes))
             if boxes[k][3] - boxes[k][1] > 110 or boxes[k][2] - boxes[k][0] > 600]
    held = {}
    for k in range(1, len(boxes)):
        for f in frame:
            if (boxes[k][0] >= boxes[f][0] and boxes[k][1] >= boxes[f][1]
                    and boxes[k][2] <= boxes[f][2] and boxes[k][3] <= boxes[f][3]):
                cy = (int(boxes[f][1]) + int(boxes[f][3])) / 2
                held[k] = min(range(C.LINES), key=lambda j: abs(top + (j + 0.5) * pitch - cy))
    out = piece_lines(boxes, top + pitch / 2, pitch, held, fixes)
    for k, line in held.items():
        out[k] = line
    return out


def own_rects(labels, line_map, k, x0, y0, x1, y1):
    """Rectangles covering piece k's pixels in (x0, y0)-(x1, y1) and no
    ink of another line: the tight box if it is clean, else STRIP-wide
    column strips, else, where a strip still holds such ink, the pixel runs
    of each column."""
    lab = labels[y0:y1, x0:x1]
    mine = lab == k
    lines = line_map[y0:y1, x0:x1]
    j = lines[mine][0] if mine.any() else -1
    other = (lab != 0) & (lines != j)

    def tight(m, ox, oy):
        yy, xx = np.nonzero(m)
        return (ox + int(xx.min()), oy + int(yy.min()), ox + int(xx.max()) + 1, oy + int(yy.max()) + 1)

    if not mine.any():
        return []
    r = tight(mine, x0, y0)
    if not other[r[1] - y0:r[3] - y0, r[0] - x0:r[2] - x0].any():
        return [r]
    out = []
    for sx in range(0, x1 - x0, STRIP):
        m = mine[:, sx:sx + STRIP]
        if not m.any():
            continue
        r = tight(m, x0 + sx, y0)
        if not other[r[1] - y0:r[3] - y0, r[0] - x0:r[2] - x0].any():
            out.append(r)
            continue
        for cx in range(sx, min(sx + STRIP, x1 - x0)):
            col = np.flatnonzero(mine[:, cx])
            if not len(col):
                continue
            start = prev = int(col[0])
            for y in list(col[1:]) + [None]:
                if y is not None and y == prev + 1:
                    prev = int(y)
                    continue
                out.append((x0 + cx, y0 + start, x0 + cx + 1, y0 + prev + 1))
                if y is not None:
                    start = prev = int(y)
    return out


def overflow(labels, boxes, line_of, edges):
    """[(line, x0, y0, x1, y1)]: every piece's ink outside its line's band
    ([edges]: the top of each band and the bottom of the last)."""
    line_map = np.asarray(line_of)[labels]
    out = []
    for k in range(1, len(boxes)):
        x0, y0, x1, y1 = (int(v) for v in boxes[k])
        j = int(line_of[k])
        if j < 0:
            continue
        for lo, hi in ((y0, min(y1, edges[j])), (max(y0, edges[j + 1]), y1)):
            if hi > lo:
                out += [(j, *r) for r in own_rects(labels, line_map, k, x0, lo, x1, hi)]
    return out
