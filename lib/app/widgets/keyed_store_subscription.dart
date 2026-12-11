import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/auth/account_store.dart';
import '../../core/mutation/keyed_state_listeners.dart';

/// Watches only the signed-in account ID so keyed store widgets reset
/// synchronously on account switch (`STORE-12`) without subscribing to full
/// map mutations on every feed page append.
final _accountBoundaryIdProvider = Provider<String?>((ref) {
  return ref.watch(
    accountStoreProvider.select((async) => async.value?.usableCurrent?.id),
  );
});

/// Subscribes a [ConsumerStatefulWidget] to a single key in a
/// [KeyedStateListeners] store with O(1) notification fan-out.
///
/// Mirrors Riverpod 3's `TickerMode` pause semantics: mutations arriving while
/// the widget sits in an offstage tab or covered route defer `setState` until
/// `TickerMode` re-enables.
mixin KeyedStoreSubscription<K, V, W extends ConsumerStatefulWidget>
    on ConsumerState<W> {
  KeyedStateListeners<K>? _store;
  K? _key;
  V? Function(K key)? _read;
  V? _lastValue;
  ValueListenable<TickerModeData>? _tickerNotifier;
  bool _dirtyWhileHidden = false;
  late final VoidCallback _onKeyChangedCb = _onKeyChanged;
  late final VoidCallback _onTickerChangedCb = _onTickerChanged;

  void _onKeyChanged() {
    final read = _read;
    final key = _key;
    if (!mounted || read == null || key == null) return;
    final ticker = TickerMode.getValuesNotifier(context);
    if (!ticker.value.enabled) {
      if (!_dirtyWhileHidden) {
        _dirtyWhileHidden = true;
        _tickerNotifier = ticker;
        ticker.addListener(_onTickerChangedCb);
      }
      return;
    }
    final next = read(key);
    if (next != _lastValue) {
      _lastValue = next;
      setState(() {});
    }
  }

  void _onTickerChanged() {
    final ticker = _tickerNotifier;
    if (ticker == null || !ticker.value.enabled) return;
    _detachTicker();
    _onKeyChanged();
  }

  void _detachTicker() {
    _tickerNotifier?.removeListener(_onTickerChangedCb);
    _tickerNotifier = null;
    _dirtyWhileHidden = false;
  }

  /// Subscribes to [key] on [store] and returns the current entry.
  V? watchKeyedEntry(
    KeyedStateListeners<K> store,
    K key,
    V? Function(K key) read,
  ) {
    // Re-read synchronously on account switch (STORE-12).
    ref.watch(_accountBoundaryIdProvider);
    _detachTicker();
    if (!identical(_store, store) || _key != key) {
      detachKeyedEntry();
      _store = store;
      _key = key;
      store.addKeyListener(key, _onKeyChangedCb);
    }
    _read = read;
    return _lastValue = read(key);
  }

  void detachKeyedEntry() {
    _detachTicker();
    final store = _store;
    final key = _key;
    if (store != null && key != null) {
      store.removeKeyListener(key, _onKeyChangedCb);
    }
    _store = null;
    _key = null;
    _read = null;
  }

  @override
  void dispose() {
    detachKeyedEntry();
    super.dispose();
  }
}
