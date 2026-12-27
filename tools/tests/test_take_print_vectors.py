import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import take_print_vectors as T  # noqa: E402


def oblong(x0, y0, x1, y1):
    return [('M', (x0, y0)), ('L', (x1, y0)), ('L', (x1, y1)), ('L', (x0, y1))]


class Vectors(unittest.TestCase):
    def test_a_madd_is_no_line(self):
        self.assertTrue(T.flat_line(oblong(0, 0, 30, 1)))
        self.assertFalse(T.flat_line([('M', (0, 1)), ('L', (4, 0)), ('L', (9, .8)), ('L', (5, 1.5))]))

    def test_a_line_belongs_to_the_row_over_it(self):
        letter = oblong(100, 90, 110, 110)
        page = dict(page=9, ink=[('text', False, [letter]), ('text', False, [oblong(100, 130, 110, 150)]),
                                 ('red', False, [oblong(90, 121, 120, 122)])])
        line, _ = T.lines_of(page, [100, 140])
        self.assertEqual(line, {(0, 0): 0, (1, 0): 1, (2, 0): 0})

    def test_white_over_a_letter_is_an_opening(self):
        body, patch = oblong(0, 0, 20, 20), oblong(5, 5, 9, 9)
        ink = [('red', False, [body], 0), ('red', False, [patch], 1)]
        self.assertTrue(T.cut(ink, [list(patch)]))
        self.assertEqual(len(ink), 1)
        self.assertNotEqual(T.turn(ink[0][2][0]), T.turn(ink[0][2][1]))
        self.assertFalse(T.cut(ink, [oblong(50, 50, 52, 52)]))

    def test_a_line_stops_at_the_marker_over_it(self):
        m = dict(y=0, caps=[(None, None, [oblong(10, -5, 20, 5)], 0)], rings=[])
        a, b = T.parted(oblong(0, 0, 30, 1), [m])
        self.assertAlmostEqual(T.box(a)[2], 10, delta=.1)
        self.assertAlmostEqual(T.box(b)[0], 20, delta=.1)


if __name__ == '__main__':
    unittest.main()
