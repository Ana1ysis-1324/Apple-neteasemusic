import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'widgets/page_transitions.dart';

/// Apple Music 风格配色
const kBg = Color(0xFF000000);
const kCard = Color(0xFF1C1C1E);
const kCard2 = Color(0xFF2C2C2E);
const kCard3 = Color(0xFF3A3A3C);
const kAccent = Color(0xFFFA2D48);
const kSub = Color(0xFF8E8E93);
const kSub2 = Color(0xFF636366);

ThemeData buildAppTheme() {
  final base = ThemeData(brightness: Brightness.dark, useMaterial3: true);
  final scheme =
      ColorScheme.fromSeed(
        seedColor: kAccent,
        brightness: Brightness.dark,
      ).copyWith(
        primary: kAccent,
        onPrimary: Colors.white,
        surface: kBg,
        onSurface: Colors.white,
        surfaceContainerHighest: kCard,
      );
  return base.copyWith(
    colorScheme: scheme,
    scaffoldBackgroundColor: kBg,
    canvasColor: kBg,
    appBarTheme: const AppBarTheme(
      backgroundColor: kBg,
      foregroundColor: Colors.white,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
      centerTitle: false,
    ),
    textTheme: base.textTheme.apply(
      bodyColor: Colors.white,
      displayColor: Colors.white,
    ),
    dividerColor: const Color(0xFF2C2C2E),
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    sliderTheme: const SliderThemeData(
      trackHeight: 3,
      activeTrackColor: Colors.white,
      inactiveTrackColor: Color(0x33FFFFFF),
      thumbColor: Colors.white,
      overlayShape: RoundSliderOverlayShape(overlayRadius: 14),
      thumbShape: RoundSliderThumbShape(enabledThumbRadius: 6),
      trackShape: RoundedRectSliderTrackShape(),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: const Color(0xFF3A3A3C),
      contentTextStyle: const TextStyle(color: Colors.white, fontSize: 14),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? Colors.white : null,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? kAccent : null,
      ),
    ),
  );
}

/// ---------- MeiloX 风格浅色主界面配色 ----------
/// 参考 MeiloX 首页截图的纯白背景、纯黑文字与 iOS 红选中态。
const mBg = Color(0xFFFFFFFF);
const mGrouped = Color(0xFFF2F2F7);
const mCard = Color(0xFFFFFFFF);
const mText = Color(0xFF000000);
const mText2 = Color(0xFF8E8E93);
const mText3 = Color(0xFFC7C7CC);
const mSeparator = Color(0xFFE5E5EA);
const mFill = Color(0xFFF2F2F7);
const mFill2 = Color(0xFFE9E9EE);
const mAccent = Color(0xFFFF453A);
const mBlue = Color(0xFF007AFF);

ThemeData buildLightTheme() {
  final base = ThemeData(brightness: Brightness.light, useMaterial3: true);
  final scheme =
      ColorScheme.fromSeed(
        seedColor: mAccent,
        brightness: Brightness.light,
      ).copyWith(
        primary: mAccent,
        onPrimary: Colors.white,
        surface: mBg,
        onSurface: mText,
        onSurfaceVariant: mText2,
        surfaceContainerHighest: mFill,
        outline: mText3,
      );
  return base.copyWith(
    colorScheme: scheme,
    scaffoldBackgroundColor: mBg,
    canvasColor: mBg,
    appBarTheme: const AppBarTheme(
      backgroundColor: mBg,
      foregroundColor: mText,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
      centerTitle: false,
      iconTheme: IconThemeData(color: mText),
      titleTextStyle: TextStyle(
        color: mText,
        fontSize: 17,
        fontWeight: FontWeight.w600,
      ),
    ),
    textTheme: base.textTheme.apply(bodyColor: mText, displayColor: mText),
    dividerColor: mSeparator,
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    hoverColor: Colors.transparent,
    // 保留 1.1.7 的 Android 预测返回 / 淡入前进转场外观，并在返回转场期间
    // 用快照替换整页内容参与缩放、圆角裁剪与淡出，避免每帧重新栅格化复杂页面
    // （见 widgets/page_transitions.dart）。
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: <TargetPlatform, PageTransitionsBuilder>{
        TargetPlatform.android: SnapshotPredictiveBackTransitionsBuilder(),
        TargetPlatform.fuchsia: SnapshotPredictiveBackTransitionsBuilder(),
        TargetPlatform.linux: SnapshotPredictiveBackTransitionsBuilder(),
        TargetPlatform.windows: SnapshotPredictiveBackTransitionsBuilder(),
      },
    ),
    textSelectionTheme: const TextSelectionThemeData(
      cursorColor: mAccent,
      selectionColor: Color(0x33FF453A),
      selectionHandleColor: mAccent,
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: const Color(0xFF2C2C2E),
      contentTextStyle: const TextStyle(color: Colors.white, fontSize: 14),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) => Colors.white),
      trackColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected)
            ? mAccent
            : const Color(0xFFE5E5EA),
      ),
      trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: mCard,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      titleTextStyle: const TextStyle(
        color: mText,
        fontSize: 18,
        fontWeight: FontWeight.w700,
      ),
      contentTextStyle: const TextStyle(
        color: mText2,
        fontSize: 14,
        height: 1.5,
      ),
    ),
  );
}

void applySystemUi() {
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
      statusBarBrightness: Brightness.light,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarIconBrightness: Brightness.dark,
      systemNavigationBarContrastEnforced: false,
    ),
  );
}

/// 播放页固定为 Apple Music 深色风格，进入时切换为白色状态栏图标。
void applyPlayerSystemUi() {
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      statusBarBrightness: Brightness.dark,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarIconBrightness: Brightness.light,
      systemNavigationBarContrastEnforced: false,
    ),
  );
}

String fmtDuration(int ms) {
  if (ms <= 0) return '';
  final total = (ms / 1000).round();
  final m = total ~/ 60;
  final s = total % 60;
  return '$m:${s.toString().padLeft(2, '0')}';
}

String fmtTime(Duration d) {
  if (d <= Duration.zero) return '0:00';
  final total = d.inSeconds;
  final m = total ~/ 60;
  final s = total % 60;
  return '$m:${s.toString().padLeft(2, '0')}';
}

String fmtCount(int n) {
  if (n >= 100000000) return '${(n / 100000000).toStringAsFixed(1)}亿';
  if (n >= 10000)
    return '${(n / 10000).toStringAsFixed(n >= 1000000 ? 0 : 1)}万';
  return '$n';
}

/// 文件大小格式化（B / KB / MB / GB）。
String fmtBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }
  return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
}
