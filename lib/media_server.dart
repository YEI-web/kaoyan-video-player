import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'models.dart';
import 'zip_source.dart';

class _Route {
  _Route(this.zip, this.entry);

  final ZipSource zip;
  final ZipEntry entry;
}

/// 本地 HTTP 服务：把压缩包里的视频以 Range 请求的方式喂给播放器
class MediaHub {
  MediaHub._();

  static final MediaHub instance = MediaHub._();

  HttpServer? _server;
  final Map<String, _Route> _routes = {};
  final Map<String, String> _tokenByKey = {};
  final Map<String, ZipSource> _zips = {};
  int _seq = 0;

  int get port => _server?.port ?? 0;

  Future<void> ensureStarted() async {
    if (_server != null) return;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.autoCompress = false;
    server.listen(_handle, onError: (_) {});
    _server = server;
  }

  Future<ZipSource> zipSource(String path) async {
    final cached = _zips[path];
    if (cached != null) return cached;
    final zip = await ZipSource.open(path);
    _zips[path] = zip;
    return zip;
  }

  void forgetZip(String path) {
    _zips.remove(path);
    _tokenByKey.removeWhere((_, token) => _routes[token]?.zip.filePath == path);
    _routes.removeWhere((_, route) => route.zip.filePath == path);
  }

  /// 给压缩包内的视频生成可播放地址
  Future<Uri> uriFor(VideoFile v) async {
    if (!v.inZip) throw StateError('不是压缩包内的视频');
    await ensureStarted();
    final key = v.path;
    var token = _tokenByKey[key];
    if (token == null) {
      final zip = await zipSource(v.zipPath!);
      final entry = zip.entries[v.zipEntry!];
      if (entry == null) {
        throw StateError('压缩包里找不到这个文件：${v.zipEntry}');
      }
      token = 'm${_seq++}';
      _tokenByKey[key] = token;
      _routes[token] = _Route(zip, entry);
    }
    // 结尾带上文件名，方便播放器按扩展名识别格式
    final name = Uri.encodeComponent(p.basename(v.fileName));
    return Uri.parse('http://127.0.0.1:$port/media/$token/$name');
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    try {
      final segs = req.uri.pathSegments;
      if (segs.length < 2 || segs[0] != 'media') {
        res.statusCode = HttpStatus.notFound;
        await res.close();
        return;
      }
      final route = _routes[segs[1]];
      if (route == null) {
        res.statusCode = HttpStatus.notFound;
        await res.close();
        return;
      }
      final entry = route.entry;
      final total = entry.uncompressedSize;
      if (total <= 0) {
        res.statusCode = HttpStatus.notFound;
        await res.close();
        return;
      }

      res.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      res.headers.set(HttpHeaders.contentTypeHeader, _mimeOf(entry.name));
      res.headers.set(HttpHeaders.cacheControlHeader, 'no-store');

      var start = 0;
      var end = total - 1;
      final range = req.headers.value(HttpHeaders.rangeHeader);
      final m = range == null ? null : RegExp(r'bytes=(\d*)-(\d*)').firstMatch(range);
      if (m != null && (m.group(1)!.isNotEmpty || m.group(2)!.isNotEmpty)) {
        final s = m.group(1)!;
        final e = m.group(2)!;
        if (s.isNotEmpty) {
          start = int.tryParse(s) ?? 0;
          if (e.isNotEmpty) end = int.tryParse(e) ?? end;
        } else if (e.isNotEmpty) {
          final suffix = int.tryParse(e) ?? 0;
          start = total - suffix;
          end = total - 1;
        }
        if (start < 0) start = 0;
        if (start >= total) {
          res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$total');
          await res.close();
          return;
        }
        if (end >= total) end = total - 1;
        if (end < start) end = total - 1;
        res.statusCode = HttpStatus.partialContent;
        res.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$total',
        );
      }

      final length = end - start + 1;
      res.headers.contentLength = length;
      if (req.method == 'HEAD') {
        await res.close();
        return;
      }
      await res.addStream(route.zip.openRange(entry, start, length));
      await res.close();
    } catch (_) {
      try {
        res.statusCode = HttpStatus.internalServerError;
        await res.close();
      } catch (_) {
        // 忽略关闭异常
      }
    }
  }

  static String _mimeOf(String name) {
    switch (p.extension(name).toLowerCase()) {
      case '.mp4':
      case '.m4v':
        return 'video/mp4';
      case '.mkv':
        return 'video/x-matroska';
      case '.webm':
        return 'video/webm';
      case '.avi':
        return 'video/x-msvideo';
      case '.mov':
        return 'video/quicktime';
      case '.flv':
        return 'video/x-flv';
      case '.ts':
        return 'video/mp2t';
      case '.3gp':
        return 'video/3gpp';
      default:
        return 'application/octet-stream';
    }
  }
}
