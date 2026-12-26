import 'package:flutter/foundation.dart'
    show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'widgets/page_transitions.dart';

/// Windows 端统一使用的界面字体。
///
/// Flutter 在 Windows 上默认用 Segoe UI 渲染西文，中文再按字符回退到微软雅黑。
/// 两套字体的字重档位对不上：Segoe UI 有 Semilight / Semibold，微软雅黑只有
/// Light / Regular / Bold，于是 w500、w600 时同一行里的西文和中文会被匹配到
/// 不同的粗细（例如「WiFi 下默认音质」里的 WiFi 明显比后面的中文粗一截），
/// 看起来就是字形粗细忽轻忽重。Android 上西文 Roboto 与中文 Noto Sans CJK
/// 字重一致，所以平板没有这个问题。
///
/// 这里在 Windows 上把整行文字都交给微软雅黑（它的西文字形与中文同一套设计），
/// 其他平台仍用系统默认字体（Android 即 Roboto + Noto Sans CJK）。
String? get platformFontFamily =>
    (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows)
        ? 'Microsoft YaHei UI'
        : null;

/// Windows 字体回退链：优先「微软雅黑 UI」，再退回同族「微软雅黑」与 Segoe UI。
const List<String> platformFontFallback = <String>[
  'Microsoft YaHei UI',
  'Microsoft YaHei',
  'Segoe UI',
];

/// Apple Music 风格配色（播放页固定深色，不随外观设置变化）
const kBg = Color(0xFF000000);
const kCard = Color(0xFF1C1C1E);
const kCard2 = Color(0xFF2C2C2E);
const kCard3 = Color(0xFF3A3A3C);
const kAccent = Color(0xFFFA2D48);
const kSub = Color(0xFF8E8E93);
const kSub2 = Color(0xFF636366);

/// ---------- 外观设置（跟随系统 / 浅色 / 深色） ----------

/// 持久化键：'system' | 'light' | 'dark'。
const kThemeModePrefKey = 'app_theme_mode';

class AppThemeController extends ChangeNotifier {
  ThemeMode _mode = ThemeMode.system;
  bool _systemDark = false;
  SharedPreferences? _prefs;

  ThemeMode get mode => _mode;

  /// 当前实际是否使用深色界面（系统模式时跟随系统亮度）。
  bool get isDark =>
      _mode == ThemeMode.dark ||
      (_mode == ThemeMode.system && _systemDark);

  /// 在 runApp 之前调用：读取保存的外观设置与当前系统亮度。
  Future<void> init(SharedPreferences prefs) async {
    _prefs = prefs;
    final saved = prefs.getString(kThemeModePrefKey);
    _mode = switch (saved) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    _systemDark = _platformDark();
  }

  bool _platformDark() =>
      WidgetsBinding.instance.platformDispatcher.platformBrightness ==
      Brightness.dark;

  /// 系统深浅色切换（仅「跟随系统」时生效）。
  void updateSystemBrightness(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    if (_systemDark == dark) return;
    _systemDark = dark;
    if (_mode == ThemeMode.system) notifyListeners();
  }

  Future<void> setMode(ThemeMode mode) async {
    if (_mode == mode) return;
    _mode = mode;
    // 重新读取系统亮度，避免长时间后台后系统已切换而值过期。
    _systemDark = _platformDark();
    notifyListeners();
    await _prefs?.setString(kThemeModePrefKey, switch (mode) {
      ThemeMode.light => 'light',
      ThemeMode.dark => 'dark',
      ThemeMode.system => 'system',
    });
  }

  String get modeLabel => switch (_mode) {
    ThemeMode.light => '浅色',
    ThemeMode.dark => '深色',
    ThemeMode.system => '跟随系统（${isDark ? '当前深色' : '当前浅色'}）',
  };
}

final AppThemeController appTheme = AppThemeController();

/// 在 build 中调用：声明对该组件所在处主题的依赖，浅色/深色切换时触发重建。
@pragma('vm:prefer-inline')
void watchAppTheme(BuildContext context) {
  Theme.of(context);
}

