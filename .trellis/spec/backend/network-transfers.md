---
prefix: NET
applies_to:
  - lib/core/network/pixiv_http_client.dart
  - lib/core/network/http_client_providers.dart
  - lib/core/network/api_error.dart
  - lib/core/network/local_network_address.dart
  - lib/core/network/compat/continued_fetch.dart
  - lib/core/network/compat/forwarding_byte_subscription.dart
  - lib/core/network/compat/network_policy.dart
  - lib/core/network/compat/network_policy_idle_guard.dart
  - lib/core/network/compat/network_policy_ladder.dart
  - lib/core/network/compat/network_probe.dart
  - lib/core/network/compat/pixiv_network_factory.dart
  - lib/core/network/compat/secure_resolver.dart
  - lib/core/network/compat/dns_message.dart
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
- **Rule:** The image idle guard drops late cancel errors from rhttp streams and resolves `cancel()` immediately without waiting on Rust; any other rhttp body cancel wraps `cancel()` in `try` or `.ignore()`, never `unawaited`.
- **Why:** Uncaught late `AnyhowException` killed the image worker isolate and delayed stall detection by 15–30 s.
- **Check:** `test/restricted_compat_image_test.dart` "a body error after the idle timeout is dropped" "a cancel completes though the body errs after it" "a mapped body errors after an idle gap though its cancel waits"
- **Code:** `lib/core/network/compat/forwarding_byte_subscription.dart`, `lib/core/network/compat/network_policy.dart`, `lib/core/network/compat/network_policy_idle_guard.dart`

## Clients and diagnostics

### NET-11 Pixiv traffic goes only through the policy stack
- **Rule:** Pixiv API/OAuth use `PixivNetworkFactory`, images use the image worker, downloads use `PolicyDownloadTransport`; third-party services use `thirdPartyHttpClientProvider`; DoH and probes use `resolverHttpClientProvider`.
- **Why:** Bypassing the policy broke blocked networks; third-party hosts inside it failed registry checks.
- **Check:** `test/restricted_compat_network_test.dart` "API and download exits share one route ladder"
- **Code:** `lib/core/network/http_client_providers.dart`, `lib/core/network/compat/pixiv_network_factory.dart`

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
- **Rule:** Originals and downloads run one connection at a time (`bytes=N-`; only 206 with total continues, while an initial 200 is consumed as a complete file). Continuations send `If-Range` with the first ETag and require 206 matching offset and total (else terminal `ContinuedFetchMismatch`). A 200 to a continuation requested without `If-Range` marks the candidate as range-ignoring per network and retries elsewhere without consuming its bytes. All ranges of a transfer share one `ImageRoutePin`.
- **Why:** Mismatched ranges corrupted files, and parallel range splitting lost to single-connection streaming on every measured network.
- **Check:** `test/continued_fetch_test.dart` "every continuation asks If-Range with the first ETag" "$name fails the transfer without appending or a retry" "a 200 to a continuation without If-Range is asked again elsewhere; each time, it fails the transfer" "streams $size bytes on one connection" "cancelling closes the live connection", `test/restricted_compat_image_test.dart` "every range of a transfer keeps to the route of its first" "a resumed transfer tries last a route that sent a whole file for a range, until it serves one", `test/download_resume_test.dart` "a large file arrives on one connection, in order" "a retry after pause continues from the anchor", `test/image_worker_host_test.dart` "arrives whole on one range request, its progress against the whole length"
- **Code:** `lib/core/network/compat/continued_fetch.dart`, `lib/core/network/compat/network_policy_ladder.dart`, `lib/core/download/download_manager.dart`, `lib/core/download/download_manager_adapters.dart`, `rust/crates/parfait-net/src/image_pipeline/policy_adapters.rs`

### NET-16 A stopped connection continues from its received byte
- **Rule:** On `ImageStall.body`/`ImageStall.headers`, error, or early EOF (paused readers excluded), the transfer closes and continues from its received byte up to `ContinuedFetch.defaultContinuations` times. Consecutive zero-byte stops switch routes via `ImageRoutePin.awayFrom`. Past the bound, normal idle timeout ends the transfer as a transport failure (preserving download resume anchors). Teardown uses `subscription.cancel().ignore()` before closing.
- **Why:** Waiting 15 s on stalled connections failed recoverable loads; awaiting `cancel()` hung `fakeAsync` and surfaced teardown errors.
- **Check:** `test/continued_fetch_test.dart` "a stalled body continues from the received byte after 2 s; a second stall without a byte goes elsewhere" "a dropped connection continues on the same route" "continuations stop at the bound, then $ending ends it as a transport failure" "a paused reader is not a stall; resuming finishes", `test/download_resume_test.dart` "a dropped connection continues from the received byte, on the same route" "network failure preserves bytes; retry resumes ($failure)", `test/image_worker_host_test.dart` "a dropped connection continues from its received byte on the same route, asking If-Range", `test/restricted_compat_image_test.dart` "a restarted range goes to another candidate that serves ranges, else back to its own"
- **Code:** `lib/core/network/compat/continued_fetch.dart`, `lib/core/network/compat/network_policy_ladder.dart`
