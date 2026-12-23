import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tibyan/core/db/ayahinfo_database.dart';
import 'package:tibyan/core/db/content_database.dart';
import 'package:tibyan/core/db/user_database.dart';
import 'package:tibyan/core/flags/feature_flags.dart';
import 'package:tibyan/core/settings/app_settings.dart';
import 'package:tibyan/core/settings/settings_controller.dart';
import 'package:tibyan/core/theme/app_theme.dart';
import 'package:tibyan/core/theme/theme_registry.dart';
import 'package:tibyan/core/theme/theme_tokens.dart';
import 'package:tibyan/features/hifz/domain/memorize_session.dart';
import 'package:tibyan/features/hifz/domain/recitation_test.dart';
import 'package:tibyan/features/hifz/hifz_providers.dart';
import 'package:tibyan/features/mushaf/data/page_ink.dart';
import 'package:tibyan/features/mushaf/data/svg_contours.dart';
import 'package:tibyan/features/mushaf/mushaf_providers.dart';
import 'package:tibyan/features/mushaf/presentation/widgets/mushaf_page.dart';
import 'package:tibyan/features/mushaf/presentation/widgets/old_mushaf_page.dart';
import 'package:tibyan/features/mushaf/presentation/widgets/page_interaction.dart';
import 'package:tibyan/features/mushaf/presentation/widgets/shamarly_page.dart';
import 'package:tibyan/features/tasmee/domain/alignment_engine.dart';
import 'package:tibyan/features/tasmee/domain/expected_words.dart';
import 'package:tibyan/features/tasmee/presentation/tasmee_page.dart';

import '../tasmee/tasmee_test_env.dart';

/// Draws mushaf pages of any edition with words hidden, as the app's modes
/// hide them, and measures the ink left: for the regression test
/// (test/mushaf/hidden_words_test.dart) and the audit of every page
/// (test/tools/hidden_words_audit_test.dart).

/// The app's ways of hiding a page's words.
enum HideMode {
  /// Nothing hidden: the picture the others are compared with.
  none,

  /// Memorization mode, «every word».
  memorize,

  /// Recitation mode, every verse covered.
  recite,

  /// A hifz test at its start.
  test,

  /// An audio tasmee at its start (the 1441 edition only).
  tasmee,

  /// Memorization mode, every other word.
  alternate,
}

/// What a page holds, read from the app's own providers.
class HiddenPageData {
  HiddenPageData(
    this.verses,
    this.boxes,
    this.units,
    this.textLess,
    this.markers,
    this.lines,
    this.fixed,
    this.markerPieces,
  );

  final List<VerseKey> verses;
  final Map<MemoWord, List<Rect>> boxes;
  final Map<VerseKey, RevealUnits> units;

  /// The bands (edition units) of the lines that hold no verse: a surah's
  /// header, its basmala.
  final List<Rect> textLess;

  /// The verse-end markers (edition units), a little beyond their ring.
  final List<Rect> markers;

  /// How the page's lines are cut.
  final InkLines lines;

  /// The ink of the textless lines (edition units), by the line it is drawn
  /// with: a tail of the basmala reaches past its line.
  final List<(int, Rect)> fixed;

  /// The markers' own outlines (SVG pages): one held by another line than
  /// its marker's is drawn apart from it.
  final List<Rect> markerPieces;

  /// Where [shot] draws the ink in [r] that line [line] holds.
  Rect drawnAt(PageShot shot, int line, Rect r) {
    if (lines.whole) return shot.toScreen(r);
    final band = Rect.fromLTRB(
      r.left,
      lines.tops[line],
      r.right,
      lines.bottoms[line],
    );
    final on = shot.toScreen(band);
    final k = on.height / band.height;
    return Rect.fromLTRB(
      on.left,
      on.top + (r.top - band.top) * k,
      on.right,
      on.top + (r.bottom - band.top) * k,
    );
  }

  /// The markers as [shot] draws them.
  Iterable<Rect> markersOn(PageShot shot) sync* {
    for (final m in markers) {
      for (final line in lines.linesOfMarker(m.center)) {
        yield drawnAt(shot, line, m);
      }
    }
    for (final o in markerPieces) {
      // One cut between two lines is drawn in part on each.
      yield drawnAt(shot, lines.lineOfMark(o), o.inflate(0.8));
      if (lines.whole) continue;
      for (var j = 0; j < lines.tops.length; j++) {
        if (o.bottom > lines.tops[j] && o.top < lines.bottoms[j] ||
            lines.overflow.any((v) => v.$1 == j && v.$2.overlaps(o))) {
          yield drawnAt(shot, j, o.inflate(0.8));
        }
      }
    }
  }
}

