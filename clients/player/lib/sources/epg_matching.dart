/// Matching an XMLTV guide's channels onto ours.
///
/// The historical path is exact: a guide's `<programme channel="…">` id is
/// looked up in a `tvg-id → our channel id` map built from the playlist's own
/// `tvg-id` attributes. Some providers also publish regional aliases with
/// longer schedules than their primary IDs.
///
/// It contributes close to nothing for a **third-party** guide, which is the
/// whole point of letting a source carry more than one XMLTV URL: an
/// independent guide numbers its channels its own way, so almost every id
/// misses and the extra guide lands empty. Hence name matching — normalise both
/// sides' display names and claim what the ids couldn't.
///
/// Name matching is deliberately **exact-after-normalisation**, never fuzzy.
/// Edit-distance matching would paint a channel with another channel's
/// schedule, and wrong programme data is worse than none: the row looks
/// authoritative, the catch-up window is computed from it, and nothing about it
/// reads as a guess.
library;

import 'source.dart';

/// Whole-word tokens dropped from a channel name before comparing.
///
/// Stream-quality and packaging markers only — they distinguish two *feeds of
/// the same channel*, which share a schedule, so dropping them is what lets one
/// guide entry light up both the HD and the SD row of a playlist that carries
/// both.
///
/// Deliberately short. Every token added here merges two names that used to be
/// distinct, and a token that is *part of a channel's identity* rather than its
/// encoding (`plus`, `multi`, `ts`, `one`, `extra`) would silently collapse
/// genuinely different channels into one ambiguous key.
const Set<String> _qualityTokens = {
  'hd',
  'hdtv',
  'sd',
  'fhd',
  'uhd',
  'qhd',
  '4k',
  '8k',
  'hevc',
  'h265',
  'h264',
  // 'raw' is deliberately NOT here. Unlike the rest of this set it is part of
  // real channel identities — "WWE Raw" would normalise to `wwe` and collide
  // with a plain "WWE" channel, so one guide entry would paint WWE's schedule
  // onto WWE Raw. That is the "wrong data is worse than none" outcome this
  // library argues against. ('backup' stays: it is a feed marker, and no
  // channel is identified by the word.)
  'backup',
  '50fps',
  '60fps',
};

/// Accent folding for the Latin ranges an IPTV playlist actually carries.
///
/// Romanian (`ă â î ș ț`) matters here in particular: the same channel is
/// routinely spelled with and without diacritics across a playlist and a guide,
/// and with the comma-below vs cedilla variants of `ș`/`ț` — which are distinct
/// code points, so `Digi Sport` vs `Digi Șport` would otherwise never match.
const Map<String, String> _foldings = {
  'à': 'a',
  'á': 'a',
  'â': 'a',
  'ã': 'a',
  'ä': 'a',
  'å': 'a',
  'ă': 'a',
  'ā': 'a',
  'ą': 'a',
  'ç': 'c',
  'ć': 'c',
  'č': 'c',
  'ď': 'd',
  'đ': 'd',
  'è': 'e',
  'é': 'e',
  'ê': 'e',
  'ë': 'e',
  'ě': 'e',
  'ę': 'e',
  'ē': 'e',
  'ì': 'i',
  'í': 'i',
  'î': 'i',
  'ï': 'i',
  'ī': 'i',
  'į': 'i',
  'ł': 'l',
  'ĺ': 'l',
  'ľ': 'l',
  'ñ': 'n',
  'ń': 'n',
  'ň': 'n',
  'ò': 'o',
  'ó': 'o',
  'ô': 'o',
  'õ': 'o',
  'ö': 'o',
  'ő': 'o',
  'ø': 'o',
  'ř': 'r',
  'ŕ': 'r',
  'ś': 's',
  'š': 's',
  'ş': 's',
  'ș': 's',
  'ť': 't',
  'ţ': 't',
  'ț': 't',
  'ù': 'u',
  'ú': 'u',
  'û': 'u',
  'ü': 'u',
  'ű': 'u',
  'ū': 'u',
  'ů': 'u',
  'ý': 'y',
  'ÿ': 'y',
  'ź': 'z',
  'ż': 'z',
  'ž': 'z',
  'ß': 'ss',
  'æ': 'ae',
  'œ': 'oe',
};

