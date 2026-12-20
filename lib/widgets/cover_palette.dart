import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:http/http.dart' as http;

import '../api/netease_client.dart' show kUserAgent;
import '../models.dart';

/// 从封面提取一个代表色，供播放页生成「不糊」的深色渐变背景。
///
/// 之前的做法是把封面铺满全屏（无论高斯模糊还是小图上采样），
/// 结果要么卡顿、要么糊成一团色块。这里改为只取封面的主色调，
/// 用纯数学的渐变（顶部带色调 → 底部接近纯黑）作背景，
/// 视觉上干净锐利，也没有任何逐帧模糊或大图缩放开销。
class CoverPalette {
  CoverPalette._();

  /// 结果按封面地址缓存；失败不缓存，允许下次重试。
  static final Map<String, Color> _cache = <String, Color>{};
  static final Map<String, Future<Color?>> _inflight = <String, Future<Color?>>{};

  /// 同步读取已缓存的主色；未命中返回 null。
  static Color? cached(String url) => _cache[url];

  /// 异步提取封面主色；失败返回 null。
  static Future<Color?> colorOf(String url) {
    if (url.isEmpty) return Future<Color?>.value(null);
    final hit = _cache[url];
    if (hit != null) return Future<Color?>.value(hit);
    return _inflight[url] ??= _fetch(url).whenComplete(() {
      _inflight.remove(url);
    }).then((color) {
      if (color != null) _cache[url] = color;
      return color;
    });
  }

  static Future<Color?> _fetch(String url) async {
    try {
      // 只请求 64px 小图并解码到 24×24，颜色统计足够且几乎零开销。
      final uri = Uri.parse(sizedPic(url, 64));
      final resp = await http
          .get(uri, headers: const {'User-Agent': kUserAgent})
          .timeout(const Duration(seconds: 8));
      if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) return null;

      final codec = await ui.instantiateImageCodec(
        resp.bodyBytes,
        targetWidth: 24,
        targetHeight: 24,
      );
      final frame = await codec.getNextFrame();
      final image = frame.image;
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      codec.dispose();
      if (bytes == null) return null;
      return _pickDominant(bytes);
    } catch (_) {
      return null;
    }
  }

  /// 主色选取：按 4bit/通道分桶，综合「像素数量 × 饱和度」，并排除接近
  /// 纯黑 / 纯白 / 灰的像素；若无彩色像素则退回整体平均色。
  static Color? _pickDominant(ByteData data) {
    final px = data.lengthInBytes ~/ 4;
    if (px <= 0) return null;

    final counts = List<int>.filled(4096, 0);
    final sumR = List<int>.filled(4096, 0);
    final sumG = List<int>.filled(4096, 0);
    final sumB = List<int>.filled(4096, 0);
    var allR = 0, allG = 0, allB = 0, allN = 0;

    for (var i = 0; i < px; i++) {
      final o = i * 4;
      final a = data.getUint8(o + 3);
      if (a < 128) continue;
      final r = data.getUint8(o);
      final g = data.getUint8(o + 1);
      final b = data.getUint8(o + 2);
      final maxC = r > g ? (r > b ? r : b) : (g > b ? g : b);
      final minC = r < g ? (r < b ? r : b) : (g < b ? g : b);
      final luma = (0.299 * r + 0.587 * g + 0.114 * b) / 255.0;
      final sat = maxC == 0 ? 0.0 : (maxC - minC) / maxC;
      if (luma < 0.06 || luma > 0.94) continue;
      allR += r;
      allG += g;
      allB += b;
      allN++;
      if (sat < 0.12) continue;
      final idx = ((r >> 4) << 8) | ((g >> 4) << 4) | (b >> 4);
      counts[idx]++;
      sumR[idx] += r;
      sumG[idx] += g;
      sumB[idx] += b;
    }

    var best = -1;
    var bestScore = 0.0;
    for (var i = 0; i < 4096; i++) {
      final c = counts[i];
      if (c == 0) continue;
      final r = sumR[i] / c;
      final g = sumG[i] / c;
      final b = sumB[i] / c;
      final maxC = r > g ? (r > b ? r : b) : (g > b ? g : b);
      final minC = r < g ? (r < b ? r : b) : (g < b ? g : b);
      final sat = maxC == 0 ? 0.0 : (maxC - minC) / maxC;
      final score = c * (0.2 + sat);
      if (score > bestScore) {
        bestScore = score;
        best = i;
      }
    }

    if (best >= 0) {
      final c = counts[best];
      final r = (sumR[best] / c).round().clamp(0, 255);
      final g = (sumG[best] / c).round().clamp(0, 255);
      final b = (sumB[best] / c).round().clamp(0, 255);
      return Color.fromARGB(255, r, g, b);
    }
    if (allN > 0) {
      return Color.fromARGB(
        255,
        (allR / allN).round().clamp(0, 255),
        (allG / allN).round().clamp(0, 255),
        (allB / allN).round().clamp(0, 255),
      );
    }
    return null;
  }
}
