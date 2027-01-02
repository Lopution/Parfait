---
prefix: QUAL
applies_to:
  - lib/**
  - analysis_options.yaml
  - tool/code_budget.py
  - tool/code_budget.json
reviewed: 2026-12-25
---

# Code quality

### QUAL-01 Suppressions carry a reason
- **Rule:** `flutter analyze` stays at zero issues. An `// ignore:` has its
  reason on the same line or in the comment directly above it.
- **Why:** Without a reason nobody can tell whether the ignore still
  applies after the analyzer or the code around it changes.
- **Check:** `test/architecture/layering_and_hygiene_test.dart` "QUAL-01 ignore suppressions carry a reason"
- **Code:** `analysis_options.yaml`

### QUAL-02 No second state machine beside the framework's
- **Rule:** A threshold, a "pointer is down" judgement or a progress value
  exists in one place. Mirroring an authoritative framework value to render
  from is fine; accumulating a private copy, deciding a threshold from it
  or overriding the framework's decision is not.
- **Why:** A pull-to-refresh wrapper that re-derived scroll state re-armed
  pulls on pointer up, vetoed refreshes the framework had started and left
  the indicator stuck on screen, all from one duplicated measurement.
- **Check:** manual
- **Code:** `lib/app/widgets/feed`

### QUAL-03 Remove a wrong guard instead of patching in front of it
- **Rule:** When a guard blocks correct behaviour, delete or relax it; do
  not add a condition before it. When the framework seems unable to deliver
  a requirement, try its other primitives (physics, gesture arena, layout,
  status callbacks) and change the design, not the requirement.
- **Why:** Stacked guards and scaled-down requirements kept the defect and
  added code.
- **Check:** manual
- **Code:** `lib`

### QUAL-04 Never wait for animations with a `Priority.idle` task
- **Rule:** Work that must wait for animations to finish re-checks from
  post-frame callbacks with a frame cap.
- **Why:** While transient callbacks exist the scheduler re-queues an idle
  task in a tight loop; under fake async `flutter_tester` grew about
  160 MB/s until the host ran out of memory.
- **Check:** `test/architecture/layering_and_hygiene_test.dart` "QUAL-04 no Priority.idle tasks in lib/"
- **Code:** `lib/features/illust/detail/illust_detail_pager_page.dart`

### QUAL-06 A future, sink or subscription ends on purpose
- **Rule:** A future started from synchronous code is awaited, or passed to
  `unawaited` when its errors are handled where it runs (a loader's own
  `catch`, a navigation push); one whose errors nobody handles gets a
  handler first, and an rhttp cancel calls `.ignore()` (NET-18). A method
  every caller drops handles its errors itself: a store's best-effort
  write logs, as a chain that only keeps its own tail alive still hands
  the error to the caller. Its owner
  closes a `StreamController` and cancels a subscription; one left open on
  purpose says why above its `// ignore:` (QUAL-01). The analyzer enforces
  this. Likewise its owner disposes a notifier, controller or animation;
  a `build` curves with a `CurveTween`, which holds nothing, not a new
  `CurvedAnimation`, and an image stream listener disposes the `ImageInfo`
  it is handed. Leak tracking (TEST-15) fails a widget test that leaves one.
- **Why:** A dropped future's error reaches the zone and the crash log with
  no handler, and nothing told a deliberate fire-and-forget from a
  forgotten `await`. The route stores' write chains said they swallowed a
  failed write, and handed it to callers that dropped it.
- **Check:** `analysis_options.yaml` "discarded_futures" "close_sinks" "cancel_subscriptions" "avoid_void_async", `test/network_fast_route_test.dart` "a learned route that fails to save completes quietly"
- **Code:** `analysis_options.yaml`

### QUAL-07 A `!` rests on what the reader sees
- **Rule:** A null assertion follows a check on the same value with nothing
  async in between, or rests on a contract of the type or the framework: a
  const map over every enum value, a regex group that is not optional, a
  laid-out child's geometry, a `NOT NULL` column. When the guarantee lives
  elsewhere (a field set and cleared with another, a value no await can
  clear), a pattern or a local carries it, else a comment names it.
- **Why:** An assertion whose guarantee lives in another method breaks
  without a sign when that method changes, and a reader cannot tell it
  from one that is a crash waiting to happen.
- **Check:** manual
- **Code:** `lib`

### QUAL-08 Lib code budget, file size, weak clones, unused l10n, and orphan files stay within ratchets
- **Rule:** User decision: non-`feat` changes (`fix`, `perf`, `refactor`, `chore`) report format-invariant token-equivalent net hand-written `lib/` growth (`6` non-comma Dart tokens = `1 eqL` in `tool/code_budget.json`) as an **advisory warning** above `+250 eqL` (`non_feat_net_lib_warn`; never hard-blocks CI or local runs; `dev -> main` and `feat` PR/push are exempt). On warning, `tool/code_budget.py` prints the Top-5 net-growing files: review once and trim genuinely redundant code or helpers where worthwhile—never shorten names, compress formatting, or drop assertions to game line counts. Hard structural ratchets remain enforced: 60-token normalized weak-clone ratio stays at or below ceiling, and zero-reference `lib/l10n/app_en.arb` keys plus unreachable `lib/` Dart files never exceed `tool/code_budget.json` (only the user raises ceilings; slimming changes tighten them downward); total and per-domain `lib/` code lines are reported as informational telemetry rather than hard ceilings. Hand-written `lib/` Dart files stay `<= 1,000` physical lines (`<= 1,400` physical lines for `part`-based logical libraries), with legacy files pinned in `test/architecture/layering_and_hygiene_test.dart` (tightened after shrinking by > 100 lines or removed once below the limit).
- **Why:** Additive drift, oversized god files, copy-pasted boilerplate, dead ARB keys, and unreachable files silently inflate maintenance cost, while physical-line cliffs against 80-col `dart format` caused tail-end formatting-Tetris loops instead of genuine subtraction.
- **Check:** `tool/code_budget.py`, `test/architecture/layering_and_hygiene_test.dart` "lib file and logical-library size ratchet (1000L / 1400L)"
- **Code:** `tool/code_budget.py`, `tool/code_budget.json`, `lib`