/// Separator run between name tokens.
///
/// Hoisted because [normalizeChannelName] runs once per channel and a large
/// portal carries 250k of them — building this pattern inside the function
/// allocated and compiled a `RegExp` per channel, on the main isolate.
final RegExp _nameSeparators = RegExp(r'[^a-z0-9]+');
final RegExp _fullHd = RegExp(r'\bfull[\s_-]+hd\b');
final RegExp _resolutionSuffix = RegExp(
  r'\s+(?:full[\s_-]+hd|fhd|hdtv|hd|sd|uhd|4k|8k|720p|1080p|2160p)$',
  caseSensitive: false,
);

/// A leading country/language tag: `RO: Digi Sport`, `UK | Sky Sports`,
/// `|FR| TF1`. Ubiquitous in IPTV playlists, absent from every real guide, so
/// without stripping it almost nothing matches.
///
/// Requires an explicit `:` or `|` separator and a 2–3 letter tag. A bare
/// leading word is **not** stripped — `Film Now` must not become `Now`.
final RegExp _leadingCountryTag = RegExp(r'^\s*\|?\s*([a-z]{2,3})\s*[:|]\s*');
final RegExp _regionalGuideTag = RegExp(
  r'^\s*\|?\s*([a-z]{2,3})(-vip)?\s*[:|]\s*',
);
final RegExp _guideCountrySuffix = RegExp(r'\.([a-z]{2})$');
final RegExp _guideQualitySuffix = RegExp(
  r'\.(?:hd|hdtv|fhd|sd|uhd|4k|8k)(\.[a-z]{2})$',
  caseSensitive: false,
);
final RegExp _vipRawSuffix = RegExp(r'\s+raw\s*$', caseSensitive: false);
final RegExp _numberedPpvSuffix = RegExp(r'\bppv\s*(?=\d+\s*$)');

/// Collapse a channel name to a comparison key, or `''` when nothing
/// identifying survives (an all-punctuation or quality-token-only name), which
/// callers must treat as unmatchable rather than as a key.
///
/// Parenthesised and bracketed content is deliberately **kept**: it is where
/// playlists put the disambiguator (`HBO (RO)` vs `HBO (HU)`), and dropping it
/// is what would let a guide paint one country's channel with another's
/// schedule.
String normalizeChannelName(String raw) {
  var s = raw.toLowerCase().trim();
  s = s.replaceFirst(_leadingCountryTag, '').replaceAll(_fullHd, 'fhd');
  final folded = StringBuffer();
  for (final rune in s.runes) {
    final ch = String.fromCharCode(rune);
    folded.write(_foldings[ch] ?? ch);
  }
  // Split on anything non-alphanumeric so quality markers are dropped as whole
  // *words* — a substring rule would turn "Sharjah" into "Sarjah" via "h"…"d"
  // and, more plausibly, eat the "hd" inside "HDNet".
  final tokens = folded
      .toString()
      .split(_nameSeparators)
      .where((t) => t.isNotEmpty && !_qualityTokens.contains(t));
  return tokens.join();
}

/// Our channels indexed by [normalizeChannelName], for the name-matching pass.
///
/// A key maps to **every** channel that normalises to it, not to one: a
/// playlist routinely carries the same channel as separate HD and SD entries,
/// and both rows should show the schedule the one guide entry describes.
/// A name shared by more than this many of our channels is treated as
/// ambiguous and matches nothing.
///
/// Two costs meet here. A name that dozens of rows share is not a channel
/// identity but a generic label, and claiming all of them is more likely wrong
/// than right. And every claim *multiplies* the guide: programmes are stored
/// per `channel_id`, so one guide channel claiming N of ours writes N copies of
/// its schedule — on a large guide an
/// uncapped fan-out is a multi-million-row ingest.
///
/// Dropping the whole group rather than keeping the first few is deliberate:
/// there is no principled way to pick which variants win, and rule 3 already
/// says an ambiguous match goes to nobody. Name matching is purely additive
/// over the exact `tvg-id` path, so the cap only ever limits what it *adds* —
/// it can never take a guide away from a channel that had one.
const int kMaxNameMatchGroup = 8;

