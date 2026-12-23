import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import '../../../hifz/domain/memorize_session.dart';
import '../../data/page_ink.dart';
import 'page_interaction.dart';
import 'mushaf_page.dart' show VerseKey;

/// How a page's layout places its lines, for erasing hidden words from its
/// ink: the edition units of one line drawn where that line is drawn.
abstract interface class LinePlaces {
  /// Pixels to an edition unit (the smaller of the two directions).
  double get pixels;

  /// The band of line [j], as wide as the page (edition units).
  Rect bandOf(int j);

  /// Runs [draw] in edition units, placed as line [j] is, unclipped.
  void atLine(Canvas canvas, int j, void Function(Canvas) draw);
}

/// How one unit of a page's text is drawn.
enum UnitState { shown, hidden, cue }

/// The units of a page's text: its words, and the lines ([pieces]) of each
/// verse that has no word boxes.
List<InkUnit> inkUnitsOf(
  Map<MemoWord, List<Rect>> words,
  Iterable<(VerseKey, Rect)> pieces,
) {
  final withWords = {for (final (s, a, _) in words.keys) (surah: s, ayah: a)};
  return [
    for (final MapEntry(key: (s, a, w), value: rects) in words.entries)
      if (rects.isNotEmpty) (surah: s, ayah: a, word: w, rects: rects),
    for (final (v, r) in pieces)
      if (!withWords.contains(v))
        (surah: v.surah, ayah: v.ayah, word: 0, rects: [r]),
  ];
}

/// What [x] does to each of [units]; null when it hides none of them.
List<UnitState>? unitStates(PageInteraction x, List<InkUnit> units) {
  if (x.hidden == null && x.coveredWords.isEmpty) return null;
  // The verses of a test shown word by word, against those (without word
  // boxes in this edition) shown line by line.
  final byWord = <VerseKey>{};
  for (final u in units) {
    final v = (surah: u.surah, ayah: u.ayah);
    if (x.revealedWords[v]?.contains(u.rects.first) ?? false) byWord.add(v);
  }
  var any = false;
  final out = [
    for (final u in units)
      () {
        final v = (surah: u.surah, ayah: u.ayah);
        final word = (u.surah, u.ayah, u.word);
        final UnitState state;
        if (x.coveredWords.contains(word)) {
          state = x.cueWords.contains(word) ? UnitState.cue : UnitState.hidden;
        } else if (x.hidden?.contains(v) ?? false) {
          final shown = x.revealedWords[v] ?? const <Rect>[];
          state =
              (byWord.contains(v)
                  ? shown.contains(u.rects.first)
                  : shown.any((r) => r.contains(u.rects.first.center)))
              ? UnitState.shown
              : UnitState.hidden;
        } else {
          state = UnitState.shown;
        }
        any = any || state != UnitState.shown;
        return state;
      }(),
  ];
  return any ? out : null;
}

/// The hidden words of a page as one picture that erases them from the ink
/// it is drawn over (in a layer of its own). Made when what is hidden
/// changes, not every frame.
class HiddenWordsMask {
  ui.Picture? _picture;
  (Object, List<UnitState>, PageInk?)? _key;

  void dispose() {
    _picture?.dispose();
    _picture = null;
    _key = null;
  }

  /// Erases, in [canvas]'s layer, what [states] hides. [place] says when
  /// the layout is another. Without [ink] (still being read, a moment) the
  /// words' boxes and the marks known to cross lines stand for it.
  void erase(
    Canvas canvas, {
    required Object place,
    required LinePlaces places,
    required InkLines lines,
    required List<InkUnit> units,
    required List<UnitState> states,
    required PageInk? ink,
  }) {
    final key = _key;
    if (_picture == null ||
        key == null ||
        key.$1 != place ||
        !identical(key.$3, ink) ||
        !listEquals(key.$2, states)) {
      _picture?.dispose();
      final recorder = ui.PictureRecorder();
      _paint(Canvas(recorder), places, lines, units, states, ink);
      _picture = recorder.endRecording();
      _key = (place, states, ink);
    }
    canvas.drawPicture(_picture!);
  }

