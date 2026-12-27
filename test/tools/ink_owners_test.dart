import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tibyan/features/mushaf/data/page_ink.dart';
import 'package:tibyan/features/mushaf/data/page_pack.dart';

import '../testing/hidden_pages.dart';

/// The word each piece of ink of an edition goes with, as the app works it
/// out in the end, held to the owners looked at and approved: whatever
/// becomes of the word boxes, no mark may change its word. Needs the pack;
/// skipped without one.
///
///   HIDE_PACKS=root flutter test test/tools/ink_owners_test.dart
///
/// The approved owners are kept as a sum a page in
/// test/testing/ink_owners, a file an edition.
///
///   HIDE_AUDIT=edition    the edition (madina1441 when not given)
///   HIDE_PACK=folder      its pack, when not the one of that name in root
///   HIDE_PAGES=1-100      these pages only
///   INK_OWNERS=file       writes the owners in full as well, a line for each
///                         piece: page, piece (its place among the page's
///                         outlines), surah:ayah:word (`fixed` a header's or
///                         a frame's, `marker` a verse's end), and its box in
///                         the artwork's units
///   INK_FREEZE=1          approves the owners as they are now
void main() {
  final env = Platform.environment;
  final root = env['HIDE_PACKS'];
  final name = env['HIDE_AUDIT'] ?? 'madina1441';
  final sums = File('test/testing/ink_owners/$name.txt');
  testWidgets(
    'every mark of $name keeps its word',
    (tester) async {
      final edition = editionNamed(name);
      final freeze = env['INK_FREEZE'] == '1';
      final kept = <int, String>{
        if (sums.existsSync())
          for (final l in sums.readAsLinesSync())
            if (l.split(' ') case [final p, final sum]) int.parse(p): sum,
      };
      final pages = HiddenPages.open(
        packRootOf(
          Directory(
            env['HIDE_PACK'] ?? '$root/packs/${PagePackSpec.of(edition).id}',
          ),
          edition,
        ),
      );
      final c = await pages.container(tester, edition);
      final range =
          env['HIDE_PAGES']?.split('-').map(int.parse).toList() ??
          [1, kept.isEmpty ? 604 : kept.keys.last];
      final wrong = <int>[];
      for (var page = range.first; page <= range.last; page++) {
        final data = (await tester.runAsync(() => hiddenPageData(c, page)))!;
        if (data.verses.isEmpty) continue;
        debugLastInk = null;
        await shootHidden(
          tester,
          c,
          page,
          HideMode.memorize,
          data,
          size: const Size(206, 430),
        );
        final ink = debugLastInk!, text = StringBuffer();
        for (final (i, p) in ink.parts.indexed) {
          final b = p.bounds;
          final owner = switch (p.unit) {
            InkPart.fixed => 'fixed',
            InkPart.marker => 'marker',
            final u =>
              '${ink.units[u].surah}:${ink.units[u].ayah}:${ink.units[u].word}',
          };
          text.writeln(
            '$page $i $owner ${[b.left, b.top, b.right, b.bottom].map((x) => x.toStringAsFixed(2)).join(' ')}',
          );
        }
        final sum = '${sha256.convert(utf8.encode('$text'))}'.substring(0, 16);
        if (env['INK_OWNERS'] case final f?) {
          File(f).writeAsStringSync('$text', mode: FileMode.append);
        }
        if (freeze) {
          kept[page] = sum;
        } else if (kept[page] != sum) {
          wrong.add(page);
        }
      }
      await tester.runAsync(pages.close);
      if (freeze) {
        sums.parent.createSync(recursive: true);
        sums.writeAsStringSync(
          [for (final p in kept.keys.toList()..sort()) '$p ${kept[p]}\n']
              .join(),
        );
      }
      expect(wrong, isEmpty, reason: 'pages with a mark of another word');
    },
    skip: root == null,
    timeout: const Timeout(Duration(hours: 2)),
  );
}
