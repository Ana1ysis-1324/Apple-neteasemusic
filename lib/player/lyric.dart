/// LRC 歌词解析（支持逐行翻译）
library;

class LyricLine {
  final Duration time;
  final String text;
  final String translation;
  const LyricLine({required this.time, required this.text, this.translation = ''});
}

final RegExp _tagReg = RegExp(r'\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]');

Map<int, String> _parseTimedText(String raw) {
  final out = <int, String>{};
  for (final line in raw.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) continue;
    final matches = _tagReg.allMatches(trimmed).toList();
    if (matches.isEmpty) continue;
    final text = trimmed.substring(matches.last.end).trim();
    if (text.isEmpty) continue;
    for (final m in matches) {
      final min = int.tryParse(m.group(1)!) ?? 0;
      final sec = int.tryParse(m.group(2)!) ?? 0;
      var frac = m.group(3) ?? '0';
      if (frac.length == 1) frac = '${frac}00';
      if (frac.length == 2) frac = '${frac}0';
      final ms = int.tryParse(frac) ?? 0;
      final t = min * 60000 + sec * 1000 + ms;
      out.putIfAbsent(t, () => text);
    }
  }
  return out;
}

List<LyricLine> parseLyric(String lrc, {String tlyric = ''}) {
  if (lrc.trim().isEmpty) return const [];
  final main = _parseTimedText(lrc);
  final trans = tlyric.trim().isEmpty ? const <int, String>{} : _parseTimedText(tlyric);
  final times = main.keys.toList()..sort();
  return times.map((t) {
    final tr = trans[t] ?? '';
    return LyricLine(time: Duration(milliseconds: t), text: main[t]!, translation: tr == main[t] ? '' : tr);
  }).toList();
}
