import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:parfait/app/layout/input_modality.dart';
import 'package:parfait/core/platform/desktop_window_channel.dart';
import 'package:parfait/core/platform/platform_caps.dart';

/// A virtual device for E2E and route-smoke scenes: panel in physical pixels,
/// density, system bar/cutout insets in logical pixels, and platform identity.
class ReviewDevice {
  const ReviewDevice({
    required this.physicalSize,
    required this.dpr,
    this.statusBar = 0,
    this.navigationBar = 0,
    this.cutout = 0,
    this.display,
    this.targetPlatform = TargetPlatform.android,
    this.platformCaps = const PlatformCaps(isAndroid: true),
    this.desktopMetrics,
    this.inputModality,
  });

  final Size physicalSize;
  final double dpr;
  final double statusBar;
  final double navigationBar;
  final double cutout;
  final Size? display;
  final TargetPlatform targetPlatform;
  final PlatformCaps platformCaps;
  final DesktopWindowPlatformMetrics? desktopMetrics;
  final InputModality? inputModality;

  Size get displaySize => display ?? physicalSize / dpr;
}

const reviewDevices = <String, ReviewDevice>{
  // 411 x 896.
  'phone': ReviewDevice(
    physicalSize: Size(1440, 3136),
    dpr: 3.5,
    statusBar: 40,
    navigationBar: 16,
  ),
  // 896 x 411, camera cutout on the left.
  'phone-landscape': ReviewDevice(
    physicalSize: Size(3136, 1440),
    dpr: 3.5,
    statusBar: 40,
    navigationBar: 16,
    cutout: 40,
  ),
  // 1280 x 800.
  'tablet-landscape': ReviewDevice(
    physicalSize: Size(2560, 1600),
    dpr: 2,
    statusBar: 24,
    navigationBar: 16,
  ),
  // 1440 x 900 desktop window on a 1920 x 1080 monitor.
  'desktop': ReviewDevice(
    physicalSize: Size(2880, 1800),
    dpr: 2,
    display: Size(1920, 1080),
    targetPlatform: TargetPlatform.windows,
    platformCaps: PlatformCaps(isWindows: true),
    inputModality: InputModality.pointer,
    desktopMetrics: DesktopWindowPlatformMetrics(usesSystemTitleBar: false),
  ),
  // 393 x 852 notched iPhone.
  'iphone': ReviewDevice(
    physicalSize: Size(1179, 2556),
    dpr: 3,
    statusBar: 59,
    navigationBar: 34,
    targetPlatform: TargetPlatform.iOS,
    platformCaps: PlatformCaps(isIOS: true),
    inputModality: InputModality.touch,
  ),
};

final ReviewDevice reviewDevice = reviewDevices['phone']!;

void applyReviewDevice(
  WidgetTester tester, {
  required Locale locale,
  double textScale = 1.0,
  Brightness brightness = Brightness.light,
  ReviewDevice? device,
}) {
  final view = tester.view;
  device ??= reviewDevice;
  addTearDown(view.reset);
  addTearDown(view.display.resetSize);
  view.physicalSize = device.physicalSize;
  view.devicePixelRatio = device.dpr;
  view.display.size = device.displaySize * view.display.devicePixelRatio;
  final insets = FakeViewPadding(
    left: device.cutout * device.dpr,
    top: device.statusBar * device.dpr,
    bottom: device.navigationBar * device.dpr,
  );
  view.padding = insets;
  view.viewPadding = insets;
  final dispatcher = tester.platformDispatcher;
  dispatcher.localesTestValue = [locale];
  dispatcher.localeTestValue = locale;
  dispatcher.textScaleFactorTestValue = textScale;
  dispatcher.platformBrightnessTestValue = brightness;
  dispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
    accessibleNavigation: true,
  );
  debugDefaultTargetPlatformOverride = device.targetPlatform;
  PlatformCaps.debugSystemOverride = device.platformCaps;
  debugDisableShadows = false;
}

void resetReviewDevice(WidgetTester tester) {
  final dispatcher = tester.platformDispatcher;
  dispatcher.clearLocalesTestValue();
  dispatcher.clearLocaleTestValue();
  dispatcher.clearTextScaleFactorTestValue();
  dispatcher.clearPlatformBrightnessTestValue();
  dispatcher.clearAccessibilityFeaturesTestValue();
  debugDefaultTargetPlatformOverride = null;
  PlatformCaps.debugSystemOverride = null;
  debugDisableShadows = true;
}
