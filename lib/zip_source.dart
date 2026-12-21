import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:gbk_codec/gbk_codec.dart';

/// 压缩包里的一个条目
class ZipEntry {
  ZipEntry({
    required this.name,
    required this.method,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.localHeaderOffset,
  });

  final String name;

  /// 0 = 仅存储，8 = deflate
  final int method;
  final int compressedSize;
  final int uncompressedSize;
  final int localHeaderOffset;

  int? _dataOffset;

  bool get isDirectory => name.endsWith('/');

  bool get supported => method == 0 || method == 8;
}

/// 只读 zip 解析器：只读中央目录，数据按需从磁盘读，不解压到临时文件
class ZipSource {
  ZipSource._(this.filePath, this.entries);

  final String filePath;
  final Map<String, ZipEntry> entries;

  static Future<ZipSource> open(String path) async {
    final file = File(path);
    if (!await file.exists()) {
      throw FileSystemException('压缩包不存在', path);
    }
    final raf = await file.open();
    try {
      final length = await raf.length();
      if (length < 22) throw const FormatException('不是有效的 zip 文件');
      final tailLen = length < 66560 ? length : 66560;
      await raf.setPosition(length - tailLen);
      final tail = await raf.read(tailLen);

      final eocdIdx = _lastIndexOfSig(tail, 0x06054b50);
      if (eocdIdx < 0) throw const FormatException('不是有效的 zip 文件');

      var cdSize = _u32(tail, eocdIdx + 12);
      var cdOffset = _u32(tail, eocdIdx + 16);

      // ZIP64
      if (cdOffset == 0xFFFFFFFF || cdSize == 0xFFFFFFFF) {
        final locIdx = eocdIdx - 20;
        if (locIdx >= 0 && _u32(tail, locIdx) == 0x07064b50) {
          final z64Off = _u64(tail, locIdx + 8);
          if (z64Off > 0 && z64Off < length) {
            await raf.setPosition(z64Off);
            final hdr = await raf.read(56);
            if (hdr.length >= 56 && _u32(hdr, 0) == 0x06064b50) {
              cdSize = _u64(hdr, 40);
              cdOffset = _u64(hdr, 48);
            }
          }
        }
      }

      if (cdOffset <= 0 || cdOffset >= length) {
        throw const FormatException('压缩包目录信息损坏');
      }

      await raf.setPosition(cdOffset);
      final cd = await raf.read(cdSize > 128 * 1024 * 1024 ? 128 * 1024 * 1024 : cdSize);

      final entries = <String, ZipEntry>{};
      var p = 0;
      while (p + 46 <= cd.length && _u32(cd, p) == 0x02014b50) {
        final method = _u16(cd, p + 10);
        var compSize = _u32(cd, p + 20);
        var uncompSize = _u32(cd, p + 24);
        final nameLen = _u16(cd, p + 28);
        final extraLen = _u16(cd, p + 30);
        final commentLen = _u16(cd, p + 32);
        var localOff = _u32(cd, p + 42);

        final nameStart = p + 46;
        final extraStart = nameStart + nameLen;
        if (extraStart + extraLen > cd.length) break;
        final nameBytes = cd.sublist(nameStart, extraStart);
        final extra = cd.sublist(extraStart, extraStart + extraLen);

        // ZIP64 扩展字段
        var ep = 0;
        while (ep + 4 <= extra.length) {
          final id = _u16(extra, ep);
          final size = _u16(extra, ep + 2);
          if (id == 0x0001) {
            var q = ep + 4;
            if (uncompSize == 0xFFFFFFFF && q + 8 <= extra.length) {
              uncompSize = _u64(extra, q);
              q += 8;
            }
            if (compSize == 0xFFFFFFFF && q + 8 <= extra.length) {
              compSize = _u64(extra, q);
              q += 8;
            }
            if (localOff == 0xFFFFFFFF && q + 8 <= extra.length) {
              localOff = _u64(extra, q);
              q += 8;
            }
          }
          ep += 4 + size;
        }

        final name = _decodeName(nameBytes).replaceAll('\\', '/');
        if (name.isNotEmpty) {
          entries[name] = ZipEntry(
            name: name,
            method: method,
            compressedSize: compSize,
            uncompressedSize: uncompSize,
            localHeaderOffset: localOff,
          );
        }

        p += 46 + nameLen + extraLen + commentLen;
      }

      if (entries.isEmpty) throw const FormatException('压缩包里没有可读取的文件');
      return ZipSource._(path, entries);
    } finally {
      await raf.close();
    }
  }

