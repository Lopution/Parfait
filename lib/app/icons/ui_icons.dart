import 'package:flutter/widgets.dart';

import 'app_icons.dart';

/// Unified fine-stroke UI icons compiled into `assets/icon.ttf`,
/// complementing custom domain glyphs in [AppIcons] so no raw Material
/// `Icons.*` glyph leaks into app chrome (`THEME-16`).
abstract final class UiIcons {
  static const IconData add = AppIcons.uiAdd;
  static const IconData arrowBack = AppIcons.uiArrowBack;
  static const IconData arrowForward = AppIcons.uiArrowForward;
  static const IconData cancelCircle = AppIcons.uiCancelCircle;
  static const IconData check = AppIcons.uiCheck;
  static const IconData checkCircle = AppIcons.uiCheckCircle;
  static const IconData checklist = AppIcons.uiChecklist;
  static const IconData chevronLeft = AppIcons.uiChevronLeft;
  static const IconData chevronRight = AppIcons.uiChevronRight;
  static const IconData circleUnchecked = AppIcons.uiCircleUnchecked;
  static const IconData clock = AppIcons.uiClock;
  static const IconData close = AppIcons.uiClose;
  static const IconData columns = AppIcons.uiColumns;
  static const IconData devices = AppIcons.uiDevices;
  static const IconData displaySettings = AppIcons.uiDisplaySettings;
  static const IconData dragHandle = AppIcons.uiDragHandle;
  static const IconData dropdown = AppIcons.uiDropdown;
  static const IconData errorFatal = AppIcons.uiErrorFatal;
  static const IconData errorOutline = AppIcons.uiErrorOutline;
  static const IconData expandLess = AppIcons.uiExpandLess;
  static const IconData expandMore = AppIcons.uiExpandMore;
  static const IconData fillSuggestion = AppIcons.uiFillSuggestion;
  static const IconData firstPage = AppIcons.uiFirstPage;
  static const IconData hourglass = AppIcons.uiHourglass;
  static const IconData inbox = AppIcons.uiInbox;
  static const IconData more = AppIcons.uiMore;
  static const IconData pause = AppIcons.uiPause;
  static const IconData pauseCircle = AppIcons.uiPauseCircle;
  static const IconData pin = AppIcons.uiPin;
  static const IconData pinOff = AppIcons.uiPinOff;
  static const IconData play = AppIcons.uiPlay;
  static const IconData pointer = AppIcons.uiPointer;
  static const IconData recordDot = AppIcons.uiRecordDot;
  static const IconData refresh = AppIcons.uiRefresh;
  static const IconData removeCircle = AppIcons.uiRemoveCircle;
  static const IconData reset = AppIcons.uiReset;
  static const IconData selectAll = AppIcons.uiSelectAll;
  static const IconData touch = AppIcons.uiTouch;
  static const IconData warning = AppIcons.uiWarning;
}
