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

/// The words of a Hafs verse that the edition being read has too, read the
/// same: what describes the Hafs reading holds for them. Null for a Hafs
/// edition, where that is every word.
final wordsReadAsHafsProvider = FutureProvider.autoDispose
    .family<Set<int>?, VerseRef>((ref, v) async {
      if (!ref.watch(editionProvider).isRiwaya) return null;
      final data = await ref.watch(riwayaDataProvider.future);
      if (data == null) return const {};
      final row = await ref.watch(verseRowProvider(v).future);
      return data.wordsReadAsHafs(v.surah, v.ayah, verseWords(row));
    });
