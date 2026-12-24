import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/db/content_database.dart';
import '../../core/settings/app_settings.dart';
import '../mushaf/mushaf_providers.dart';
import 'data/word_grammar.dart';
import 'data/word_study_repository.dart';

final wordStudyRepositoryProvider = Provider<WordStudyRepository>(
  (ref) => WordStudyRepository(ref.watch(contentDatabaseProvider)),
);

typedef VerseRef = ({int surah, int ayah});
typedef WordRef = ({int surah, int ayah, int word});

final verseRowProvider = FutureProvider.family<AyahRow, VerseRef>(
  (ref, v) => ref.watch(mushafRepositoryProvider).ayah(v.surah, v.ayah),
);

final verseGharibProvider = FutureProvider.family<List<GharibRow>, VerseRef>(
  (ref, v) =>
      ref.watch(wordStudyRepositoryProvider).gharibOfVerse(v.surah, v.ayah),
);

final wordRootProvider = FutureProvider.family<WordRootRow?, WordRef>(
  (ref, w) =>
      ref.watch(wordStudyRepositoryProvider).wordRoot(w.surah, w.ayah, w.word),
);

final rootOccurrencesProvider = FutureProvider.family<RootOccurrences, String>(
  (ref, root) => ref.watch(wordStudyRepositoryProvider).rootOccurrences(root),
);

/// The i'rab and sarf of a surah's words (Hafs), kept while a word of it is
/// studied.
final surahGrammarProvider = FutureProvider.autoDispose
    .family<SurahGrammar, int>((ref, surah) => SurahGrammar.load(surah));

/// What of a Hafs verse the edition being read has too: the words it reads
/// the same, and whether the verse's i'rab can stand there. Null for a Hafs
/// edition, where that is everything.
typedef ReadAsHafs = ({Set<int> words, bool irab});

final readAsHafsProvider = FutureProvider.autoDispose
    .family<ReadAsHafs?, VerseRef>((ref, v) async {
      if (!ref.watch(editionProvider).isRiwaya) return null;
      final data = await ref.watch(riwayaDataProvider.future);
      if (data == null) return (words: const <int>{}, irab: false);
      final row = await ref.watch(verseRowProvider(v).future);
      final words = verseWords(row);
      return (
        words: data.wordsReadAsHafs(v.surah, v.ayah, words),
        irab: data.irabHolds(v.surah, v.ayah, words),
      );
    });
