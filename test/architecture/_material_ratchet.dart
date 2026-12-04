// Terminal Level-2 de-Materialization allowlist: EXACTLY 5 host/input files in
// `lib/` may import `package:material_ui/material_ui.dart` (0 in `lib/features/`,
// 0 in `lib/core/`).
const Set<String> materialImportAllowList = {
  'lib/app/app.dart',
  'lib/app/ui/controls/parfait_selection_area.dart',
  'lib/app/ui/controls/parfait_text_field.dart',
  'lib/app/ui/theme/material_host_adapter.dart',
  'lib/l10n/app_localizations_delegates.dart',
};
