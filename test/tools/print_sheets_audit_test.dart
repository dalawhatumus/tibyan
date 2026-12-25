import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart' hide Ink;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tibyan/core/settings/app_settings.dart';
import 'package:tibyan/core/settings/settings_controller.dart';
import 'package:tibyan/core/theme/theme_tokens.dart' show ThemeModeId;
import 'package:tibyan/features/mushaf/data/page_ink.dart' show debugLastInk;
import 'package:tibyan/features/mushaf/presentation/widgets/mushaf_page.dart';
import 'package:tibyan/features/print/print_job.dart';
import 'package:tibyan/features/print/print_page.dart';
import 'package:tibyan/l10n/app_localizations.dart';

import '../testing/hidden_pages.dart';
import '../testing/pdf_reader.dart';
import '../testing/print_checks.dart';

/// Not a test of the suite: pages printed as the reader prints them (the A4
/// sheet, its frame and labels), turned back into pictures and held against
/// the page on screen, drawn by the app's own widget at the same scale and
/// at the same part of a pixel.
///
///   PRINT_SHEETS=warsh HIDE_PACKS=folder PRINT_PAGES=1,2,50 PRINT_OUT=out \
///     flutter test test/tools/print_sheets_audit_test.dart
///
/// Leaves `<edition>_<content>.pdf` in PRINT_OUT, to be looked at.
void main() {
  final env = Platform.environment;
  final name = env['PRINT_SHEETS'];
  testWidgets(
    'sheets of $name',
    skip: name == null,
    timeout: const Timeout(Duration(minutes: 30)),
    (tester) async {
      final edition = MushafEdition.values.byName(name!);
      final hidden = HiddenPages.open(Directory(env['HIDE_PACKS']!));
      final c = await hidden.container(tester, edition);
      await tester.runAsync(
        () =>
            (FontLoader('UthmanTahaNaskh')..addFont(
                  rootBundle.load('assets/fonts/kfgqpc/UthmanTN_v2-0.ttf'),
                ))
                .load(),
      );
      MushafPage.clearBaked();
      late WidgetRef ref;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: Consumer(
            builder: (_, r, _) {
              ref = r;
              return const SizedBox();
            },
          ),
        ),
      );
      final out = Directory(env['PRINT_OUT']!)..createSync(recursive: true);
      final pages = [
        for (final p in env['PRINT_PAGES']!.split(',')) int.parse(p),
      ];
      late File asIs;
      for (final content in PrintContent.values) {
        final file = File('${out.path}/${name}_${content.name}.pdf');
        if (content == PrintContent.asIs) asIs = file;
        await tester.runAsync(
          () => makePrintFile(
            ref,
            file,
            pages: pages,
            options: PrintOptions(content: content, original: false),
            style: c.read(themeRegistryProvider).styles.first,
            l: lookupAppLocalizations(const Locale('ar')),
          ),
        );
      }

      final faults = <String>[];
      final sheets = readPdf(asIs);
      for (final (i, page) in pages.indexed) {
        final data = (await tester.runAsync(() => hiddenPageData(c, page)))!;
        if (data.verses.isEmpty) continue;
        // As large as the page's own shape: scaled whole, not line by line.
        final size = edition.isSvg
            ? const Size(1100, 1740)
            : const Size(1040, 1700);
        Future<PageShot> shot(Offset shift) => shootHidden(
          tester,
          c,
          page,
          HideMode.none,
          data,
          size: size,
          fill: null,
          theme: ThemeModeId.light,
          shift: shift,
        );
        // Has the page's ink read, for where it is.
        debugLastInk = null;
        await shootHidden(
          tester,
          c,
          page,
          HideMode.recite,
          data,
          size: const Size(412, 860),
        );
        var on = await shot(Offset.zero);
        // Where an edition unit is on the sheet, from the file itself.
        final m = RegExp(r'q ([\d.]+) 0 0 -([\d.]+) ([\d.]+) ([\d.]+) cm /P0 ')
            .firstMatch(sheets[i].content)!;
        final [kx, ky, ox, oy] = [
          for (var g = 1; g <= 4; g++) double.parse(m[g]!),
        ];
        const unit = Rect.fromLTWH(0, 0, 100, 100);
        final scale = on.toScreen(unit).width / 100;
        final down = on.toScreen(unit).height / 100;
        if ((scale - down).abs() > 0.002 || kx != ky) {
          faults.add('page $page: scaled $scale by $down on screen');
          continue;
        }
        final px = scale / kx;
        double part(double v) => v - v.floorToDouble();
        final at = Offset(ox * px, (sheets[i].height - oy) * px);
        final zero = on.toScreen(unit).topLeft;
        on = await shot(
          Offset(part(at.dx) - part(zero.dx), part(at.dy) - part(zero.dy)),
        );
        final placed = on.toScreen(unit).topLeft;
        final printed = (await tester.runAsync(() async {
          final base = '${out.path}/tmp_$name';
          final run = await Process.run('nice', [
            '-n',
            '15',
            // Page images by Ghostscript: poppler moves some of a picture.
            if (edition.isSvg) ...[
              ...['pdftoppm', '-gray', '-r', '${px * 72}'],
              ...['-f', '${i + 1}', '-l', '${i + 1}', '-singlefile'],
              ...[asIs.path, base],
            ] else ...[
              ...['gs', '-q', '-dNOPAUSE', '-dBATCH', '-dSAFER'],
              ...['-sDEVICE=pgmraw', '-r${px * 72}', '-dGraphicsAlphaBits=4'],
              ...['-dFirstPage=${i + 1}', '-dLastPage=${i + 1}'],
              ...['-dInterpolateControl=-1', '-o', '$base.pgm', asIs.path],
            ],
          ]);
          if (run.exitCode != 0) throw StateError('${run.stderr}');
          final file = File('$base.pgm');
          final ink = Ink.ofPgm(file.readAsBytesSync());
          file.deleteSync();
          return ink;
        }))!;
        // The part both have: the page's own ink.
        final dx = (at.dx - placed.dx).round(),
            dy = (at.dy - placed.dy).round();
        final screen = Ink.ofRgba(on.bytes, on.width);
        final full = screen.at.reduce(math.max);
        final a = Uint8List(on.width * on.height);
        final b = Uint8List(on.width * on.height);
        final inside = _block(data);
        final clip = on.toScreen(inside).inflate(2);
        for (var y = clip.top.floor(); y < clip.bottom; y++) {
          for (var x = clip.left.floor(); x < clip.right; x++) {
            if (x < 0 || y < 0 || x >= on.width || y >= on.height) continue;
            final to = y * on.width + x;
            a[to] = screen.at[to] * 255 ~/ full;
            final sx = x + dx, sy = y + dy;
            if (sx >= 0 &&
                sy >= 0 &&
                sx < printed.width &&
                sy < printed.height) {
              b[to] = printed.at[sy * printed.width + sx];
            }
          }
        }
        final wrong = checkSame(
          Ink(a, on.width),
          Ink(b, on.width),
          'page $page, print against the screen',
        );
        faults.addAll(wrong);
        // ignore: avoid_print
        print(
          'SHEET $name $page: ${wrong.isEmpty ? 'same' : wrong.single} '
          '(${scale.toStringAsFixed(3)} px a unit)',
        );
      }
      await tester.runAsync(hidden.close);
      expect(faults, isEmpty);
    },
  );
}

/// Where the page's ink is, in its units: the words, and all above and below
/// them as wide, short of the sheet's own frame.
Rect _block(HiddenPageData data) {
  Rect? all;
  for (final p in debugLastInk!.parts) {
    if (p.bounds.right < -20) continue;
    all = all?.expandToInclude(p.bounds) ?? p.bounds;
  }
  for (final m in data.markers) {
    all = all!.expandToInclude(m);
  }
  return all!;
}
