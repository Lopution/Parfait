/// O(1) key-scoped change notification mixin for map-backed mutation stores.
///
/// Allows high-fan-out leaf widgets (like per-card bookmark/follow buttons) to
/// listen only to their own key instead of re-running `.select((s) => s[key])`
/// across hundreds of mounted cards on every page append.
library;

/// Mixin providing per-key callbacks cleaned up when widgets unmount.
mixin KeyedStateListeners<K> {
  final Map<K, List<void Function()>> _keyListeners = {};

  bool get hasKeyListeners => _keyListeners.isNotEmpty;

  void addKeyListener(K key, void Function() listener) {
    final bucket = _keyListeners[key] ??= [];
    if (!bucket.contains(listener)) bucket.add(listener);
  }

  void removeKeyListener(K key, void Function() listener) {
    final bucket = _keyListeners[key];
    if (bucket == null) return;
    bucket.remove(listener);
    if (bucket.isEmpty) _keyListeners.remove(key);
  }

  void notifyKey(K key) {
    final bucket = _keyListeners[key];
    if (bucket == null || bucket.isEmpty) return;
    for (final listener in List<void Function()>.of(bucket)) {
      listener();
    }
  }

  void notifyKeys(Iterable<K> keys) {
    for (final key in keys) {
      notifyKey(key);
    }
  }

  void notifyAllKeys() {
    if (_keyListeners.isEmpty) return;
    for (final bucket in List<List<void Function()>>.of(_keyListeners.values)) {
      for (final listener in List<void Function()>.of(bucket)) {
        listener();
      }
    }
  }
}