class HiddenPages {
  HiddenPages._(this.db, this.root);

  final ContentDatabase db;
  final Directory root;

  /// [packs] is a folder with the installed packs in `packs/<id>/`.
  static HiddenPages over(ContentDatabase db, Directory root) =>
      HiddenPages._(db, root);

  static HiddenPages open(Directory packs) => HiddenPages._(
    ContentDatabase(
      NativeDatabase(
        File('assets/db/content.db'),
        setup: (raw) => raw.execute('PRAGMA query_only = ON'),
      ),
    ),
    packs,
  );

  Future<void> close() => db.close();

  Future<ProviderContainer> container(
    WidgetTester tester,
    MushafEdition edition,
  ) async {
    SharedPreferences.setMockInitialValues({
      'settings.onboardingDone': true,
      'settings.language': 'ar',
    });
    final registry = (await tester.runAsync(
      () => ThemeRegistry.load(rootBundle),
    ))!;
    final flags = (await tester.runAsync(() => FeatureFlags.load(rootBundle)))!;
    final shared = await SharedPreferences.getInstance();
    final user = UserDatabase(NativeDatabase.memory());
    addTearDown(() => tester.runAsync(user.close));
    final c = ProviderContainer(
      overrides: [
        themeRegistryProvider.overrideWithValue(registry),
        featureFlagsProvider.overrideWithValue(flags),
        sharedPreferencesProvider.overrideWithValue(shared),
        contentDatabaseProvider.overrideWithValue(db),
        userDatabaseProvider.overrideWithValue(user),
        packRootProvider.overrideWithValue(root),
        editionProvider.overrideWithValue(edition),
        readingPositionProvider.overrideWith((ref) => Stream.value(null)),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }
}

Future<HiddenPageData> hiddenPageData(ProviderContainer c, int page) async {
  final edition = c.read(editionProvider);
  final verses = await c.read(pageVersesProvider(page).future);
  final boxes = await c.read(pageWordBoxesProvider(page).future);
  final units = await c.read(pageRevealUnitsProvider(page).future);
  final repo = c.read(mushafRepositoryProvider);
  // The lines and, on each, whether a verse is there.
  final PageGeometryBands g;
  final overflow = <(int, Rect)>[];
  var ink = const <Rect>[];
  final markers = <Rect>[];
  var markerPieces = const <Rect>[];
  final pieces = <Rect>[
    for (final rs in boxes.values) ...rs,
    for (final u in units.values)
      for (final piece in u.pieces) ...piece,
  ];
  if (edition == MushafEdition.shamarly) {
    final lines = await repo.shamarlyLines(page);
    final headers = await repo.shamarlyHeaders(page);
    final row = (await repo.shamarlyPage(page))!;
    final sg = shamarlyGeometry(row, lines, headers: headers);
    g = (sg.bandTops, sg.bandBottoms, sg.whole);
    for (final o in await repo.shamarlyOverflow(page)) {
      overflow.add((
        o.line,
        Rect.fromLTRB(
          o.x0.toDouble(),
          o.y0.toDouble(),
          o.x1.toDouble(),
          o.y1.toDouble(),
        ),
      ));
    }
    for (final m in await repo.shamarlyMarkers(page)) {
      markers.add(
        Rect.fromLTRB(
          m.x0.toDouble(),
          m.y0.toDouble(),
          m.x1.toDouble(),
          m.y1.toDouble(),
        ).inflate(3),
      );
    }
  } else if (edition == MushafEdition.madina1405) {
    final og = oldEditionGeometry(
      opening: page <= 2,
      cuts: await repo.lineCuts('madina1405', page),
    );
    g = (og.bandTops, og.bandBottoms, og.whole);
    final last = <(int, int), GlyphRow>{};
    for (final r in await c.read(ayahInfoDatabaseProvider)!.page(page)) {
      final k = (r.suraNumber, r.ayahNumber);
      if (r.position > (last[k]?.position ?? -1)) last[k] = r;
    }
    for (final m in last.values) {
      markers.add(
        Rect.fromLTRB(
          // Two boxes take in a word on the left: no ring is so wide.
          m.maxX - m.minX > 120 ? m.maxX - 85.0 : m.minX.toDouble(),
          m.minY.toDouble(),
          m.maxX.toDouble(),
          m.maxY.toDouble(),
        ).inflate(3),
      );
    }
  } else {
    final sg = await c.read(svgPageGeometryProvider(page).future);
    final lg = svgLineGeometry(
      const Rect.fromLTWH(0, 0, 345, 550),
      sg,
      opening: page <= 2,
    );
    g = (lg.bandTops, lg.bandBottoms, lg.whole);
    for (final (line, d) in sg.overflow) {
      overflow.add((line, parseOutline(d).getBounds()));
    }
    // As printed: the outlines of the markers' own group.
    final svg = await c.read(pageStoreProvider).svg(page);
    final group = svg.indexOf('<g id="ayah_markers"');
    final text = svg.indexOf('<g id="content"');
    ink = [for (final c in pageContourGeometry(svg).values) c.bounds];
    final outlines = pageContourGeometry(
      '${svg.substring(0, group)}<g id="content">'
      '${svg.substring(group, text)}',
    ).values.map((c) => c.bounds).toList();
    // Each marker is a ring with its ornament and number inside.
    markerPieces = outlines;
    outlines.sort((a, b) => b.longestSide.compareTo(a.longestSide));
    final rings = <Rect>[];
    for (final o in outlines) {
      final i = rings.indexWhere((r) => r.inflate(1).contains(o.center));
      i < 0 ? rings.add(o) : rings[i] = rings[i].expandToInclude(o);
    }
    markers.addAll([for (final r in rings) r.inflate(0.8)]);
  }
  final (tops, bottoms, whole) = g;
  final textLess = <Rect>[];
  if (!whole) {
    for (var j = 0; j < tops.length; j++) {
      final on = pieces.any((r) {
        final y = r.center.dy;
        return y >= tops[j] && y <= bottoms[j] ||
            r.top < (tops[j] + bottoms[j]) / 2 &&
                r.bottom > (tops[j] + bottoms[j]) / 2;
      });
      if (!on) textLess.add(Rect.fromLTRB(-5000, tops[j], 5000, bottoms[j]));
    }
  } else if (pieces.isNotEmpty) {
    // The opening pages: the header and the basmala are above the words.
    final top = pieces.map((r) => r.top).reduce(math.min);
    final bottom = pieces.map((r) => r.bottom).reduce(math.max);
    textLess
      ..add(Rect.fromLTRB(-5000, -5000, 5000, top - 1))
      ..add(Rect.fromLTRB(-5000, bottom + 1, 5000, 5000));
  }
  final lines = InkLines(
    tops: tops,
    bottoms: bottoms,
    whole: whole,
    overflow: overflow,
  );
  bool textless(double y) => textLess.any((t) => t.top <= y && y <= t.bottom);
  // A cut can run through a basmala: over the words of the line below it.
  bool atHeader(Rect b) {
    if (textless(b.center.dy)) return true;
    final j = lines.lineOf(b.center.dy);
    if (whole || j == 0 || !textless((tops[j - 1] + bottoms[j - 1]) / 2)) {
      return false;
    }
    return pieces
        .where((r) => lines.lineOf(r.center.dy) == j)
        .every((r) => b.center.dy < r.top);
  }

  return HiddenPageData(verses, boxes, units, textLess, markers, lines, [
    for (final b in ink)
      if (atHeader(b)) (lines.lineOfMark(b), b),
    if (ink.isEmpty)
      for (final (line, r) in overflow)
        if (textless((tops[line] + bottoms[line]) / 2)) (line, r),
  ], markerPieces);
}

typedef PageGeometryBands = (List<double>, List<double>, bool);

/// The page's hiding as mushaf_screen.dart builds it for [mode].
PageInteraction hiddenInteraction(
  HideMode mode,
  HiddenPageData d, {
  PageFill? fill,
  void Function(Canvas, Rect Function(Rect))? overlay,
  MemorizeSession? memo,
}) {
  memo ??= switch (mode) {
    HideMode.memorize => MemorizeSession(),
    HideMode.alternate => MemorizeSession(style: MaskStyle.alternate),
    _ => null,
  };
  final whole = memo?.wholeVersesOn(d.verses, d.boxes);
  final test = mode == HideMode.test ? RecitationTest() : null;
  final covers = test?.covers(d.verses, d.units);
  return PageInteraction(
    selection: const {},
    marks: const {},
    onTap: () {},
    onVerseLongPress: (_) {},
    onMarkerTap: (_) {},
    onHandleDrag: (_, _) {},
    fill: fill,
    hidden: switch (mode) {
      HideMode.recite => d.verses.toSet(),
      HideMode.test => covers!.hidden,
      _ => whole != null && whole.isNotEmpty ? whole : null,
    },
    revealedWords: test?.shownPieces(d.verses, d.units) ?? const {},
    coveredWords: memo?.hiddenOn(d.boxes) ?? const {},
    cueWords: memo?.cuesOn(d.boxes) ?? const {},
    wordOverlay: overlay,
  );
}

/// One picture of a page, as raw RGBA.
class PageShot {
  PageShot(this.bytes, this.width, this.height, this.toScreen);

  final ByteData bytes;
  final int width;
  final int height;

  /// A box in edition units to picture pixels.
  final Rect Function(Rect box) toScreen;
}

Widget _pageWidget(MushafEdition e, int page, PageInteraction x) => switch (e) {
  MushafEdition.madina1405 => OldMushafPage(page: page, interaction: x),
  MushafEdition.shamarly => ShamarlyMushafPage(page: page, interaction: x),
  _ => MushafPage(key: ValueKey('${e.name}/$page'), page: page, interaction: x),
};

final _places = <String, Rect Function(Rect)>{};

/// Draws [page] in [mode] at [size] (logical), with [ratio] pixels each.
Future<PageShot> shootHidden(
  WidgetTester tester,
  ProviderContainer container,
  int page,
  HideMode mode,
  HiddenPageData data, {
  required Size size,
  double ratio = 1,
  PageFill? fill = PageFill.lines,
  ThemeModeId theme = ThemeModeId.light,
  String style = 'zakhrafa',
  MemorizeSession? memo,
  int rounds = 40,
}) async {
  final edition = container.read(editionProvider);
  final look = tasmeeTheme(container, mode: theme, style: style);
  final t = look.extension<TibyanTokens>()!.colors;
  Rect Function(Rect)? toScreen;
  final boundary = GlobalKey();
  final interaction = hiddenInteraction(
    mode,
    data,
    fill: fill,
    memo: memo,
    overlay: (_, f) => toScreen = f,
  );
  final Widget body;
  if (mode == HideMode.tasmee) {
    final words = [
      for (final (i, (s, a, w)) in data.boxes.keys.indexed)
        ExpectedWord(
          index: i,
          verseId: 0,
          surah: s,
          ayah: a,
          word: w,
          page: page,
          display: '',
          matching: '',
          isLastInVerse: false,
        ),
    ];
    body = TasmeePage(
      page: page,
      words: words,
      state: TasmeePageState(statusOf: (_) => WordStatus.hidden),
    );
  } else {
    body = ColoredBox(
      color: t.bg,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: _pageWidget(edition, page, interaction),
      ),
    );
  }
  tester.view.devicePixelRatio = ratio;
  tester.view.physicalSize = size * ratio;
  addTearDown(tester.view.reset);
  final bakes = MushafPage.debugBakes;
  await tester.pumpWidget(
    tasmeeApp(container, body, theme: look, boundary: boundary),
  );
  // Until the page is loaded, baked and still.
  final picture =
      edition == MushafEdition.madina1405 || edition == MushafEdition.shamarly;
  var after = 0;
  for (var i = 0; i < rounds * 4 && after < 4; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 8)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    final ready = mode == HideMode.tasmee
        ? i > 12
        : toScreen != null && (picture || MushafPage.debugBakes >= bakes);
    // The page's ink is read on another isolate.
    after = ready && debugInkReads == 0 ? after + 1 : 0;
  }
  final object =
      boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  late int w, h;
  final bytes = (await tester.runAsync(() async {
    final image = await object.toImage(pixelRatio: ratio);
    w = image.width;
    h = image.height;
    final d = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    return d!;
  }))!;
  // A tasmee draws no overlay before its first word: its page lies as the
  // same page did in focus mode's lines layout.
  final place = '${edition.name}/$page/$size';
  if (toScreen case final f? when fill == PageFill.lines) {
    _places[place] = f;
  }
  final f = toScreen ?? _places[place];
  return PageShot(bytes, w, h, (r) {
    if (f == null) return Rect.zero;
    final s = f(r).shift(const Offset(6, 4));
    return Rect.fromLTRB(
      s.left * ratio,
      s.top * ratio,
      s.right * ratio,
      s.bottom * ratio,
    );
  });
}

