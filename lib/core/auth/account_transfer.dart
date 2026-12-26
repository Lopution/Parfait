import 'package:parfait_native/parfait_native.dart' as native;

import 'account.dart';
import 'credential.dart';

/// Publicly observable outcomes of the account-transfer boundary.
enum AccountTransferErrorCode {
  corrupt('accountTransferCorrupt'),
  credentialInvalid('accountTransferCredentialInvalid'),
  verificationUnavailable('accountTransferVerificationUnavailable'),
  noUsableAccount('accountTransferNoAccount'),
  credentialUnavailable('accountTransferCredentialUnavailable'),
  clipboardUnavailable('accountTransferClipboardUnavailable'),
  storageFailure('accountTransferStorageFailure');

  const AccountTransferErrorCode(this.labelKey);

  final String labelKey;
}

/// Safe, bounded error for the clipboard transfer flow.
///
/// [cause] is retained for an owning caller that needs diagnostics, but is
/// deliberately omitted from [toString] so platform errors cannot become a
/// credential or clipboard-content log sink.
class AccountTransferException implements Exception {
  const AccountTransferException(this.code, this.publicMessage, {this.cause});

  final AccountTransferErrorCode code;
  final String publicMessage;
  final Object? cause;

  @override
  String toString() => 'AccountTransferException(${code.name})';
}

/// The minimum account information needed to bind a transfer to the server
/// identity. Display name, mail address and image URLs are intentionally not
/// trusted from the clipboard; the verifier obtains fresh metadata.
class TransferAccountPayload {
  const TransferAccountPayload({
    required this.accountId,
    required this.userId,
    required this.credential,
  });

  final String accountId;
  final int userId;
  final Credential credential;

  Map<String, Object?> toJson() => {
    'accountId': accountId,
    'userId': userId,
    'credential': {
      'accessToken': credential.accessToken,
      'refreshToken': credential.refreshToken,
      if (credential.cookie != null) 'cookie': credential.cookie,
    },
  };
}

/// Versioned account-transfer envelope backed by `parfait-core::auth::transfer`.
///
/// This is a transparent transport format: it carries the credential in the
/// clear and offers no authenticity or confidentiality. The SHA-256 field only
/// detects a truncated or edited paste. Anything that arrives here is proven
/// or rejected by the server-side verifier, never by this parser.
class TransferEnvelope {
  const TransferEnvelope._({
    required this.version,
    required this.payloadType,
    required this.payload,
    required this.checksum,
  });

  factory TransferEnvelope._fromDto(native.TransferEnvelopeDto dto) =>
      TransferEnvelope._(
        version: dto.version,
        payloadType: dto.payloadType,
        payload: TransferAccountPayload(
          accountId: dto.accountId,
          userId: dto.userId,
          credential: Credential(
            accessToken: dto.accessToken,
            refreshToken: dto.refreshToken,
            cookie: dto.cookie,
          ),
        ),
        checksum: dto.checksum,
      );

  static const int currentVersion = 2;
  static const int maxEncodedLength = 32 * 1024;

  final int version;
  final String payloadType;
  final TransferAccountPayload payload;
  final String checksum;

  factory TransferEnvelope.create({
    required Account account,
    required Credential credential,
  }) => TransferEnvelope._fromDto(
    native.authTransferCreateEnvelope(
      accountId: account.id,
      userId: account.userId,
      accessToken: credential.accessToken,
      refreshToken: credential.refreshToken,
      cookie: credential.cookie,
    ),
  );

  /// Parses the base64 representation copied to the clipboard. Every failure
  /// is the same user-visible outcome: this text is not a usable transfer.
  factory TransferEnvelope.parse(String encoded) {
    try {
      return TransferEnvelope._fromDto(
        native.authTransferParseEnvelope(encoded: encoded),
      );
    } on native.TransferFfiError catch (error) {
      throw AccountTransferException(
        AccountTransferErrorCode.corrupt,
        error.message,
      );
    }
  }

  String encode() => native.authTransferEncodeEnvelope(
    accountId: payload.accountId,
    userId: payload.userId,
    accessToken: payload.credential.accessToken,
    refreshToken: payload.credential.refreshToken,
    cookie: payload.credential.cookie,
  );

  Map<String, Object?> toJson() => {
    'version': version,
    'payloadType': payloadType,
    'payload': payload.toJson(),
    'checksum': checksum,
  };

  @override
  String toString() =>
      'TransferEnvelope(version: $version, type: $payloadType)';
}

/// Recognized account-transfer input parsed from clipboard or manual paste.
sealed class ParsedTransferInput {
  const ParsedTransferInput();
}

final class TransferEnvelopeInput extends ParsedTransferInput {
  const TransferEnvelopeInput(this.envelope);
  final TransferEnvelope envelope;
}

final class TransferRefreshTokenInput extends ParsedTransferInput {
  const TransferRefreshTokenInput(this.refreshToken);
  final String refreshToken;
}

/// Parses Parfait v2 [TransferEnvelope] strings, peer JSON credential exports
/// (`refresh_token` / `refreshToken`), or bare Pixiv `refresh_token` strings.
ParsedTransferInput parseTransferInput(String raw) {
  try {
    final dto = native.authTransferParseInput(raw: raw);
    return switch (dto.kind) {
      native.ParsedTransferInputKindDto.envelope => TransferEnvelopeInput(
        TransferEnvelope._fromDto(dto.envelope!),
      ),
      native.ParsedTransferInputKindDto.refreshToken =>
        TransferRefreshTokenInput(dto.refreshToken!),
    };
  } on native.TransferFfiError catch (error) {
    throw AccountTransferException(
      AccountTransferErrorCode.corrupt,
      error.message,
    );
  }
}

/// Non-throwing variant of [parseTransferInput] for paste-dialog routing.
ParsedTransferInput? tryParseTransferInput(String raw) {
  try {
    return parseTransferInput(raw);
  } on AccountTransferException {
    return null;
  }
}
