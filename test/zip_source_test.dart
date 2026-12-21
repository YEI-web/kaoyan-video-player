﻿import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kaoyan_player/zip_source.dart';

/// 用 PowerShell 生成测试压缩包（stored / deflate 各一个）
String _makeZip({
  required Directory dir,
  required String name,
  required bool noCompression,
}) {
  final zipPath = '${dir.path}/$name';
  final level = noCompression
      ? '[System.IO.Compression.CompressionLevel]::NoCompression'
      : '[System.IO.Compression.CompressionLevel]::Optimal';
  final script = '''
Add-Type -AssemblyName System.IO.Compression.FileSystem
if (Test-Path '$zipPath') { Remove-Item '$zipPath' -Force }
[System.IO.Compression.ZipFile]::CreateFromDirectory('${dir.path}/data', '$zipPath', $level, \$false)
''';
  final result = Process.runSync(
    'powershell',
    ['-NoProfile', '-NonInteractive', '-Command', script],
  );
  if (result.exitCode != 0) {
    fail('生成压缩包失败: ${result.stderr}');
  }
  return zipPath;
}

void main() {
  late Directory dir;
  late List<int> payload;

  setUpAll(() {
    dir = Directory.systemTemp.createTempSync('kaoyan_zip_test');
    final data = Directory('${dir.path}/data')..createSync();
    payload = List<int>.generate(300000, (i) => (i * 37 + i ~/ 7) % 256);
    File('${data.path}/lesson01.mp4').writeAsBytesSync(payload);
    File('${data.path}/lesson02.srt')
        .writeAsStringSync('1\n00:00:01,000 --> 00:00:03,000\n你好\n');
  });

  tearDownAll(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {
      // 清理失败忽略
    }
  });

  Future<List<int>> readRange(ZipSource zip, ZipEntry e, int start, int len) async {
    final out = <int>[];
    await for (final chunk in zip.openRange(e, start, len)) {
      out.addAll(chunk);
    }
    return out;
  }

  for (final noCompression in [true, false]) {
    test(noCompression ? '仅存储压缩包：整读 + 区间读' : 'deflate 压缩包：整读 + 区间读',
        () async {
      final zipPath = _makeZip(
        dir: dir,
        name: noCompression ? 'stored.zip' : 'deflated.zip',
        noCompression: noCompression,
      );
      final zip = await ZipSource.open(zipPath);
      expect(zip.entries.containsKey('lesson01.mp4'), isTrue);
      expect(zip.entries.containsKey('lesson02.srt'), isTrue);

      final entry = zip.entries['lesson01.mp4']!;
      expect(entry.uncompressedSize, payload.length);

      final all = await zip.readAll(entry);
      expect(all.length, payload.length);
      expect(all.sublist(0, 4096), payload.sublist(0, 4096));
      expect(all.sublist(payload.length - 4096), payload.sublist(payload.length - 4096));

      final mid = await readRange(zip, entry, 100000, 50000);
      expect(mid.length, 50000);
      expect(mid, payload.sublist(100000, 150000));

      final tail = await readRange(zip, entry, payload.length - 1000, 1000);
      expect(tail, payload.sublist(payload.length - 1000));

      final sub = await zip.readAll(zip.entries['lesson02.srt']!);
      expect(utf8.decode(sub).contains('你好'), isTrue);
    });
  }
}
