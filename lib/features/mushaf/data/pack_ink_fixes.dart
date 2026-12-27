/// The ink fixes that came inside a riwaya's pack (`ink_fixes.json.xz`), by
/// page (edition/page), each written as the compiled table writes it: the
/// mark of the shares it was made for, then piece:word for each, in base 36.
///
/// The compiled table (`ink_fixes.dart`) keeps the built-in editions: a pack
/// is asked only for a page the table does not have. The page's ink is read
/// on a worker isolate, which does not see this: ask here first, and pass
/// what is found to it.
String? packInkFixes(String page) => _fixes[page];

final _fixes = <String, String>{};

/// Takes the fixes of [edition]'s pack in place of those held for it.
void setPackInkFixes(String edition, Map<String, String> fixes) {
  _fixes
    ..removeWhere((page, _) => page.startsWith('$edition/'))
    ..addAll(fixes);
}

final _fix = RegExp(r'^\d+/[0-9a-z]+( [0-9a-z]+:-?[0-9a-z]+)+$');

/// The fixes in a pack's `ink_fixes.json`, only those of [edition]'s own
/// pages and in the form above; a format this version does not know gives
/// none.
Map<String, String> parsePackInkFixes(Object? json, String edition) {
  if (json is! Map || json['format'] != 1) return const {};
  final pages = json['pages'];
  if (pages is! Map) return const {};
  return {
    for (final MapEntry(:key, :value) in pages.entries)
      if (key is String &&
          key.startsWith('$edition/') &&
          value is String &&
          _fix.hasMatch(value))
        key: value,
  };
}
