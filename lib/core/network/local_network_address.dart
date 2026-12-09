import 'dart:io';

import 'package:parfait_native/parfait_native.dart' as native;

/// Whether Android 17 treats [address] as local network: an app that
/// targets 37 needs the "nearby devices" permission to reach it, and
/// without it a TCP connect hangs until it times out.
///
/// The ranges follow the platform's definition: RFC 1918, link-local,
/// CGNAT (100.64/10), multicast and broadcast; on IPv6 link-local, unique
/// local (fc00::/7) and multicast. Loopback is not local network. An
/// IPv4-mapped IPv6 address (::ffff:a.b.c.d) is judged by its IPv4 part.
bool isLocalNetworkAddress(InternetAddress address) =>
    native.netIsLocalNetworkIp(rawBytes: address.rawAddress);

/// A request to [host] stopped before connecting: the host is on the local
/// network and the app may not reach it.
class LocalNetworkBlocked implements Exception {
  const LocalNetworkBlocked(this.host);

  /// A host the user configured (image source, DoH, LLM, proxy); not
  /// secret.
  final String host;

  @override
  String toString() => 'LocalNetworkBlocked($host)';
}
