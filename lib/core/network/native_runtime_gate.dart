/// Global readiness gate for the native `parfait-net` Rust runtime.
///
/// [main] starts `ParfaitTransport.init()` before building widgets, and
/// every native exit waits on [ready] before invoking FFI.
class NativeRuntimeGate {
  NativeRuntimeGate._();

  static Future<void>? ready;
}
