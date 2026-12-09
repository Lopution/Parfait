//! Pure-Rust Pixiv networking constants, destination allowlists, DNS/ECH wire
//! codec, image route scoring, range parsing, and rate-limit cooldown state.
//!
//! Zero async runtime, socket, or Flutter dependencies: every module here is
//! deterministic and reusable across Flutter, CLI, and native shells.

pub mod destination;
pub mod dns;
pub mod identity;
pub mod range;
pub mod rate_limit;
pub mod scores;