// A separate key space keeps explicit aliases distinct from normalised names
// and lets both travel through the XMLTV parser and manual-mapping filter.
String _tvgNameKey(String name) =>
    'tvg-name:${name.trim().toLowerCase().replaceAll('_', ' ')}';

Map<String, List<String>> buildTvgNameIndex(List<Channel> channels) {
  final index = <String, List<String>>{};
  for (final channel in channels) {
    final name = channel.extra['tvgName'];
    if (name is String && name.trim().isNotEmpty) {
      (index[_tvgNameKey(name)] ??= []).add(channel.id);
    }
  }
  index.removeWhere((_, ids) => ids.length > kMaxNameMatchGroup);
  return index;
}

String? _region(String name) =>
    _regionalGuideTag.firstMatch(name.toLowerCase())?.group(1);

Map<String, List<String>> buildChannelNameIndex(
  List<Channel> channels, {
  Map<String, List<String>> explicitNames = const {},
}) {
  final index = <String, List<String>>{...explicitNames};
  final rawVariants = <(String, String, String, String), List<String>>{};
  final regions = <String, String?>{};
  for (final c in channels) {
    final key = _providerKey(c.name);
    if (key.isEmpty) continue;
    final region = _region(c.name);
    if (region != null) {
      (index['$region:$key'] ??= <String>[]).add(c.id);
      if (regions.putIfAbsent(key, () => region) != region) regions[key] = null;
    }
    (index[key] ??= <String>[]).add(c.id);

    if (!_vipRawSuffix.hasMatch(c.name)) continue;
    final name = c.name.toLowerCase();
    final tag = _regionalGuideTag.firstMatch(name);
    final tvgId = c.extra['tvgId'];
    final logo = c.logo;
    if (tag == null ||
        tag[2] == null ||
        tvgId is! String ||
        tvgId.trim().isEmpty ||
        logo == null ||
        logo.trim().isEmpty) {
      continue;
    }
    final station = name.substring(tag.end).replaceFirst(_vipRawSuffix, '');
    final base = _providerKey(
      station.replaceFirst(_numberedPpvSuffix, ''),
    );
    if (base.isNotEmpty) {
      (rawVariants[(tag[1]!, tvgId, logo, base)] ??= []).add(c.id);
    }
  }
  // An ordinary variant corroborates the RAW label for a differently keyed guide.
  for (final c in channels) {
    if (rawVariants.isEmpty) break;
    final tvgId = c.extra['tvgId'];
    final logo = c.logo;
    if (tvgId is! String || logo == null) continue;
    final tag = _regionalGuideTag.firstMatch(c.name.toLowerCase());
    if (tag == null || tag[2] != null) continue;
    final key = _providerKey(c.name);
    final variants = rawVariants.remove((tag[1]!, tvgId, logo, key));
    if (variants == null) continue;
    final ids = index[key]!;
    if (ids.length + variants.length <= kMaxNameMatchGroup) {
      ids.addAll(variants);
    }
    final regionalIds = index['${tag[1]}:$key']!;
    if (regionalIds.length + variants.length <= kMaxNameMatchGroup) {
      regionalIds.addAll(variants);
    }
  }
  // An untagged display name cannot disambiguate two regional schedules.
  regions.forEach((key, region) {
    if (region == null) index.remove(key);
  });
  index.removeWhere((_, ids) => ids.length > kMaxNameMatchGroup);
  return index;
}

/// The name index to use for a source carrying [extraCount] user-added guides
/// — empty when there are none.
///
/// Only user-added guides use unqualified display-name matching.
Map<String, List<String>> epgNameIndexFor(
  List<Channel> channels, {
  required int extraCount,
}) => extraCount <= 0 ? const {} : buildChannelNameIndex(channels);

