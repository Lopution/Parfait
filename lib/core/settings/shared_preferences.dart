import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Single owner of the app-wide [SharedPreferencesAsync] instance (C5b).
///
/// Production code never constructs a preferences instance directly; stores
/// receive one through their constructor from a provider that watches this.
/// Pre-`runApp` bootstrap code (before [ProviderScope] exists) uses
/// [createSharedPreferences]. Tests override [sharedPreferencesProvider] or
/// inject an in-memory implementation.
SharedPreferencesAsync createSharedPreferences() => SharedPreferencesAsync();

final sharedPreferencesProvider = Provider<SharedPreferencesAsync>(
  (ref) => createSharedPreferences(),
);
