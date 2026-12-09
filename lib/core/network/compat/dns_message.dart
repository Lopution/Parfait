/// Minimal RFC 1035 wire codec for the subset of DNS messages used by the
/// strict DoH resolver: one question, A/AAAA answers, TTLs, truncation and
/// error status. Delegates wire parsing/encoding to `parfait_native`.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:parfait_native/parfait_native.dart' as native;

/// A parsed DNS question (QNAME + QTYPE).
class DnsQuestion {
  const DnsQuestion({required this.name, required this.type});

  final String name;
  final int type;
}

/// A single resource record from the answer section. Non-address record
/// types are carried opaquely (the strict resolver ignores them), except
/// HTTPS records (type 65) whose rdata is retained for ECH config parsing.
class DnsAnswer {
  const DnsAnswer({
    required this.name,
    required this.type,
    required this.ttl,
    this.address,
    this.rdata,
  });

  final String name;
  final int type;
  final int ttl;
  final InternetAddress? address;

  /// Raw RDATA for non-A/AAAA records (only kept for type 65 HTTPS so the
  /// SvcParams can be parsed). Null for A/AAAA answers.
  final Uint8List? rdata;
}

/// A decoded DNS response.
class DnsResponse {
  const DnsResponse({
    required this.id,
    required this.isTruncated,
    required this.rcode,
    required this.question,
    required this.answers,
    required this.rawSize,
  });

  final int id;
  final bool isTruncated;
  final int rcode;

  /// The question echoed by the server (may be empty on FORMERR).
  final DnsQuestion? question;
  final List<DnsAnswer> answers;
  final int rawSize;

  bool get isOk => rcode == 0;

  /// Address-bearing answers (A/AAAA) for the asked name.
  List<DnsAnswer> get addressAnswers =>
      answers.where((a) => a.address != null).toList(growable: false);
}

class DnsCodecException implements Exception {
  const DnsCodecException(this.message);

  final String message;

  @override
  String toString() => 'DnsCodecException: $message';
}

Never _rethrowDnsError(native.DnsFfiError error) {
  switch (error.kind) {
    case native.DnsFfiErrorKind.invalidArgument:
      throw ArgumentError(error.message);
    case native.DnsFfiErrorKind.codec:
      throw DnsCodecException(error.message);
  }
}

/// Encodes one query for [name] of [type] (1 = A, 28 = AAAA) with [id].
Uint8List encodeQuery({
  required int id,
  required String name,
  int type = 1,
  bool recursionDesired = true,
}) {
  try {
    return native.netDnsEncodeQuery(
      id: id,
      name: name,
      qtype: type,
      recursionDesired: recursionDesired,
    );
  } on native.DnsFfiError catch (error) {
    _rethrowDnsError(error);
  }
}

/// Decodes a response payload (the body of `application/dns-message`).
DnsResponse decodeResponse(Uint8List bytes) {
  try {
    final dto = native.netDnsDecodeResponse(bytes: bytes);
    return DnsResponse(
      id: dto.id,
      isTruncated: dto.isTruncated,
      rcode: dto.rcode,
      question: dto.question == null
          ? null
          : DnsQuestion(name: dto.question!.name, type: dto.question!.qtype),
      answers: [
        for (final a in dto.answers)
          DnsAnswer(
            name: a.name,
            type: a.rtype,
            ttl: a.ttl,
            address: a.addressBytes == null
                ? null
                : InternetAddress.fromRawAddress(a.addressBytes!),
            rdata: a.rdata,
          ),
      ],
      rawSize: dto.rawSize,
    );
  } on native.DnsFfiError catch (error) {
    _rethrowDnsError(error);
  }
}

/// One parsed SvcParam from an HTTPS record's RDATA (RFC 9460 §2.2).
class HttpsSvcParam {
  const HttpsSvcParam({required this.key, required this.value});

  final int key;
  final Uint8List value;
}

/// Parses the SvcParams of an HTTPS (type 65) RDATA payload.
List<HttpsSvcParam> parseHttpsSvcParams(Uint8List rdata) {
  try {
    return [
      for (final p in native.netDnsParseHttpsSvcParams(rdata: rdata))
        HttpsSvcParam(key: p.key, value: p.value),
    ];
  } on native.DnsFfiError catch (error) {
    _rethrowDnsError(error);
  }
}

/// Extracts the ECH config list bytes (SvcParam key 5) from an HTTPS
/// record's RDATA. Returns null when the parameter is absent.
Uint8List? echConfigFromHttpsRdata(Uint8List rdata) {
  try {
    return native.netDnsEchConfigFromHttpsRdata(rdata: rdata);
  } on native.DnsFfiError catch (error) {
    _rethrowDnsError(error);
  }
}

/// Extracts the ipv4hint addresses (SvcParam key 4) from an HTTPS record's
/// RDATA. Empty when absent or malformed.
List<InternetAddress> ipv4HintFromHttpsRdata(Uint8List rdata) {
  try {
    return [
      for (final raw in native.netDnsIpv4HintsFromHttpsRdata(rdata: rdata))
        InternetAddress.fromRawAddress(raw),
    ];
  } on native.DnsFfiError catch (error) {
    _rethrowDnsError(error);
  }
}
