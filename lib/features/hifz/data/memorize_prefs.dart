import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/settings/settings_controller.dart';
import '../../mushaf/data/writing_lines.dart';
import '../domain/memorize_session.dart';

/// The reader's choices in memorization mode, kept between sessions: how
/// the words are hidden, what is in their place, and whether reciting aloud
/// reveals them.
class MemorizePrefs {
  const MemorizePrefs({
    this.style = MaskStyle.all,
    this.place = HiddenPlace.blank,
    this.byVoice = false,
  });

  final MaskStyle style;
  final HiddenPlace place;
  final bool byVoice;

  MemorizePrefs copyWith({
    MaskStyle? style,
    HiddenPlace? place,
    bool? byVoice,
  }) => MemorizePrefs(
    style: style ?? this.style,
    place: place ?? this.place,
    byVoice: byVoice ?? this.byVoice,
  );
}

class MemorizePrefsController extends Notifier<MemorizePrefs> {
  static const _kStyle = 'memorize.style';
  static const _kPlace = 'memorize.place';
  static const _kVoice = 'memorize.byVoice';

  @override
  MemorizePrefs build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    return MemorizePrefs(
      style:
          MaskStyle.values.asNameMap()[prefs.getString(_kStyle) ?? ''] ??
          MaskStyle.all,
      place:
          HiddenPlace.values.asNameMap()[prefs.getString(_kPlace) ?? ''] ??
          HiddenPlace.blank,
      byVoice: prefs.getBool(_kVoice) ?? false,
    );
  }

  Future<void> setStyle(MaskStyle style) async {
    state = state.copyWith(style: style);
    await ref.read(sharedPreferencesProvider).setString(_kStyle, style.name);
  }

  Future<void> setPlace(HiddenPlace place) async {
    state = state.copyWith(place: place);
    await ref.read(sharedPreferencesProvider).setString(_kPlace, place.name);
  }

  Future<void> setByVoice(bool on) async {
    state = state.copyWith(byVoice: on);
    await ref.read(sharedPreferencesProvider).setBool(_kVoice, on);
  }
}

final memorizePrefsProvider =
    NotifierProvider<MemorizePrefsController, MemorizePrefs>(
      MemorizePrefsController.new,
    );
