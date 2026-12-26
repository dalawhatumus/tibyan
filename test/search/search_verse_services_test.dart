import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:tibyan/core/db/content_database.dart';
import 'package:tibyan/core/settings/app_settings.dart';
import 'package:tibyan/core/ui/look_kit.dart';
import 'package:tibyan/features/audio/recitation.dart';
import 'package:tibyan/features/mushaf/data/riwaya_data.dart';
import 'package:tibyan/features/mushaf/mushaf_providers.dart';
import 'package:tibyan/features/mushaf/presentation/widgets/verse_services.dart';
import 'package:tibyan/features/search/search_engine.dart';
import 'package:tibyan/features/search/search_screen.dart';
import 'package:tibyan/features/tafsir/tafsir_screen.dart';
import 'package:tibyan/l10n/app_localizations.dart';

import '../tasmee/tasmee_test_env.dart';

class _RecordingRecitation extends RecitationController {
  (int, int?)? played;

  @override
  RecitationState build() => const RecitationState();

  @override
  Future<void> play(
    int surah, {
    int? from,
    int? to,
    int? rangeFrom,
    int? repeat,
    int? verseRepeat,
    Duration? silence,
    bool start = true,
    bool nearSpeech = false,
    int? word,
    ReciterRow? reciter,
  }) async {
    played = (surah, from);
  }
}