class _MeiloPalette {
  const _MeiloPalette({
    required this.bg,
    required this.grouped,
    required this.card,
    required this.text,
    required this.text2,
    required this.text3,
    required this.separator,
    required this.fill,
    required this.fill2,
    required this.accent,
    required this.blue,
    required this.elevated,
    required this.hairline,
    required this.placeholder,
    required this.glassTint,
    required this.glassEdge,
    required this.glassShadowAlpha,
  });

  final Color bg;
  final Color grouped;
  final Color card;
  final Color text;
  final Color text2;
  final Color text3;
  final Color separator;
  final Color fill;
  final Color fill2;
  final Color accent;
  final Color blue;

  /// 浮在渐变背景上的卡片 / 胶囊底色（浅色为白，深色为深灰）。
  final Color elevated;

  /// 轻描边 / 分割线（浅色为淡黑，深色为淡白）。
  final Color hairline;

  /// 图片加载占位底色。
  final Color placeholder;

  /// 液态玻璃染色（浅色为透明白，深色为半透明深灰）。
  final Color glassTint;

  /// 玻璃边缘高光。
  final Color glassEdge;

  /// 玻璃投影不透明度。
  final double glassShadowAlpha;
}

const _lightPalette = _MeiloPalette(
  bg: Color(0xFFFFFFFF),
  grouped: Color(0xFFF2F2F7),
  card: Color(0xFFFFFFFF),
  text: Color(0xFF000000),
  text2: Color(0xFF8E8E93),
  text3: Color(0xFFC7C7CC),
  separator: Color(0xFFE5E5EA),
  fill: Color(0xFFF2F2F7),
  fill2: Color(0xFFE9E9EE),
  accent: Color(0xFFFF453A),
  blue: Color(0xFF007AFF),
  elevated: Color(0xFFFFFFFF),
  hairline: Color(0x14000000),
  placeholder: Color(0xFFD8D8DC),
  glassTint: Color(0x29FFFFFF),
  glassEdge: Color(0x8CFFFFFF),
  glassShadowAlpha: 0.10,
);

const _darkPalette = _MeiloPalette(
  bg: Color(0xFF000000),
  grouped: Color(0xFF000000),
  card: Color(0xFF1C1C1E),
  text: Color(0xFFFFFFFF),
  text2: Color(0xFF98989F),
  text3: Color(0xFF6C6C70),
  separator: Color(0xFF38383A),
  fill: Color(0xFF1C1C1E),
  fill2: Color(0xFF2C2C2E),
  accent: Color(0xFFFF453A),
  blue: Color(0xFF0A84FF),
  elevated: Color(0xFF1C1C1E),
  hairline: Color(0x24FFFFFF),
  placeholder: Color(0xFF2C2C2E),
  glassTint: Color(0x4D1C1C1E),
  glassEdge: Color(0x2EFFFFFF),
  glassShadowAlpha: 0.34,
);

_MeiloPalette get _pal => appTheme.isDark ? _darkPalette : _lightPalette;

/// ---------- MeiloX 风格主界面配色（浅色 / 深色自动切换） ----------
Color get mBg => _pal.bg;
Color get mGrouped => _pal.grouped;
Color get mCard => _pal.card;
Color get mText => _pal.text;
Color get mText2 => _pal.text2;
Color get mText3 => _pal.text3;
Color get mSeparator => _pal.separator;
Color get mFill => _pal.fill;
Color get mFill2 => _pal.fill2;
Color get mAccent => _pal.accent;
Color get mBlue => _pal.blue;
Color get mElevated => _pal.elevated;
Color get mHairline => _pal.hairline;
Color get mPlaceholder => _pal.placeholder;
Color get mGlassTint => _pal.glassTint;
Color get mGlassEdge => _pal.glassEdge;
double get mGlassShadowAlpha => _pal.glassShadowAlpha;

