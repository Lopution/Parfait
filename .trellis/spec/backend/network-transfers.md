---
prefix: NET
applies_to:
  - lib/core/network/pixiv_http_client.dart
  - lib/core/network/http_client_providers.dart
  - lib/core/network/api_error.dart
  - lib/core/network/local_network_address.dart
  - lib/core/network/compat/network_policy.dart
  - lib/core/network/compat/network_probe.dart
  - lib/core/network/compat/pixiv_network_factory.dart
  - lib/core/network/compat/policy_download_transport.dart
  - lib/core/network/compat/secure_resolver.dart
  - lib/core/network/compat/dns_message.dart
  - rust/crates/parfait-net/src/policy/**
  - lib/core/download/**
  - lib/core/image/image_worker.dart
  - lib/core/image/native_image_worker_backend.dart
  - lib/core/image/image_worker_providers.dart
  - lib/core/platform/local_network.dart
  - lib/core/settings/network_endpoint_validation.dart
reviewed: 2026-12-09
---

# Network auth, clients, diagnostics and continued transfers

## Auth, rate limits and cancellation

### NET-08 Refresh on 401 or 400 invalid_grant, once per account
- **Rule:** Refresh runs on 401 or 400 containing `invalid_grant` (never plain 400), coalesced per account. POST replays once after refresh only when `allowAuthReplay: true` (bookmark, follow, comment). Requests stay bound to their starting account across switches; removed/signed-out accounts never refresh.
- **Why:** `/v1/illust/recommended` returns 400 `invalid_grant` on expiry; unpinned requests replayed Account A writes with Account B tokens.
- **Check:** `test/pixiv_http_client_test.dart` "plain 400 without invalid_grant never triggers refresh" "opt-in POST surfaces a second 401 without another replay" "a request keeps its account through a switch, its refresh too", `test/token_refresh_gate_test.dart` "20 concurrent callers share exactly one refresh per account"
- **Code:** `lib/core/network/pixiv_http_client.dart`, `lib/core/network/http_client_providers.dart`

### NET-09 Rate limits pause reads, not writes
- **Rule:** 429 maps to `ApiRateLimited` with `Retry-After`; reads respect the cooldown scoped per `accountId` while writes still proceed.
- **Why:** Hammering reads after 429 extended bans; global cooldowns blocked switched accounts.
- **Check:** `test/pixiv_http_client_test.dart` "429, server, parse and transport failures map to errors, no retry" "after a 429 reads wait out the cooldown; posts still go" "a 429 cooldown scopes to the rate-limited account across switches"
- **Code:** `lib/core/network/pixiv_http_client.dart`

### NET-10 Identical GETs share one flight
- **Rule:** Uncancelled GETs coalesce only when URI and bearer token match; cancellable calls stay independent and responses are never cached post-completion.
- **Why:** Simultaneous widget mounts doubled load while response caching would break pull-to-refresh.
- **Check:** `test/pixiv_http_client_test.dart` "concurrent identical GETs share one transport flight"
- **Code:** `lib/core/network/pixiv_http_client.dart`

### NET-17 A blocked local address fails before connecting
- **Rule:** On Android 17, user-configured hosts resolving to local networks request `ACCESS_LOCAL_NETWORK` via the system dialog once per host set; while pending or denied, policy, DoH, ECH, LLM, and login WebView fail immediately with `LocalNetworkBlocked` (`ErrorCategory.localNetwork`) without connecting. DoH and ECH endpoints also require HTTPS without userinfo or loopback/localhost hosts and enforce `blockedHosts` on both DoH and ECH queries before sending. Built-in hosts are never checked. Known gap: requests are not held back while the first check after settings load or change runs (at most 3 s).
- **Why:** User decision: fail immediately with the system permission dialog rather than hanging until TCP timeout; unvalidated DoH/ECH overrides could downgrade DNS to HTTP or probe loopback/blocked local hosts.
- **Check:** `test/local_network_test.dart` "configured local hosts ask once; denied, none connects", `test/doh_resolver_test.dart` "a blocked local endpoint is skipped without a request" "rejects http, userinfo, and loopback endpoints and blocks ECH hosts"
- **Code:** `lib/core/platform/local_network.dart`, `lib/core/network/local_network_address.dart`, `lib/core/network/compat/secure_resolver.dart`, `lib/core/settings/network_endpoint_validation.dart`, `android/app/src/main/kotlin/io/github/lopution/parfait/LocalNetworkChannel.kt`

### NET-18 A cancelled body's late error is dropped
- **Rule:** Rust `idle_guard` and `ParfaitPolicyHttp` drop late cancel errors from aborted streams and resolve cancellation immediately without waiting on upstream teardown; Dart stream teardown uses `.cancel().ignore()` or `unawaited(close())` rather than blocking on unlistened streams.
- **Why:** Uncaught late native errors crashed callers and delayed stall detection by 15–30 s, while awaiting `close()` on an unlistened Dart `StreamController` deadlocks teardown.
- **Check:** `rust/crates/parfait-net/src/policy/idle_guard.rs` "idle_guard_times_out_stalled_body_and_aborts_token" "idle_guard_cancel_resolves_immediately_and_marks_abandoned_before_stall" "idle_guard_cancel_after_body_stall_reports_failed"
- **Code:** `rust/crates/parfait-net/src/policy/idle_guard.rs`, `plugins/parfait_native/lib/src/policy.dart`, `lib/core/network/compat/network_policy.dart`

## Clients and diagnostics

### NET-11 Pixiv traffic goes only through the policy stack
- **Rule:** Pixiv API/OAuth (`PixivNetworkFactory`), images (`ParfaitImagePipeline`), downloads (`PolicyDownloadTransport`), Ugoira ZIP fetches (`UgoiraRepository`), auto-source probes (`AutoImageSource`), and single-route diagnostics (`NetworkProbePage` via isolated `probeRoute`) all run over the single shared `ParfaitNetworkPolicy` pool; third-party services use `thirdPartyHttpClientProvider`; DoH uses `resolverHttpClientProvider`.
- **Why:** Bypassing the policy broke blocked networks, duplicate pools wasted TLS handshakes and drifted route memory, and third-party hosts inside the policy failed registry checks.
- **Check:** `rust/crates/parfait-net/tests/policy_integration.rs` "shared_policy_routes_api_and_images_and_refused_oauth_post_advances_once" "probe_route_executes_single_route_without_fallback_or_mutating_policy_state"
- **Code:** `lib/core/network/http_client_providers.dart`, `lib/core/network/compat/pixiv_network_factory.dart`, `lib/core/network/compat/policy_download_transport.dart`, `rust/crates/parfait-net/src/policy/probe.rs`

### NET-12 The image worker never persists routes
- **Rule:** The Rust image pipeline (`ParfaitImagePipeline`) runs directly over the single shared process-wide `Arc<ParfaitNetworkPolicy>` (zero Dart worker isolate, zero `SendPort` protocol, and zero duplicate policy/resolver/pool state) and never writes `SharedPreferences` directly. Learned routes, score samples, range marks, front discoveries, and proven origins drain via `drain_side_effects()` into main-isolate preference stores (sole preference writer) tagged with their network identity, with fresh Rust discoveries outranking stale reseed configs.
- **Why:** Single-writer preference ownership avoids clobbered writes, and sharing one process-wide `Arc<ParfaitNetworkPolicy>` eliminates redundant cold-start ECH/DoH lookups and duplicate connection pools between API, downloads, and images.
- **Check:** `test/image_worker_host_test.dart` "route samples go back to the main isolate under their network", `test/route_discovery_test.dart` "the worker sends its discoveries home, and a config sent before the main isolate heard of one does not undo it"
- **Code:** `lib/core/image/native_image_worker_backend.dart`, `lib/core/image/image_worker_providers.dart`, `rust/crates/parfait-net/src/image_pipeline/orchestrator.rs`, `lib/core/network/compat/route_kind_store.dart`, `lib/core/network/compat/image_route_score_store.dart`

### NET-13 Diagnostics and errors carry no secrets
- **Rule:** Route diagnostics carry only host, purpose, route, DNS source, IP family, failure, latency, and revision (no queries, cookies, tokens, bodies, or full IPs). Error details clamp body snippets without credentials; DNS discrepancies stay secondary when ECH/no-SNI succeeds.
- **Why:** Diagnostics are pasted into public bug reports.
- **Check:** `test/restricted_compat_network_test.dart` "diagnostics contain route metadata but no URL or credential material", `test/pixiv_http_client_test.dart` "error objects never embed tokens or authorization material", `test/network_probe_test.dart` "DNS discrepancy does not hide a working ECH transport"
- **Code:** `lib/core/network/compat/network_probe.dart`, `lib/core/network/api_error.dart`

### NET-14 Protocol tests use checked-in bytes
- **Rule:** DNS and TLS parser tests use repository-owned fixtures or builders, never local captures or live network calls.
- **Why:** Machine-local captures break CI and other checkouts.
- **Check:** `test/doh_resolver_test.dart` "resolves a host to its public address via DoH wire format" "TTL is clamped to the configured bounds"
- **Code:** `lib/core/network/compat/dns_message.dart`

## Continued transfers

### NET-15 A continuation appends only the same file
- **Rule:** Originals, downloads, and Ugoira ZIPs run one connection at a time through Rust `execute_continued_fetch_from` (`bytes=N-`; only 206 with total continues, while an initial 200 is consumed as a complete file). Continuations send `If-Range` with the first ETag and require 206 matching offset and total (else terminal `ContinuedFetchMismatch`). A 200 to a continuation without `If-Range` marks the candidate range-ignoring per network and retries elsewhere without consuming its bytes. All ranges of a transfer share one route pin.
- **Why:** Mismatched ranges corrupted files, and parallel range splitting lost to single-connection streaming on every measured network.
- **Check:** `rust/crates/parfait-net/tests/continued_fetch_parity.rs` "continuations_send_if_range_and_reject_200_or_shifted_range_or_overshoot" "continuation_200_without_if_range_retries_elsewhere_or_fails_if_always_200" "streams_1b_1mib_and_10_5mib_on_single_connection" "cancelling_mid_transfer_and_before_listening_closes_live_connection" "execute_continued_fetch_from_resumes_validates_range_handles_plain_and_preserves_headers", `rust/crates/parfait-net/tests/policy_integration.rs` "pixiv_image_ladder_order_scores_pins_tracks_resuming_and_network_seed_parity", `test/download_resume_test.dart` "a large file arrives on one connection, in order" "a retry after pause continues from the anchor", `test/image_worker_host_test.dart` "arrives whole on one range request, its progress against the whole length"
- **Code:** `rust/crates/parfait-net/src/policy/continued_fetch.rs`, `rust/crates/parfait-net/src/policy/ladder.rs`, `lib/core/network/compat/policy_download_transport.dart`, `lib/core/download/download_transfer_runner.dart`, `lib/core/ugoira/ugoira_repository.dart`, `rust/crates/parfait-net/src/image_pipeline/policy_adapters.rs`

### NET-16 A stopped connection continues from its received byte
- **Rule:** On body/headers stall, error, or early EOF (paused readers excluded), Rust `execute_continued_fetch_from` closes the connection and continues from its received byte up to the configured continuation bound. Consecutive zero-byte stops switch routes away from the stalled candidate. Past the bound, normal idle timeout ends the transfer as a transport failure (preserving download resume anchors).
- **Why:** Waiting 15 s on stalled connections failed recoverable loads, and aborting the native cancel token cleanly avoids dangling sockets or teardown hangs.
- **Check:** `rust/crates/parfait-net/tests/continued_fetch_parity.rs` "stalled_body_continues_after_2s_and_zero_byte_stall_goes_elsewhere" "dropped_connection_continues_on_same_route" "continuations_stop_at_bound_then_failure_or_early_end_fails_as_transport" "paused_reader_is_not_a_stall_and_resuming_finishes" "execute_continued_fetch_from_sets_pin_resuming_and_honors_idle_timeout_override", `test/download_resume_test.dart` "a dropped continued stream preserves its anchor and retries from the stored offset" "network failure preserves bytes; retry resumes ($failure)", `test/image_worker_host_test.dart` "a dropped connection continues from its received byte on the same route, asking If-Range"
- **Code:** `rust/crates/parfait-net/src/policy/continued_fetch.rs`, `rust/crates/parfait-net/src/policy/ladder.rs`, `lib/core/network/compat/policy_download_transport.dart`
