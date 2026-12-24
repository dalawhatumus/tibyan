import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tibyan/core/backup/backup.dart';
import 'package:tibyan/core/db/content_database.dart';
import 'package:tibyan/core/db/user_database.dart';
import 'package:tibyan/core/settings/app_settings.dart';
import 'package:tibyan/core/settings/settings_controller.dart';
import 'package:tibyan/core/sync/cloud/cloud_store.dart';
import 'package:tibyan/core/sync/cloud/cloud_sync_engine.dart';
import 'package:tibyan/core/sync/cloud/sync_records.dart';
import 'package:tibyan/core/theme/theme_registry.dart';
import 'package:tibyan/features/khatma/data/khatmah_book.dart';
import 'package:tibyan/features/khatma/data/khatmah_store.dart';
import 'package:tibyan/features/khatma/data/quran_index_loader.dart';
import 'package:tibyan/features/khatma/domain/day.dart';
import 'package:tibyan/features/khatma/domain/interval_set.dart';
import 'package:tibyan/features/khatma/domain/khatmah.dart';
import 'package:tibyan/features/khatma/domain/planner.dart';
import 'package:tibyan/features/khatma/domain/quran_index.dart';
import 'package:tibyan/features/khatma/khatma_providers.dart';
import 'package:tibyan/features/khatma/services/home_widget_sync.dart';
import 'package:tibyan/features/khatma/services/reminder_scheduler.dart';
import 'package:tibyan/features/mushaf/data/riwaya_data.dart';
import 'package:tibyan/features/mushaf/mushaf_providers.dart';

import 'support.dart';

