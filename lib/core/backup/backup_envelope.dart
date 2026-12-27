import 'dart:convert';

import '../history/history_models.dart';
import '../mute/mute_models.dart';
import '../network/data_worker.dart';
import '../recommendation/recommendation_models.dart';

BackupEnvelope _parseBackupEnvelope(List<int> bytes) =>
    BackupEnvelope.parse(bytes);

List<int> _encodeBackupEnvelope(BackupEnvelope envelope) => envelope.encode();

/// How imported data is combined with the current account's state.
enum BackupImportStrategy {
  /// Local mute tags, users and works union (preserving existing metadata),
  /// history upserts keeping the newer `last_viewed_at`, and settings stay
  /// untouched.
  merge,

  /// Settings overwrite, local mute tags, users and works are replaced by the
  /// imported sets, and history is cleared for the current account before
  /// reinserting.
  overwrite,
}

/// Public, user-presentable import failure: the file is not a usable
/// `pixivfunc.backup.v1` payload.
class BackupImportException implements Exception {
  const BackupImportException(this.code, this.publicMessage, {this.cause});

  final BackupImportErrorCode code;
  final String publicMessage;
  final Object? cause;

  @override
  String toString() => 'BackupImportException(${code.name})';
}

enum BackupImportErrorCode {
  notJson,
  unknownSchema,
  malformedField,

  /// Apply-time failure: mutes and history are account-scoped, so an
  /// import with no signed-in account has no boundary to land in.
  accountRequired,
}

/// Versioned backup document covering settings, the effective mute set and
/// the local browsing history of one account.
///
/// `settings` stays a raw `AppSettings.toJson()` map: per-field validation
/// lives in `AppSettings.fromJson`, so a damaged setting degrades to the
/// current value instead of rejecting the whole file. Credentials never
/// enter this document — `AppSettings.toJson` carries `SecretSettingRef`
/// ids only.
class BackupEnvelope {
  const BackupEnvelope({
    required this.exportedAt,
    this.accountId,
    required this.settings,
    this.muteTags = const {},
    this.muteUsers = const [],
    this.muteWorks = const {},
    this.history = const [],
    this.recommendation,
  });

  static const schema = 'pixivfunc.backup.v1';
  static const mimeType = 'application/json';

  /// Largest accepted document. History rows are bounded display records;
  /// anything past this is not a plausible export.
  static const maxEncodedLength = 64 * 1024 * 1024;

  final DateTime exportedAt;

  /// The account that produced the file. Informational only — imported
  /// mutes and history always land inside the *current* account boundary.
  final String? accountId;

  final Map<String, dynamic> settings;
  final Set<String> muteTags;
  final List<MutedUser> muteUsers;

  /// Keyed by illust id.
  final Map<int, MutedWork> muteWorks;
  final List<HistoryRecord> history;

  /// Optional recommendation preferences (soft dislikes & suppressions).
  /// `null` when absent from a legacy backup file (never wipes local data on
  /// overwrite).
  final RecommendationBackupData? recommendation;

  static String fileName(DateTime now) {
    String two(int value) => value.toString().padLeft(2, '0');
    return 'parfait-backup-'
        '${now.year}${two(now.month)}${two(now.day)}-'
        '${two(now.hour)}${two(now.minute)}.json';
  }

  Map<String, Object?> toJson() => {
    'schema': schema,
    'exportedAt': exportedAt.toUtc().toIso8601String(),
    if (accountId != null) 'accountId': accountId,
    'settings': settings,
    'mutes': {
      'tags': muteTags.toList()..sort(),
      'users': [
        for (final user in muteUsers)
          {
            'userId': user.userId,
            'name': user.name,
            if (user.account != null) 'account': user.account,
          },
      ]..sort((a, b) => (a['userId'] as int).compareTo(b['userId'] as int)),
      'works': [
        for (final id in muteWorks.keys.toList()..sort())
          muteWorks[id]!.toJson(),
      ],
    },
    'history': [for (final record in history) record.toColumns()],
    if (recommendation != null) 'recommendation': recommendation!.toJson(),
  };