/// A provider guide may list a station even when its playlist omitted the ID.
/// Same-country names can fill missing or obsolete IDs. Declared IDs win.
Map<String, List<String>> buildPrimaryEpgNameIndex(
  List<Channel> channels, {
  Map<String, List<String>> explicitNames = const {},
}) {
  final index = <String, List<String>>{...explicitNames};
  final ordinaryNames = <String>{};
  final rawVariants = <(String, String)>[];
  for (final channel in channels) {
    final name = channel.name.toLowerCase();
    final tag = _regionalGuideTag.firstMatch(name);
    if (tag == null) continue;
    final station = name.substring(tag.end);
    final key = _providerKey(station);
    if (key.isEmpty) continue;
    final regionalKey = '${tag[1]}:$key';
    (index[regionalKey] ??= []).add(channel.id);
    if (tag[2] == null) {
      ordinaryNames.add(regionalKey);
    } else if (_vipRawSuffix.hasMatch(station)) {
      final base = _providerKey(station.replaceFirst(_vipRawSuffix, ''));
      rawVariants.add(('${tag[1]}:$base', channel.id));
    }
  }
  // RAW is only a packaging alias when an ordinary same-country row backs it up.
  for (final (key, id) in rawVariants) {
    if (ordinaryNames.contains(key)) index[key]!.add(id);
  }
  index.removeWhere((_, ids) => ids.length > kMaxNameMatchGroup);
  return index;
}

Iterable<({String key, bool regionAgrees, bool idAgrees})> _guideNameKeys(
  String id,
  List<String> names,
) sync* {
  final declaredRegions = names.map(_region).nonNulls.toSet();
  if (declaredRegions.length > 1) return;
  final declaredRegion = declaredRegions.firstOrNull;
  final regions = <String>{};
  final suffix = _guideCountrySuffix.firstMatch(id.toLowerCase());
  final idRegion = suffix?.group(1);
  final idName = suffix == null
      ? null
      : _providerKey(id.substring(0, suffix.start));
  var confirmedRawAlias = false;
  if (idRegion != null) regions.add(idRegion);
  for (final name in names) {
    final lower = name.toLowerCase();
    final tag = _regionalGuideTag.firstMatch(lower);
    if (tag == null) {
      final key = _providerKey(name);
      if (key.isNotEmpty) {
        yield (
          key: declaredRegion == null ? key : '$declaredRegion:$key',
          regionAgrees: false,
          idAgrees: false,
        );
      }
    }
    if (tag != null) {
      final region = tag[1]!;
      final label = lower.substring(tag.end);
      final station = _providerKey(label);
      regions.add(region);
      if (region == idRegion && tag[2] != null && _vipRawSuffix.hasMatch(label)) {
        confirmedRawAlias |=
            idName == _providerKey(label.replaceFirst(_vipRawSuffix, ''));
      }
      yield (
        key: '$region:$station',
        regionAgrees: region == idRegion,
        idAgrees: station == idName,
      );
    }
  }
  // IDs like PolsatGames.pl or Polsat Café identify the station when the
  // display name also carries package labels such as RAW or (NA).
  if (regions.length == 1) {
    yield (
      key: '${regions.single}:${idName ?? _providerKey(id)}',
      regionAgrees: confirmedRawAlias,
      idAgrees: confirmedRawAlias,
    );
  }
}

/// Resolve explicit guide IDs and fill missing IDs within a resolution family.
/// Family keys retain the category, region prefix and remaining channel name.
/// Variants with their own ID always keep it. An explicit name also takes
/// precedence over an inferred family ID.
Map<String, List<String>> buildTvgIdIndex(List<Channel> channels) {
  final map = <String, List<String>>{};
  final groups = <String, List<Channel>>{};
  final polishIds = <String, String?>{};
  final missing = <(String?, String), List<String>>{};

  (String?, String)? family(Channel channel) {
    final name = channel.name.trimRight();
    final suffix = _resolutionSuffix.firstMatch(name);
    if (suffix == null || suffix.start == 0) return null;
    return (channel.categoryId, name.substring(0, suffix.start).toLowerCase());
  }

  void addMissing(Channel c) {
    if (c.extra['tvgName'] != null) return;
    final key = family(c);
    if (key != null) (missing[key] ??= []).add(c.id);
  }

  for (final c in channels) {
    final tvg = c.extra['tvgId']?.toString() ?? '';
    if (tvg.trim().isEmpty) {
      addMissing(c);
    } else {
      (groups[tvg] ??= []).add(c);
      final pl = _polishName(c.name);
      if (pl.isNotEmpty && polishIds.putIfAbsent(pl, () => tvg) != tvg) {
        polishIds[pl] = null;
      }
    }
  }
  for (final entry in groups.entries) {
    final group = entry.value;
    if (group.length > 1) {
      final rejected = _conflictingStreams(entry.key, group, polishIds);
      for (final c in rejected) {
        addMissing(c);
      }
      group.removeWhere(rejected.contains);
    }
    if (group.isNotEmpty) map[entry.key] = [for (final c in group) c.id];
  }
  if (missing.isEmpty) return map;

  final anchors = <(String?, String), String?>{};
  for (final entry in groups.entries) {
    for (final c in entry.value) {
      final key = family(c);
      if (key == null || !missing.containsKey(key)) continue;
      if (anchors.putIfAbsent(key, () => entry.key) != entry.key) {
        anchors[key] = null;
      }
    }
  }
  for (final entry in missing.entries) {
    final tvg = anchors[entry.key];
    if (tvg != null && entry.value.length <= kMaxNameMatchGroup) {
      map[tvg]!.addAll(entry.value);
    }
  }
  return map;
}

