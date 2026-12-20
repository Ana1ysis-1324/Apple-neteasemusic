/// Apple Music / MeiloX 风格的自绘图标
///
/// 造型对齐 SF Symbols（44dp 基准）：
/// - 暂停：两根圆角竖条（总宽约 30dp、高约 38dp）
/// - 播放：圆角三角
/// - 上一首 / 下一首：双三角（整体约 42×22dp）
/// - 歌词：带引号的对话气泡（描边 / 实心）
/// - 播放队列：带圆点的三行列表
/// - 工具栏选中态：36dp 白色圆形底 + `BlendMode.clear` 抠空图标
library;

import 'package:flutter/material.dart';

enum AppleGlyphKind {
  play,
  pause,
  skipBack,
  skipForward,
  quote,
  quoteFilled,
  queue,
}

/// 在 [size] 画布上按 Apple Music 造型绘制图标。
///
/// [blendMode] 用于工具栏选中态的抠空绘制。
void paintAppleGlyph(
  Canvas canvas,
  Size size,
  AppleGlyphKind kind, {
  required Color color,
  BlendMode blendMode = BlendMode.srcOver,
}) {
  final w = size.width;
  final h = size.height;
  final fill = Paint()
    ..color = color
    ..style = PaintingStyle.fill
    ..isAntiAlias = true
    ..blendMode = blendMode;
  final stroke = Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeJoin = StrokeJoin.round
    ..strokeCap = StrokeCap.round
    ..isAntiAlias = true
    ..blendMode = blendMode;

  switch (kind) {
    case AppleGlyphKind.play:
      // SF play.fill：圆角三角，视觉重心略偏右
      final path = Path()
        ..moveTo(w * 0.28, h * 0.13)
        ..lineTo(w * 0.84, h * 0.50)
        ..lineTo(w * 0.28, h * 0.87)
        ..close();
      stroke.strokeWidth = w * 0.14;
      canvas.drawPath(path, stroke);
      canvas.drawPath(path, fill);
    case AppleGlyphKind.pause:
      // 实测 MeiloX：整体宽约 30dp、高约 38dp（44dp 图标内）
      final bw = w * 0.285;
      final gap = w * 0.125;
      final total = bw * 2 + gap;
      final left = (w - total) / 2;
      final top = h * 0.07;
      final bottom = h * 0.93;
      final radius = Radius.circular(bw * 0.24);
      canvas.drawRRect(
        RRect.fromLTRBR(left, top, left + bw, bottom, radius),
        fill,
      );
      canvas.drawRRect(
        RRect.fromLTRBR(left + bw + gap, top, left + total, bottom, radius),
        fill,
      );
    case AppleGlyphKind.skipBack:
    case AppleGlyphKind.skipForward:
      // 实测 MeiloX：双三角整体约 42×22dp；两个三角之间留小缝
      final forward = kind == AppleGlyphKind.skipForward;
      final tw = w * 0.425;
      final th = h * 0.50;
      final gap = w * 0.055;
      final total = tw * 2 + gap;
      final top = (h - th) / 2;
      final startX = (w - total) / 2;
      stroke.strokeWidth = w * 0.07;
      for (var i = 0; i < 2; i++) {
        final left = startX + i * (tw + gap);
        final path = Path();
        if (forward) {
          path
            ..moveTo(left, top)
            ..lineTo(left + tw, h * 0.5)
            ..lineTo(left, top + th)
            ..close();
        } else {
          path
            ..moveTo(left + tw, top)
            ..lineTo(left, h * 0.5)
            ..lineTo(left + tw, top + th)
            ..close();
        }
        canvas.drawPath(path, stroke);
        canvas.drawPath(path, fill);
      }
    case AppleGlyphKind.quote:
    case AppleGlyphKind.quoteFilled:
      final filled = kind == AppleGlyphKind.quoteFilled;
      final body = Path()
        ..addRRect(
          RRect.fromLTRBR(
            w * 0.09,
            h * 0.14,
            w * 0.91,
            h * 0.70,
            Radius.circular(w * 0.22),
          ),
        );
      final tail = Path()
        ..moveTo(w * 0.26, h * 0.65)
        ..lineTo(w * 0.18, h * 0.90)
        ..lineTo(w * 0.46, h * 0.69)
        ..close();
      final bubble = Path.combine(PathOperation.union, body, tail);

      if (filled) {
        if (blendMode == BlendMode.srcOver) {
          canvas.saveLayer(Offset.zero & size, Paint());
          canvas.drawPath(bubble, fill);
          _drawQuotes(
            canvas,
            w,
            h,
            Paint()
              ..color = color
              ..blendMode = BlendMode.clear
              ..isAntiAlias = true,
          );
          canvas.restore();
        } else {
          // 抠空模式：直接把整个实心气泡从目标层清除
          canvas.drawPath(bubble, fill);
        }
      } else {
        stroke.strokeWidth = w * 0.085;
        canvas.drawPath(bubble, stroke);
        _drawQuotes(canvas, w, h, fill);
      }
    case AppleGlyphKind.queue:
      final rows = [0.26, 0.5, 0.74];
      final dot = w * 0.11;
      final lineH = h * 0.09;
      for (final y in rows) {
        final cy = h * y;
        canvas.drawRRect(
          RRect.fromLTRBR(
            w * 0.12,
            cy - dot / 2,
            w * 0.12 + dot,
            cy + dot / 2,
            Radius.circular(dot * 0.4),
          ),
          fill,
        );
        canvas.drawRRect(
          RRect.fromLTRBR(
            w * 0.35,
            cy - lineH / 2,
            w * 0.88,
            cy + lineH / 2,
            Radius.circular(lineH / 2),
          ),
          fill,
        );
      }
  }
}

