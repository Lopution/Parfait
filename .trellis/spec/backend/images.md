---
prefix: IMG
applies_to:
  - lib/core/image/**
  - lib/core/ugoira/**
  - lib/app/pixiv_image.dart
  - lib/app/widgets/pixiv_image_surface.dart
  - lib/app/widgets/ambient_wash.dart
  - lib/app/image_tier_cache.dart
  - lib/app/widgets/image_load_progress.dart
reviewed: 2026-12-09
---

# Image pipeline and animated media

## Contents

- [One pipeline](#one-pipeline)
- [Demand, lanes and retry](#demand-lanes-and-retry)
- [Tests](#tests)
- [Ugoira](#ugoira)

## One pipeline

### IMG-01 Every Pixiv image goes through PixivImage and the worker
- **Rule:** Every Pixiv CDN image, originals included, is painted by
  `PixivImage` (via its native `PixivImageSurface` — zero permanent tickers,
  `OpacityLayer`s, `LayoutBuilder`s, or inner `RepaintBoundary`s once settled)
  or warmed by `PixivImage.preload`; both load through `ImageWorker` backed by
  Rust `ParfaitImagePipeline` (`NativeImageWorkerBackend`) sharing the single
  process-wide `Arc<ParfaitNetworkPolicy>`, with in-flight codec decodes
  bounded to 2 concurrent frames in `WorkerImageProvider`. Never paint
  `WorkerImageProvider` directly. There is no fallback pipeline: `PixivImage`
  must sit under a `ProviderScope`.
- **Why:** A surface painting the provider directly held no demand, so a
  prefetch queued for it was never promoted, and it skipped retry,
  progress and the decode history; `OctoImage` stacked permanent fade
  controllers, `OpacityLayer`s, and `LayoutBuilder`s on every feed card;
  unbounded concurrent decodes saturated the raster/IO threads on flings.
- **Check:** `test/pixiv_image_pipelines_test.dart` "a card frame stands in while the original loads" "a preload lands on the entry of the widget that will show it" "settled PixivImage leaves zero FadeTransition and zero extra RepaintBoundary"
- **Code:** `lib/app/pixiv_image.dart`, `lib/app/widgets/pixiv_image_surface.dart`, `lib/core/image/image_worker.dart`, `lib/core/image/native_image_worker_backend.dart`, `lib/core/image/worker_image_provider.dart`

### IMG-02 Progress is a subscription by URL
- **Rule:** Load progress comes from `ImageWorker.watchProgress(url, …)`,
  never from a flag on the fetch or the image stream's chunk events. Every
  worker that starts, a replacement included, is told every watched URL.
- **Why:** A card-tap warm-up resolved the entry first, so the detail
  page's ring attached later never saw a byte.
- **Check:** `test/image_worker_test.dart` "progress reaches each watcher of a URL until it stops", `test/image_load_progress_test.dart` "PixivImage reports the download it is painting"
- **Code:** `lib/core/image/image_worker.dart`

### IMG-03 A decode is identified by URL and width
- **Rule:** Decode identity is `(url, decode width)`. A stand-in (Hero
  hand-off, tier underlay) paints only a decode that actually completed and is
  still live in `PaintingBinding.instance.imageCache` (`statusForKey` tracked
  and not pending); never a guessed or evicted width. A request whose own width
  has not decoded paints the URL's live uncapped decode or its last live decode
  when that is at least as wide. `PixivImage.feed` honors an explicit
  `decodeWidth`, and otherwise resolves target physical width dynamically from
  the ambient `BuildContext` DPR (`MediaQuery.maybeDevicePixelRatioOf` via
  `decodeWidthOf`, without subscribing to `sizeOf` or `viewInsets`); callers
  inside the widget tree resolve via `PixivImage.decodeWidthOf` /
  `PixivImage.screenDecodeWidthOf` (passing `listen: false` in callbacks),
  while masonry feed cards (`IllustCard`) use `PixivImage.feedDecodeWidthOf`
  (64px upward buckets above 64px) for both the card decode and
  `heroImageDecodeWidth` so continuous desktop window resizes reuse cached
  decodes while preserving exact Hero cache-key matches. Viewer preview decodes
  (`viewerPreviewDecodeWidth`) cap at 2560px physical width.
- **Why:** A guessed or evicted width forced full-resolution re-decodes when
  returning to a feed card; a detail page returning from the viewer's wider
  preview dropped to its placeholder; freezing constructor-time primary-view
  DPR missed display changes or ignored explicit feed overrides; exact
  per-pixel card decode widths triggered full feed re-decodes on every desktop
  resize frame.
- **Check:** `test/pixiv_image_pipelines_test.dart` "a card frame stands in while the original loads" "a wider decode paints a narrower request at once" "evicted wider decode does not force uncapped re-decode for a narrower request", `test/pixiv_image_variants_test.dart` "feed honors explicit decodeWidth and tracks ambient display DPR without viewInsets rebuilds" "feedDecodeWidthFor quantizes widths above 64px into 64px buckets"
- **Code:** `lib/app/pixiv_image.dart`, `lib/app/image_tier_cache.dart`, `lib/app/navigation/viewer_session.dart`

### IMG-13 A shrunk JPEG decodes clear of MCU edge padding without blowing up high-res originals
- **Rule:** A capped JPEG decode (`JpegEdgeSafeResizeImage`, picked by the
  URL's extension) computes `jpegEdgeSafeDecodeWidth(intrinsicWidth, targetWidth)`:
  for thumbnail/medium JPEGs (`intrinsicWidth <= 1024`), it raises the target
  to the smallest exact `intrinsicWidth * n / 8` multiple (full width at worst)
  so MCU edge padding cannot bleed; for high-res JPEGs (`intrinsicWidth > 1024`),
  it uses an exact `n/8` multiple only when within `1.25×` of `targetWidth` and
  otherwise downsamples to `targetWidth` so odd-width 2000–4000px files never
  blow up to full resolution.
- **Why:** Decoders shrink a JPEG by n/8 inside its 8×8 blocks; with a
  fractional result on small thumbnails the last pixel spans zero-filled right
  padding (a green column on 88dp of a 382-wide cover), whereas rounding
  odd-width high-res originals to full width decoded 10–30 MiB bitmaps per card.
- **Check:** `test/jpeg_edge_safe_resize_image_test.dart` "a shrunk JPEG keeps the padding past its edge out", `test/pixiv_image_variants_test.dart` "a shrunk JPEG decodes clear of its edge padding"
- **Code:** `lib/core/image/jpeg_edge_safe_resize_image.dart`, `lib/app/pixiv_image.dart`

### IMG-14 A muted image is blurred once, at decode, and takes no stand-in
- **Rule:** A blurred image is `PixivImage.blur`: `BlurredImage` blurs the
  decode once, at a quarter of its size, into its own cache entry. No
  `ImageFiltered` over an image. A blurred `PixivImage` paints no
  transition or tier stand-in, and blurring or unblurring never keeps the
  other one's frame.
- **Why:** `ImageFiltered` blurred every visible muted card offscreen on
  every frame (Impeller keeps no raster cache). Every stand-in is a sharp
  frame of the work and would show what the user hid.
- **Check:** `test/card_action_test.dart` "muted card blurs the cover and tap reveals in place", `test/blurred_image_test.dart` "a blurred image is a quarter of its decode, opaque to the edges, and cached apart from the sharp one", `test/pixiv_image_pipelines_test.dart` "a blurred image never paints a sharp frame in its place"
- **Code:** `lib/core/image/blurred_image.dart`, `lib/app/pixiv_image.dart`, `lib/app/widgets/feed/muted_cover.dart`

### IMG-04 A dead worker is replaced a bounded number of times
- **Rule:** The native image pipeline backend starts on the first fetch or
  startup `warmUp()`. A dead backend fails its pending requests with
  `ImageWorkerUnavailable` and is replaced on the next fetch, at most
  `maxStarts` per session; every failure goes to the crash log. Snapshots for
  diagnostics never start a backend.
- **Why:** An endless respawn loop burned battery when backend startup failed.
- **Check:** `test/image_worker_test.dart` "a worker that dies is replaced on the next request" "failed starts are retried until the budget is spent" "a snapshot never starts a worker"
- **Code:** `lib/core/image/image_worker.dart`, `lib/core/image/native_image_worker_backend.dart`

### IMG-05 Downloads reuse the worker's disk cache
- **Rule:** Downloads and the viewer's save read cached files through `ImageWorker.cachedFile` before going to the
  network; a miss or eviction falls back with a log line.
- **Why:** Saving an image already on screen downloaded it again.
- **Check:** `test/image_worker_test.dart` "a cache lookup starts the worker and answers from its disk"
- **Code:** `lib/core/image/image_worker.dart`, `lib/core/download`

### IMG-12 The worker writes files without an IOSink
- **Rule:** Image disk writes execute in Rust `DiskImageCache::store` on
  Tokio's blocking pool (never Dart `File.openWrite` / `IOSink`), buffering
  small TLS chunks up to 256 KiB before each file write, recreating the cache
  directory on demand when missing, dropping the upstream body immediately when
  it cannot write, verifying `expected_length` before atomic `.tmp` rename, and
  tracking active `.tmp` filenames so `open_deferred`/`finish_scan` sweeps only
  stale interrupted writes without deleting live writes or double-counting
  concurrent `lookup_entry` hits.
- **Why:** Unhandled async sink errors could crash the pipeline; buffering
  small TLS chunks avoids hundreds of tiny syscalls per original image while
  keeping explicit fallible writes, and tracking active `.tmp` files prevents
  background cold-start scans from unlinking concurrent writes on POSIX
  filesystems.
- **Check:** `test/disk_image_cache_test.dart` "a directory cleared while the app runs is recreated by the next write" "a write the cache cannot hold fails alone and lets go of the body" "buffered multi-chunk write (>256 KiB) commits exact bytes" "openDeferred async scan keeps active store tmp files and avoids double-counting concurrent lookups"
- **Code:** `rust/crates/parfait-net/src/image_pipeline/cache.rs`, `rust/crates/parfait-ffi/src/api/image_pipeline.rs`

## Demand, lanes and retry

### IMG-06 Widgets hold their URL; unwanted fetches are dropped
- **Rule:** Every mounted `PixivImage` holds its URL in
  `ImageWorker.demand` (new before releasing old). A URL stays wanted for
  500 ms after release. An in-flight request nobody wants is cancelled: a
  queued fetch drops with `ImageFetchDropped`, a streaming one finishes,
  except an original (`/img-original/`) or a transfer that has stalled
  (IMG-16): it stops, now or when it stalls, its partial file is deleted,
  and its URL leaves the books at once, so asking again starts a fresh
  flight. A first `hold` or any `holdFor` promotes a queued background
  fetch.
- **Why:** Flinging a feed queued hundreds of images the user never saw;
  Hero flights and re-layouts briefly release and re-hold. Originals the
  user swiped past in the viewer kept downloading megabytes each and
  slowed the one on screen; a thumbnail is done in a moment, and stopping
  it would cost the next one a new connection, unless it has stalled: a
  stalled one held its slot until the idle budget, and a widget that came
  back joined it stalled.
- **Check:** `test/image_fetch_scheduler_test.dart` "a foreground interest promotes a queued background fetch" "a transfer already streaming is never interrupted by a cancel" "an original nobody wants stops; one still shared runs on" "a streaming transfer that $name stops and admits the next waiter" "a stall that moved on again lets the transfer run on", `test/hedged_image_fetch_test.dart` "a stalled image nobody wants is given up", `test/image_worker_host_test.dart` "an original nobody wants stops, and asking again starts afresh", `test/image_demand_test.dart` "a released URL stays wanted for the grace period"
- **Code:** `lib/core/image/image_demand.dart`, `lib/core/image/native_image_worker_backend.dart`, `rust/crates/parfait-net/src/image_pipeline/scheduler.rs`, `rust/crates/parfait-net/src/image_pipeline/orchestrator.rs`

### IMG-07 Two lanes: foreground 8, background 2
- **Rule:** Background priority is only for `PixivImage.preload` without a
  user request; everything else is foreground. A user-asked preload (card
  tap, opening the viewer) is foreground with a 10 s `holdFor`. A disk hit
  answers before any lane. Beyond the lanes the worker runs at most three
  hedges (IMG-16) and three extra range connections (NET-15).
- **Why:** Prefetches starved visible images of transfer slots.
- **Check:** `test/image_fetch_scheduler_test.dart` "lane caps hold; a finished transfer admits the next waiter", `test/pixiv_image_preload_test.dart` "a preload the user asked for skips the queued prefetch"
- **Code:** `rust/crates/parfait-net/src/image_pipeline/scheduler.rs`

### IMG-16 A stalled visible image is sent again over another route
- **Rule:** A whole-body image GET (not an original) with no headers for
  2.5 s, or no body bytes for 2 s (`ImageStall`, tracked via a lazy
  monotonic stopwatch timer without per-chunk timer churn), has stalled and
  tells its flight. While a foreground request waits on the flight, now or
  once one joins it, the GET is sent once more to a route candidate the
  first send did not use (`ImageRouteTrack.avoid`; never a fallback tier,
  never a mirror), at most three at once per worker. The first whole body is
  kept: the first send streams to disk as any fetch, the hedge's body is
  held in memory (at most 8 MB), and the other send stops. Progress
  follows the further send; when both fail, the first send's error is the
  fetch's.
- **Why:** On one carrier half the image bodies through the default fronts
  stalled for good while the routes beside them served; scores (NET-04)
  learnt from those loads, but the image that hit the stall waited 15 s
  for its idle budget and a retry. A healthy route sends headers within
  about 2 s (p90) and leaves at most 1.3 s between chunks (p99).
- **Check:** `test/hedged_image_fetch_test.dart` "a send stalled after its first bytes is sent again elsewhere at 2 s; the second whole body is stored once" "the first send finishing stops the hedge" "a fourth image stalled at once is not sent again" "a prefetch is sent again only once a visible request joins it" "a hedge that $name ends alone" "both sends failing fail with the first one's error" "progress follows the further of the two sends" "lazy monotonic timer resets across chunk bursts and stalls on time", `test/restricted_compat_image_test.dart` "a second send goes to a candidate the first did not use, and finds none once every one was"
- **Code:** `rust/crates/parfait-net/src/image_pipeline/hedge.rs`, `rust/crates/parfait-net/src/image_pipeline/orchestrator.rs`, `lib/core/network/compat/network_policy_ladder.dart`

### IMG-08 Retry belongs to the visible image
- **Rule:** A failed preload is not retried and never reported through
  `FlutterError.onError`. The visible `PixivImage` retries a transient
  failure after 1 s, 3 s and 8 s, showing what it shows while loading
  until then, and then a retry button; 403, 404 and 410 are permanent and
  show the button at once. A regained network
  (`networkRestoreSignalProvider`) reloads a transient failure at once,
  spent retries included, with the count reset. A fetch the worker's
  network changed under (a new identity or a rebuilt policy closes the
  pools in use) is sent once more inside the worker, so the change costs
  the widget no retry. A retry evicts the key the widget resolves: the
  `ResizeImage` wrapping, or the `BlurredImage` around it. A file whose
  header or any frame fails to decode is dropped from the worker's disk
  cache (`ImageFetcher.discard`) before the error surfaces, so the retry
  downloads it again.
- **Why:** Preload failures flooded the crash log; evicting the bare
  provider key missed the cached error, so retry did nothing. An error
  page served with 200, or a body cut short, was cached under the image
  URL and answered every retry; a cut body fails only at its frame. A
  stall that the first retry fixed flashed a broken icon first, and
  images that failed while the device was offline stayed broken after it
  came back. A network switch failed every image in flight at once.
- **Check:** `test/pixiv_image_retry_test.dart` "a transient failure retries after 1 s and 3 s, looking like it loads, then shows the image" "three failed retries end in a manual retry button" "a missing image is asked for once; the button asks again" "bytes that do not decode are downloaded again" "a regained network reloads a failed image: ${outcome.name}", `test/pixiv_image_preload_test.dart` "a failed preload stays out of the crash log and is not recorded as decoded" "a warm-up nobody wants any more ends as dropped, without a log line or a request", `test/image_worker_host_test.dart` "a fetch the network changed under is sent once more" "a fetch failing on the same network fails at once"
- **Code:** `lib/app/pixiv_image.dart`, `lib/core/image/worker_image_provider.dart`, `rust/crates/parfait-net/src/image_pipeline/orchestrator.rs`

## Tests

### IMG-09 Image tests run the real worker host
- **Rule:** Widget tests use `inProcessImageWorker` (real Rust `DiskImageCache`
  and demand/lane scheduling; only `http.Client` scripted) or
  `withStalledImages`, while native pipeline tests drive
  `NativeImageWorkerBackend` / `ParfaitImagePipelineBridge` over loopback
  servers. A test leaving a transfer in flight ends with
  `unmountPastReleaseGrace`. A test world that answers the path_provider
  channel overrides `imageWorkerProvider`. Tests reusing a URL clear
  `imageCache` in `setUp`.
- **Why:** Production runs real Rust transport sockets; the release re-check
  timer outlived the test; a cached error answered without the network.
- **Check:** manual
- **Code:** `test/helpers/image_network.dart`

## Ugoira

### IMG-10 An animated work owns its resources and frees them
- **Rule:** Each ugoira load owns one temporary archive, one index, one
  bounded frame cache and one scheduler. The cache disposes every
  `ui.Image` it evicts or replaces; playback uses `loopAware: true` eviction
  with `pinnedKey` protecting the currently displayed frame (`peek` on render
  paths so build never mutates LRU order), display-width `targetWidth` decode
  (`jpegEdgeSafeDecodeWidth`, IMG-13), first-loop 1-frame lookahead prefetch,
  a VSync `Ticker` driver (`UgoiraScheduler.startTick`), and isolated
  `RepaintBoundary` + `ValueNotifier` frame/progress updates; the viewer stops
  the scheduler before teardown. Playback (`UgoiraViewer`) and app-level GIF
  export (`UgoiraExportController`) each load and dispose their own independent
  `UgoiraAsset` and temporary archive — an export never borrows the viewer's
  playback asset.
- **Why:** Undisposed frames and temp files leaked across viewers; plain LRU
  thrashed 0% on looping playback when frames exceeded the cache cap; unpinned
  `loopAware` prefetch evicted the live on-screen frame; missing first-loop
  prefetch stalled every frame on loop 1; full-widget `setState` + unaligned
  `Timer.periodic` caused per-frame jitter; borrowing the viewer's asset deleted
  the ZIP mid-export when leaving the detail page.
- **Check:** `test/ugoira_test.dart` "evicts the least recently used frame and disposes it" "loopAware prefetch preserves pinned on-screen frame and peek leaves LRU intact" "startTick driver advances deadlines and initialIndex starts on target frame" "loopAware cache retains prefix frames, worker reads ZIP, and octree encodes encoded frames" "UgoiraExportController owns its temp ZIP independently, deduplicates, cancels, and cleans up on every terminal state"
- **Code:** `lib/core/ugoira`, `lib/features/illust/detail/ugoira_viewer.dart`

### IMG-15 A ugoira entry never inflates past its declared size
- **Rule:** `SafeZipIndex` opens and validates file-backed ZIP metadata/local
  headers on Rust's blocking pool (`parfait-core::ugoira`), checks every entry
  against the metadata, its local header and the compression-ratio limit, and
  inflates in 64 KiB chunks while failing as soon as output passes the declared
  size; the size and CRC checks follow before returning bytes.
- **Why:** Opening 100+ local headers or inflating whole entries on the UI
  isolate stalled playback start and frames, and let forged entries expand
  unboundedly before size checks ran.
- **Check:** `test/ugoira_test.dart` "a forged entry fails once it inflates past its declared size" "rejects metadata count mismatch and forged local sizes"
- **Code:** `lib/core/ugoira/ugoira_zip.dart`, `rust/crates/parfait-core/src/ugoira/zip_index.rs`

### IMG-11 GIF export is a cancellable DownloadManager worker job with one terminal state
- **Rule:** GIF export runs as `DownloadTarget.ugoiraGif` inside
  `DownloadManager` via `UgoiraGifDownloadExecutor` (bridged by
  `UgoiraExportController` and `IllustDownloadCoordinator.downloadUgoiraGif`,
  invoked across card actions, multi-select, detail bar, `UgoiraViewer`, and
  opt-in bulk author downloads without ever falling back to a static cover
  JPEG). It populates full `NamingRule` metadata and `CaptionExporter`
  sidecars, caps active GIF exports to one, decodes/quantizes frames directly
  from the native archive inside `parfait-core::media` on Rust's blocking pool
  (zero UI-isolate `ui.Image` decode for JPEG/PNG frames, WebP/GIF fallback via
  `addFrame`), writes chunks via `Uint8List.sublistView`, checks cancellation
  and ownership throughout, owns its temporary archive and cleans it on every
  terminal path, and surfaces live progress, cancel, explicit retry, and
  desktop reveal in `DownloadTasksPage`. Interrupted `ugoiraGif` records
  never use HTTP `Range` resume and become `orphaned` on restart (`DL-02`/`DL-05`).
- **Why:** Quantization on the UI isolate froze the app, parallel GIF encodes
  risked OOM, card/multi-select paths saved static JPEGs, and standalone
  exports bypassed templates, captions, and task history.
- **Check:** `test/ugoira_test.dart` "GIF quantization runs through the bounded worker and is decodable" "cancellation aborts only the owned pending output" "UgoiraExportController owns its temp ZIP independently, deduplicates, cancels, and cleans up on every terminal state", `test/ugoira_viewer_test.dart` "UgoiraViewer exports GIF on demand without prior playback, survives leaving page, and shows progress/cancel on re-entry", `test/illust_detail_download_test.dart` "blank-area tap keeps page selection, single-page hides select-pages, and ugoira bottom button routes to GIF export", `test/download_recovery_test.dart` "interrupted Ugoira output is orphaned and its owned pending row is cleaned", `test/author_works_download_test.dart` "author bulk dialog separates ugoira works and supports opt-in GIF export"
- **Code:** `lib/core/ugoira/ugoira_export.dart`, `lib/core/ugoira/ugoira_gif_download_executor.dart`, `lib/core/ugoira/ugoira_export_controller.dart`, `rust/crates/parfait-core/src/media/gif.rs`, `lib/core/download/illust_download_coordinator.dart`, `lib/core/illust/illust_download_controller.dart`, `lib/features/illust/detail/ugoira_export_action.dart`, `lib/features/illust/detail/ugoira_viewer.dart`, `lib/features/illust/detail/widgets/detail_action_bar.dart`