final _qualityPlus = RegExp(r'\b4k\+', caseSensitive: false);

String _providerKey(String name) => normalizeChannelName(
  name.replaceAll(_qualityPlus, '4k').replaceAll('+', ' plus '),
);

// RAW can identify a different channel outside this panel (e.g. WWE Raw).
String _polishName(String name) {
  if (name.startsWith('PL-VIP|')) {
    name = name.substring(7);
    if (name.endsWith(' RAW')) name = name.substring(0, name.length - 4);
  } else if (name.startsWith('PL|')) {
    name = name.substring(3);
    if (name.endsWith(' (NA)')) name = name.substring(0, name.length - 5);
  } else {
    return '';
  }
  return _providerKey(name);
}

final _idRegion = RegExp(r'^[a-z]{2}\.|\.[a-z]{2}$', caseSensitive: false);
final _panelMarkers = RegExp(
  r'^[A-Z0-9+-]+\||\s+(?:ⱽᴵᴾ|ᴿᴬᵂ|ᴴᴰ|ᵁᴸᵀᴿᴬ|◉|ULTRA|LQ|POLSKA|RAW|\(NA\))(?=\s|$)|PPV(?=\d)',
);
final _feedNumber = RegExp(r'\d+$');

// Some panels reuse a placeholder or copy one station's ID down a whole list.
Set<Channel> _conflictingStreams(
  String id,
  List<Channel> group,
  Map<String, String?> polishIds,
) {
  final regions = group.map((c) => _region(c.name)).nonNulls.toSet();
  if (regions.isEmpty && id != '0') return const {};
  final names = {
    for (final c in group)
      c: _providerKey(c.name.replaceAll(_panelMarkers, '')),
  };
  final distinct = names.values.toSet();
  if (regions.length > 1 && distinct.length > kMaxNameMatchGroup) {
    return group.toSet();
  }
  if (regions.length > 1) {
    final tag = _idRegion.firstMatch(id)?[0]?.replaceAll('.', '').toLowerCase();
    final region = _region(id) ?? tag;
    if (region == null) return group.toSet();
    if (regions.contains(region) && distinct.length == 1) {
      return group.where((c) {
        final country = _region(c.name);
        return country != null && country != region;
      }).toSet();
    }
  }
  if (distinct.length == 1) return const {};
  if (id == '0') return group.toSet();
  final key = _providerKey(id.replaceAll(_idRegion, ''));
  if (key.isEmpty) return const {};
  if (distinct.contains(key)) {
    final full = _providerKey(id);
    bool conflicts(Channel channel) {
      final name = names[channel]!;
      if (name == key || name == full || name == '${key}1') return false;
      final pl = _polishName(channel.name);
      if (pl.isNotEmpty && polishIds[pl] == null) return true;
      if (name.endsWith(key) || key.endsWith(name)) return false;
      if (key.startsWith(name)) {
        return distinct.length > 2 && _feedNumber.hasMatch(key);
      }
      if (name.startsWith(key)) {
        return _feedNumber.hasMatch(name);
      }
      return true;
    }

    return group.where(conflicts).toSet();
  }
  // When the provider spells the brand differently, compare only siblings
  // differing by the final feed number. Never choose by playlist order.
  if (distinct.every(_feedNumber.hasMatch) &&
      distinct.map((n) => n.replaceFirst(_feedNumber, '')).toSet().length == 1) {
    final number = _feedNumber.firstMatch(key)?.group(0);
    if (number == null) {
      return distinct.contains('${key}1') ? group.toSet() : const {};
    }
    if (number == key ||
        !distinct.any((n) => _feedNumber.firstMatch(n)![0] == number)) {
      return const {};
    }
    return {
      for (final c in group)
        if (_feedNumber.firstMatch(names[c]!)![0] != number) c,
    };
  }
  return const {};
}