  /// Parses a file body. Every structural failure maps to one public
  /// [BackupImportException] — the file either is a well-formed v1
  /// document or it is not imported at all.
  factory BackupEnvelope.parse(List<int> bytes) {
    if (bytes.isEmpty || bytes.length > maxEncodedLength) {
      throw const BackupImportException(
        BackupImportErrorCode.notJson,
        'not a Parfait backup file',
      );
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(bytes));
    } on Object catch (error) {
      throw BackupImportException(
        BackupImportErrorCode.notJson,
        'file is not valid JSON',
        cause: error,
      );
    }
    if (decoded is! Map<String, dynamic>) {
      throw const BackupImportException(
        BackupImportErrorCode.notJson,
        'backup root is not an object',
      );
    }
    if (decoded['schema'] != schema) {
      throw const BackupImportException(
        BackupImportErrorCode.unknownSchema,
        'unsupported backup schema',
      );
    }

    final exportedAtRaw = decoded['exportedAt'];
    final exportedAt = exportedAtRaw is String
        ? DateTime.tryParse(exportedAtRaw)
        : null;
    if (exportedAt == null) {
      throw const BackupImportException(
        BackupImportErrorCode.malformedField,
        'exportedAt is missing or invalid',
      );
    }

    final accountId = decoded['accountId'];
    if (accountId != null && accountId is! String) {
      throw const BackupImportException(
        BackupImportErrorCode.malformedField,
        'accountId must be a string',
      );
    }

    final settings = decoded['settings'];
    if (settings != null && settings is! Map<String, dynamic>) {
      throw const BackupImportException(
        BackupImportErrorCode.malformedField,
        'settings must be an object',
      );
    }

    final mutes = decoded['mutes'];
    if (mutes != null && mutes is! Map<String, dynamic>) {
      throw const BackupImportException(
        BackupImportErrorCode.malformedField,
        'mutes must be an object',
      );
    }
    final mutesMap = mutes as Map<String, dynamic>? ?? const {};

    final historyRaw = decoded['history'];
    if (historyRaw != null && historyRaw is! List) {
      throw const BackupImportException(
        BackupImportErrorCode.malformedField,
        'history must be a list',
      );
    }

    final recommendation = decoded.containsKey('recommendation')
        ? _readRecommendation(decoded['recommendation'])
        : null;