void main() {
  late TasmeeTestData data;
  setUpAll(() => data = TasmeeTestData.open());
  tearDownAll(() => data.close());

  final field = find.byType(TextField);
  final panel = find.byType(VerseServicesPanel);
  const readerKey = ValueKey('test-reader-route');
  final first = find.byKey(const ValueKey('search-result-1:4'));

  Future<GoRouter> open(
    WidgetTester tester, {
    bool warsh = false,
    double scale = 1,
    bool many = false,
  }) async {
    tester.view
      ..physicalSize = const Size(360, 800)
      ..devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final audio = _RecordingRecitation();
    final container = await tasmeeContainer(
      tester,
      data,
      overrides: [
        searchVersesProvider.overrideWith(
          (ref) async => [
            SearchVerse(1, 4, 'هدف', juz: 1),
            if (many)
              for (var ayah = 1; ayah <= 35; ayah++)
                SearchVerse(2, ayah, 'هدف', juz: 1),
          ],
        ),
        recitationProvider.overrideWith(() => audio),
        if (warsh) ...[
          editionProvider.overrideWith((ref) => MushafEdition.warsh),
          riwayaDataProvider.overrideWith(
            (ref) async => RiwayaData(
              id: 'warsh',
              nameAr: 'ورش',
              nameEn: 'Warsh',
              pageCount: 1,
              firstLine: 0,
              pitch: 1,
              openingInk: [],
              openingBody: [],
              fontFile: '',
              surahCounts: [7],
              surahStartPages: [1],
              verses: const [
                RiwayaVerse(
                  surah: 1,
                  ayah: 3,
                  page: 1,
                  juz: 1,
                  hafsFrom: 3,
                  hafsTo: 4,
                  text: '',
                ),
              ],
              polygonsByPage: {},
              linesByPage: {},
            ),
          ),
        ],
      ],
    );
    final router = GoRouter(
      initialLocation: '/search',
      routes: [
        GoRoute(
          path: '/search',
          builder: (_, _) => const LookTheme(child: SearchScreen()),
        ),
        GoRoute(
          path: '/mushaf',
          builder: (_, _) => const Scaffold(key: readerKey),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          routerConfig: router,
          locale: const Locale('ar'),
          theme: tasmeeTheme(container),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      ),
    );
    await settle(tester);
    await tester.enterText(field, 'هدف');
    await tester.pump(const Duration(milliseconds: 350));
    await settle(tester);
    return router;
  }

  testWidgets('long press opens the verse and preserves the scrolled results', (
    tester,
  ) async {
    final router = await open(tester, many: true);
    final scope = find.byKey(const ValueKey('search-scope'));
    await tester.tap(scope);
    await settle(tester);
    await tester.tap(find.widgetWithText(ChoiceChip, '١'));
    await settle(tester);
    final scopeLabel = tester.widget<IconButton>(scope).tooltip;
    final list = find.byType(ListView).first;
    final scroll = find
        .descendant(of: list, matching: find.byType(Scrollable))
        .first;
    await tester.drag(list, const Offset(0, -360));
    await settle(tester);
    final position = tester.state<ScrollableState>(scroll).position;
    final pixels = position.pixels;
    expect(pixels, greaterThan(0));
    final result = find
        .byWidgetPredicate((widget) {
          final key = widget.key;
          return key is ValueKey<String> &&
              key.value.startsWith('search-result-2:');
        })
        .hitTestable()
        .first;
    final label = (tester.widget(result).key! as ValueKey<String>).value;
    final ayah = int.parse(label.split(':').last);
    await tester.longPress(result);
    await settle(tester);
    expect(tester.widget<VerseServicesPanel>(panel).verses, [
      (surah: 2, ayah: ayah),
    ]);
    router.pop();
    await settle(tester);
    expect(panel, findsNothing);
    expect(position.pixels, pixels);
    expect(tester.widget<IconButton>(scope).tooltip, scopeLabel);
    expect(tester.widget<TextField>(field).controller!.text, 'هدف');
  });

  testWidgets(
    'tap opens the reader and each reader service returns to search',
    (tester) async {
      final router = await open(tester);
      Map<String, String> params() =>
          GoRouterState.of(tester.element(find.byKey(readerKey)))
              .uri
              .queryParameters;
      await tester.tap(first);
      await settle(tester);
      expect(params(), containsPair('a', '4'));
      final page = params()['page'];
      expect(page, isNotNull);
      router.pop();
      await settle(tester);

      for (final action in ['wordStudy', 'multiSelect', 'memorize']) {
        await tester.longPress(first);
        await settle(tester);
        final services = tester.widget<VerseServicesPanel>(panel);
        switch (action) {
          case 'wordStudy':
            services.onWordStudy!();
          case 'multiSelect':
            services.onMultiSelect();
          case 'memorize':
            services.onMemorize!();
        }
        await settle(tester);
        expect(params(), containsPair('page', page));
        expect(params(), containsPair('a', '4'));
        if (action == 'memorize') {
          expect(params(), containsPair('memorize', '1'));
          expect(params(), containsPair('from', '1:4'));
          expect(params(), containsPair('to', '1:4'));
        } else {
          expect(params(), containsPair('verseAction', action));
        }
        router.pop();
        await settle(tester);
        expect(first, findsOneWidget);
        expect(tester.widget<TextField>(field).controller!.text, 'هدف');
      }
    },
  );

  testWidgets('right click opens the same panel at 200% on width 360', (
    tester,
  ) async {
    await open(tester, scale: 2);
    final mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await mouse.down(tester.getCenter(first));
    await mouse.up();
    await settle(tester);
    expect(tester.widget<VerseServicesPanel>(panel).verses, [
      (surah: 1, ayah: 4),
    ]);
    expect(
      tester.getSize(panel).height,
      lessThanOrEqualTo(800 * VerseServicesPanel.maxHeightShare),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Warsh listens with its number and opens tafsir with the exact Hafs result',
    (tester) async {
      await open(tester, warsh: true);
      await tester.longPress(first);
      await settle(tester);
      final services = tester.widget<VerseServicesPanel>(panel);
      expect(services.verses, [(surah: 1, ayah: 3)]);
      expect(services.onCopy, isNull);
      expect(services.onShareText, isNull);
      final audio = ProviderScope.containerOf(
        tester.element(first),
      ).read(recitationProvider.notifier) as _RecordingRecitation;
      services.onListen();
      await settle(tester);
      expect(audio.played, (1, 3));
      await tester.longPress(first);
      await settle(tester);
      tester.widget<VerseServicesPanel>(panel).onTafsir();
      await settle(tester);
      final tafsir = tester.widget<TafsirScreen>(find.byType(TafsirScreen));
      expect(tafsir.ayah, 4);
      expect(tafsir.riwayaAyah, 3);
    },
  );
}