final _numberedId = RegExp(r'^[A-Za-z]+ [0-9]+$');

bool _hasRegionalId(
  String id,
  List<String> targets,
  Map<String, List<String>> exact,
) =>
    _numberedId.hasMatch(id) &&
    (exact['${id.replaceAll(' ', '')}.pl']?.any(targets.contains) ?? false);

/// Keep the region and require independent evidence before rejecting an ID
/// assigned to an unrelated stream (e.g. TVP 1 on AXN Spin).
Map<String, List<String>> providerVariants(
  List<Channel> channels,
  Map<String, List<String>> exact,
) {
  final variants = <String, List<String>>{};
  final polish = <String>{};
  for (final c in channels) {
    final key = _polishName(c.name);
    if (key.isEmpty || c.extra['tvgName'] != null) continue;
    (variants[key] ??= []).add(c.id);
    polish.add(c.id);
  }
  variants.removeWhere((_, ids) => ids.length > kMaxNameMatchGroup);
  if (variants.isEmpty) return variants;
  for (final entry in exact.entries) {
    if (!_numberedId.hasMatch(entry.key)) continue;
    final targets = variants[_providerKey(entry.key)];
    if (targets == null || !_hasRegionalId(entry.key, targets, exact)) continue;
    entry.value.removeWhere((id) => polish.contains(id) && !targets.contains(id));
  }
  // Bridge RAW and (NA) categories only after resolving closer HD/FHD pairs.
  final assigned = {
    for (final entry in exact.entries)
      for (final id in entry.value)
        if (polish.contains(id)) id: entry.key,
  };
  for (final ids in variants.values) {
    if (ids.length == 1) continue;
    final guides = ids.map((id) => assigned[id]).nonNulls.toSet();
    if (guides.length == 1) {
      exact[guides.single]!.addAll(ids.where((id) => !assigned.containsKey(id)));
    }
  }
  return variants;
}

/// Only a unique, readable XMLTV ID in the same region may extend an exact
/// schedule. The provider sometimes copies the wrong stream's display name.
Map<String, List<String>> providerAliasIndex(
  Map<String, List<String>> variants,
  Map<String, List<String>> exact,
  Map<String, List<String>> catalogue,
) {
  final aliases = <String, String?>{};
  for (final entry in catalogue.entries) {
    final id = entry.key;
    if (id.contains('.') || entry.value.isEmpty) continue;
    final key = _providerKey(id);
    final targets = variants[key];
    if (targets == null) continue;
    final names = entry.value.map(_polishName).toSet();
    if (names.contains('') || names.length != 1) continue;
    if (names.single != key && !_hasRegionalId(id, targets, exact)) continue;
    if (aliases.putIfAbsent(key, () => id) != id) aliases[key] = null;
  }
  final result = <String, List<String>>{};
  for (final entry in aliases.entries) {
    final id = entry.value;
    if (id == null) continue;
    final targets = variants[entry.key]!
        .where((target) => !(exact[id]?.contains(target) ?? false))
        .toList();
    if (targets.isNotEmpty) result[id] = targets;
  }
  return result;
}