    return BackupEnvelope(
      exportedAt: exportedAt,
      accountId: accountId as String?,
      settings: settings as Map<String, dynamic>? ?? const {},
      muteTags: _readTags(mutesMap['tags']),
      muteUsers: _readUsers(mutesMap['users']),
      muteWorks: mutesMap.containsKey('works')
          ? _readWorks(mutesMap['works'], 'works')
          : _readWorks(mutesMap['workIds'], 'workIds'),
      history: _readHistory(historyRaw as List? ?? const []),
      recommendation: recommendation,
    );
  }

  List<int> encode() => utf8.encode(jsonEncode(toJson()));

  /// Parses [bytes] off the UI isolate via [worker].
  static Future<BackupEnvelope> parseOn(DataWorker worker, List<int> bytes) =>
      worker.run(_parseBackupEnvelope, bytes, label: 'backup.parse');

  /// Encodes this document off the UI isolate via [worker].
  Future<List<int>> encodeOn(DataWorker worker) =>
      worker.run(_encodeBackupEnvelope, this, label: 'backup.encode');

  static Set<String> _readTags(Object? raw) {
    if (raw == null) return const {};
    if (raw is! List) throw _field('mutes.tags must be a list');
    return {
      for (final tag in raw)
        tag is String
            ? tag
            : throw _field('mutes.tags entries must be strings'),
    };
  }

  static List<MutedUser> _readUsers(Object? raw) {
    if (raw == null) return const [];
    if (raw is! List) throw _field('mutes.users must be a list');
    return [
      for (final entry in raw)
        entry is Map
            ? MutedUser(
                userId: entry['userId'] is num
                    ? (entry['userId'] as num).toInt()
                    : throw _field('mutes.users[].userId must be a number'),
                name: entry['name'] is String
                    ? entry['name'] as String
                    : throw _field('mutes.users[].name must be a string'),
                account: entry['account'] as String?,
              )
            : throw _field('mutes.users entries must be objects'),
    ];
  }

  /// `works` holds `{id, title, thumbnailUrl}` objects; files from before
  /// titles were kept have bare ids under `workIds`. Either entry shape is
  /// accepted under either name.
  static Map<int, MutedWork> _readWorks(Object? raw, String name) {
    if (raw == null) return const {};
    if (raw is! List) throw _field('mutes.$name must be a list');
    final works = <int, MutedWork>{};
    for (final entry in raw) {
      try {
        final work = MutedWork.fromJson(entry);
        works[work.illustId] = work;
      } on FormatException catch (error) {
        throw _field('mutes.$name: ${error.message}');
      }
    }
    return works;
  }

  static List<HistoryRecord> _readHistory(List<Object?> raw) {
    return [
      for (final entry in raw)
        entry is Map<String, dynamic>
            ? _readHistoryRow(entry)
            : throw _field('history entries must be objects'),
    ];
  }

  static HistoryRecord _readHistoryRow(Map<String, dynamic> row) {
    try {
      // Refused here, before an import writes anything.
      return HistoryRecord.fromRow(row)..checkStorable();
    } on Object catch (error) {
      throw BackupImportException(
        BackupImportErrorCode.malformedField,
        'history entry is malformed',
        cause: error,
      );
    }
  }

  static RecommendationBackupData? _readRecommendation(Object? raw) {
    if (raw == null) return null;
    if (raw is! Map<String, dynamic>) {
      throw _field('recommendation must be an object');
    }
    final dislikesRaw = raw['softDislikes'];
    if (dislikesRaw != null && dislikesRaw is! List) {
      throw _field('recommendation.softDislikes must be a list');
    }
    final suppressionsRaw = raw['suppressions'];
    if (suppressionsRaw != null && suppressionsRaw is! List) {
      throw _field('recommendation.suppressions must be a list');
    }
    final dislikes = <SoftDislikeEntry>[];
    for (final entry in (dislikesRaw as List? ?? const [])) {
      if (entry is! Map<String, dynamic>) {
        throw _field('recommendation.softDislikes entries must be objects');
      }
      dislikes.add(_readSoftDislike(entry));
    }
    final suppressions = <ProfileSuppression>[];
    for (final entry in (suppressionsRaw as List? ?? const [])) {
      if (entry is! Map<String, dynamic>) {
        throw _field('recommendation.suppressions entries must be objects');
      }
      suppressions.add(_readSuppression(entry));
    }
    return RecommendationBackupData(
      softDislikes: dislikes,
      suppressions: suppressions,
    );
  }

  static SoftDislikeEntry _readSoftDislike(Map<String, dynamic> row) {
    try {
      final key = row['targetKey'];
      final label = row['displayLabel'];
      final penalty = row['penalty'];
      final createdRaw = row['createdAt'];
      final createdAt = createdRaw is String
          ? DateTime.tryParse(createdRaw)
          : null;
      if (key is! String ||
          key.isEmpty ||
          label is! String ||
          penalty is! num ||
          !penalty.isFinite ||
          penalty <= 0 ||
          createdAt == null) {
        throw const FormatException('invalid softDislike fields');
      }
      return SoftDislikeEntry(
        contentType: RecommendationContentType.fromStorage(row['contentType']),
        targetKind: SoftDislikeTargetKind.fromStorage(row['targetKind']),
        targetKey: key,
        displayLabel: label,
        penalty: penalty.toDouble(),
        createdAt: createdAt.toUtc(),
      );
    } on Object catch (error) {
      throw BackupImportException(
        BackupImportErrorCode.malformedField,
        'recommendation softDislike entry is malformed',
        cause: error,
      );
    }
  }

  static ProfileSuppression _readSuppression(Map<String, dynamic> row) {
    try {
      final key = row['targetKey'];
      final label = row['displayLabel'];
      final createdRaw = row['createdAt'];
      final createdAt = createdRaw is String
          ? DateTime.tryParse(createdRaw)
          : null;
      if (key is! String ||
          key.isEmpty ||
          label is! String ||
          createdAt == null) {
        throw const FormatException('invalid suppression fields');
      }
      return ProfileSuppression(
        contentType: RecommendationContentType.fromStorage(row['contentType']),
        targetKind: ProfileSuppressionKind.fromStorage(row['targetKind']),
        targetKey: key,
        displayLabel: label,
        createdAt: createdAt.toUtc(),
      );
    } on Object catch (error) {
      throw BackupImportException(
        BackupImportErrorCode.malformedField,
        'recommendation suppression entry is malformed',
        cause: error,
      );
    }
  }

  static BackupImportException _field(String message) =>
      BackupImportException(BackupImportErrorCode.malformedField, message);
}
