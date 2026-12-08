---
reviewed: 2026-12-08
---

# Frontend

UI code: `lib/app`, `lib/features`, `lib/l10n`. Format and admission rules
for every spec file are in the [spec root](../index.md).

## Pre-Development Checklist

1. For a new page, a visual or interaction change, or a design proposal,
   read the [design language](../../../docs/design-language.md) (in
   Chinese) first: the rules below implement its principles.
2. Run `python3 tool/check_spec.py --for <paths you will change> --rules-brief` and read
   the applicable rules. Without paths yet, pick from the table below.
3. Read [guides](../guides/index.md).
4. Rules marked "User decision", and the design language's principles and
   settled options, are not yours to change; ask first.

## Files

| File | Read when |
|---|---|
| [shared-components.md](./shared-components.md) | Adding or modifying shared UI controls, overlays, feed blocks, entity rows, settings tiles, or skeletons. |
| [theme.md](./theme.md) | Touching colours, type, spacing, text fields, chrome over artwork. |
| [navigation.md](./navigation.md) | Adding routes, pushing pages, the bottom bar, branch switching, top tabs, choice controls, resize and Esc back. |
| [desktop-shell.md](./desktop-shell.md) | Wide rails, docked search, desktop command bar, workspace tabs, window geometry, macOS Dock and menu bar. |
| [system-ui.md](./system-ui.md) | Changing status or navigation bar style, immersive pages, edge-to-edge chrome. |
| [transitions.md](./transitions.md) | Page transitions, back gesture, Hero flights, image quality hand-off. |
| [artwork-detail.md](./artwork-detail.md) | The work detail page, its sections and the viewer. |
| [feedback.md](./feedback.md) | Menus, dialogs, sheets, prompts, Undo, haptics, clipboard. |
| [motion.md](./motion.md) | Any animation, press feedback, removal animations, per-card rebuild cost. |
| [feeds.md](./feeds.md) | Feed grids, empty and error states, pull to refresh, scroll physics, skeletons. |
| [layout.md](./layout.md) | New or changed UI text, rows of controls, headers, keyboards, semantics. |
| [pages.md](./pages.md) | Profile, ranking, search results, comments, translation, library and management lists. |
| [settings.md](./settings.md) | Settings rows, settings search, the Me tab, adding a setting. |
| [novel-reader.md](./novel-reader.md) | Novel markup parsing, reader layout, bilingual reading, reader chrome. |

## Hotspot Primary Owners

Cross-cutting UI files appear in several spec files, but each hotspot has one primary owner for new rules (other specs cross-reference its ID instead of duplicating behavior):

| Hotspot file | Primary owner | Scope |
|---|---|---|
| `lib/app/navigation/routes.dart` | `navigation.md` | Route tree, typed facade, branch isolation |
| `lib/app/navigation/func_page.dart` | `transitions.md` | Page transitions, iOS edge-swipe, back gesture, hidden-route freeze |
| `lib/app/motion/app_overlays.dart` | `feedback.md` | Modal dialogs, bottom sheets, barriers, adaptive popovers |
| `lib/app/motion/hero_transition.dart` | `transitions.md` | Scoped Hero tags, flight lifecycle |
| `lib/app/layout/two_pane.dart` | `artwork-detail.md` | Adaptive two-pane split, book/tabletop hinge avoidance, resize handle |
| `lib/app/layout/window_layout_spec.dart` | `pages.md` | Breakpoints, fold posture classification, DPR/input modality |
| `lib/app/widgets/home_branch_stack.dart` | `navigation.md` | Shell branches, rail scrim, resize preservation |
| `lib/app/widgets/app_top_bar.dart` | `navigation.md` | Page header chrome, scroll shadow, flat desktop bar |
| `lib/app/widgets/func_bottom_nav.dart` | `navigation.md` | Bottom bar visibility, handoff, arrangement |
| `lib/app/window/desktop_command_bar.dart` | `desktop-shell.md` | Desktop command bar chrome, modal scrim, forward history |
| `lib/app/window/desktop_window.dart` | `desktop-shell.md` | Window geometry persistence, macOS Dock residency, close lifecycle |
| `lib/app/widgets/feed/feed_grid.dart` | `feeds.md` | Masonry grid layout, paging, selection |
| `lib/features/illust/detail/illust_detail_page.dart` | `artwork-detail.md` | Detail lifecycle, sections, overlay host |
| `lib/features/illust/detail/illust_detail_shells.dart` | `artwork-detail.md` | Single-column vs two-pane / inspector shells |
| `lib/features/illust/detail/widgets/page_image.dart` | `artwork-detail.md` | Per-page sizing, panorama scroll, image handoff |
| `lib/features/illust/viewer/image_viewer_page.dart` | `artwork-detail.md` | Fullscreen viewer, zoom decode upgrade, accessible chrome |
| `lib/features/novel/novel_reader_stage.dart` | `novel-reader.md` | Pagination stage, chrome, immersive lifecycle |

## Quality Check

- `python3 tool/check_spec.py --diff` lists the spec files for your
  changes; confirm each rule there still holds.
- `dart format --output=none --set-exit-if-changed lib test` and
  `flutter analyze` are clean.
- Run the tests named in the **Check** fields of the rules you touched,
  plus `test/architecture/`.
- UI text changes: run `test/locale_layout/`.
- Any new animation has a reduced-motion test.
