import 'dart:convert';
import 'dart:io';

import 'package:gbk_codec/gbk_codec.dart';
import 'package:path/path.dart' as p;

import 'media_server.dart';
import 'zip_source.dart';

class SubtitleCue {
  const SubtitleCue(this.start, this.end, this.text);

  final Duration start;
  final Duration end;
  final String text;
}

class SubtitleTrack {
  SubtitleTrack(this.path, this.cues);

  final String path;
  final List<SubtitleCue> cues;

  String? textAt(Duration pos) {
    if (cues.isEmpty) return null;
    var lo = 0;
    var hi = cues.length - 1;
    var found = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (cues[mid].start <= pos) {
        found = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    if (found < 0) return null;
    final cue = cues[found];
    if (pos > cue.end + const Duration(milliseconds: 200)) return null;
    return cue.text;
  }
}

const _subtitleExts = ['.srt', '.ass', '.ssa', '.vtt'];

/// 在视频同目录里找同名字幕（支持 xxx.srt / xxx.chs.srt 这类命名）
Future<SubtitleTrack?> findSubtitle(String videoPath) async {
  final dir = File(videoPath).parent;
  if (!await dir.exists()) return null;
  final base = p.basenameWithoutExtension(videoPath).toLowerCase();

  List<FileSystemEntity> entries;
  try {
    entries = dir.listSync(followLinks: false);
  } catch (_) {
    return null;
  }

  File? exact;
  final fuzzy = <File>[];
  for (final e in entries) {
    if (e is! File) continue;
    final name = p.basename(e.path);
    final lower = name.toLowerCase();
    if (!_subtitleExts.any(lower.endsWith)) continue;
    final stem = p.basenameWithoutExtension(lower);
    if (stem == base) {
      exact ??= e;
    } else if (stem.startsWith('$base.') ||
        stem.startsWith('${base}_') ||
        stem.startsWith('$base-')) {
      fuzzy.add(e);
    }
  }
  final target = exact ?? (fuzzy.isNotEmpty ? fuzzy.first : null);
  if (target == null) return null;

  final bytes = await target.readAsBytes();
  final content = _decodeText(bytes);
  final cues = _parse(content, p.extension(target.path).toLowerCase());
  if (cues.isEmpty) return null;
  return SubtitleTrack(target.path, cues);
}

/// 从压缩包里找同名外挂字幕
Future<SubtitleTrack?> findZipSubtitle(String zipPath, String videoEntry) async {
  final ZipSource zip;
  try {
    zip = await MediaHub.instance.zipSource(zipPath);
  } catch (_) {
    return null;
  }
  final dirRaw = p.posix.dirname(videoEntry);
  final dirPrefix = dirRaw == '.' ? '' : '$dirRaw/';
  final base = p.basenameWithoutExtension(videoEntry).toLowerCase();

  ZipEntry? exact;
  final fuzzy = <ZipEntry>[];
  for (final e in zip.entries.values) {
    if (e.isDirectory) continue;
    if (!e.name.startsWith(dirPrefix)) continue;
    final rest = e.name.substring(dirPrefix.length);
    if (rest.contains('/')) continue;
    final lower = rest.toLowerCase();
    if (!_subtitleExts.any(lower.endsWith)) continue;
    final stem = p.basenameWithoutExtension(lower);
    if (stem == base) {
      exact ??= e;
    } else if (stem.startsWith('$base.') ||
        stem.startsWith('${base}_') ||
        stem.startsWith('$base-')) {
      fuzzy.add(e);
    }
  }

  final target = exact ?? (fuzzy.isNotEmpty ? fuzzy.first : null);
  if (target == null) return null;
  try {
    final bytes = await zip.readAll(target);
    final cues = _parse(
      _decodeText(bytes),
      p.extension(target.name).toLowerCase(),
    );
    if (cues.isEmpty) return null;
    return SubtitleTrack('$zipPath|${target.name}', cues);
  } catch (_) {
    return null;
  }
}

String _decodeText(List<int> bytes) {
  var data = bytes;
  if (data.length >= 3 &&
      data[0] == 0xEF &&
      data[1] == 0xBB &&
      data[2] == 0xBF) {
    data = data.sublist(3);
  }
  if (data.length >= 2 && data[0] == 0xFF && data[1] == 0xFE) {
    return String.fromCharCodes(_utf16le(data.sublist(2)));
  }
  try {
    return utf8.decode(data);
  } catch (_) {
    try {
      return gbk.decode(data);
    } catch (_) {
      return utf8.decode(data, allowMalformed: true);
    }
  }
}

List<int> _utf16le(List<int> bytes) {
  final out = <int>[];
  for (var i = 0; i + 1 < bytes.length; i += 2) {
    out.add(bytes[i] | (bytes[i + 1] << 8));
  }
  return out;
}

final _timeRe = RegExp(
  r'(\d{1,2}):(\d{1,2}):(\d{1,2})[.,](\d{1,3})\s*-->\s*(\d{1,2}):(\d{1,2}):(\d{1,2})[.,](\d{1,3})',
);

Duration _toDuration(String h, String m, String s, String ms) {
  final millis = int.parse(ms.padRight(3, '0').substring(0, 3));
  return Duration(
    hours: int.parse(h),
    minutes: int.parse(m),
    seconds: int.parse(s),
    milliseconds: millis,
  );
}

List<SubtitleCue> _parse(String content, String ext) {
  if (ext == '.ass' || ext == '.ssa') return _parseAss(content);
  return _parseSrtLike(content);
}

List<SubtitleCue> _parseSrtLike(String content) {
  final cues = <SubtitleCue>[];
  final normalized = content.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final blocks = normalized.split(RegExp(r'\n\s*\n'));
  for (final block in blocks) {
    final lines = block.split('\n');
    var idx = -1;
    for (var i = 0; i < lines.length; i++) {
      if (_timeRe.hasMatch(lines[i])) {
        idx = i;
        break;
      }
    }
    if (idx < 0) continue;
    final m = _timeRe.firstMatch(lines[idx])!;
    final start = _toDuration(m.group(1)!, m.group(2)!, m.group(3)!, m.group(4)!);
    final end = _toDuration(m.group(5)!, m.group(6)!, m.group(7)!, m.group(8)!);
    final text = lines
        .skip(idx + 1)
        .where((l) => l.trim().isNotEmpty)
        .map(_cleanText)
        .where((l) => l.isNotEmpty)
        .join('\n');
    if (text.isEmpty) continue;
    cues.add(SubtitleCue(start, end, text));
  }
  return cues;
}

List<SubtitleCue> _parseAss(String content) {
  final cues = <SubtitleCue>[];
  final lines = content.replaceAll('\r\n', '\n').split('\n');
  final timeRe = RegExp(r'(\d):(\d{2}):(\d{2})\.(\d{1,2})');
  for (final line in lines) {
    final trimmed = line.trimLeft();
    if (!trimmed.toLowerCase().startsWith('dialogue:')) continue;
    final parts = trimmed.split(',');
    if (parts.length < 10) continue;
    final startM = timeRe.firstMatch(parts[1].trim());
    final endM = timeRe.firstMatch(parts[2].trim());
    if (startM == null || endM == null) continue;
    final start = _toDuration(
        startM.group(1)!, startM.group(2)!, startM.group(3)!, startM.group(4)!);
    final end = _toDuration(
        endM.group(1)!, endM.group(2)!, endM.group(3)!, endM.group(4)!);
    final raw = parts.sublist(9).join(',');
    final text = _cleanText(raw).replaceAll(r'\N', '\n').replaceAll(r'\n', '\n');
    if (text.trim().isEmpty) continue;
    cues.add(SubtitleCue(start, end, text.trim()));
  }
  cues.sort((a, b) => a.start.compareTo(b.start));
  return cues;
}

String _cleanText(String input) {
  var s = input;
  s = s.replaceAll(RegExp(r'\{[^}]*\}'), '');
  s = s.replaceAll(RegExp(r'<[^>]*>'), '');
  s = s.replaceAll('&nbsp;', ' ');
  s = s.replaceAll('&amp;', '&');
  s = s.replaceAll('&lt;', '<');
  s = s.replaceAll('&gt;', '>');
  return s.trim();
}
