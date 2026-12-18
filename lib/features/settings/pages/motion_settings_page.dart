import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/haptics/app_haptics.dart';
import '../../../app/haptics/haptics_driver.dart';
import '../../../app/widgets/app_menu_button.dart';
import '../../../app/widgets/settings/settings_control.dart';
import '../../../app/widgets/settings/settings_group.dart';
import '../../../app/widgets/settings/settings_menu_tile.dart';
import '../../../core/settings/app_settings.dart';
import '../../../core/settings/settings_controller.dart';
import '../../../l10n/context.dart';
import '../settings_catalog.dart';
import '../settings_helpers.dart';
import '../settings_page_scaffold.dart';

/// Motion and haptics: page transition style, animation speed, reduce
/// motion, press feedback and the Android haptic strength picker.
class MotionSettingsPage extends ConsumerWidget {
  const MotionSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => SettingsLoadedPage(
    titleKey: 'motionSettings',
    childrenBuilder: (context, ref, settings) {
      final caps = settingsPlatformCaps(context);
      return [
        SettingsGroup(
          title: Text(context.l10n.motionAnimation),
          children: [
            SettingsMenuTile<AnimationSpeed>(
              setting: Setting.animationSpeed,
              value: settings.animationSpeed,
              options: [
                for (final speed in AnimationSpeed.values)
                  AppMenuEntry<AnimationSpeed>(
                    value: speed,
                    label: animationSpeedLabel(context, speed),
                  ),
              ],
              // Greyed out while reduce motion is on: the gate collapses every
              // animation to zero, so the speed has nothing to drive.
              onChanged: settings.reduceMotion
                  ? null
                  : persistSettingUpdate(
                      context,
                      ref,
                      (s, speed) => s.copyWith(animationSpeed: speed),
                    ),
            ),
            SettingsControl(
              setting: Setting.reduceMotion,
              subtitle: Text(context.l10n.reduceMotionHint),
              value: settings.reduceMotion,
              onChanged: persistSettingUpdate(
                context,
                ref,
                (s, v) => s.copyWith(reduceMotion: v),
              ),
            ),
            SettingsControl(
              setting: Setting.pressFeedback,
              subtitle: Text(context.l10n.pressFeedbackHint),
              value: settings.pressFeedback,
              onChanged: persistSettingUpdate(
                context,
                ref,
                (s, v) => s.copyWith(pressFeedback: v),
              ),
            ),
          ],
        ),
        // Android always exposes haptic strength; iOS exposes it when the
        // device reports Taptic / Core Haptics capability.
        if (caps.isAndroid ||
            (caps.isIOS &&
                switch (ref.watch(hapticsCapabilityProvider)) {
                  AsyncData(:final value) => value.tier != HapticsTier.none,
                  _ => false,
                }))
          _HapticStrengthGroup(selected: settings.hapticStrength),
      ];
    },
  );
}

/// Strength picker with the device's capability under it. Picking a level
/// plays it at once, so the user feels the choice before leaving the page.
class _HapticStrengthGroup extends ConsumerWidget {
  const _HapticStrengthGroup({required this.selected});

  final HapticStrength selected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final capability = ref.watch(hapticsCapabilityProvider);
    return SettingsGroup(
      title: Text(l10n.motionHaptics),
      children: [
        SettingsMenuTile<HapticStrength>(
          setting: Setting.hapticStrength,
          subtitle: switch (capability) {
            AsyncData(:final value) => Text(
              [
                _hapticTierText(context, value.tier),
                if (value.systemOff) l10n.hapticSystemOff,
              ].join('\n'),
            ),
            AsyncError() => Text(l10n.hapticTierUnknown),
            _ => null,
          },
          value: selected,
          options: [
            for (final strength in HapticStrength.values)
              AppMenuEntry<HapticStrength>(
                value: strength,
                label: _hapticStrengthText(context, strength),
              ),
          ],
          // The preview below is this picker's haptic.
          haptics: false,
          onChanged: (strength) {
            AppHaptics.preview(strength);
            unawaited(
              persistSettings(
                context,
                () => ref
                    .read(settingsProvider.notifier)
                    .patch((s) => s.copyWith(hapticStrength: strength)),
              ),
            );
          },
        ),
      ],
    );
  }
}

String _hapticStrengthText(BuildContext context, HapticStrength strength) =>
    switch (strength) {
      HapticStrength.off => context.l10n.hapticStrengthOff,
      HapticStrength.light => context.l10n.hapticStrengthLight,
      HapticStrength.standard => context.l10n.hapticStrengthStandard,
      HapticStrength.strong => context.l10n.hapticStrengthStrong,
    };

String _hapticTierText(BuildContext context, HapticsTier tier) =>
    switch (tier) {
      HapticsTier.composition => context.l10n.hapticTierComposition,
      HapticsTier.predefined => context.l10n.hapticTierPredefined,
      HapticsTier.system => context.l10n.hapticTierSystem,
      HapticsTier.none => context.l10n.hapticTierNone,
    };
