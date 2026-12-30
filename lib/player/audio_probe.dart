/// 音频源格式探测（采样率 / 位深 / 声道）。
///
/// 仅用于 iOS「USB 外接输出优化」：在播放前读取曲目头部少量字节，得到源采样率后
/// 把 AVAudioSession 的首选采样率切到与曲目一致，避免系统输出重采样。
/// 只支持常见格式（FLAC / MP3 / OGG / Opus / M4A），探测失败返回 null，不影响播放。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

class ProbedAudioFormat {
  const ProbedAudioFormat({
    required this.sampleRate,
    this.bitDepth = 0,
    this.channels = 2,
  });

  final int sampleRate;
  final int bitDepth;
  final int channels;
}

/// 探测音频格式；失败或超时返回 null。
Future<ProbedAudioFormat?> probeAudioFormat({
  required String url,
  required String source,
  Map<String, String>? headers,
  Duration timeout = const Duration(seconds: 2),
}) async {
  try {
    return await _probe(url, source, headers).timeout(timeout);
  } catch (_) {
    return null;
  }
}

Future<ProbedAudioFormat?> _probe(
  String url,
  String source,
  Map<String, String>? headers,
) async {
  final isRemote = url.startsWith('http://') || url.startsWith('https://');
  Uint8List? head;
  if (!isRemote || source == 'local') {
    head = await _readLocal(url, 0, 65536);
  } else {
    head = await _fetchRange(url, headers, start: 0, end: 65535);
  }
  if (head == null || head.isEmpty) return null;
  var result = _parse(head);
  if (result != null) return result;

  // MP4/M4A 的 moov 可能位于文件尾部，再取末尾一段尝试一次。
  if (isRemote && source != 'local') {
    final tail = await _fetchRange(
      url,
      headers,
      start: -131072,
      end: 0,
      suffix: true,
    );
    if (tail != null && tail.isNotEmpty) result = _parse(tail);
  }
  return result;
}

Future<Uint8List?> _readLocal(String path, int offset, int length) async {
  try {
    final f = File(path);
    if (!await f.exists()) return null;
    final raf = await f.open();
    try {
      final len = await raf.length();
      final start = offset < 0
          ? (len + offset).clamp(0, len)
          : offset.clamp(0, len);
      final toRead = length.clamp(0, len - start);
      await raf.setPosition(start);
      return await raf.read(toRead);
    } finally {
      await raf.close();
    }
  } catch (_) {
    return null;
  }
}

Future<Uint8List?> _fetchRange(
  String url,
  Map<String, String>? headers, {
  required int start,
  required int end,
  bool suffix = false,
}) async {
  final client = http.Client();
  try {
    final req = http.Request('GET', Uri.parse(url));
    if (headers != null) req.headers.addAll(headers);
    req.headers['Range'] = suffix ? 'bytes=-$end' : 'bytes=$start-$end';
    final resp = await client.send(req).timeout(const Duration(seconds: 3));
    if (resp.statusCode < 200 || resp.statusCode >= 300) return null;
    final limit = suffix ? end : (end - start + 1);
    final builder = BytesBuilder(copy: false);
    await for (final chunk in resp.stream.timeout(const Duration(seconds: 2))) {
      builder.add(chunk);
      if (builder.length >= limit) break;
    }
    final bytes = builder.takeBytes();
    if (bytes.length > limit) return Uint8List.sublistView(bytes, 0, limit);
    return bytes;
  } catch (_) {
    return null;
  } finally {
    client.close();
  }
}

String _asciiAt(Uint8List b, int offset, int length) {
  if (offset < 0 || offset + length > b.length) return '';
  final codes = <int>[];
  for (int i = 0; i < length; i++) {
    codes.add(b[offset + i]);
  }
  return String.fromCharCodes(codes);
}

int _findAscii(Uint8List b, String needle) {
  final n = needle.length;
  for (int i = 0; i + n <= b.length; i++) {
    var ok = true;
    for (int j = 0; j < n; j++) {
      if (b[i + j] != needle.codeUnitAt(j)) {
        ok = false;
        break;
      }
    }
    if (ok) return i;
  }
  return -1;
}