void _drawQuotes(Canvas canvas, double w, double h, Paint paint) {
  for (final cx in [w * 0.35, w * 0.58]) {
    final cy = h * 0.42;
    final r = w * 0.062;
    canvas.drawCircle(Offset(cx, cy), r, paint);
    final tail = Path()
      ..moveTo(cx - r * 0.95, cy + r * 0.15)
      ..quadraticBezierTo(
        cx - r * 1.05,
        cy + r * 1.9,
        cx - r * 2.0,
        cy + r * 2.3,
      )
      ..lineTo(cx - r * 0.15, cy + r * 0.95)
      ..close();
    canvas.drawPath(tail, paint);
  }
}

class AppleGlyph extends StatelessWidget {
  const AppleGlyph({
    super.key,
    required this.kind,
    this.size = 40,
    this.color = Colors.white,
  });

  final AppleGlyphKind kind;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _AppleGlyphPainter(kind: kind, color: color),
        isComplex: false,
      ),
    );
  }
}

class _AppleGlyphPainter extends CustomPainter {
  const _AppleGlyphPainter({required this.kind, required this.color});

  final AppleGlyphKind kind;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    paintAppleGlyph(canvas, size, kind, color: color);
  }

  @override
  bool shouldRepaint(covariant _AppleGlyphPainter oldDelegate) =>
      oldDelegate.kind != kind || oldDelegate.color != color;
}

/// 工具栏选中态：36dp 实心白圆，图标以 `BlendMode.clear` 从圆中抠出，
/// 露出后面的模糊背景（对齐 MeiloX 的 `BlendMode.DstOut` 实现）。
class AppleGlyphBadge extends StatelessWidget {
  const AppleGlyphBadge({
    super.key,
    required this.kind,
    this.diameter = 36,
    this.glyphSize = 24,
  });

  final AppleGlyphKind kind;
  final double diameter;
  final double glyphSize;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: diameter,
      height: diameter,
      child: CustomPaint(
        painter: _AppleGlyphBadgePainter(kind: kind, glyphSize: glyphSize),
        isComplex: false,
      ),
    );
  }
}

class _AppleGlyphBadgePainter extends CustomPainter {
  const _AppleGlyphBadgePainter({required this.kind, required this.glyphSize});

  final AppleGlyphKind kind;
  final double glyphSize;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    canvas.saveLayer(Offset.zero & size, Paint());
    canvas.drawCircle(center, size.width / 2, Paint()..color = Colors.white);
    final g = Size(glyphSize, glyphSize);
    canvas.save();
    canvas.translate(center.dx - glyphSize / 2, center.dy - glyphSize / 2);
    paintAppleGlyph(
      canvas,
      g,
      kind,
      color: Colors.white,
      blendMode: BlendMode.clear,
    );
    canvas.restore();
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _AppleGlyphBadgePainter oldDelegate) =>
      oldDelegate.kind != kind || oldDelegate.glyphSize != glyphSize;
}
