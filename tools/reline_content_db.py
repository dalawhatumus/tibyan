"""Measure the lines of the new Madina edition again in the bundled content
database (assets/content_db), and change nothing else in it.

`line_cut` (its 1441 rows) and `line_overflow` are written again by
build_line_cuts.svg_page_cuts_by_line: marks that stand wholly past a cut
were drawn with the neighbouring line. Every other table, index and row is
checked to be as it was.

Usage: python3 tools/reline_content_db.py <folder of the 1441 page pack>
"""
import hashlib
import json
import lzma
import sqlite3
import sys
import tempfile
from pathlib import Path

import build_lean_content as lean
import build_line_cuts as C

EDITION = 'madina1441'


def rest(db):
    """A hash of each table but the lines of this edition, and the schema."""
    out = {'schema': db.execute('SELECT type, name, sql FROM sqlite_master ORDER BY name').fetchall(),
           'user_version': db.execute('PRAGMA user_version').fetchone()}
    for (name,) in db.execute("SELECT name FROM sqlite_master WHERE type = 'table'").fetchall():
        if name == 'line_overflow':
            continue
        where = f" WHERE edition <> '{EDITION}'" if name == 'line_cut' else ''
        h = hashlib.sha256()
        for row in db.execute(f'SELECT * FROM "{name}"{where}'):
            h.update(repr(row).encode())
        out[name] = h.hexdigest()
    return out


def main(pack):
    manifest = json.loads((lean.PARTS / 'manifest.json').read_text())
    data = b''.join((lean.PARTS / p).read_bytes() for p in manifest['parts'])
    assert hashlib.sha256(data).hexdigest() == manifest['sha256']
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / 'content.db'
        path.write_bytes(data)
        db = sqlite3.connect(path)
        before = rest(db)
        old = {}
        for page, line, d in db.execute('SELECT page, line, path FROM line_overflow'):
            old.setdefault(page, set()).add((line, d))
        db.execute('DELETE FROM line_cut WHERE edition = ?', (EDITION,))
        db.execute('DELETE FROM line_overflow')
        changed = []
        for page in range(3, 605):
            svg = lzma.decompress((pack / f'{page:03d}.svg.xz').read_bytes()).decode()
            cuts, overflow = C.svg_page_cuts_by_line(svg, fixes=C.line_fixes(EDITION, page))
            db.executemany('INSERT INTO line_cut VALUES (?,?,?,?)',
                           [(EDITION, page, j, round(y, 2)) for j, y in enumerate(cuts)])
            db.executemany('INSERT INTO line_overflow VALUES (?,?,?)',
                           [(page, line, d) for line, d in overflow])
            if set(overflow) != old.get(page, set()):
                changed.append(page)
        db.commit()
        assert rest(db) == before
        assert db.execute('PRAGMA integrity_check').fetchone()[0] == 'ok'
        db.close()
        # The whole database too (not in git), which tools and tests read.
        whole = lean.DB
        lean.DB = path
        lean.cut_parts()
        whole.write_bytes(path.read_bytes())
    print(f'{len(changed)} pages changed:', *changed)


if __name__ == '__main__':
    main(Path(sys.argv[1]))
