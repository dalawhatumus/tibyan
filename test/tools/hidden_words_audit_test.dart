import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tibyan/core/settings/app_settings.dart';
import 'package:tibyan/core/theme/theme_tokens.dart';
import 'package:tibyan/features/hifz/domain/memorize_session.dart';
import 'package:tibyan/features/mushaf/data/page_pack.dart';
import 'package:tibyan/features/mushaf/presentation/widgets/mushaf_page.dart';

import '../testing/hidden_pages.dart';

/// Not a test of the suite: the audit of hidden pages. Draws every page of
/// an edition with its words hidden, in each way the app hides them, and
/// reports the ink left outside the verse-end markers.
///
/// Runs only with HIDE_AUDIT set to an edition; tools/audit_hidden_words.sh
/// sets it up (the pack, its page count, the shards) and sums up.
///
///   HIDE_AUDIT=warsh      a [MushafEdition]'s name, or a new riwaya's
///   HIDE_PACK=folder      its unpacked pack; or HIDE_PACKS, a folder with
///                         every pack as installed (`packs/<pack id>/`)
///   HIDE_PAGES=3-60       the pages
///   HIDE_MODES=memorize,recite,test,tasmee   (default); also
///                         none,alternate: every other word hidden, against
///                         the whole page: hidden ink left and shown ink
///                         gone (`cut`), where the words' boxes tell
///   HIDE_SIZE=412x860     the page's room, logical
///   HIDE_RATIO=1.5        pixels per logical pixel
///   HIDE_FILL=lines       lines | stretch | full | none (framed layout)
///   HIDE_THEME=light, HIDE_STYLE=zakhrafa
///   HIDE_OUT=folder       `<edition>.jsonl`, a line a page and mode, and a
///                         crop of each shard's worst page
///   HIDE_SAVE=1           saves every picture whole
void main() {
  final env = Platform.environment;
  final name = env['HIDE_AUDIT'];

  testWidgets(
    'hidden pages of $name',
    (tester) async {
      // An edition the app does not know yet: a riwaya's pack, drawn as
      // any other riwaya's (they differ only in their packs).
      final edition =
          MushafEdition.values.asNameMap()[name] ?? MushafEdition.warsh;
      final root = env['HIDE_PACK'] == null
          ? Directory(env['HIDE_PACKS']!)
          : _rootOf(Directory(env['HIDE_PACK']!), edition);
      final range = env['HIDE_PAGES']!.split('-');
      final modes = [
        for (final m
            in (env['HIDE_MODES'] ?? 'memorize,recite,test,tasmee').split(','))
          HideMode.values.byName(m),
      ];
      final size = (env['HIDE_SIZE'] ?? '412x860').split('x');
      final ratio = double.parse(env['HIDE_RATIO'] ?? '1.5');
      final fill = env['HIDE_FILL'] == 'none'
          ? null
          : PageFill.values.byName(env['HIDE_FILL'] ?? 'lines');
      final theme = ThemeModeId.values.byName(env['HIDE_THEME'] ?? 'light');
      final style = env['HIDE_STYLE'] ?? 'zakhrafa';
      final out = Directory(env['HIDE_OUT'] ?? 'build/hidden_audit')
        ..createSync(recursive: true);
      final log = File('${out.path}/$name.jsonl');
      final pages = HiddenPages.open(root);
      final c = await pages.container(tester, edition);
      MushafPage.clearBaked();
      final faint = faintOf(c, theme, style: style);
      final worst = <HideMode, (int, PageShot, Rect, int)>{};
      for (
        var page = int.parse(range.first);
        page <= int.parse(range.last);
        page++
      ) {
        final data = (await tester.runAsync(() => hiddenPageData(c, page)))!;
        if (data.verses.isEmpty) {
          log.writeAsStringSync(
            '${jsonEncode({'page': page, 'mode': 'no text'})}\n',
            mode: FileMode.append,
          );
          continue;
        }
        PageShot? whole;
        for (final mode in modes) {
          if (mode == HideMode.tasmee && edition != MushafEdition.madina1441) {
            continue;
          }
          final shot = await shootHidden(
            tester,
            c,
            page,
            mode,
            data,
            size: Size(double.parse(size[0]), double.parse(size[1])),
            ratio: ratio,
            fill: fill,
            theme: theme,
            style: style,
          );
          if (mode == HideMode.none) {
            whole = shot;
            if (env['HIDE_SAVE'] != '1') continue;
          }
          final Leftover left;
          int? cut, header;
          if (mode == HideMode.alternate) {
            // «memorize» every other word: against the whole page.
            final partly = partlyHidden(
              whole!,
              shot,
              data,
              hidden: MemorizeSession(style: MaskStyle.alternate)
                  .hiddenOn(data.boxes),
            );
            cut = partly.cut;
            left = Leftover(
              partly.left + partly.cut,
              0,
              partly.leftAt ?? partly.cutAt,
            );
          } else {
            left = leftoverOf(shot, data, faint: faint);
            if (whole != null) header = headerLost(whole, shot, data);
          }
          log.writeAsStringSync(
            '${jsonEncode({
              'page': page,
              'mode': mode.name,
              'pixels': left.pixels,
              if ((header ?? 0) > 0) 'header': header,
              'strongest': left.strongest,
              'cut': ?cut,
              if (!markerInk(shot, data)) 'markers': 'missing',
              if (left.box case final b?) 'at': [b.center.dx, b.center.dy],
              'size': env['HIDE_SIZE'] ?? '412x860',
              'fill': fill?.name ?? 'none',
              'theme': '$style/${theme.name}',
            })}\n',
            mode: FileMode.append,
          );
          if (left.box != null && left.pixels > (worst[mode]?.$1 ?? 0)) {
            worst[mode] = (left.pixels, shot, left.box!, page);
          }
          if (env['HIDE_SAVE'] == '1') {
            await saveShot(
              tester,
              shot,
              null,
              File('${out.path}/${name}_p${page}_${mode.name}.png'),
            );
          }
        }
      }
      for (final MapEntry(key: mode, value: (_, shot, box, page))
          in worst.entries) {
        await saveShot(
          tester,
          shot,
          box,
          File('${out.path}/crop_${name}_p${page}_${mode.name}.png'),
        );
      }
      await tester.runAsync(pages.close);
    },
    skip: name == null,
    timeout: const Timeout(Duration(hours: 2)),
  );
}