/// Several khatmas at once: each keeps its own name, plan, mushaf, place
/// and progress; one is the primary one and what reads «the khatma»
/// follows it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late QuranIndex index;
  late ThemeRegistry registry;
  setUpAll(() async {
    index = await realIndex();
    registry = await ThemeRegistry.load(rootBundle);
  });

  group('the app\'s own service', () {
    late UserDatabase db;
    late ContentDatabase content;
    late ProviderContainer c;
    late KhatmaService service;
    late KhatmahStore store;
    late NoHomeWidget widget;
    late NoReminders reminders;

    setUp(() async {
      SharedPreferences.setMockInitialValues({
        'settings.edition': MushafEdition.madina1441.name,
      });
      final prefs = await SharedPreferences.getInstance();
      db = UserDatabase(NativeDatabase.memory());
      content = ContentDatabase(
        NativeDatabase(
          File('assets/db/content.db'),
          setup: (raw) => raw.execute('PRAGMA query_only = ON'),
        ),
      );
      widget = NoHomeWidget();
      reminders = NoReminders();
      c = ProviderContainer(
        overrides: [
          userDatabaseProvider.overrideWithValue(db),
          contentDatabaseProvider.overrideWithValue(content),
          themeRegistryProvider.overrideWithValue(registry),
          sharedPreferencesProvider.overrideWithValue(prefs),
          quranIndexProvider.overrideWith((ref) async => index),
          homeWidgetSyncProvider.overrideWithValue(widget),
          reminderSchedulerProvider.overrideWithValue(reminders),
          installedEditionsProvider.overrideWithValue(const {
            MushafEdition.madina1441,
            MushafEdition.madina1405,
            MushafEdition.shamarly,
          }),
        ],
      );
      service = c.read(khatmaServiceProvider);
      store = c.read(khatmahStoreProvider);
    });
    tearDown(() async {
      c.dispose();
      await db.close();
      await content.close();
    });

    Future<Khatmah> make(
      String title, {
      bool primary = false,
      MushafEdition edition = MushafEdition.madina1441,
      bool own = true,
      int? reminder,
      CountingMode counting = CountingMode.manual,
    }) {
      final today = Day.logical(DateTime.now(), 3);
      return service.createPlan(
        Khatmah(
          uuid: '',
          title: title,
          startDate: today,
          targetDate: today.add(29),
          isPrimary: primary,
          counting: counting,
          edition: edition.name,
          editionOwn: own,
          reminderTime: reminder,
        ),
      );
    }

    Future<Map<String, KhatmaStatus>> all() async => {
      for (final s in await service.openStatuses()) s.khatmah.title: s,
    };

    test('each has its own mushaf and place; reading one leaves the other '
        'where it was', () async {
      final a = await make('أ', primary: true);
      final b = await make('ب', edition: MushafEdition.shamarly);
      await service.markRead(b.uuid, index.shamarly.versesReadOn([2, 3]));
      final s = await all();
      expect(s['أ']!.edition, MushafEdition.madina1441);
      expect(s['أ']!.done, 0);
      expect(s['ب']!.edition, MushafEdition.shamarly);
      expect(s['ب']!.read, {2, 3});
      expect(s['ب']!.nextPage, 4);
      expect(s['ب']!.total, index.shamarly.textPages.length);
      expect((await store.byUuid(a.uuid))!.isPrimary, isTrue);
    });

    test('finishing one, then deleting another, leaves the rest', () async {
      final a = await make('أ', primary: true);
      final b = await make('ب');
      final d = await make('ج');
      await service.markRead(d.uuid, index.madina1441.versesReadOn([1, 2]));
      await service.markRead(a.uuid, IntervalSet.range(1, 6236));
      expect((await store.byUuid(a.uuid))!.status, KhatmahStatus.completed);
      expect((await all()).keys, unorderedEquals(['ب', 'ج']));
      // One of those left is the primary one.
      expect((await service.openStatuses()).first.khatmah.isPrimary, isTrue);
      await service.delete(b.uuid);
      final s = await all();
      expect(s.keys, ['ج']);
      expect(s['ج']!.done, 2);
      expect(s['ج']!.khatmah.isPrimary, isTrue);
    });

    test('the widget and «continue» follow the primary one', () async {
      await make('أ', primary: true);
      final b = await make('ب', edition: MushafEdition.shamarly);
      expect(widget.last!.title, 'أ');
      expect(widget.last!.edition, 'madina1441');
      await service.setPrimary(b.uuid);
      expect(widget.last!.title, 'ب');
      expect(widget.last!.edition, 'shamarly');
      expect((await store.khatmahs()).where((k) => k.isPrimary), hasLength(1));
      // The reader's own edition is not turned by a switch…
      expect(c.read(editionProvider), MushafEdition.madina1441);
      // …the widget's page of it opens in its own mushaf.
      final uri = Uri.parse(
        await service.routeFor(
          Uri.parse('tibyan://khatma?page=2&edition=shamarly'),
        ),
      );
      expect(uri.queryParameters['page'], '2');
      expect(c.read(editionProvider), MushafEdition.shamarly);
    });

    test('continuing a khatma makes it the primary one and turns the '
        'reader to its mushaf', () async {
      final a = await make('أ', primary: true, counting: CountingMode.auto);
      final b = await make(
        'ب',
        edition: MushafEdition.shamarly,
        counting: CountingMode.ask,
      );
      await service.markRead(b.uuid, index.shamarly.versesReadOn([2, 3]));
      final uri = Uri.parse(
        await service.routeFor(
          Uri.parse('tibyan://khatmah/${b.uuid}/continue'),
        ),
      );
      expect(uri.path, '/mushaf');
      expect(uri.queryParameters['page'], '4');
      expect(c.read(editionProvider), MushafEdition.shamarly);
      final now = {for (final k in await store.khatmahs()) k.uuid: k};
      expect(now[b.uuid]!.isPrimary, isTrue);
      expect(now[b.uuid]!.counting, CountingMode.auto);
      expect(now[a.uuid]!.isPrimary, isFalse);
      expect(now[a.uuid]!.counting, CountingMode.ask);
      await pumpEventQueue();
      await service.refresh();
    });

    test('each khatma reminds for itself', () async {
      final at = DateTime.now().add(const Duration(hours: 1));
      final minutes = at.hour * 60 + at.minute;
      final a = await make('أ', primary: true, reminder: minutes);
      final b = await make('ب', reminder: minutes);
      expect(
        {
          for (final n in reminders.replaced.last)
            Uri.parse(n.payload).pathSegments[0],
        },
        {a.uuid, b.uuid},
      );
      await service.delete(a.uuid);
      expect(
        {
          for (final n in reminders.replaced.last)
            Uri.parse(n.payload).pathSegments[0],
        },
        {b.uuid},
      );
    });

    test('a khatma whose mushaf is not on the device shows in the one '
        'open; one that follows it always does', () async {
      await make('أ', primary: true, edition: MushafEdition.warsh);
      await make('ب', edition: MushafEdition.shamarly, own: false);
      final s = await all();
      expect(s['أ']!.edition, MushafEdition.madina1441);
      expect(s['ب']!.edition, MushafEdition.madina1441);
      // The choice itself is kept.
      expect(s['أ']!.khatmah.edition, 'warsh');
      expect(s['أ']!.khatmah.editionOwn, isTrue);
    });

    test('the reader\'s own marks follow the mushaf open', () async {
      await make('أ', primary: true, edition: MushafEdition.shamarly);
      expect(
        (await c.read(khatmaStatusProvider.future))!.edition,
        MushafEdition.shamarly,
      );
      expect(
        (await c.read(readerKhatmaStatusProvider.future))!.edition,
        MushafEdition.madina1441,
      );
      expect(await c.read(openKhatmaCountProvider.future), 1);
    });
  });

  test('two primary khatmas after a sync: one steps down and asks', () async {
    final db = UserDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = KhatmahStore(db);
    final book = KhatmahBook(store: store, index: index);
    for (final (i, uuid) in ['old', 'new'].indexed) {
      await store.insert(
        Khatmah(
          uuid: uuid,
          title: uuid,
          startDate: Day(2026, 10, 1),
          targetDate: Day(2026, 10, 30),
          dailyWeight: 20,
          isPrimary: true,
          counting: CountingMode.auto,
          createdAt: DateTime(2026, 10, 1 + i),
        ),
      );
    }
    await book.prepare((e) => index.hafsPages(e));
    final old = (await store.byUuid('old'))!,
        neu = (await store.byUuid('new'))!;
    expect((old.isPrimary, old.counting), (true, CountingMode.auto));
    expect((neu.isPrimary, neu.counting), (false, CountingMode.ask));
  });

  group('what older versions wrote', () {
    Future<UserDatabase> version14() async {
      final file = File(
        '${Directory.systemTemp.createTempSync('khatma14').path}/user.db',
      );
      addTearDown(() => file.parent.deleteSync(recursive: true));
      final now = UserDatabase(NativeDatabase(file));
      final store = KhatmahStore(now);
      await store.insert(
        Khatmah(
          uuid: 'k',
          title: 'ختمتي',
          startDate: Day(2026, 10, 1),
          targetDate: Day(2026, 10, 30),
          dailyWeight: 20,
          isPrimary: true,
          counting: CountingMode.auto,
          edition: 'shamarly',
          reminderTime: 1200,
        ),
      );
      final at = DateTime(2026, 10, 1, 9);
      await store.putSession(
        SessionRecord(
          uuid: 's',
          start: at,
          end: at,
          ranges: IntervalSet.range(1, 148),
        ),
      );
      await store.putCredit(
        Credit(
          sessionUuid: 's',
          khatmaUuid: 'k',
          ranges: IntervalSet.range(1, 148),
          newWeight: index.weightOf(1, 148),
          decidedBy: DecidedBy.auto,
          day: Day(2026, 10, 1),
          at: at,
        ),
      );
      // Back to what version 14 left on the device.
      await now.customStatement('ALTER TABLE khatma DROP COLUMN edition_own');
      await now.customStatement('PRAGMA user_version = 14');
      await now.close();
      return UserDatabase(NativeDatabase(file));
    }

    test('the one khatma of a schema 14 database keeps everything', () async {
      final db = await version14();
      addTearDown(db.close);
      final store = KhatmahStore(db);
      final k = (await store.khatmahs(open: true)).single;
      expect(k.title, 'ختمتي');
      expect(k.isPrimary, isTrue);
      expect(k.counting, CountingMode.auto);
      expect(k.reminderTime, 1200);
      expect(k.edition, 'shamarly');
      // It follows whatever mushaf is open, as it did.
      expect(k.editionOwn, isFalse);
      expect(
        khatmaEdition(
          k,
          MushafEdition.madina1405,
          () => {...MushafEdition.values},
        ),
        MushafEdition.madina1405,
      );
      final ledger = await store.ledger(k, index);
      expect(ledger.covered, IntervalSet.range(1, 148));
    });

    test('an old backup is read, its khatma and progress whole', () async {
      final a = await version14();
      final json = jsonDecode(await Backup(a).export()) as Map;
      await a.close();
      for (final row in (json['tables'] as Map)['khatma'] as List) {
        (row as Map).remove('edition_own');
      }
      final b = UserDatabase(NativeDatabase.memory());
      addTearDown(b.close);
      await Backup(b).import(jsonEncode(json));
      final store = KhatmahStore(b);
      final k = (await store.khatmahs(open: true)).single;
      expect((k.uuid, k.isPrimary, k.editionOwn), ('k', true, false));
      expect((await store.ledger(k, index)).covered, IntervalSet.range(1, 148));
    });

    test('a backup of several khatmas brings each back', () async {
      final a = UserDatabase(NativeDatabase.memory());
      final b = UserDatabase(NativeDatabase.memory());
      addTearDown(a.close);
      addTearDown(b.close);
      for (final (i, e) in ['shamarly', 'warsh'].indexed) {
        await KhatmahStore(a).insert(
          Khatmah(
            uuid: e,
            title: e,
            startDate: Day(2026, 10, 1),
            dailyWeight: 20,
            isPrimary: i == 0,
            edition: e,
            editionOwn: true,
          ),
        );
      }
      await Backup(b).import(await Backup(a).export());
      final got = {for (final k in await KhatmahStore(b).khatmahs()) k.uuid: k};
      expect(got['shamarly']!.isPrimary, isTrue);
      expect(got['warsh']!.isPrimary, isFalse);
      expect(got.values.every((k) => k.editionOwn), isTrue);
      expect(got['warsh']!.edition, 'warsh');
    });
  });

  group('sync with a device on the version before', () {
    test('its khatma arrives without the new column; its edit keeps the '
        'mushaf chosen here', () async {
      final cloud = MemoryCloudStore();
      final a = UserDatabase(NativeDatabase.memory());
      final old = UserDatabase(NativeDatabase.memory());
      addTearDown(a.close);
      addTearDown(old.close);
      await old.customStatement('SELECT 1');
      // The device before: its table has no such column.
      await old.customStatement('ALTER TABLE khatma DROP COLUMN edition_own');
      var now = DateTime(2026, 10, 1, 9);
      CloudSyncEngine engine(UserDatabase db, String id) => CloudSyncEngine(
        db: db,
        prefs: MapSyncPrefs(),
        store: cloud,
        deviceId: id,
        clock: () => now,
      );
      final ea = engine(a, 'a'), eo = engine(old, 'old');
      await KhatmahStore(a).insert(
        Khatmah(
          uuid: 'k',
          title: 'قبل',
          startDate: Day(2026, 10, 1),
          dailyWeight: 20,
          isPrimary: true,
          edition: 'shamarly',
          editionOwn: true,
          createdAt: now,
        ),
      );
      await a.customStatement('UPDATE khatma SET updated_at = ?', [
        now.millisecondsSinceEpoch ~/ 1000,
      ]);
      await ea.sync();
      await eo.sync();
      final there = await old.customSelect('SELECT * FROM khatma').get();
      expect(there.single.data['title'], 'قبل');
      expect(there.single.data['edition'], 'shamarly');

      now = now.add(const Duration(minutes: 5));
      await old.customStatement(
        "UPDATE khatma SET title = 'بعد', updated_at = ?",
        [now.millisecondsSinceEpoch ~/ 1000],
      );
      await eo.sync();
      now = now.add(const Duration(minutes: 5));
      await ea.sync();
      final k = (await KhatmahStore(a).khatmahs()).single;
      expect(k.title, 'بعد');
      expect(k.edition, 'shamarly');
      expect(k.editionOwn, isTrue);
    });
  });

  // `RIWAYA_PACKS=<dir>` with <riwaya>/riwaya.json.xz of the page packs.
  final packs = Platform.environment['RIWAYA_PACKS'];
  for (final id in const ['warsh', 'qalun', 'douri', 'shubah']) {
    test('$id: portions stop at its own divisions and verses', () async {
      final data = await RiwayaData.load(Directory('$packs/$id'));
      final pages = riwayaPages(id, data, index);
      final d = pages.divisions!;
      expect(d.juzEnds, hasLength(30));
      expect(d.hizbEnds, hasLength(60));
      expect(d.quarterEnds, hasLength(240));
      for (final ends in [d.juzEnds, d.hizbEnds, d.quarterEnds]) {
        expect(ends.last, 6236);
        for (var i = 1; i < ends.length; i++) {
          expect(ends[i], greaterThan(ends[i - 1]));
        }
      }
      if (id == 'warsh') {
        // Its second quarter starts at its own 2:25, Hafs 2:26; the ends
        // are not all Hafs's.
        final h = data.firstHafs(2, 25);
        expect(d.quarterEnds.first, index.idOf(h.surah, h.ayah) - 1);
        expect(d.quarterEnds, isNot(index.quarterEnds));
      }
      // The last verse of al-Baqara by its own number.
      final r = riwayaRangeInHafs(
        data,
        index,
        (surah: 2, ayah: 1),
        (surah: 2, ayah: data.surahCounts[1]),
      )!;
      expect((r.from, r.to), (index.idOf(2, 1), index.idOf(2, 286)));
      expect(Snapper(index, pages, quarters: false), isNotNull);
    }, skip: packs == null);
  }
}
