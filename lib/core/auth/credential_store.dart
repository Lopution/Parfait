import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'credential.dart';

/// Raised when the platform secure storage cannot fulfil an operation.
///
/// Callers translate this into an observable re-auth flow instead of assuming
/// the account does not exist.
class CredentialStoreException implements Exception {
  CredentialStoreException(this.operation, this.accountId, this.cause);

  final String operation;
  final String accountId;
  final Object cause;

  @override
  String toString() =>
      'CredentialStoreException(operation: $operation, accountId: $accountId, cause: $cause)';
}

/// Isolated access to per-account secrets on platform secure storage.
abstract class CredentialStore {
  Future<Credential?> read(String accountId);
  Future<void> write(String accountId, Credential credential);
  Future<void> delete(String accountId);
}

/// Shared [FlutterSecureStorage] options for all five platforms.
///
/// iOS uses [KeychainAccessibility.first_unlock_this_device] so credentials
/// remain readable after unlock and never migrate to iCloud/backups. macOS sets
/// `usesDataProtectionKeychain: false` so ad-hoc / unsigned builds use the
/// legacy Keychain instead of failing with `-34018` (`errSecMissingEntitlement`).
const FlutterSecureStorage defaultFlutterSecureStorage = FlutterSecureStorage(
  iOptions: IOSOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  ),
  mOptions: MacOsOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
    usesDataProtectionKeychain: false,
  ),
);

/// Keystore / Keychain / Secret Service backed implementation with a versioned
/// key namespace.
class SecureCredentialStore implements CredentialStore {
  SecureCredentialStore({FlutterSecureStorage? storage})
    : _storage = storage ?? defaultFlutterSecureStorage;

  static const int schemaVersion = 1;
  static const String _keyPrefix = 'replica.credentials.v1.';

  final FlutterSecureStorage _storage;

  String _key(String accountId) => '$_keyPrefix$accountId';

  @override
  Future<Credential?> read(String accountId) async {
    String? raw;
    try {
      raw = await _storage.read(key: _key(accountId));
    } catch (error) {
      throw CredentialStoreException('read', accountId, error);
    }
    if (raw == null) return null;
    try {
      return _decode(raw);
    } on FormatException catch (error) {
      // A JSON error's toString quotes the stored text, tokens included,
      // and this exception reaches the crash log (ERR-06): keep only why.
      throw CredentialStoreException(
        'read',
        accountId,
        FormatException(error.message),
      );
    }
  }

  @override
  Future<void> write(String accountId, Credential credential) async {
    final raw = jsonEncode({
      'v': schemaVersion,
      'accessToken': credential.accessToken,
      'refreshToken': credential.refreshToken,
      if (credential.cookie != null) 'cookie': credential.cookie,
    });
    try {
      await _storage.write(key: _key(accountId), value: raw);
    } catch (error) {
      throw CredentialStoreException('write', accountId, error);
    }
  }

  @override
  Future<void> delete(String accountId) async {
    try {
      await _storage.delete(key: _key(accountId));
    } catch (error) {
      throw CredentialStoreException('delete', accountId, error);
    }
  }

  Credential _decode(String raw) {
    final json = jsonDecode(raw) as Map<String, dynamic>;
    if (json['v'] != schemaVersion) {
      throw const FormatException('unsupported credential schema version');
    }
    final accessToken = json['accessToken'];
    final refreshToken = json['refreshToken'];
    if (accessToken is! String || refreshToken is! String) {
      throw const FormatException('credential payload is incomplete');
    }
    return Credential(
      accessToken: accessToken,
      refreshToken: refreshToken,
      cookie: json['cookie'] as String?,
    );
  }
}

/// Write-through in-memory cache over [CredentialStore] that eliminates
/// repeated Keystore / Keychain IPC and JSON decoding on authenticated API
/// requests while preserving persistent writes as the source of truth.
class CachingCredentialStore implements CredentialStore {
  CachingCredentialStore(this._inner);

  final CredentialStore _inner;
  final Map<String, Credential?> _cache = {};
  final Map<String, _InFlightRead> _inFlight = {};
  final Map<String, int> _versions = {};

  int _bump(String accountId) {
    final next = (_versions[accountId] ?? 0) + 1;
    _versions[accountId] = next;
    return next;
  }

  @override
  Future<Credential?> read(String accountId) async {
    if (_cache.containsKey(accountId)) return _cache[accountId];
    final pending = _inFlight[accountId];
    if (pending != null) return pending.future;
    final version = _versions[accountId] ?? 0;
    final entry = _InFlightRead(_inner.read(accountId));
    _inFlight[accountId] = entry;
    try {
      final credential = await entry.future;
      if ((_versions[accountId] ?? 0) == version) {
        _cache[accountId] = credential;
      }
      return credential;
    } finally {
      if (identical(_inFlight[accountId], entry)) {
        _inFlight.remove(accountId);
      }
    }
  }

  Future<void> _mutate(
    String accountId,
    Future<void> Function() op,
    Credential? committedValue,
  ) async {
    final startVersion = _bump(accountId);
    _inFlight.remove(accountId);
    _cache.remove(accountId);
    try {
      await op();
    } catch (_) {
      _bump(accountId);
      _inFlight.remove(accountId);
      _cache.remove(accountId);
      rethrow;
    }
    final unchanged = (_versions[accountId] ?? 0) == startVersion;
    _bump(accountId);
    _inFlight.remove(accountId);
    if (unchanged) {
      _cache[accountId] = committedValue;
    } else {
      _cache.remove(accountId);
    }
  }

  @override
  Future<void> write(String accountId, Credential credential) =>
      _mutate(accountId, () => _inner.write(accountId, credential), credential);

  @override
  Future<void> delete(String accountId) =>
      _mutate(accountId, () => _inner.delete(accountId), null);
}

class _InFlightRead {
  _InFlightRead(this.future);
  final Future<Credential?> future;
}