/// A pack root holding only [pack], as the installed pack of [edition].
Directory _rootOf(Directory pack, MushafEdition edition) {
  final root = Directory.systemTemp.createTempSync('hidden_audit');
  final dir = Directory('${root.path}/packs/${PagePackSpec.of(edition).id}')
    ..createSync(recursive: true);
  for (final f in pack.absolute.listSync().whereType<File>()) {
    Link('${dir.path}/${f.uri.pathSegments.last}').createSync(f.path);
  }
  final done = File('${dir.path}/.installed');
  if (!done.existsSync()) done.createSync();
  return root;
}

/// Writes [shot] (its [box] only, when given) as a PNG.
Future<void> saveShot(WidgetTester tester, PageShot shot, Rect? box, File to) =>
    tester.runAsync(() async {
      final buffer = await ui.ImmutableBuffer.fromUint8List(
        shot.bytes.buffer.asUint8List(),
      );
      final codec = await ui.ImageDescriptor.raw(
        buffer,
        width: shot.width,
        height: shot.height,
        pixelFormat: ui.PixelFormat.rgba8888,
      ).instantiateCodec();
      final image = (await codec.getNextFrame()).image;
      final all = Rect.fromLTWH(
        0,
        0,
        shot.width.toDouble(),
        shot.height.toDouble(),
      );
      final part = box == null ? all : box.intersect(all);
      final recorder = ui.PictureRecorder();
      Canvas(recorder)
          .drawImageRect(image, part, Offset.zero & part.size, Paint());
      final cut = await recorder.endRecording().toImage(
        part.width.round(),
        part.height.round(),
      );
      final png = await cut.toByteData(format: ui.ImageByteFormat.png);
      to.writeAsBytesSync(png!.buffer.asUint8List());
    });
