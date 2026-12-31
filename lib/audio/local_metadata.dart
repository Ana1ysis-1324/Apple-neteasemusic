/// 本地音频标签解析：读取 MP3（ID3v2）/ FLAC / WAV / M4A（MP4）的标题、歌手、
/// 专辑与时长。
///
/// 只读取文件头部（最多约 2MB），不依赖第三方库；解析失败时返回空信息，
/// 由调用方用文件名兜底。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// 从本地音频文件解析出的元数据（缺失字段为空串 / 0）。
class LocalAudioMeta {
  const LocalAudioMeta({
    this.title = '',
    this.artist = '',
    this.album = '',
    this.durationMs = 0,
  });

  final String title;
  final String artist;
  final String album;
  final int durationMs;

  bool get isEmpty =>
      title.isEmpty && artist.isEmpty && album.isEmpty && durationMs == 0;
}

/// 读取本地音频文件的标签信息；任何异常都吞掉并返回空信息。
Future<LocalAudioMeta> readLocalAudioMeta(String path) async {
  RandomAccessFile? raf;
  try {
    raf = await File(path).open();
    final head = await raf.read(16);
    if (head.length < 4) return const LocalAudioMeta();
    if (_startsWith(head, 'ID3')) return await _readId3(raf);
    if (_startsWith(head, 'fLaC')) return await _readFlac(raf);
    if (_startsWith(head, 'RIFF')) return await _readWav(raf);
    if (head.length >= 12 && _ascii(head, 4, 4) == 'ftyp') {
      return await _readMp4(raf);
    }
    return const LocalAudioMeta();
  } catch (_) {
    return const LocalAudioMeta();
  } finally {
    try {
      await raf?.close();
    } catch (_) {}
  }
}

/// 从文件名推断「歌手 / 歌名」：如 `周杰伦 - 晴天.mp3` → 歌手 周杰伦，歌名 晴天。
({String title, String artist}) splitLocalFileName(String fileName) {
  var base = fileName;
  final slash = base.lastIndexOf(RegExp(r'[\\/]'));
  if (slash >= 0) base = base.substring(slash + 1);
  final dot = base.lastIndexOf('.');
  if (dot > 0) base = base.substring(0, dot);
  base = base.replaceAll('_', ' ').trim();
  for (final sep in const [' - ', ' – ', ' — ', ' -', '- ']) {
    final i = base.indexOf(sep);
    if (i > 0 && i + sep.length < base.length) {
      final a = base.substring(0, i).trim();
      final t = base.substring(i + sep.length).trim();
      if (a.isNotEmpty && t.isNotEmpty) {
        return (artist: a, title: t);
      }
    }
  }
  return (artist: '', title: base);
}

/* ============================ 工具 ============================ */

bool _startsWith(Uint8List b, String s) {
  if (b.length < s.length) return false;
  for (var i = 0; i < s.length; i++) {
    if (b[i] != s.codeUnitAt(i)) return false;
  }
  return true;
}

String _ascii(List<int> b, int start, int len) {
  final sb = StringBuffer();
  for (var i = start; i < start + len && i < b.length; i++) {
    sb.writeCharCode(b[i] & 0xFF);
  }
  return sb.toString();
}

int _be32(List<int> b, int o) =>
    ((b[o] & 0xFF) << 24) |
    ((b[o + 1] & 0xFF) << 16) |
    ((b[o + 2] & 0xFF) << 8) |
    (b[o + 3] & 0xFF);

int _be64(List<int> b, int o) =>
    (_be32(b, o) << 32) | _be32(b, o + 4);

int _syncsafe(List<int> b, int o) =>
    ((b[o] & 0x7F) << 21) |
    ((b[o + 1] & 0x7F) << 14) |
    ((b[o + 2] & 0x7F) << 7) |
    (b[o + 3] & 0x7F);

/* ============================ ID3v2（MP3） ============================ */

