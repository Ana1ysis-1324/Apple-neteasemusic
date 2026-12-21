import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// 是否使用「平板横屏 / 桌面宽屏」布局。
///
/// - Windows / Linux / macOS 桌面：窗口足够宽且为横屏比例（宽 ≥ 840 且宽 > 高）。
/// - Android / iPad：短边 ≥ 600 且横屏（宽度 > 高度）；竖屏一律保持手机样式。
/// - 手机横屏（短边 < 600）仍保持手机样式，避免控制区被压扁。
bool usesTabletWide(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  final w = size.width;
  final h = size.height;
  if (w < 840 || w <= h) return false;
  if (kIsWeb) return false;
  switch (defaultTargetPlatform) {
    case TargetPlatform.windows:
    case TargetPlatform.linux:
    case TargetPlatform.macOS:
      return true;
    default:
      return h >= 600;
  }
}
