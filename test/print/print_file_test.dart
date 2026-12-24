import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tibyan/core/settings/app_settings.dart';
import 'package:tibyan/core/settings/settings_controller.dart';
import 'package:tibyan/core/theme/theme_tokens.dart';
import 'package:tibyan/features/mushaf/mushaf_providers.dart';
import 'package:tibyan/features/print/pdf_file.dart';
import 'package:tibyan/features/print/print_job.dart';
import 'package:tibyan/features/print/print_page.dart';
import 'package:tibyan/l10n/app_localizations.dart';

import '../testing/hidden_pages.dart';
import '../testing/pdf_reader.dart';

PageArt _mark(String what) => PageArt(
  const Rect.fromLTRB(0, 0, 345, 550),
  deflate(ascii.encode('% $what\n')),
);

void main() {
  late HiddenPages pages;
  late Directory dir;
  setUpAll(() => pages = HiddenPages.open(Directory('assets')));
  tearDownAll(() => pages.close());
  setUp(() => dir = Directory.systemTemp.createTempSync('print_test'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<(bool, File)> make(
    WidgetTester tester,
    PrintOptions options, {
    List<int> of = const [7, 8, 9],
    Future<PrintedPage> Function(int page)? page,
    bool Function()? cancelled,
    ValueChanged<int>? onPage,
  }) async {
    final c = await pages.container(tester, MushafEdition.madina1441);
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
    final file = File('${dir.path}/a.pdf');
    final TibyanStyle style = c.read(themeRegistryProvider).styles.first;
    final done = await tester.runAsync(
      () => makePrintFile(
        ref,
        file,
        pages: of,
        options: options,
        style: style,
        l: lookupAppLocalizations(const Locale('ar')),
        cancelled: cancelled,
        onPage: onPage,
        make:
            page ??
            (n) async => (
              original: _mark('$n whole'),
              hidden: options.content == PrintContent.asIs
                  ? null
                  : _mark('$n hidden'),
            ),
      ),
    );
    return (done!, file);
  }

  List<String> drawn(File file) => [
    for (final p in readPdf(file))
      [
        for (final n in ['P0', 'P1'])
          if (p.drawings[n] case final d?) d.substring(2).trim(),
      ].join(' + '),
  ];

  testWidgets('each page once, in order, on A4', (tester) async {
    final seen = <int>[];
    final (done, file) = await make(
      tester,
      const PrintOptions(),
      onPage: seen.add,
    );
    expect(done, isTrue);
    expect(drawn(file), ['7 whole', '8 whole', '9 whole']);
    expect(seen, [1, 2, 3]);
    final p = readPdf(file).first;
    expect((p.width, p.height), (595.28, 841.89));
  });

  testWidgets('with lines: the page as it is follows each', (tester) async {
    final (_, file) = await make(
      tester,
      const PrintOptions(content: PrintContent.lines, paper: PrintPaper.a5),
    );
    expect(drawn(file), [
      for (final n in [7, 8, 9]) ...['$n hidden', '$n whole'],
    ]);
    expect(readPdf(file).first.width, 419.53);
  });

  testWidgets('two to a sheet: the first on the right, the last sheet with '
      'what is left', (tester) async {
    final (_, file) = await make(
      tester,
      const PrintOptions(paper: PrintPaper.a4Two),
    );
    expect(drawn(file), ['7 whole + 8 whole', '9 whole']);
    final sheet = readPdf(file).first;
    double x(String name) => double.parse(
      RegExp(
        '0 0 -[\\d.]+ ([\\d.]+) [\\d.]+ cm /$name ',
      ).firstMatch(sheet.content)![1]!,
    );
    expect(x('P0'), greaterThan(sheet.width / 2));
    expect(x('P1'), lessThan(sheet.width / 2));
    expect(const PrintOptions(paper: PrintPaper.a4Two).sheets(3), 2);
  });

  testWidgets('cancelled: nothing is left behind', (tester) async {
    var asked = 0;
    final (done, file) = await make(
      tester,
      const PrintOptions(),
      cancelled: () => ++asked > 2,
    );
    expect(done, isFalse);
    expect(file.existsSync(), isFalse);
  });

  testWidgets('a page that cannot be read: no half file', (tester) async {
    Object? error;
    try {
      await make(
        tester,
        const PrintOptions(),
        page: (n) async => n == 8
            ? throw const FileSystemException('gone')
            : (original: _mark('$n'), hidden: null),
      );
    } on Object catch (e) {
      error = e;
    }
    // Inside runAsync the binding keeps the error for the test.
    error ??= tester.takeException();
    expect(error, isA<FileSystemException>());
    expect(File('${dir.path}/a.pdf').existsSync(), isFalse);
  });

  test('numbers as PDF takes them', () {
    expect(pdfNumber(1.5), '1.5');
    expect(pdfNumber(2), '2');
    expect(pdfNumber(-0.001), '0');
    expect(pdfNumber(12.3456, 3), '12.346');
    expect(pdfNumber(1e-7, 5), '0');
  });
}
