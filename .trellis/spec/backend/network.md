---
prefix: NET
applies_to:
  - lib/core/network/compat/**
  - lib/core/auth/oauth_service.dart
  - lib/core/platform/network_identity.dart
  - lib/core/settings/image_mirror.dart
reviewed: 2026-12-09
---

# Network routes, scoring and replay policy

## Destinations and routes

### NET-01 Routes steer connections, never URLs
- **Rule:** A route changes only the TCP destination; the original URI keeps `Host`, certificate hostname verification, and SNI (except on no-SNI tiers). The only URL rewrite is the user's image source on image-purpose requests.
- **Why:** Rewriting URLs to IPs or mirrors broke caching, Referer checks, and TLS verification.
- **Check:** `test/restricted_compat_image_test.dart` "the factory only rewrites image-purpose requests" "a rewritten host missing from the registry fails loudly"
- **Code:** `lib/core/network/compat/pixiv_network_factory.dart`, `lib/core/network/compat/network_policy.dart`

### NET-02 Destinations are exact allowlisted hosts
- **Rule:** `PixivDestinationRegistry` accepts only exact ASCII HTTPS Pixiv hosts for their purpose (rejecting userinfo, fragments, IP literals, trailing dots, IDN, non-443 ports, and non-public resolved addresses). An image source's allowlist covers every host it rewrites to, including each auto winner's `s.` host.
- **Why:** Suffix matching would leak tokens; omitting `s.` hosts blocked rewritten avatars.
- **Check:** `test/restricted_compat_network_test.dart` "destination registry accepts only canonical Pixiv hosts and purposes" "policy rejects private addresses from an injected resolver", `test/image_mirror_test.dart` "every winner rewrites to hosts the auto allowlist admits"
- **Code:** `lib/core/network/compat/network_contracts.dart`, `lib/core/settings/image_mirror.dart`

### NET-03 Tier order per destination group
- **Rule:** Cold automatic order is: API/OAuth/web `ech` → `dohRealSni` → `direct`; `i.pximg.net`/`s.pximg.net` scored candidates (NET-04) → `dohRealSni` → `direct` (`bootstrapNoSni` serves only Pixiv image hosts as `origin`); image mirrors `direct` (8 s connect budget) → `noSni` → `dohRealSni`. Last working kind persists per network identity (except Pixiv image hosts). Only cold mirror image loads race two tiers (failing legs yield to the next; terminal failures end racing). One request looks up its host once per network revision; concurrent DoH/ECH lookups share one wire query, and a caller's cancel ends only its wait.
- **Why:** Plain DNS/SNI is blocked on mainland networks; Pixiv's origin 403s non-Cloudflare API traffic; mirrors behind Cloudflare reject no-SNI handshakes while direct connects cleanly.
- **Check:** `test/restricted_compat_network_test.dart` "an empty GET prefers the strict tier over direct, and so does a POST" "a network change mid-request looks the host up again" "policy rejects private addresses from an injected resolver", `test/network_fast_route_test.dart` "API, OAuth and web never reach the bootstrap tier", `test/restricted_compat_image_test.dart` "a cold API GET stays serial — racing is image-only" "a cold mirror answers from direct while DoH hangs" "a raced tier that fails gives its place to the next while the other hangs" "a real-SNI certificate mismatch stays terminal", `test/doh_resolver_test.dart` "concurrent address lookups share one wire query; a cancel ends only its own wait" "concurrent ECH lookups share one wire query, cancellable or not"
- **Code:** `lib/core/network/compat/network_policy.dart`, `lib/core/network/compat/network_policy_ladder.dart`, `lib/core/network/compat/rhttp_client_factory.dart`

### NET-04 Pixiv image routes follow per-network scores
- **Rule:** Pixiv image hosts rank up to four `ech:<front>` candidates (NET-20) plus `origin` (built-in ten + NET-21 proven addresses), then `dohRealSni` and `direct`. Body cost is seconds/100 KB (12 s for stall/failure/5xx; aborted loads count as stalls only past 2.5 s without headers or 2 s without body bytes via `ImageStall`). Samples halve weight every 10 min (cap 6); switching requires 15% lower cost. Only prefetches probe one stale candidate at a time. Scoreboards persist per network identity (last 16 networks, 8 candidates); UI displays "Cloudflare n · colo" or origin, never raw IPs (NET-13).
- **Why:** Best routes invert across carriers; first-byte races miss stalled bodies.
- **Check:** `test/image_route_scores_test.dart` "visible loads settle on a good route within six and stay there" "a route that turns slow loses the choice within minutes" "another route takes over only when 15 % cheaper" "prefetches explore one stale route at a time, visible loads never" "a snapshot seeds the next visit to the network", `test/restricted_compat_image_test.dart` "pixiv images walk their candidates, then dohRealSni and direct, in either mode" "a stalled body counts against its route; one given up does not" "a body given up after a stall counts against its route" "a request aborted with no headers after the stall gap counts against its route; one aborted sooner does not" "a prefetch may try another route; a visible load never" "a network starts on the route that served it last time", `test/settings_test.dart` "effective routes list the image worker's hosts and route candidates too", `test/network_fast_route_test.dart` "a failed origin address gives way to the next, where the next start begins"
- **Code:** `lib/core/network/compat/image_route_scores.dart`, `lib/core/network/compat/image_route_score_store.dart`, `lib/core/network/compat/network_policy.dart`, `lib/core/network/compat/network_policy_idle_guard.dart`, `lib/core/network/compat/network_policy_ladder.dart`

### NET-20 Each network finds its own Cloudflare fronts
- **Rule:** Beyond ECH config hints, each network keeps extra Cloudflare fronts (4 `ech:` total; seed `162.159.152.4` initially). Rust `FrontDiscovery` runs in `ParfaitImagePipeline` only while idle (after 20 samples or when all sampled fronts cost >= 1.5x best or fail > 30%, min 6 h backoff up to 48 h), probing 8 addresses across 15 prefixes (10 s each, verified `cdn-cgi/trace` + thumbnail) and keeping the best two (< 0.8x cost or new colo <= 1.2x). Failed fronts cool down 24 h; fronts >= 1.5x for a day drop. Results drain as side-effects and persist per network via the main-isolate preference store (NET-12).
- **Why:** Anycast colo varies by carrier and prefix; every front must prove it serves real images without 403/stalls.
- **Check:** `test/route_discovery_test.dart` "a run keeps the two fronts that beat the hints or add a colo, rejects the 403, refused, colourless and slow ones, and only that network routes through them; labels are read again a day on" "a front worse than the best other for a day is dropped; a better sample starts the day again" "a discovery survives a restart and seeds a new worker's candidates" "the sample spreads over Cloudflare's prefixes by size" "a run is due"
- **Code:** `rust/crates/parfait-net/src/image_pipeline/front_discovery.rs`, `rust/crates/parfait-net/src/image_pipeline/route_discovery.rs`, `lib/core/network/compat/image_route_discovery.dart`, `lib/core/image/native_image_worker_backend.dart`

### NET-21 Pixiv's origin addresses follow encrypted DNS
- **Rule:** At most once daily while idle, Rust `OriginRefresh` queries `i.pximg.net` via DoH (never system DNS), proves each new public IP with a verified empty-SNI image GET (10 s), keeps up to ten, and drops addresses DNS no longer lists. Visible loads pause probing and resume later without re-querying. Proven addresses failing three loads without a full response cool down for 24 h (reset on network/setting change); built-in addresses never cool down. Results drain to the main-isolate fast-route store (NET-12).
- **Why:** Origin IPs rotate between releases while mainland system DNS poisons them.
- **Check:** `test/route_discovery_test.dart` "it keeps the address DNS names that serves an image, ignores those that do not, and asks once a day" "a proven address from a new worker's config is tried after the last served one, and is skipped once it $failure three loads in a row, even after an origin refresh; a built-in one never is" "the worker sends its proven origins home, and a config sent before the main isolate heard of them does not undo them" "a visible image arriving mid-refresh stops it before the next probe; the next idle sample probes the rest of the same DNS answer" "a whole image from a proven address between its failures starts its count again"
- **Code:** `rust/crates/parfait-net/src/image_pipeline/origin_refresh.rs`, `lib/core/network/compat/network_fast_route_store.dart`, `lib/core/network/compat/network_policy.dart`

### NET-19 A network is its carrier or its link
- **Rule:** Network identity keys route memory, scoreboards, and auto image source. On Android it tracks the default network callback on the main looper (`mobile:<MCC+MNC>`, `wifi:<hash>` of IPv6 /32 or gateways+DNS, `vpn`, `none`, or bare `wifi`/`mobile`); elsewhere it uses `connectivity_plus`. When the first online identity arrives at cold start (`0/initial` → first non-`none` identity), `bindInitialNetworkIdentity` re-keys pooled clients, route memory, and DoH/ECH caches in place without closing warm pools or bumping the revision; every subsequent identity change (including data-SIM switches and offline transitions) advances the network revision.
- **Why:** Collapsing all carriers into `mobile` mixed opposite route winners, while bumping revision on the first startup connectivity callback tore down warm cold-start pools and duplicated DNS/ECH queries.
- **Check:** `android/app/src/test/kotlin/io/github/lopution/parfait/NetworkIdentityChannelTest.kt` "the kind and the data SIM's operator name the network" "a local link is named by its provider's IPv6 block, else by its router", `test/restricted_compat_network_test.dart` "on Android a data-SIM switch is a network change" "on Windows a failed first look still follows network changes" "bindInitialNetworkIdentity rebinds revision 0 in place without closing pools"
- **Code:** `android/app/src/main/kotlin/io/github/lopution/parfait/NetworkIdentityChannel.kt`, `lib/core/platform/network_identity.dart`, `lib/core/network/compat/network_providers.dart`, `lib/core/network/compat/network_policy.dart`, `lib/core/network/compat/secure_resolver.dart`

### NET-22 The auto source measures each network rarely
- **Rule:** Auto image-source startup waits for both settings load and the first connectivity identity (or a 500 ms fallback) before notifying `AutoSourceSelector`, avoiding premature `'initial'` races. Remembered winners apply immediately; missing winners race immediately; winners older than 24 h (or without timestamp) race once 30 s after seeing the network, replacing the winner only if >= 1/0.85x faster or the winner failed. A winner failing all tiers falls back to direct and races immediately (or after 30 s cooldown). Network changes and dispose cancel in-flight races via `NetworkCancelSignal` and discard cross-network results.
- **Why:** Racing on every launch or before the first connectivity event arrived stalled the first screen with cold ECH lookups and flipped sources across launches.
- **Check:** `test/restricted_compat_image_test.dart` "no winner remembered: the race runs at once and applies; an exhausted winner races again after the throttle" "a stale winner applies at once, races after the deferral and stays within 15 %" "a race replaces a winner it beats by 15 % or that failed" "a network change drops the old network's pending race; a winner measured within a day applies with no race" "the winner persists scoped to the network identity"
- **Code:** `lib/core/network/compat/auto_image_source.dart`, `lib/core/network/compat/network_providers.dart`

### NET-05 Image and download exits use HTTP/1.1
- **Rule:** Image and download exits use HTTP/1.1 streaming (one connection per transfer, connect budget + lazy monotonic idle guard, no total timeout); non-streaming exits (API/OAuth/web) negotiate ALPN and buffer response bytes in one FFI call (`RhttpClient.requestBytes` with `throwOnStatusCode: false`). Idle timeouts propagate to post-`listen` handlers (so `drain()` ends on stalls), survive non-terminal errors, and forward unhandled errors to the listener's zone. Headers timeout, idle timeout, or reader cancel aborts the underlying request; raced losers cancel immediately (`stream.listen(null).cancel().ignore()`) rather than draining remaining bytes.
- **Why:** Shared HTTP/2 connections suffered head-of-line stalls, un-aborted stalled bodies leaked rhttp sockets, per-chunk timer churn and streamed API responses added FFI overhead, and draining losing raced mirror bodies wasted bandwidth.
- **Check:** `test/rhttp_client_factory_test.dart` "image exits use HTTP/1.1, every other exit negotiates" "streaming exits carry no total timeout", `test/restricted_compat_image_test.dart` "send() surfaces a headers timeout for image clients, aborting the request" "the response body errors after an idle gap: $name" "a body that errs and goes on still times out" "an idle timeout nobody handles reaches the zone" "an abandoned body aborts its request: $name"
- **Code:** `lib/core/network/compat/rhttp_client_factory.dart`, `lib/core/network/compat/network_policy_idle_guard.dart`, `lib/core/network/compat/network_policy_ladder.dart`

## Failures and replay

### NET-06 Only undelivered failures move to the next tier
- **Rule:** DNS, connect, reset, and handshake failures advance tiers (each tried once); GET/HEAD also advance on timeout. POST, token exchange, and requests with bodies advance only when nothing reached the server. HTTP answers, auth, parse, certificate, and cancellation outcomes never replay.
- **Why:** Replaying a timed-out POST risks duplicate server mutations.
- **Check:** `test/restricted_compat_network_test.dart` "a timed-out POST is never replayed across routes" "HTTP, auth, certificate and cancellation responses do not fallback" "a refused token exchange moves on and is sent exactly once"
- **Code:** `lib/core/network/compat/network_policy_ladder.dart`

### NET-07 Certificates are always verified
- **Rule:** `RhttpClientFactory.settingsFor` is the sole `TlsSettings` constructor and always verifies certificates (including no-SNI tiers); mismatches are terminal.
- **Why:** Bypassing verification masks hijacked routes.
- **Check:** `test/rhttp_client_factory_test.dart` "no route kind turns certificate verification off", `test/restricted_compat_image_test.dart` "a real-SNI certificate mismatch stays terminal"
- **Code:** `lib/core/network/compat/rhttp_client_factory.dart`