/// Ink left on a page with every word hidden.
class Leftover {
  Leftover(this.pixels, this.strongest, this.box);

  /// Pixels unlike the ground, and how far the strongest is from it (0
  /// to 765: the sum over the three channels).
  final int pixels;
  final int strongest;

  /// Around the strongest pixel's surroundings (picture pixels).
  final Rect? box;
}

/// How far the faint lines of memorization mode are from the ground, as
/// [leftoverOf] counts it: two words' lines can lie on each other.
int faintOf(
  ProviderContainer c,
  ThemeModeId theme, {
  String style = 'zakhrafa',
}) {
  final t = tasmeeTheme(
    c,
    mode: theme,
    style: style,
  ).extension<TibyanTokens>()!.colors;
  final faded = t.border.withValues(alpha: .7);
  final line = Color.alphaBlend(faded, Color.alphaBlend(faded, t.bg));
  int far(double a, double b) => ((a - b).abs() * 255).ceil();
  return far(line.r, t.bg.r) + far(line.g, t.bg.g) + far(line.b, t.bg.b) + 6;
}

/// Whether every verse-end marker of [shot] is drawn.
bool markerInk(PageShot shot, HiddenPageData data) {
  int at(int x, int y) => (y * shot.width + x) * 4;
  final r0 = shot.bytes.getUint8(0),
      g0 = shot.bytes.getUint8(1),
      b0 = shot.bytes.getUint8(2);
  return data.markers.every(
    (marker) => data.lines.linesOfMarker(marker.center).any((line) {
      final m = data.drawnAt(shot, line, marker);
      var n = 0;
      for (var y = m.top.ceil(); y < m.bottom && y < shot.height; y++) {
        for (var x = m.left.ceil(); x < m.right && x < shot.width; x++) {
          if (_distance(shot, at(x, y), r0, g0, b0) > 200) n++;
        }
      }
      return n > 20;
    }),
  );
}