ProbedAudioFormat? _parse(Uint8List b) {
  if (b.length < 16) return null;

  // FLAC: "fLaC" + STREAMINFO
  if (b[0] == 0x66 && b[1] == 0x4C && b[2] == 0x61 && b[3] == 0x43) {
    if (b.length < 24) return null;
    final sr = (b[18] << 12) | (b[19] << 4) | (b[20] >> 4);
    final ch = ((b[20] >> 1) & 0x07) + 1;
    final bits = (((b[20] & 0x01) << 4) | (b[21] >> 4)) + 1;
    if (sr > 0) {
      return ProbedAudioFormat(sampleRate: sr, bitDepth: bits, channels: ch);
    }
  }

  // OGG: Vorbis / Opus
  if (_asciiAt(b, 0, 4) == 'OggS') {
    for (int i = 0; i + 16 <= b.length && i < 128; i++) {
      if (b[i] == 0x01 && _asciiAt(b, i + 1, 6) == 'vorbis') {
        final ch = b[i + 11];
        final sr = b[i + 12] |
            (b[i + 13] << 8) |
            (b[i + 14] << 16) |
            (b[i + 15] << 24);
        if (sr > 0 && ch >= 1 && ch <= 8) {
          return ProbedAudioFormat(sampleRate: sr, bitDepth: 0, channels: ch);
        }
      }
    }
    final opus = _findAscii(b, 'OpusHead');
    if (opus >= 0 && opus + 10 <= b.length) {
      return ProbedAudioFormat(
        sampleRate: 48000,
        bitDepth: 0,
        channels: b[opus + 9],
      );
    }
  }

  // M4A / MP4: AudioSampleEntry "mp4a"
  final m4a = _findAscii(b, 'mp4a');
  if (m4a >= 0 && m4a + 32 <= b.length) {
    final ch = (b[m4a + 20] << 8) | b[m4a + 21];
    final bits = (b[m4a + 22] << 8) | b[m4a + 23];
    final sr = (b[m4a + 28] << 8) | b[m4a + 29];
    if (sr >= 8000 && sr <= 384000 && ch >= 1 && ch <= 8) {
      return ProbedAudioFormat(
        sampleRate: sr,
        bitDepth: (bits >= 4 && bits <= 32) ? bits : 16,
        channels: ch,
      );
    }
  }

  // MP3: 跳过 ID3v2 后扫描帧同步
  int pos = 0;
  if (_asciiAt(b, 0, 3) == 'ID3') {
    if (b.length < 10) return null;
    final size =
        ((b[6] & 0x7F) << 21) |
        ((b[7] & 0x7F) << 14) |
        ((b[8] & 0x7F) << 7) |
        (b[9] & 0x7F);
    pos = 10 + size;
  }
  const baseRates = [44100, 48000, 32000];
  for (int i = pos; i + 4 <= b.length; i++) {
    if (b[i] != 0xFF) continue;
    final b1 = b[i + 1];
    if ((b1 & 0xE0) != 0xE0) continue;
    final verBits = (b1 >> 3) & 0x03; // 0=MPEG2.5, 2=MPEG2, 3=MPEG1
    final layerBits = (b1 >> 1) & 0x03; // 1=Layer III
    if (verBits == 1 || layerBits == 0) continue;
    final b2 = b[i + 2];
    final brIdx = (b2 >> 4) & 0x0F;
    final srIdx = (b2 >> 2) & 0x03;
    if (brIdx == 0 || brIdx == 15 || srIdx == 3) continue;
    var sr = baseRates[srIdx];
    if (verBits == 2) {
      sr = sr ~/ 2;
    } else if (verBits == 0) {
      sr = sr ~/ 4;
    }
    final b3 = b[i + 3];
    final ch = ((b3 >> 6) & 0x03) == 3 ? 1 : 2;
    return ProbedAudioFormat(sampleRate: sr, bitDepth: 16, channels: ch);
  }
  return null;
}