ThemeData buildAppTheme() {
  final base = ThemeData(
    brightness: Brightness.dark,
    useMaterial3: true,
    fontFamily: platformFontFamily,
    fontFamilyFallback: platformFontFallback,
  );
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
      contentTextStyle: TextStyle(
        color: Colors.white,
        fontSize: 14,
        fontFamily: platformFontFamily,
        fontFamilyFallback: platformFontFallback,
      ),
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

/// 依据当前外观设置（跟随系统 / 浅色 / 深色）返回主界面主题。
ThemeData buildMeiloXTheme() =>
    appTheme.isDark ? buildDarkMeiloXTheme() : buildLightTheme();

ThemeData buildLightTheme() => _buildMeiloXTheme(dark: false);

ThemeData buildDarkMeiloXTheme() => _buildMeiloXTheme(dark: true);

ThemeData _buildMeiloXTheme({required bool dark}) {
  final p = dark ? _darkPalette : _lightPalette;
  final brightness = dark ? Brightness.dark : Brightness.light;
  final overlay = SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
    statusBarBrightness: dark ? Brightness.dark : Brightness.light,
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarDividerColor: Colors.transparent,
    systemNavigationBarIconBrightness: dark ? Brightness.light : Brightness.dark,
    systemNavigationBarContrastEnforced: false,
  );
  final base = ThemeData(
    brightness: brightness,
    useMaterial3: true,
    fontFamily: platformFontFamily,
    fontFamilyFallback: platformFontFallback,
  );
  final scheme =
      ColorScheme.fromSeed(
        seedColor: p.accent,
        brightness: brightness,
      ).copyWith(
        primary: p.accent,
        onPrimary: Colors.white,
        surface: p.bg,
        onSurface: p.text,
        onSurfaceVariant: p.text2,
        surfaceContainerHighest: p.fill,
        outline: p.text3,
      );
  return base.copyWith(
    colorScheme: scheme,
    scaffoldBackgroundColor: p.bg,
    canvasColor: p.bg,
    appBarTheme: AppBarTheme(
      backgroundColor: p.bg,
      foregroundColor: p.text,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
      centerTitle: false,
      iconTheme: IconThemeData(color: p.text),
      systemOverlayStyle: overlay,
      titleTextStyle: TextStyle(
        color: p.text,
        fontSize: 17,
        fontWeight: FontWeight.w600,
        fontFamily: platformFontFamily,
        fontFamilyFallback: platformFontFallback,
      ),
    ),
    textTheme: base.textTheme.apply(bodyColor: p.text, displayColor: p.text),
    dividerColor: p.separator,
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
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: p.accent,
      selectionColor: p.accent.withValues(alpha: 0.22),
      selectionHandleColor: p.accent,
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: dark ? const Color(0xFF3A3A3C) : const Color(0xFF2C2C2E),
      contentTextStyle: TextStyle(
        color: Colors.white,
        fontSize: 14,
        fontFamily: platformFontFamily,
        fontFamilyFallback: platformFontFallback,
      ),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) => Colors.white),
      trackColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? p.accent : p.separator,
      ),
      trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: p.card,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      titleTextStyle: TextStyle(
        color: p.text,
        fontSize: 18,
        fontWeight: FontWeight.w700,
        fontFamily: platformFontFamily,
        fontFamilyFallback: platformFontFallback,
      ),
      contentTextStyle: TextStyle(
        color: p.text2,
        fontSize: 14,
        height: 1.5,
        fontFamily: platformFontFamily,
        fontFamilyFallback: platformFontFallback,
      ),
    ),
  );
}

/// 应用启动时的系统栏样式（随外观设置调整状态栏图标明暗）。
void applySystemUi() {
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  final dark = appTheme.isDark;
  SystemChrome.setSystemUIOverlayStyle(
    SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
      statusBarBrightness: dark ? Brightness.dark : Brightness.light,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarIconBrightness: dark
          ? Brightness.light
          : Brightness.dark,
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
