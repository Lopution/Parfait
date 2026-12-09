//! Flutter-independent core library for Parfait.
//!
//! This crate intentionally carries zero Flutter, FRB, JNI, or UI framework
//! dependencies so the same core can power Flutter frontends, native desktop
//! shells, CLIs, and headless tests.

pub mod auth;
pub mod host;
pub mod media;
pub mod net;
pub mod recommend;
pub mod ugoira;