Future<LocalAudioMeta> _readId3(RandomAccessFile raf) async {
  await raf.setPosition(3);
  final vh = await raf.read(7);
  if (vh.length < 7) return const LocalAudioMeta();
  final major = vh[0];
  final flags = vh[2];
  final size = _syncsafe(vh, 3);
  if (size <= 0 || major < 2 || major > 4) return const LocalAudioMeta();
  final limit = size.clamp(0, 2 * 1024 * 1024);
  final buf = await raf.read(limit);
  if (buf.isEmpty) return const LocalAudioMeta();
  var off = 0;
  // v2.3 / v2.4 扩展头
  if (flags & 0x40 != 0 && major >= 3 && buf.length >= 10) {
    final esz = major == 4 ? _syncsafe(buf, 0) : _be32(buf, 0);
    off = major == 4 ? esz : 4 + esz;
  }
  var title = '';
  var artist = '';
  var album = '';
  var durMs = 0;
  var guard = 0;
  while (off < buf.length && guard++ < 256) {
    if (buf[off] == 0) break; // padding
    String id;
    int fsz;
    int hdr;
    if (major == 2) {
      if (off + 6 > buf.length) break;
      id = _ascii(buf, off, 3);
      fsz = ((buf[off + 3] & 0xFF) << 16) |
          ((buf[off + 4] & 0xFF) << 8) |
          (buf[off + 5] & 0xFF);
      hdr = 6;
    } else {
      if (off + 10 > buf.length) break;
      id = _ascii(buf, off, 4);
      fsz = major == 4 ? _syncsafe(buf, off + 4) : _be32(buf, off + 4);
      hdr = 10;
    }
    if (id.trim().isEmpty || fsz <= 0 || off + hdr + fsz > buf.length) {
      break;
    }
    final frame = Uint8List.sublistView(buf, off + hdr, off + hdr + fsz);
    if (id == 'TIT2' || id == 'TT2') {
      title = _id3Text(frame);
    } else if (id == 'TPE1' || id == 'TP1') {
      artist = _id3Text(frame);
    } else if (id == 'TALB' || id == 'TAL') {
      album = _id3Text(frame);
    } else if (id == 'TLEN' || id == 'TLE') {
      final ms = int.tryParse(_id3Text(frame).trim()) ?? 0;
      if (ms > 0) durMs = ms;
    }
    off += hdr + fsz;
  }
  return LocalAudioMeta(
    title: title,
    artist: artist,
    album: album,
    durationMs: durMs,
  );
}

String _id3Text(Uint8List frame) {
  if (frame.length <= 1) return '';
  final enc = frame[0];
  final body = Uint8List.sublistView(frame, 1);
  try {
    switch (enc) {
      case 0:
        return _cutNul(latin1.decode(body));
      case 1:
        return _decodeUtf16(body, bigEndian: false);
      case 2:
        return _decodeUtf16(body, bigEndian: true);
      case 3:
        return _cutNul(utf8.decode(body, allowMalformed: true));
      default:
        return _cutNul(latin1.decode(body));
    }
  } catch (_) {
    return '';
  }
}

String _cutNul(String s) {
  final i = s.indexOf('\u0000');
  return (i >= 0 ? s.substring(0, i) : s).trim();
}

String _decodeUtf16(List<int> b, {required bool bigEndian}) {
  var big = bigEndian;
  var start = 0;
  if (b.length >= 2) {
    if (b[0] == 0xFE && b[1] == 0xFF) {
      big = true;
      start = 2;
    } else if (b[0] == 0xFF && b[1] == 0xFE) {
      big = false;
      start = 2;
    }
  }
  final units = <int>[];
  for (var i = start; i + 1 < b.length; i += 2) {
    final u = big
        ? (((b[i] & 0xFF) << 8) | (b[i + 1] & 0xFF))
        : (((b[i + 1] & 0xFF) << 8) | (b[i] & 0xFF));
    if (u == 0) break;
    units.add(u);
  }
  return String.fromCharCodes(units).trim();
}

/* ============================ FLAC ============================ */

Future<LocalAudioMeta> _readFlac(RandomAccessFile raf) async {
  await raf.setPosition(4);
  var durMs = 0;
  var title = '';
  var artist = '';
  var album = '';
  var guard = 0;
  while (guard++ < 32) {
    final h = await raf.read(4);
    if (h.length < 4) break;
    final last = (h[0] & 0x80) != 0;
    final type = h[0] & 0x7F;
    final len = ((h[1] & 0xFF) << 16) |
        ((h[2] & 0xFF) << 8) |
        (h[3] & 0xFF);
    final dataStart = await raf.position();
    if (type == 0 && len >= 34) {
      final b = await raf.read(34);
      if (b.length >= 18) {
        final rate = ((b[10] & 0xFF) << 12) |
            ((b[11] & 0xFF) << 4) |
            ((b[12] & 0xFF) >> 4);
        final total = ((b[13] & 0x0F) << 32) |
            ((b[14] & 0xFF) << 24) |
            ((b[15] & 0xFF) << 16) |
            ((b[16] & 0xFF) << 8) |
            (b[17] & 0xFF);
        if (rate > 0 && total > 0) durMs = total * 1000 ~/ rate;
      }
    } else if (type == 4 && len > 0 && len <= 4 * 1024 * 1024) {
      final b = await raf.read(len);
      final tags = _parseVorbisComment(b);
      title = tags['TITLE'] ?? '';
      artist = tags['ARTIST'] ?? '';
      album = tags['ALBUM'] ?? '';
    }
    if (last) break;
    await raf.setPosition(dataStart + len);
  }
  return LocalAudioMeta(
    title: title,
    artist: artist,
    album: album,
    durationMs: durMs,
  );
}

