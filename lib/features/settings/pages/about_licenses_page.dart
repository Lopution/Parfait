import 'dart:async';

import 'package:flutter/foundation.dart' show LicenseEntry, LicenseRegistry;
import 'package:flutter/widgets.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../../app/layout/content_widths.dart';
import '../../../app/motion/motion_tokens.dart';
import '../../../app/navigation/func_page.dart';
import '../../../app/theme/func_semantic_tokens.dart';
import '../../../app/ui/ui.dart';
import '../../../app/widgets/app_spinner.dart';
import '../../../app/widgets/app_top_bar.dart';
import '../../../app/widgets/settings/settings_group.dart';
import '../../../app/widgets/settings/settings_group_content.dart';
import '../../../app/widgets/settings/settings_tile.dart';
import '../../../l10n/context.dart';
import '../settings_helpers.dart';

/// The launcher icon, the app's name and its attribution, on the page
/// surface where the group titles start.
class AboutAppHeader extends StatelessWidget {
  const AboutAppHeader({
    super.key,
    required this.name,
    required this.attribution,
  });

  final String name;
  final Widget attribution;

  static const _artworkSize = 56.0;

  @override
  Widget build(BuildContext context) {
    final theme = ParfaitTheme.of(context);
    return Padding(
      // A group's margin and its rows' inset: where the titles start.
      padding: const EdgeInsets.fromLTRB(
        FuncSpacing.xxl,
        FuncSpacing.sm,
        FuncSpacing.xxl,
        FuncSpacing.xl,
      ),
      child: Row(
        children: [
          // Decoration: the name beside it names the app.
          Image.asset(
            'assets/branding/parfait_icon.png',
            width: _artworkSize,
            height: _artworkSize,
            excludeFromSemantics: true,
          ),
          const SizedBox(width: FuncSpacing.lg),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name, style: theme.typography.titleLarge),
                const SizedBox(height: FuncSpacing.xxs),
                DefaultTextStyle.merge(
                  style: theme.typography.bodyMedium.copyWith(
                    color: theme.colors.textSecondary,
                  ),
                  child: attribution,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Open-source licenses page wrapped in [AppTopBar] so mobile and desktop keep
/// the app's unified header instead of Flutter's default [LicensePage] chrome.
class LicensesSettingsPage extends StatefulWidget {
  const LicensesSettingsPage({super.key, this.applicationVersion});

  final String? applicationVersion;

  @override
  State<LicensesSettingsPage> createState() => _LicensesSettingsPageState();
}

class _LicensesSettingsPageState extends State<LicensesSettingsPage> {
  late final Future<_LicenseCatalog> _catalog = _load();

  Future<_LicenseCatalog> _load() async {
    final results = await Future.wait<Object>([
      PackageInfo.fromPlatform(),
      LicenseRegistry.licenses.toList(),
    ]);
    final info = results[0] as PackageInfo;
    final entries = results[1] as List<LicenseEntry>;
    final byPackage = <String, List<String>>{};
    for (final entry in entries) {
      final buffer = StringBuffer();
      for (final paragraph in entry.paragraphs) {
        if (paragraph.text.isEmpty) continue;
        if (buffer.isNotEmpty) buffer.write('\n\n');
        if (paragraph.indent > 0) {
          buffer.write('  ' * paragraph.indent);
        }
        buffer.write(paragraph.text);
      }
      final block = buffer.toString();
      if (block.isEmpty) continue;
      for (final package in entry.packages) {
        (byPackage[package] ??= []).add(block);
      }
    }
    final packages = byPackage.entries.toList()
      ..sort((a, b) => a.key.toLowerCase().compareTo(b.key.toLowerCase()));
    return _LicenseCatalog(version: info.version, packages: packages);
  }

  @override
  Widget build(BuildContext context) {
    final materialL10n = context.l10n;
    final embedded = SettingsDetailScope.maybeOf(context) != null;
    final contentWidth = embedded ? 780.0 : ContentWidths.settings;
    final paperSurface = settingsPageSurface(context);
    return ParfaitScaffold(
      backgroundColor: paperSurface,
      appBar: AppTopBar(
        backgroundColor: paperSurface,
        contentWidth: contentWidth,
        title: Text(materialL10n.licensesPageTitle),
      ),
      body: settingsNarrowBody(
        FutureBuilder<_LicenseCatalog>(
          future: _catalog,
          builder: (context, snapshot) {
            final data = snapshot.data;
            if (data == null) {
              return const Center(child: AppSpinner());
            }
            final effectiveVersion = widget.applicationVersion ?? data.version;
            return ListView(
              padding: const EdgeInsets.only(
                top: FuncSpacing.sm,
                bottom: FuncSpacing.xl,
              ),
              children: [
                AboutAppHeader(
                  name: 'Parfait',
                  attribution: Text(
                    effectiveVersion.isEmpty
                        ? context.l10n.aboutLicenseText
                        : '$effectiveVersion\n${context.l10n.aboutLicenseText}',
                  ),
                ),
                SettingsGroup(
                  children: [
                    for (final entry in data.packages)
                      SettingsTile(
                        title: entry.key,
                        subtitle: Text(
                          materialL10n.licensesPackageDetailText(
                            entry.value.length,
                          ),
                        ),
                        onTap: () {
                          final duration = MotionTokens.resolve(
                            context,
                            MotionTokens.pageTransition,
                          );
                          unawaited(
                            Navigator.of(context).push<void>(
                              FuncPage<void>(
                                transitionDuration: duration,
                                reverseTransitionDuration: duration,
                                child: _PackageLicensesPage(
                                  packageName: entry.key,
                                  blocks: entry.value,
                                  contentWidth: contentWidth,
                                ),
                              ).createRoute(context),
                            ),
                          );
                        },
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _LicenseCatalog {
  const _LicenseCatalog({required this.version, required this.packages});

  final String version;
  final List<MapEntry<String, List<String>>> packages;
}

class _PackageLicensesPage extends StatelessWidget {
  const _PackageLicensesPage({
    required this.packageName,
    required this.blocks,
    required this.contentWidth,
  });

  final String packageName;
  final List<String> blocks;
  final double contentWidth;

  @override
  Widget build(BuildContext context) {
    final paperSurface = settingsPageSurface(context);
    return ParfaitScaffold(
      backgroundColor: paperSurface,
      appBar: AppTopBar(
        backgroundColor: paperSurface,
        contentWidth: contentWidth,
        title: Text(packageName),
      ),
      body: settingsNarrowBody(
        ListView(
          padding: const EdgeInsets.only(
            top: FuncSpacing.sm,
            bottom: FuncSpacing.xl,
          ),
          children: [
            SettingsGroup(
              children: [
                for (final block in blocks)
                  SettingsGroupContent(
                    child: ParfaitSelectableText(
                      block,
                      style: ParfaitTheme.typographyOf(context).bodyMedium,
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