/// How far a pixel must be from the ground to count.
const inkThreshold = 36;

int _distance(PageShot s, int i, int r, int g, int b) =>
    (s.bytes.getUint8(i) - r).abs() +
    (s.bytes.getUint8(i + 1) - g).abs() +
    (s.bytes.getUint8(i + 2) - b).abs();

/// Measures the ink of [shot] outside the verse-end markers and the textless lines. The mode's own faint lines, up to [faint] from
/// the ground, do not count.
Leftover leftoverOf(PageShot shot, HiddenPageData data, {int faint = 0}) {
  final w = shot.width, h = shot.height;
  // The ground: the page's top left corner (its margin).
  final r0 = shot.bytes.getUint8(0),
      g0 = shot.bytes.getUint8(1),
      b0 = shot.bytes.getUint8(2);
  final skip = Uint8List(w * h);
  void fill(Rect r, int v, [bool Function(int x, int y)? test]) {
    for (
      var y = math.max(0, r.top.floor());
      y < math.min(h, r.bottom.ceil());
      y++
    ) {
      for (
        var x = math.max(0, r.left.floor());
        x < math.min(w, r.right.ceil());
        x++
      ) {
        if (test == null || test(x, y)) skip[y * w + x] = v;
      }
    }
  }

  for (final rs in data.boxes.values) {
    for (final r in rs) {
      final (a, b) = maskLine(maskBox(shot.toScreen(r)));
      fill(Rect.fromPoints(a, b).inflate(3), 1);
    }
  }
  for (final r in data.textLess) {
    fill(shot.toScreen(r), 2);
  }
  for (final (line, r) in data.fixed) {
    fill(data.drawnAt(shot, line, r.inflate(1)), 2);
  }
  for (final m in data.markersOn(shot)) {
    fill(m, 2, (x, y) {
      if (m.width < m.height * 0.6 || m.height < m.width * 0.6) return true;
      final dx = (x + .5 - m.center.dx) / (m.width / 2);
      final dy = (y + .5 - m.center.dy) / (m.height / 2);
      return dx.abs() <= 1 && dy.abs() <= 1 && dx * dx + dy * dy <= 1.2;
    });
  }
  var n = 0, best = 0, bx = 0, by = 0;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final k = skip[y * w + x];
      if (k == 2) continue;
      final d = _distance(shot, (y * w + x) * 4, r0, g0, b0);
      if (d < inkThreshold || (k == 1 && d <= faint)) continue;
      n++;
      if (d > best) {
        best = d;
        bx = x;
        by = y;
      }
    }
  }
  return Leftover(
    n,
    best,
    n == 0
        ? null
        : Rect.fromCenter(
            center: Offset(bx.toDouble(), by.toDouble()),
            width: 160,
            height: 120,
          ),
  );
}