  Future<int> _dataOffset(ZipEntry e) async {
    if (e._dataOffset != null) return e._dataOffset!;
    final raf = await File(filePath).open();
    try {
      await raf.setPosition(e.localHeaderOffset + 26);
      final b = await raf.read(4);
      if (b.length < 4) throw const FormatException('压缩包条目损坏');
      final nameLen = b[0] | (b[1] << 8);
      final extraLen = b[2] | (b[3] << 8);
      e._dataOffset = e.localHeaderOffset + 30 + nameLen + extraLen;
      return e._dataOffset!;
    } finally {
      await raf.close();
    }
  }

  /// 按区间读取条目内容（供本地 HTTP 服务使用）
  Stream<List<int>> openRange(ZipEntry e, int start, int length) async* {
    if (length <= 0) return;
    if (!e.supported) {
      throw FormatException('不支持的压缩方式：${e.method}');
    }
    final raf = await File(filePath).open();
    try {
      final dataOffset = await _dataOffset(e);
      if (e.method == 0) {
        await raf.setPosition(dataOffset + start);
        var left = length;
        while (left > 0) {
          final chunk = await raf.read(left > 262144 ? 262144 : left);
          if (chunk.isEmpty) break;
          left -= chunk.length;
          yield chunk;
        }
      } else {
        await raf.setPosition(dataOffset);
        final filter = RawZLibFilter.inflateFilter(raw: true);
        var skip = start;
        var want = length;
        var compressedLeft = e.compressedSize;
        while (compressedLeft > 0 && want > 0) {
          final chunk = await raf.read(
            compressedLeft > 262144 ? 262144 : compressedLeft,
          );
          if (chunk.isEmpty) break;
          compressedLeft -= chunk.length;
          filter.process(chunk, 0, chunk.length);
          while (true) {
            final out = filter.processed(flush: false);
            if (out == null || out.isEmpty) break;
            var bytes = out;
            if (skip > 0) {
              if (bytes.length <= skip) {
                skip -= bytes.length;
                continue;
              }
              bytes = bytes.sublist(skip);
              skip = 0;
            }
            if (bytes.length > want) bytes = bytes.sublist(0, want);
            want -= bytes.length;
            yield bytes;
            if (want <= 0) return;
          }
        }
      }
    } finally {
      await raf.close();
    }
  }

  Future<Uint8List> readAll(ZipEntry e) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in openRange(e, 0, e.uncompressedSize)) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  // ---------- 字节解析辅助 ----------

  static int _u16(List<int> b, int i) => b[i] | (b[i + 1] << 8);

  static int _u32(List<int> b, int i) =>
      b[i] | (b[i + 1] << 8) | (b[i + 2] << 16) | (b[i + 3] << 24);

  static int _u64(List<int> b, int i) {
    var v = 0;
    for (var k = 7; k >= 0; k--) {
      v = (v << 8) | b[i + k];
    }
    return v;
  }

  static int _lastIndexOfSig(List<int> b, int sig) {
    for (var i = b.length - 4; i >= 0; i--) {
      if (b[i] == (sig & 0xFF) &&
          b[i + 1] == ((sig >> 8) & 0xFF) &&
          b[i + 2] == ((sig >> 16) & 0xFF) &&
          b[i + 3] == ((sig >> 24) & 0xFF)) {
        return i;
      }
    }
    return -1;
  }

  static String _decodeName(List<int> bytes) {
    try {
      return utf8.decode(bytes);
    } catch (_) {
      try {
        return gbk.decode(bytes);
      } catch (_) {
        return utf8.decode(bytes, allowMalformed: true);
      }
    }
  }
}
