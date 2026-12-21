import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'models.dart';

/// 全局状态：上次的文件夹、播放进度、书签、偏好设置
class AppStore extends ChangeNotifier {
  AppStore._();

  static final AppStore instance = AppStore._();

  File? _file;
  Timer? _saveTimer;
  bool _loaded = false;

  bool get loaded => _loaded;

  /// 上次选择的视频根目录
  String? rootPath;

  /// 当前打开的压缩包（为空表示普通文件夹模式）
  String? zipPath;

  /// 上次播放的视频
  String? lastPlayedPath;

  /// 上次播放位置（毫秒），用于“继续观看”
  int lastPositionMs = 0;

  /// 默认倍速
  double speed = 1.0;

  /// 字幕总开关
  bool subtitlesEnabled = true;

  /// 字幕字号
  double subtitleSize = 20;

  /// 自动连播下一节
  bool autoNext = true;

  /// 长按瞬时快进的倍速
  double boostSpeed = 3.0;

  final Map<String, ProgressEntry> _progress = {};
  final Map<String, List<Bookmark>> _bookmarks = {};

  Future<void> load() async {
    try {
      final dir = await getApplicationSupportDirectory();
      _file = File(p.join(dir.path, 'kaoyan_state.json'));
      if (await _file!.exists()) {
        final raw = await _file!.readAsString();
        final m = jsonDecode(raw) as Map<String, dynamic>;
        rootPath = m['rootPath'] as String?;
        zipPath = m['zipPath'] as String?;
        lastPlayedPath = m['lastPlayedPath'] as String?;
        lastPositionMs = (m['lastPositionMs'] as num?)?.toInt() ?? 0;
        speed = (m['speed'] as num?)?.toDouble() ?? 1.0;
        subtitlesEnabled = m['subtitlesEnabled'] as bool? ?? true;
        subtitleSize = (m['subtitleSize'] as num?)?.toDouble() ?? 20;
        autoNext = m['autoNext'] as bool? ?? true;
        boostSpeed = (m['boostSpeed'] as num?)?.toDouble() ?? 3.0;
        final prog = m['progress'];
        if (prog is Map) {
          prog.forEach((k, v) {
            if (v is Map) {
              _progress[k.toString()] =
                  ProgressEntry.fromJson(Map<String, dynamic>.from(v));
            }
          });
        }
        final bms = m['bookmarks'];
        if (bms is Map) {
          bms.forEach((k, v) {
            if (v is List) {
              _bookmarks[k.toString()] = v
                  .whereType<Map>()
                  .map((e) => Bookmark.fromJson(Map<String, dynamic>.from(e)))
                  .toList();
            }
          });
        }
      }
    } catch (e) {
      debugPrint('读取状态失败: $e');
    }
    _loaded = true;
    notifyListeners();
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 800), saveNow);
  }

  Future<void> saveNow() async {
    final f = _file;
    if (f == null) return;
    try {
      final m = <String, dynamic>{
        'rootPath': rootPath,
        'zipPath': zipPath,
        'lastPlayedPath': lastPlayedPath,
        'lastPositionMs': lastPositionMs,
        'speed': speed,
        'subtitlesEnabled': subtitlesEnabled,
        'subtitleSize': subtitleSize,
        'autoNext': autoNext,
        'boostSpeed': boostSpeed,
        'progress': _progress.map((k, v) => MapEntry(k, v.toJson())),
        'bookmarks': _bookmarks.map(
          (k, v) => MapEntry(k, v.map((b) => b.toJson()).toList()),
        ),
      };
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(jsonEncode(m), flush: true);
      if (await f.exists()) await f.delete();
      await tmp.rename(f.path);
    } catch (e) {
      debugPrint('保存状态失败: $e');
    }
  }

  // ---------- 文件夹 ----------

  void setRoot(String path) {
    rootPath = path;
    zipPath = null;
    notifyListeners();
    _scheduleSave();
  }

  void setZip(String path) {
    zipPath = path;
    notifyListeners();
    _scheduleSave();
  }

  void clearZip() {
    zipPath = null;
    notifyListeners();
    _scheduleSave();
  }

  // ---------- 进度 ----------

  ProgressEntry? progressOf(String path) => _progress[path];

  void markPlayed(String path) {
    lastPlayedPath = path;
    _scheduleSave();
  }

  /// 记录进度；看完（>=90%）自动标记已学完
  void setProgress(
    String path, {
    required int posMs,
    required int durMs,
    bool? watched,
  }) {
    final e = _progress[path] ?? ProgressEntry(
      posMs: 0,
      durMs: 0,
      watched: false,
      updatedAt: 0,
    );
    final ratio = durMs > 0 ? posMs / durMs : 0.0;
    e.posMs = posMs;
    e.durMs = durMs > 0 ? durMs : e.durMs;
    e.updatedAt = DateTime.now().millisecondsSinceEpoch;
    if (watched == true || ratio >= 0.9) {
      e.watched = true;
      // 学完后清掉续播点，下次从头看
      e.posMs = 0;
    }
    _progress[path] = e;
    if (path == lastPlayedPath) lastPositionMs = posMs;
    _scheduleSave();
  }

  void resetProgress(String path) {
    final e = _progress[path];
    if (e == null) return;
    e.posMs = 0;
    e.watched = false;
    _scheduleSave();
    notifyListeners();
  }

  void clearAllProgress() {
    _progress.clear();
    _bookmarks.clear();
    lastPlayedPath = null;
    lastPositionMs = 0;
    notifyListeners();
    _scheduleSave();
  }

  int watchedCount(Iterable<String> paths) =>
      paths.where((e) => _progress[e]?.watched == true).length;

  double folderPercent(Library lib, Chapter chapter) {
    if (chapter.videos.isEmpty) return 0;
    var sum = 0.0;
    for (final v in chapter.videos) {
      final e = _progress[v.path];
      if (e == null) continue;
      sum += e.watched ? 1.0 : e.percent;
    }
    return (sum / chapter.videos.length).clamp(0.0, 1.0);
  }

  // ---------- 书签 ----------

  List<Bookmark> bookmarksOf(String path) =>
      List<Bookmark>.unmodifiable(_bookmarks[path] ?? const <Bookmark>[]);

  void addBookmark(String path, int posMs, String note) {
    final list = _bookmarks.putIfAbsent(path, () => <Bookmark>[]);
    list.add(
      Bookmark(
        posMs: posMs,
        note: note,
        createdAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    list.sort((a, b) => a.posMs.compareTo(b.posMs));
    notifyListeners();
    _scheduleSave();
  }

  void removeBookmark(String path, Bookmark b) {
    _bookmarks[path]?.remove(b);
    notifyListeners();
    _scheduleSave();
  }

  // ---------- 偏好 ----------

  void setSpeed(double v) {
    speed = v;
    _scheduleSave();
  }

  void setSubtitlesEnabled(bool v) {
    subtitlesEnabled = v;
    notifyListeners();
    _scheduleSave();
  }

  void setSubtitleSize(double v) {
    subtitleSize = v;
    notifyListeners();
    _scheduleSave();
  }

  void setAutoNext(bool v) {
    autoNext = v;
    notifyListeners();
    _scheduleSave();
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    super.dispose();
  }
}
