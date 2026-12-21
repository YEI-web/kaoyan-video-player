import 'package:path/path.dart' as p;

/// 支持的视频扩展名（小写，含点）
const Set<String> kVideoExtensions = {
  '.mp4',
  '.mkv',
  '.avi',
  '.mov',
  '.m4v',
  '.flv',
  '.wmv',
  '.ts',
  '.m2ts',
  '.webm',
  '.rmvb',
  '.rm',
  '.3gp',
  '.mpg',
  '.mpeg',
  '.vob',
  '.ogv',
};

bool isVideoFile(String path) =>
    kVideoExtensions.contains(p.extension(path).toLowerCase());

/// 一节课（单个视频文件，可能来自普通文件或压缩包）
class VideoFile {
  const VideoFile({
    required this.path,
    required this.fileName,
    required this.title,
    required this.folderPath,
    required this.relFolder,
    this.zipPath,
    this.zipEntry,
  });

  /// 唯一键：普通文件为绝对路径，压缩包内为 “压缩包路径|条目名”
  final String path;

  /// 带扩展名的文件名
  final String fileName;

  /// 显示用标题（去掉扩展名）
  final String title;

  /// 所在文件夹绝对路径（压缩包内为显示用路径）
  final String folderPath;

  /// 相对根目录的文件夹路径，根目录为空串
  final String relFolder;

  /// 不为空表示来自压缩包
  final String? zipPath;

  /// 压缩包内的条目名
  final String? zipEntry;

  bool get inZip => zipPath != null;

  /// 章节显示名
  String get chapterTitle => relFolder.isEmpty
      ? p.basename(inZip ? zipPath! : folderPath)
      : relFolder;
}

/// 一个文件夹里的全部视频
class Chapter {
  const Chapter({
    required this.relPath,
    required this.title,
    required this.videos,
  });

  final String relPath;
  final String title;
  final List<VideoFile> videos;
}

/// 扫描结果
class Library {
  const Library({
    required this.root,
    required this.chapters,
    required this.flat,
  });

  final String root;

  /// 按章节分组的树
  final List<Chapter> chapters;

  /// 按自然顺序展开的全部视频
  final List<VideoFile> flat;

  int indexOfPath(String? path) {
    if (path == null) return -1;
    return flat.indexWhere((v) => v.path == path);
  }

  VideoFile? byPath(String? path) {
    final i = indexOfPath(path);
    return i < 0 ? null : flat[i];
  }

  bool get isEmpty => flat.isEmpty;
}

/// 数字感知排序：第1讲 < 第2讲 < 第10讲
int naturalCompare(String a, String b) {
  final ra = RegExp(r'\d+|\D+').allMatches(a.toLowerCase()).map((m) => m[0]!).toList();
  final rb = RegExp(r'\d+|\D+').allMatches(b.toLowerCase()).map((m) => m[0]!).toList();
  final n = ra.length < rb.length ? ra.length : rb.length;
  for (var i = 0; i < n; i++) {
    final x = ra[i];
    final y = rb[i];
    final dx = int.tryParse(x);
    final dy = int.tryParse(y);
    if (dx != null && dy != null) {
      final c = dx.compareTo(dy);
      if (c != 0) return c;
    } else {
      final c = x.compareTo(y);
      if (c != 0) return c;
    }
  }
  return ra.length.compareTo(rb.length);
}

/// 时长格式化：01:23:45 / 23:45
String formatDuration(Duration d) {
  if (d <= Duration.zero) return '00:00';
  final h = d.inHours;
  final m = d.inMinutes % 60;
  final s = d.inSeconds % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '${two(h)}:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
}

/// 学习进度
class ProgressEntry {
  ProgressEntry({
    required this.posMs,
    required this.durMs,
    required this.watched,
    required this.updatedAt,
  });

  int posMs;
  int durMs;
  bool watched;
  int updatedAt;

  double get percent {
    if (durMs <= 0) return 0;
    final v = posMs / durMs;
    return v.clamp(0.0, 1.0);
  }

  bool get started => posMs > 3000;

  Map<String, dynamic> toJson() => {
        'pos': posMs,
        'dur': durMs,
        'watched': watched,
        'at': updatedAt,
      };

  static ProgressEntry fromJson(Map<String, dynamic> m) => ProgressEntry(
        posMs: (m['pos'] as num?)?.toInt() ?? 0,
        durMs: (m['dur'] as num?)?.toInt() ?? 0,
        watched: m['watched'] == true,
        updatedAt: (m['at'] as num?)?.toInt() ?? 0,
      );
}

/// 书签
class Bookmark {
  Bookmark({
    required this.posMs,
    required this.note,
    required this.createdAt,
  });

  final int posMs;
  final String note;
  final int createdAt;

  Map<String, dynamic> toJson() => {
        'pos': posMs,
        'note': note,
        'at': createdAt,
      };

  static Bookmark fromJson(Map<String, dynamic> m) => Bookmark(
        posMs: (m['pos'] as num?)?.toInt() ?? 0,
        note: (m['note'] as String?) ?? '',
        createdAt: (m['at'] as num?)?.toInt() ?? 0,
      );
}