Map<String, String> _parseVorbisComment(Uint8List b) {
  final out = <String, String>{};
  if (b.length < 8) return out;
  int u32(int o) =>
      (b[o] & 0xFF) |
      ((b[o + 1] & 0xFF) << 8) |
      ((b[o + 2] & 0xFF) << 16) |
      ((b[o + 3] & 0xFF) << 24);
  final vendorLen = u32(0);
  var off = 4 + vendorLen;
  if (off + 4 > b.length) return out;
  final count = u32(off);
  off += 4;
  for (var i = 0; i < count && off + 4 <= b.length; i++) {
    final len = u32(off);
    off += 4;
    if (len < 0 || off + len > b.length) break;
    final s = utf8.decode(
      Uint8List.sublistView(b, off, off + len),
      allowMalformed: true,
    );
    off += len;
    final eq = s.indexOf('=');
    if (eq > 0) {
      out.putIfAbsent(
        s.substring(0, eq).toUpperCase(),
        () => s.substring(eq + 1).trim(),
      );
    }
  }
  return out;
}

/* ============================ WAV ============================ */

Future<LocalAudioMeta> _readWav(RandomAccessFile raf) async {
  final total = await raf.length();
  var pos = 12; // 跳过 "RIFFxxxxWAVE"
  var byteRate = 0;
  var dataSize = 0;
  var guard = 0;
  while (pos + 8 <= total && guard++ < 64) {
    await raf.setPosition(pos);
    final h = await raf.read(8);
    if (h.length < 8) break;
    final id = _ascii(h, 0, 4);
    final size = (h[4] & 0xFF) |
        ((h[5] & 0xFF) << 8) |
        ((h[6] & 0xFF) << 16) |
        ((h[7] & 0xFF) << 24);
    if (id == 'fmt ') {
      final b = await raf.read(size.clamp(0, 64));
      if (b.length >= 12) {
        byteRate = (b[8] & 0xFF) |
            ((b[9] & 0xFF) << 8) |
            ((b[10] & 0xFF) << 16) |
            ((b[11] & 0xFF) << 24);
      }
    } else if (id == 'data') {
      dataSize = size;
      break;
    }
    pos += 8 + size + (size & 1);
  }
  final ms = byteRate > 0 && dataSize > 0
      ? dataSize * 1000 ~/ byteRate
      : 0;
  return LocalAudioMeta(durationMs: ms);
}

/* ============================ MP4 / M4A ============================ */

Future<LocalAudioMeta> _readMp4(RandomAccessFile raf) async {
  final total = await raf.length();
  var pos = 0;
  var guard = 0;
  while (pos + 8 <= total && guard++ < 128) {
    await raf.setPosition(pos);
    final h = await raf.read(8);
    if (h.length < 8) break;
    var size = _be32(h, 0);
    final type = _ascii(h, 4, 4);
    if (size == 1) {
      final ext = await raf.read(8);
      if (ext.length == 8) size = _be64(ext, 0);
    } else if (size == 0) {
      size = total - pos;
    }
    if (size < 8) break;
    if (type == 'moov') {
      return LocalAudioMeta(durationMs: await _readMvhd(raf, pos + 8, pos + size));
    }
    pos += size;
  }
  return const LocalAudioMeta();
}

Future<int> _readMvhd(RandomAccessFile raf, int start, int end) async {
  var p = start;
  var guard = 0;
  while (p + 8 <= end && guard++ < 128) {
    await raf.setPosition(p);
    final ch = await raf.read(8);
    if (ch.length < 8) break;
    final csize = _be32(ch, 0);
    final ctype = _ascii(ch, 4, 4);
    if (csize < 8) break;
    if (ctype == 'mvhd') {
      await raf.setPosition(p + 8);
      final b = await raf.read((csize - 8).clamp(0, 64));
      if (b.length >= 20) {
        final v = b[0];
        int timescale;
        int duration;
        if (v == 1 && b.length >= 32) {
          timescale = _be32(b, 20);
          duration = _be64(b, 24);
        } else {
          timescale = _be32(b, 12);
          duration = _be32(b, 16);
        }
        if (timescale > 0 && duration > 0) {
          return duration * 1000 ~/ timescale;
        }
      }
      return 0;
    }
    p += csize;
  }
  return 0;
}