  static void _paint(
    Canvas canvas,
    LinePlaces places,
    InkLines lines,
    List<InkUnit> units,
    List<UnitState> states,
    PageInk? ink,
  ) {
    // The antialiased rim of a mark: about a pixel; and what its outline,
    // drawn as chords, leaves of its curves.
    final rim = 1.1 / places.pixels + 0.3;
    final solid = Paint();
    final clear = Paint()..blendMode = BlendMode.clear;
    final covered = <int>{
      if (!lines.whole)
        for (final (i, u) in units.indexed)
          if (states[i] != UnitState.shown)
            for (final r in u.rects) lines.lineOf(r.center.dy),
    };
    canvas.saveLayer(null, Paint()..blendMode = BlendMode.dstOut);
    // The lines with a hidden word, whole: nothing on them is left, whether
    // or not a word is known to own it.
    for (final j in covered) {
      final b = places.bandOf(j);
      places.atLine(
        canvas,
        j,
        (c) => c.drawRect(
          Rect.fromLTRB(b.left, b.top - rim, b.right, b.bottom + rim),
          solid,
        ),
      );
    }
    final parts =
        ink?.parts ??
        [
          for (final (i, u) in units.indexed)
            for (final r in u.rects) _box(i, lines, r),
          for (final (line, r) in lines.overflow)
            if (covered.contains(line)) _box(_nearest(r, units), lines, r),
        ];
    UnitState stateOf(InkPart p) =>
        p.unit < 0 ? UnitState.shown : states[p.unit];

    // The part of a first word left as a cue: what begins in it.
    final cues = <int, Rect>{
      for (final (i, u) in units.indexed)
        if (states[i] == UnitState.cue) i: cueRect(u.rects),
    };
    final hidden = <InkPart>[];
    final shown = <(int, Rect)>[];
    // Of a header or basmala: on its own line only. The next one draws a
    // sliver of a mark that reaches the cut.
    final apart = <(int, Rect)>[];
    final shownParts = <InkPart>[];
    for (final p in parts) {
      switch (stateOf(p)) {
        case UnitState.hidden:
          hidden.add(p);
        case UnitState.shown:
          (p.unit == InkPart.fixed ? apart : shown).add((
            p.line,
            p.bounds.inflate(rim),
          ));
          shownParts.add(p);
        case UnitState.cue:
          final cue = cues[p.unit]!;
          if (p.bounds.left >= cue.left - rim) {
            shown.add((p.line, p.bounds.inflate(rim)));
            shownParts.add(p);
          } else if (p.bounds.right > cue.left) {
            // A letter joined to the next ones: its share of them.
            shown.add((
              p.line,
              Rect.fromLTRB(
                cue.left,
                p.bounds.top - rim,
                p.bounds.right + rim,
                p.bounds.bottom + rim,
              ),
            ));
          } else {
            hidden.add(p);
          }
      }
    }

    // Marks drawn past their own line's band.
    void eraseAll(Iterable<InkPart> marks) {
      for (final p in marks) {
        void draw(Canvas c) => p.draw(c, solid, rim);
        places.atLine(canvas, p.line, draw);
        if (lines.whole) continue;
        // A mark cut between two lines shows on both: where the other one
        // draws.
        for (var j = 0; j < lines.tops.length; j++) {
          if (j == p.line) continue;
          for (final b in [
            places.bandOf(j).inflate(rim),
            for (final (line, r) in lines.overflow)
              if (line == j) r.inflate(rim),
          ]) {
            if (!b.overlaps(p.bounds.inflate(rim))) continue;
            places.atLine(canvas, j, (c) {
              c
                ..save()
                ..clipRect(b);
              draw(c);
              c.restore();
            });
          }
        }
      }
    }

    bool pastBand(InkPart p) {
      if (lines.whole || !covered.contains(p.line)) return true;
      final b = places.bandOf(p.line);
      final ink = p.bounds.inflate(rim);
      return ink.top < b.top ||
          ink.bottom > b.bottom ||
          // Beside a mark of another line, whose box takes in its edge.
          lines.overflow.any(
            (o) => o.$1 != p.line && o.$2.inflate(rim).overlaps(ink),
          );
    }

    eraseAll(hidden.where(pastBand));

    // The words shown, back where a covered line took them; then the
    // hidden words' ink that lies among theirs.
    final back = [
      for (final s in shown)
        if (lines.whole ||
            covered.any((j) {
              if ((j - s.$1).abs() > 1) return false;
              final b = places.bandOf(j);
              return j == s.$1 || b.inflate(rim).overlaps(s.$2);
            }))
          s,
    ];
    for (final (line, r) in apart) {
      places.atLine(canvas, line, (c) => c.drawRect(r, clear));
    }
    for (final (line, r) in back) {
      places.atLine(canvas, line, (c) => c.drawRect(r, clear));
      if (lines.whole) continue;
      for (final j in [line - 1, line + 1]) {
        if (!covered.contains(j)) continue;
        final b = places.bandOf(j);
        if (!b.overlaps(r)) continue;
        places.atLine(canvas, j, (c) => c.drawRect(r.intersect(b), clear));
      }
    }
    final among = [
      for (final p in hidden)
        if (back
            .followedBy(apart)
            .any(
              (s) =>
                  (s.$1 - p.line).abs() <= 1 &&
                  s.$2.overlaps(p.bounds.inflate(rim)),
            ))
          p,
    ];
    eraseAll(among);
    // Where a hidden letter crosses a shown one, the ink is the shown one's.
    if (ink != null) {
      for (final p in shownParts) {
        if (among.any(
          (h) =>
              (h.line - p.line).abs() <= 1 &&
              h.bounds.inflate(rim).overlaps(p.bounds),
        )) {
          places.atLine(canvas, p.line, (c) => p.draw(c, clear, rim * 0.3));
        }
      }
    }
    canvas.restore();
  }

  static InkPart _box(int unit, InkLines lines, Rect r) => InkPart(
    unit,
    lines.lineOfMark(r),
    r,
    runs: Float32List.fromList([r.left, r.top, r.right, r.bottom]),
  );

  static int _nearest(Rect r, List<InkUnit> units) {
    var best = InkPart.fixed;
    var least = double.infinity;
    for (final (i, u) in units.indexed) {
      for (final b in u.rects) {
        final d = (b.center - r.center).distanceSquared;
        if (d < least) {
          least = d;
          best = i;
        }
      }
    }
    return best;
  }
}

/// The boxes (edition units) of [x]'s hidden words, for their faint lines;
/// of a cue word, the hidden part.
List<Rect> hiddenLineBoxes(PageInteraction x, List<InkUnit> units) => [
  for (final u in units)
    if ((u.surah, u.ayah, u.word) case final w when x.coveredWords.contains(w))
      if (x.cueWords.contains(w)) ...cueMasks(u.rects) else ...u.rects,
];

/// The faint line where each hidden word sits (memorization mode), so the
/// page keeps its lines. [boxes] are the words' boxes on screen.
void paintHiddenLines(Canvas canvas, Iterable<Rect> boxes, Color line) {
  final stroke = Paint()
    ..color = line
    ..strokeWidth = 1
    ..strokeCap = StrokeCap.round;
  for (final b in boxes) {
    final m = maskBox(b);
    if (m.width <= 6) continue;
    final (a, z) = maskLine(m);
    canvas.drawLine(a, z, stroke);
  }
}