/// Resolves a guide's channel ids onto ours, over one streaming parse.
///
/// Usage is driven by XMLTV's document order, which the DTD fixes as
/// `(channel*, programme*)`: every `<channel>` declaration is fed to
/// [declareChannel], and the first [resolve] call — necessarily from a
/// `<programme>`, i.e. after the last declaration — freezes the claims. That is
/// what makes a single pass enough to let exact ids beat names *globally*
/// rather than merely in document order.
///
/// Claim rules, in order:
///
///  1. **A guide channel whose id is one of our `tvg-id`s claims that channel.**
///     Exact, and it beats every name claim — but only among the channels the
///     guide actually *declares*. A malformed guide that emits a programme for
///     an id it never declared cannot beat a name claim, because by then the
///     claims are frozen and that channel's rows are already written: honouring
///     it would stack a second schedule on the channel rather than replace the
///     first, which is the overlap all of this exists to prevent. See
///     [resolve].
///  2. **A unique guide display name matching a playlist's `tvg-name` wins
///     before the channel's own display name.** Ties rule out the alias.
///  3. **A guide channel whose *name* normalises onto ours claims it, but only
///     if step 1 left it unclaimed.** So a playlist whose `tvg-id`s are
///     provider-specific junk still gets a guide, while a channel the guide
///     already covers properly is never second-guessed. If all competing IDs
///     differ from the same declared ID only by a resolution suffix, use that ID.
///  4. **Prefer a corroborated regional name.** The XMLTV ID and display name
///     must agree on region and station, unless an exact sibling confirms the
///     station. Ties still go to neither.
///
/// A guide that declares no `<channel>` elements at all (some do skip them)
/// resolves purely through rule 1 — byte-for-byte the historical behaviour.
class XmltvChannelResolver {
  XmltvChannelResolver({
    required this.tvgIdToChannelIds,
    this.nameToChannelIds = const {},
  });

  /// Our channels' `tvg-id`s (rule 1). Never mutated.
  final Map<String, List<String>> tvgIdToChannelIds;

  /// Our channels by explicit alias and normalised display name.
  final Map<String, List<String>> nameToChannelIds;

  /// Guide channel id → the display names it declared, in document order.
  final Map<String, List<String>> _declared = {};
  final Set<String> _providerAliasIds = {};

  /// Regional ID evidence from the provider index takes precedence over
  /// an automatic claim based on the guide's possibly incorrect display name.
  void preferProviderAliases(Iterable<String> ids) =>
      _providerAliasIds.addAll(ids);

  /// Guide channel id → our channel ids, once frozen.
  Map<String, List<String>>? _claims;

  /// Records one `<channel id="…">` declaration and its `<display-name>`s.
  /// Ignored once [resolve] has frozen the claims — a guide that interleaves
  /// declarations among its programmes gets the ones that arrived in time,
  /// rather than a mapping that changes halfway through the parse.
  void declareChannel(String guideId, Iterable<String> displayNames) {
    if (_claims != null || guideId.isEmpty) return;
    (_declared[guideId] ??= <String>[]).addAll(displayNames);
  }

  /// Our channel ids a guide programme on [guideId] applies to — empty when the
  /// guide channel is not one of ours. Freezes the claims on first call.
  ///
  /// A guide id the guide never *declared* is answered straight from the exact
  /// map, which is what keeps a declaration-less guide on exactly the
  /// historical path. That answer is memoised rather than rebuilt per
  /// programme: a real guide carries ~10^6 programmes over ~10^4 channels, so
  /// allocating a variant list once per programme would be the
  /// dominant allocation of the whole parse.
  List<String> resolve(String guideId) {
    final claims = _claims ??= _freeze();
    final declared = claims[guideId];
    if (declared != null) return declared;
    return _undeclared.putIfAbsent(guideId, () {
      final exact = tvgIdToChannelIds[guideId];
      // A channel a *name* already claimed is not re-claimed by an undeclared
      // id — that would be the same overlap rule 3 exists to prevent, arriving
      // through the back door.
      if (exact == null) return const [];
      return exact.where((id) => !_nameClaimed.contains(id)).toList();
    });
  }

  /// True once [resolve] has been called and [declareChannel] is inert.
  bool get isFrozen => _claims != null;

  bool isDeclared(String id) => _declared.containsKey(id);

  List<String> programmeOnlyRegionalCandidates(String id) {
    final region = _guideCountrySuffix.firstMatch(id.toLowerCase());
    if (region == null) return const [];
    final station = _providerKey(id.substring(0, region.start));
    final candidates = nameToChannelIds['${region[1]}:$station'];
    if (candidates == null) return const [];
    return candidates.where((channelId) => !_contested.contains(channelId)).toList();
  }

  /// Retain unmatched declarations for the manual mapper as well. Guides that
  /// omit declarations still expose the ids encountered in programme tags.
  Map<String, List<String>> get catalogue => {
    ..._declared,
    for (final id in _undeclared.keys)
      if (!_declared.containsKey(id)) id: const [],
  };

  /// Memoised answers for guide ids that were never declared.
  final Map<String, List<String>> _undeclared = {};

