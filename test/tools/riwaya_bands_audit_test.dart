import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tibyan/features/mushaf/data/compiled_svg.dart';
import 'package:tibyan/features/mushaf/presentation/widgets/mushaf_page.dart';

/// Not a test: draws every page of an installed riwaya pack in its 15 line
/// bands ([pageLineClips]) at their printed places, and compares each pixel
/// with the page drawn whole. Pages of `$BANDS_SHEET` (a comma list) are also
/// written to `$BANDS_OUT/NNN.png` with the lines spread by 14 units.
/// Runs only with `BANDS_PACK=<pack folder>` (and `BANDS_PAGES=from-to`).
void main() {
  final env = Platform.environment;
  final pack = env['BANDS_PACK'];
  testWidgets(
    'riwaya bands audit',
    (tester) async {
      const scale = 2.0;
      String read(String name) => utf8.decode(
        XZDecoder().decodeBytes(File('$pack/$name').readAsBytesSync()),
      );
      final data = jsonDecode(read('riwaya.json.xz')) as Map<String, dynamic>;
      final grid = (data['grid'] as List).cast<num>();
      final range = (env['BANDS_PAGES'] ?? '3-604').split('-').map(int.parse);
      final sheet = {
        for (final s in (env['BANDS_SHEET'] ?? '').split(','))
          if (s.isNotEmpty) int.parse(s),
      };
      var pages = 0, differ = 0, worst = 0;
      final list = <String>[];
      await tester.runAsync(() async {
        for (var page = range.first; page <= range.last; page++) {
          if (env['BANDS_ONLY_SHEET'] == '1' && !sheet.contains(page)) continue;
          final name = '$page'.padLeft(3, '0');
          final svg = read('$name.svg.xz');
          final info = await compiledSvgPicture(svg, name: name);
          final vb = RegExp('viewBox="([^"]+)"')
              .firstMatch(svg)![1]!
              .trim()
              .split(RegExp(r'[\s,]+'))
              .map(double.parse)
              .toList();
          final box = Rect.fromLTWH(vb[0], vb[1], vb[2], vb[3]);
          final overflow = <int, List<Path>>{};
          for (final o in (data['overflow']['$page'] ?? const []) as List) {
            (overflow[o[0] as int] ??= []).add(parseOutline(o[1] as String));
          }
          final clips = pageLineClips(
            box,
            [
              for (final c in data['cuts']['$page'] as List)
                (c as num).toDouble(),
            ],
            overflow,
            firstLine: grid[0].toDouble(),
            pitch: grid[1].toDouble(),
          );
          Future<ui.Image> draw({required bool bands, double spread = 0}) {
            final w = (box.width * scale).round();
            final h = ((box.height + 14 * spread) * scale).round();
            final rec = ui.PictureRecorder();
            final c = Canvas(rec)..drawColor(Colors.white, BlendMode.src);
            if (!bands) {
              c
                ..scale(scale)
                ..drawPicture(info.picture);
            } else {
              for (var j = 0; j < 15; j++) {
                c
                  ..save()
                  ..scale(scale)
                  ..translate(-box.left, -box.top + j * spread)
                  ..clipPath(clips[j])
                  ..translate(box.left, box.top)
                  ..drawPicture(info.picture)
                  ..restore();
              }
            }
            return rec.endRecording().toImage(w, h);
          }

          Future<Uint8List> bytes(ui.Image i) async =>
              (await i.toByteData())!.buffer.asUint8List();
          final a = await bytes(await draw(bands: false));
          final b = await bytes(await draw(bands: true));
          var n = 0, most = 0;
          for (var i = 0; i < a.length; i++) {
            final d = (a[i] - b[i]).abs();
            if (d > 8) n++;
            if (d > most) most = d;
          }
          pages++;
          if (n > 0) {
            differ++;
            list.add('$page:$n/$most');
          }
          if (most > worst) worst = most;
          if (sheet.contains(page)) {
            final img = await draw(bands: true, spread: 14);
            final png = await img.toByteData(format: ui.ImageByteFormat.png);
            File('${env['BANDS_OUT']}/$name.png')
              ..parent.createSync(recursive: true)
              ..writeAsBytesSync(png!.buffer.asUint8List());
          }
          info.picture.dispose();
        }
      });
      debugPrint(
        'BANDS $pack: $pages pages, $differ differ from the whole page '
        '(most by $worst of 255) ${list.take(12).join(' ')}',
        wrapWidth: 4000,
      );
    },
    skip: pack == null,
    timeout: const Timeout(Duration(minutes: 40)),
  );
}
