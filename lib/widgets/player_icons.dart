/// Apple Music 风格的自绘图标（参考 MeiloX / SF Symbols 的造型）
///
/// - 暂停：两根圆角竖条
/// - 播放：圆角三角
/// - 上一首 / 下一首：双三角（快退 / 快进造型）
/// - 歌词：带引号的对话气泡（可选实心）
/// - 播放队列：带圆点的三行列表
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
    final w = size.width;
    final h = size.height;
    final fill = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;

    switch (kind) {
      case AppleGlyphKind.play:
        final path = Path()
          ..moveTo(w * 0.24, h * 0.14)
          ..lineTo(w * 0.84, h * 0.50)
          ..lineTo(w * 0.24, h * 0.86)
          ..close();
        stroke.strokeWidth = w * 0.15;
        canvas.drawPath(path, stroke);
        canvas.drawPath(path, fill);
      case AppleGlyphKind.pause:
        final bw = w * 0.30;
        final gap = w * 0.17;
        final total = bw * 2 + gap;
        final left = (w - total) / 2;
        final top = h * 0.07;
        final bottom = h * 0.93;
        final radius = Radius.circular(bw * 0.32);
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
        final forward = kind == AppleGlyphKind.skipForward;
        final tw = w * 0.42;
        final th = h * 0.56;
        final gap = w * 0.07;
        final total = tw * 2 + gap;
        final top = (h - th) / 2;
        final startX = (w - total) / 2;
        stroke.strokeWidth = w * 0.075;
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
              w * 0.10,
              h * 0.13,
              w * 0.90,
              h * 0.70,
              Radius.circular(w * 0.22),
            ),
          );
        final tail = Path()
          ..moveTo(w * 0.27, h * 0.64)
          ..lineTo(w * 0.19, h * 0.90)
          ..lineTo(w * 0.47, h * 0.69)
          ..close();
        final bubble = Path.combine(PathOperation.union, body, tail);

        if (filled) {
          // 实心气泡：引号用 clear 抠出来
          canvas.saveLayer(Rect.fromLTWH(0, 0, w, h), Paint());
          canvas.drawPath(bubble, fill);
          _drawQuotes(canvas, w, h, Paint()..blendMode = BlendMode.clear);
          canvas.restore();
        } else {
          stroke.strokeWidth = w * 0.085;
          canvas.drawPath(bubble, stroke);
          _drawQuotes(canvas, w, h, fill);
        }
      case AppleGlyphKind.queue:
        final rows = [0.25, 0.5, 0.75];
        final dot = w * 0.105;
        final lineH = h * 0.085;
        for (final y in rows) {
          final cy = h * y;
          canvas.drawRRect(
            RRect.fromLTRBR(
              w * 0.12,
              cy - dot / 2,
              w * 0.12 + dot,
              cy + dot / 2,
              Radius.circular(dot * 0.35),
            ),
            fill,
          );
          canvas.drawRRect(
            RRect.fromLTRBR(
              w * 0.34,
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
    for (final cx in [w * 0.35, w * 0.56]) {
      final cy = h * 0.41;
      final r = w * 0.062;
      canvas.drawCircle(Offset(cx, cy), r, paint);
      final tail = Path()
        ..moveTo(cx - r * 0.95, cy + r * 0.15)
        ..quadraticBezierTo(cx - r * 1.05, cy + r * 1.9, cx - r * 2.0, cy + r * 2.3)
        ..lineTo(cx - r * 0.15, cy + r * 0.95)
        ..close();
      canvas.drawPath(tail, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _AppleGlyphPainter oldDelegate) =>
      oldDelegate.kind != kind || oldDelegate.color != color;
}
