//! FRB runtime initialization (no JNI/platform-verifier setup needed: `parfait-net`
//! verifies exclusively against bundled `webpki-root-certs` per `RHTTP-07`).

#[flutter_rust_bridge::frb(init)]
pub fn init_app() {
    flutter_rust_bridge::setup_default_user_utils();
}
