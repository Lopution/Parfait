import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../log.dart';
import '../../settings/preference_keys.dart';
import 'image_route_discovery.dart';
import 'image_route_scores.dart';
import 'route_memory.dart';

/// Persists what pixiv's image route candidates scored on each network
/// identity, so a network the device has seen starts on the route that
/// served it last time.
///
/// It keeps a board per identity, fed every sample the app takes: the main
/// isolate's own and those the image pipeline forwards. A board answers at
/// once; the disk is written [writeDelay] after a change, so the samples
/// of a scroll cost one write. It keeps the [maxIdentities] networks used
/// last, each with the [maxCandidates] candidates sampled last (the fronts
/// an ECH config names change over time). What front discovery came to on
/// each of those networks is kept beside, under [discoveryKey].
class ImageRouteScoreStore implements ImageRouteScoreMemory {
  ImageRouteScoreStore({
    required SharedPreferencesAsync preferences,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now {
    _boards = _DebouncedIdentityStore<ImageRouteScores>(
      preferences: preferences,
      key: storageKey,
      label: 'image route scores',
      decode: (raw) => raw is! Map
          ? null
          : ImageRouteScores(
              seed: {
                for (final MapEntry(key: candidate, value: score)
                    in raw.entries)
                  if (candidate is String)
                    candidate: ?ImageRouteScore.fromJson(score),
              },
              clock: _clock,
            ),
      encode: (board) => {
        for (final MapEntry(key: candidate, value: score)
            in (board.snapshot().entries.toList()
                  ..sort((a, b) => b.value.at.compareTo(a.value.at)))
                .take(maxCandidates))
          candidate: score.toJson(),
      },
    );
    _discoveries = _DebouncedIdentityStore<ImageRouteDiscovery>(
      preferences: preferences,
      key: discoveryKey,
      label: 'image route discovery',
      decode: ImageRouteDiscovery.fromJson,
      encode: (discovery) => discovery.toJson(),
    );
  }

  static const storageKey = PreferenceKeys.imageRouteScores;
  static const discoveryKey = PreferenceKeys.imageRouteDiscovery;
  static const maxIdentities = 16;
  static const maxCandidates = 8;
  static const writeDelay = Duration(seconds: 30);

  final DateTime Function() _clock;
  late final _DebouncedIdentityStore<ImageRouteScores> _boards;
  late final _DebouncedIdentityStore<ImageRouteDiscovery> _discoveries;

  @override
  Future<Map<String, ImageRouteScore>> scoresFor(
    String networkIdentity,
  ) async => (await _boards.load())[networkIdentity]?.snapshot() ?? const {};

  @override
  void record(String networkIdentity, ImageRouteSample sample) =>
      _change(networkIdentity, (board) => board.record(sample));

  @override
  void noteRanges(
    String networkIdentity,
    String candidate, {
    required bool served,
  }) => _change(
    networkIdentity,
    (board) => board.noteRanges(candidate, served: served),
  );

  @override
  Future<ImageRouteDiscovery?> discoveryFor(String networkIdentity) async =>
      (await _discoveries.load())[networkIdentity];

  @override
  void discovered(String networkIdentity, ImageRouteDiscovery discovery) =>
      _discoveries.mutate(networkIdentity, (_) => discovery);

  /// Writes the changes still waiting for their [writeDelay], those
  /// waiting for the load included.
  Future<void> flush() async {
    await _boards.flush();
    await _discoveries.flush();
  }

  /// Changes apply in call order: each waits on the same load.
  void _change(
    String networkIdentity,
    void Function(ImageRouteScores board) change,
  ) {
    _boards.mutate(networkIdentity, (existing) {
      final board = existing ?? ImageRouteScores(clock: _clock);
      change(board);
      return board;
    });
  }
}

class _DebouncedIdentityStore<V> {
  _DebouncedIdentityStore({
    required this.preferences,
    required this.key,
    required this.label,
    required this.decode,
    required this.encode,
  });

  final SharedPreferencesAsync preferences;
  final String key;
  final String label;
  final V? Function(Object? raw) decode;
  final Object Function(V value) encode;

  Future<Map<String, V>>? _loadFuture;
  Timer? _pendingWrite;

  Future<Map<String, V>> load() => _loadFuture ??= _read();

  void mutate(String identity, V Function(V? existing) update) {
    unawaited(
      load().then((entries) {
        final next = update(entries.remove(identity));
        entries[identity] = next;
        while (entries.length > ImageRouteScoreStore.maxIdentities) {
          entries.remove(entries.keys.first);
        }
        _pendingWrite ??= Timer(ImageRouteScoreStore.writeDelay, () {
          _pendingWrite = null;
          unawaited(_write());
        });
      }),
    );
  }

  Future<void> flush() async {
    await load();
    if (_pendingWrite case final pending?) {
      pending.cancel();
      _pendingWrite = null;
      await _write();
    }
  }

  Future<void> _write() async {
    final entries = await load();
    final json = {
      for (final MapEntry(:key, :value) in entries.entries) key: encode(value),
    };
    try {
      await preferences.setString(key, jsonEncode(json));
    } on Object catch (error) {
      log('$label not saved: $error');
    }
  }

  Future<Map<String, V>> _read() async {
    try {
      final raw = await preferences.getString(key);
      final decoded = raw == null || raw.isEmpty ? null : jsonDecode(raw);
      if (decoded is! Map) return {};
      final entries = <String, V>{};
      for (final MapEntry(key: id, :value) in decoded.entries) {
        if (id is! String) continue;
        try {
          if (decode(value) case final parsed?) entries[id] = parsed;
        } on Object catch (error) {
          log('$label entry skipped: $error');
        }
      }
      return entries;
    } on Object catch (error) {
      log('$label not read: $error');
      return {};
    }
  }
}
