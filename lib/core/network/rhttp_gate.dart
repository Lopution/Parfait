/// Global readiness gate for the native `parfait-net` Rust transport.
///
/// [main] starts `ParfaitTransport.init()` before building widgets, and
/// every network exit waits on [ready] before creating a client.
class RhttpGate {
  RhttpGate._();

  static Future<void>? ready;
}