  /// Our channel ids taken by rule 2, so an undeclared exact id can't also
  /// take them in [resolve].
  final Set<String> _nameClaimed = {};
  final Set<String> _contested = {};

  Map<String, List<String>> _freeze() {
    final claims = <String, List<String>>{};
    final nameConflicts = <String, Set<String>>{};
    // Our channel id → the guide channel holding it. An entry survives a
    // contest even though the claim itself is revoked: it marks the channel
    // *taken*, so a third claimant can't quietly pick up what two others were
    // denied.
    final claimedBy = <String, String>{};

    bool claim(String guideId, String channelId, {bool rememberConflict = false}) {
      final existing = claimedBy[channelId];
      if (existing == guideId) return false;
      if (existing != null) {
        // Contested (rule 3): revoke the earlier claim rather than choose.
        claims[existing]?.remove(channelId);
        _nameClaimed.remove(channelId);
        _contested.add(channelId);
        if (rememberConflict) {
          (nameConflicts[channelId] ??= {existing}).add(guideId);
        }
        return false;
      }
      claimedBy[channelId] = guideId;
      (claims[guideId] ??= <String>[]).add(channelId);
      return true;
    }

    // Rule 1 — exact ids. Iterates the *guide's* declarations, not our
    // `tvg-id` map: the latter runs to one entry per channel (250k on a large
    // portal), and walking it here would build a second map that size for no
    // gain. An id the guide declares but we don't carry simply misses, and one
    // we carry but the guide never declares is answered by [resolve]'s
    // fallback.
    for (final guideId in _declared.keys) {
      final channelIds = tvgIdToChannelIds[guideId];
      if (channelIds == null) continue;
      for (final channelId in channelIds) {
        claim(guideId, channelId);
      }
    }
    final exactlyClaimed = Set<String>.of(claimedBy.keys);

    void claimByName(
      String guideId,
      List<String> candidates,
      Set<String> reserved, {
      bool rememberConflict = false,
    }) {
      for (final channelId in candidates) {
        if (!reserved.contains(channelId) &&
            claim(guideId, channelId, rememberConflict: rememberConflict)) {
          _nameClaimed.add(channelId);
        }
      }
    }

    for (final entry in _declared.entries) {
      if (nameToChannelIds.isEmpty) break;
      for (final name in entry.value) {
        final candidates = nameToChannelIds[_tvgNameKey(name)];
        if (candidates != null) {
          claimByName(entry.key, candidates, exactlyClaimed);
        }
      }
    }
    final explicitlyClaimed = claimedBy.length == exactlyClaimed.length
        ? exactlyClaimed
        : Set<String>.of(claimedBy.keys);

    // Let agreement on the station settle regional names before weaker names.
    final otherNames = <(String, List<String>)>[];
    for (final entry in _declared.entries) {
      if (nameToChannelIds.isEmpty) break;
      if (_providerAliasIds.contains(entry.key)) continue;
      for (final (:key, :regionAgrees, :idAgrees) in _guideNameKeys(
        entry.key,
        entry.value,
      )) {
        final candidates = nameToChannelIds[key];
        if (candidates == null) continue;
        if (regionAgrees &&
            (idAgrees || candidates.any((id) =>
                exactlyClaimed.contains(id) && claimedBy[id] == entry.key))) {
          claimByName(entry.key, candidates, explicitlyClaimed);
        } else {
          otherNames.add((entry.key, candidates));
        }
      }
    }
    if (otherNames.isNotEmpty) {
      final reserved = Set<String>.of(claimedBy.keys);
      for (final (guideId, candidates) in otherNames) {
        claimByName(guideId, candidates, reserved, rememberConflict: true);
      }
    }

    for (final MapEntry(key: channelId, value: guideIds) in nameConflicts.entries) {
      final baseIds = {
        for (final id in guideIds)
          id.replaceFirstMapped(_guideQualitySuffix, (match) => match[1]!),
      };
      if (baseIds.length != 1 || !guideIds.contains(baseIds.single)) continue;
      (claims[baseIds.single] ??= []).add(channelId);
      _nameClaimed.add(channelId);
      _contested.remove(channelId);
    }

    claims.removeWhere((_, ids) => ids.isEmpty);
    return claims;
  }
}