/// The ink of the headers and basmalas (the lines that hold no verse) that
/// is in [whole] and gone from [shot], in pixels.
int headerLost(PageShot whole, PageShot shot, HiddenPageData data) {
  if (data.lines.whole) return 0;
  final r0 = shot.bytes.getUint8(0),
      g0 = shot.bytes.getUint8(1),
      b0 = shot.bytes.getUint8(2);
  var n = 0;
  for (final t in data.textLess) {
    final r = shot.toScreen(t);
    for (
      var y = math.max(0, r.top.ceil());
      y < math.min(shot.height, r.bottom.floor());
      y++
    ) {
      for (var i = y * shot.width; i < (y + 1) * shot.width; i++) {
        if (_distance(whole, i * 4, r0, g0, b0) > 330 &&
            _distance(shot, i * 4, r0, g0, b0) < 200) {
          n++;
        }
      }
    }
  }
  return n;
}

/// Of a page with some words hidden: hidden ink still there, and shown ink
/// gone, in pixels. Judged from the words' boxes alone, not from how the
/// app shares the ink: by each connected piece of the whole page's ink that
/// lies in boxes of one kind only. A piece in both kinds (letters of two
/// words that touch, a mark between two words) is not judged.
({int left, int cut, Rect? leftAt, Rect? cutAt}) partlyHidden(
  PageShot whole,
  PageShot shot,
  HiddenPageData data, {
  required Set<MemoWord> hidden,
}) {
  final w = shot.width, h = shot.height;
  // 1: a hidden word's box, 2: a shown one's, 4: a marker's.
  final on = Uint8List(w * h);
  void fill(Rect r, int v) {
    for (
      var y = math.max(0, r.top.floor());
      y < math.min(h, r.bottom.ceil());
      y++
    ) {
      for (
        var x = math.max(0, r.left.floor());
        x < math.min(w, r.right.ceil());
        x++
      ) {
        on[y * w + x] |= v;
      }
    }
  }

  for (final MapEntry(key: k, value: rs) in data.boxes.entries) {
    for (final r in rs) {
      final s = shot.toScreen(r);
      fill(s.inflate(1), hidden.contains(k) ? 1 : 2);
    }
  }
  for (final m in data.markersOn(shot)) {
    fill(m, 4);
  }
  // Verses without word boxes: shown or hidden whole, not judged here.
  final r0 = shot.bytes.getUint8(0),
      g0 = shot.bytes.getUint8(1),
      b0 = shot.bytes.getUint8(2);
  var left = 0, cut = 0;
  Rect? leftAt, cutAt;
  final seen = Uint8List(w * h);
  bool inked(PageShot p, int i) => _distance(p, i * 4, r0, g0, b0) > 330;
  for (var start = 0; start < w * h; start++) {
    if (seen[start] != 0 || !inked(whole, start)) continue;
    seen[start] = 1;
    final piece = [start];
    var inHidden = 0, inShown = 0, inMarker = 0, there = 0;
    for (var n = 0; n < piece.length; n++) {
      final i = piece[n], k = on[i];
      if (k & 4 != 0) inMarker++;
      if (k & 3 == 1) inHidden++;
      if (k & 3 == 2) inShown++;
      if (inked(shot, i)) there++;
      final x = i % w, y = i ~/ w;
      for (var v = math.max(0, y - 1); v <= math.min(h - 1, y + 1); v++) {
        for (var u = math.max(0, x - 1); u <= math.min(w - 1, x + 1); u++) {
          final j = v * w + u;
          if (seen[j] != 0 || !inked(whole, j)) continue;
          seen[j] = 1;
          piece.add(j);
        }
      }
    }
    if (inMarker > 0) continue;
    final gone = piece.length - there;
    final at = Rect.fromCenter(
      center: Offset((start % w).toDouble(), (start ~/ w).toDouble()),
      width: 200,
      height: 120,
    );
    if (inHidden >= piece.length * 0.9 && there > piece.length * 0.1) {
      left += there;
      leftAt ??= at;
    } else if (inShown >= piece.length * 0.9 && gone > piece.length * 0.1) {
      cut += gone;
      cutAt ??= at;
    }
  }
  return (left: left, cut: cut, leftAt: leftAt, cutAt: cutAt);
}
