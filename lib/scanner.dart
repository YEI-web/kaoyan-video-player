import 'dart:io';

import 'package:path/path.dart' as p;

import 'media_server.dart';
import 'models.dart';

/// 扫描失败
class ScanResult {
  ScanResult(this.library, {this.error});

  final Library library;
  final String? error;

  bool get ok => error == null;
}

/// 找出文件夹里的压缩包（最多向下找 [maxDepth] 层）
Future<List<String>> findZipFiles(String root, {int maxDepth = 2}) async {
  final out = <String>[];
  void walk(Directory d, int depth) {
    if (depth > maxDepth) return;
    List<FileSystemEntity> entries;
    try {
      entries = d.listSync(followLinks: false);
    } catch (_) {
      return;
    }
    for (final e in entries) {
      final name = p.basename(e.path);
      if (name.startsWith('.')) continue;
      if (e is File && p.extension(name).toLowerCase() == '.zip') {
        out.add(e.path);
      } else if (e is Directory && depth < maxDepth) {
        if (name == 'Android' || name == 'LOST.DIR') continue;
        walk(e, depth + 1);
      }
    }
  }

  walk(Directory(root), 0);
  out.sort((a, b) => naturalCompare(p.basename(a), p.basename(b)));
  return out;
}

/// 扫描压缩包内的视频，按“章节 → 课时”自然顺序返回
Future<ScanResult> scanZipLibrary(String zipPath) async {
  final chapters = <Chapter>[];
  String? error;
  try {
    final zip = await MediaHub.instance.zipSource(zipPath);
    final byDir = <String, List<VideoFile>>{};
    for (final entry in zip.entries.values) {
      if (entry.isDirectory) continue;
      final name = entry.name;
      if (name.startsWith('__MACOSX/')) continue;
      if (p.basename(name).startsWith('._')) continue;
      if (!isVideoFile(name)) continue;
      final dirRaw = p.dirname(name);
      final dir = dirRaw == '.' ? '' : dirRaw;
      byDir.putIfAbsent(dir, () => <VideoFile>[]).add(
            VideoFile(
              path: '$zipPath|$name',
              fileName: p.basename(name),
              title: p.basenameWithoutExtension(name),
              folderPath: '$zipPath|$dir',
              relFolder: dir,
              zipPath: zipPath,
              zipEntry: name,
            ),
          );
    }

    final dirs = byDir.keys.toList()..sort(naturalCompare);
    for (final dir in dirs) {
      final videos = byDir[dir]!
        ..sort((a, b) => naturalCompare(a.title, b.title));
      chapters.add(
        Chapter(
          relPath: dir,
          title: dir.isEmpty ? p.basenameWithoutExtension(zipPath) : p.posix.basename(dir),
          videos: videos,
        ),
      );
    }
  } catch (e) {
    error = '读取压缩包失败：$e';
  }

  final flat = <VideoFile>[];
  for (final c in chapters) {
    flat.addAll(c.videos);
  }
  return ScanResult(
    Library(root: zipPath, chapters: chapters, flat: flat),
    error: chapters.isEmpty ? (error ?? '压缩包里没有找到视频文件') : error,
  );
}

/// 扫描一个文件夹下的全部视频，按“章节 -> 课时”的自然顺序返回
Future<ScanResult> scanLibrary(String root, {int maxDepth = 6}) async {
  final dir = Directory(root);
  if (!await dir.exists()) {
    return ScanResult(
      Library(root: root, chapters: const [], flat: const []),
      error: '文件夹不存在或已被移动',
    );
  }

  final chapters = <Chapter>[];
  String? firstError;
  try {
    await dir.list().take(1).toList();
  } catch (e) {
    firstError = '无法读取文件夹，请确认已授予“所有文件访问权限”';
  }

  void walk(Directory d, String rel, int depth) {
    if (depth > maxDepth) return;
    List<FileSystemEntity> entries;
    try {
      entries = d.listSync(followLinks: false);
    } catch (e) {
      firstError ??= '部分文件夹无法读取：${p.basename(d.path)}';
      return;
    }

    final files = <VideoFile>[];
    final subdirs = <Directory>[];
    for (final e in entries) {
      final name = p.basename(e.path);
      if (name.startsWith('.')) continue;
      if (e is File) {
        if (isVideoFile(e.path)) {
          files.add(
            VideoFile(
              path: e.path,
              fileName: name,
              title: p.basenameWithoutExtension(name),
              folderPath: d.path,
              relFolder: rel,
            ),
          );
        }
      } else if (e is Directory) {
        // 系统目录直接跳过，避免无权限和超长扫描
        if (rel.isEmpty && (name == 'Android' || name == 'LOST.DIR')) continue;
        subdirs.add(e);
      }
    }

    files.sort((a, b) => naturalCompare(a.title, b.title));
    if (files.isNotEmpty) {
      chapters.add(
        Chapter(
          relPath: rel,
          title: rel.isEmpty ? p.basename(d.path) : rel.split('/').last,
          videos: files,
        ),
      );
    }

    subdirs.sort((a, b) => naturalCompare(p.basename(a.path), p.basename(b.path)));
    for (final sub in subdirs) {
      final name = p.basename(sub.path);
      walk(sub, rel.isEmpty ? name : '$rel/$name', depth + 1);
    }
  }

  walk(dir, '', 0);

  final flat = <VideoFile>[];
  for (final c in chapters) {
    flat.addAll(c.videos);
  }

  return ScanResult(
    Library(root: root, chapters: chapters, flat: flat),
    error: chapters.isEmpty ? (firstError ?? '这个文件夹里没有找到视频文件') : firstError,
  );
}
