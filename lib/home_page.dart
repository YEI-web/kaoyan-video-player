import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';

import 'models.dart';
import 'player_page.dart';
import 'scanner.dart';
import 'store.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  final _store = AppStore.instance;
  Library? _lib;
  List<String> _zips = const [];
  bool _scanning = false;
  String? _notice;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _rescan(silent: true));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _lib == null) {
      _rescan(silent: true);
    }
  }

  Future<void> _rescan({bool silent = false}) async {
    final root = _store.rootPath;
    final zip = _store.zipPath;
    if (root == null && zip == null) return;
    if (!silent) setState(() => _scanning = true);

    final res = zip != null
        ? await scanZipLibrary(zip)
        : await scanLibrary(root!);
    var zips = const <String>[];
    if (zip == null && root != null) {
      try {
        zips = await findZipFiles(root);
      } catch (_) {
        zips = const [];
      }
    }
    if (!mounted) return;
    setState(() {
      _lib = res.library;
      _zips = zips;
      _notice = res.error;
      _scanning = false;
    });
  }

  Future<void> _openZip(String path) async {
    _store.setZip(path);
    setState(() {
      _lib = null;
      _notice = null;
      _scanning = true;
    });
    await _rescan();
  }

  Future<void> _closeZip() async {
    _store.clearZip();
    setState(() {
      _lib = null;
      _notice = null;
      _scanning = true;
    });
    await _rescan();
  }

  Future<bool> _ensureStoragePermission() async {
    if (!Platform.isAndroid) return true;
    if ((await Permission.manageExternalStorage.status).isGranted) return true;
    if (!mounted) return false;
    final go = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('需要“所有文件访问权限”'),
        content: const Text(
          '为了读取你手机里的视频文件夹，需要开启这个权限。\n\n'
          '点「去授权」后在系统设置里打开开关，然后返回即可。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('以后再说'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('去授权'),
          ),
        ],
      ),
    );
    if (go != true) return false;
    final res = await Permission.manageExternalStorage.request();
    if (!res.isGranted && mounted) {
      _toast('没有获得权限，可能读不到视频文件');
    }
    return res.isGranted;
  }

  /// 把 file_picker 返回的目录 Uri 转换成真实路径（配合“所有文件访问权限”使用）
  String? _pathFromUri(Uri uri) {
    if (uri.scheme == 'file') return uri.toFilePath();
    final segs = uri.pathSegments;
    final treeIdx = segs.indexOf('tree');
    String? docId;
    if (treeIdx >= 0 && treeIdx + 1 < segs.length) {
      docId = segs[treeIdx + 1];
    } else if (segs.isNotEmpty) {
      docId = segs.last;
    }
    if (docId == null) return null;
    final colon = docId.indexOf(':');
    if (colon < 0) return null;
    final volume = docId.substring(0, colon);
    final rel = docId.substring(colon + 1);
    final base = volume == 'primary' ? '/storage/emulated/0' : '/storage/$volume';
    return rel.isEmpty ? base : '$base/$rel';
  }

  Future<void> _chooseFolder() async {
    final ok = await _ensureStoragePermission();
    if (!ok) return;
    String? dir;
    try {
      final uri = await FilePicker.pickDirectory(
        dialogTitle: '选择存放考研视频的文件夹',
      );
      if (uri != null) dir = _pathFromUri(uri);
    } catch (e) {
      _toast('打开文件夹选择器失败：$e');
      return;
    }
    if (dir == null || !mounted) return;
    if (!Directory(dir).existsSync()) {
      _toast('访问不到这个文件夹，请确认已开启“所有文件访问权限”');
      return;
    }
    _store.setRoot(dir);
    await _rescan();
    if (!mounted) return;
    if ((_lib?.isEmpty ?? true)) {
      _toast('这个文件夹里没找到视频，可以换一个试试');
    }
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _openVideo(Library lib, int index) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PlayerPage(library: lib, startIndex: index),
      ),
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _store,
      builder: (context, _) {
        final hasRoot = _store.rootPath != null;
        return Scaffold(
          appBar: AppBar(
            title: const Text(
              '视频播放器',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            actions: [
              IconButton(
                tooltip: '设置',
                onPressed: _openSettings,
                icon: const Icon(Icons.tune),
              ),
            ],
          ),
          body: hasRoot ? _buildLibrary() : _buildWelcome(),
        );
      },
    );
  }

  Widget _buildWelcome() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.play_circle_outline,
              size: 84,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(height: 20),
            const Text(
              '先选一个视频文件夹',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 10),
            Text(
              '选好之后每次打开都会直接进这个文件夹，\n'
              '课程按“章节 → 课时”自动排好顺序。\n'
              '文件夹里放了 zip 压缩包也能直接播放，不用解压。',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14,
                height: 1.6,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 26),
            FilledButton.icon(
              onPressed: _chooseFolder,
              icon: const Icon(Icons.folder_open),
              label: const Text('选择视频文件夹'),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLibrary() {
    if (_scanning && _lib == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final lib = _lib;
    final inZip = _store.zipPath != null;
    final hasVideos = lib != null && lib.flat.isNotEmpty;

    if (!hasVideos && _zips.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.folder_off_outlined, size: 64),
              const SizedBox(height: 16),
              Text(
                _notice ?? '这里没有找到视频文件',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 14, height: 1.6),
              ),
              const SizedBox(height: 22),
              Wrap(
                spacing: 12,
                children: [
                  OutlinedButton(
                    onPressed: () => _rescan(),
                    child: const Text('重新扫描'),
                  ),
                  if (inZip)
                    FilledButton(
                      onPressed: _closeZip,
                      child: const Text('返回文件夹'),
                    )
                  else
                    FilledButton(
                      onPressed: _chooseFolder,
                      child: const Text('换一个文件夹'),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    final lastIndex = lib == null ? -1 : lib.indexOfPath(_store.lastPlayedPath);
    final last = lastIndex >= 0 ? lib!.flat[lastIndex] : null;
    final watched =
        lib == null ? 0 : _store.watchedCount(lib.flat.map((e) => e.path));
    final total = lib?.flat.length ?? 0;

    return RefreshIndicator(
      onRefresh: () => _rescan(),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          if (inZip)
            _zipHeader(_store.zipPath!)
          else
            _folderCard(lib, watched, total),
          if (_notice != null) ...[
            const SizedBox(height: 10),
            _noticeBanner(_notice!),
          ],
          if (!inZip && _zips.isNotEmpty) ...[
            const SizedBox(height: 18),
            Row(
              children: [
                const Text(
                  '压缩包',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                ),
                const SizedBox(width: 8),
                Text(
                  '${_zips.length} 个 · 不进解压直接播',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            for (final z in _zips) _zipTile(z),
          ],
          if (last != null) ...[
            const SizedBox(height: 12),
            _continueCard(lib!, lastIndex, last),
          ],
          if (hasVideos) ...[
            const SizedBox(height: 16),
            Row(
              children: [
                const Text(
                  '课程目录',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                ),
                const SizedBox(width: 8),
                Text(
                  '共 $total 讲',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            for (var ci = 0; ci < lib.chapters.length; ci++)
              _chapterTile(lib, ci, last?.path),
          ],
        ],
      ),
    );
  }

  Widget _zipHeader(String zipPath) {
    final cs = Theme.of(context).colorScheme;
    final file = File(zipPath);
    var sizeText = '';
    try {
      final size = file.lengthSync();
      sizeText = '${(size / 1024 / 1024).toStringAsFixed(0)} MB';
    } catch (_) {
      sizeText = '';
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        children: [
          Icon(Icons.folder_zip_rounded, color: cs.primary, size: 22),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  p.basenameWithoutExtension(zipPath),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  sizeText.isEmpty ? '压缩包' : '压缩包 · $sizeText',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: _closeZip,
            child: const Text('返回'),
          ),
        ],
      ),
    );
  }

  Widget _zipTile(String zipPath) {
    final cs = Theme.of(context).colorScheme;
    var sizeText = '';
    try {
      sizeText =
          '${(File(zipPath).lengthSync() / 1024 / 1024).toStringAsFixed(0)} MB';
    } catch (e) {
      debugPrint('读取压缩包大小失败: $e');
    }
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
      ),
      child: ListTile(
        leading: Icon(Icons.folder_zip_outlined, color: cs.primary),
        title: Text(
          p.basename(zipPath),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 14),
        ),
        subtitle: Text(sizeText, style: const TextStyle(fontSize: 11.5)),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => _openZip(zipPath),
      ),
    );
  }

  Widget _folderCard(Library? lib, int watched, int total) {
    final cs = Theme.of(context).colorScheme;
    final percent = total == 0 ? 0.0 : watched / total;
    final root = lib?.root ?? _store.rootPath ?? '';
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.folder_rounded, color: cs.primary, size: 22),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      p.basename(root),
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      '$watched / $total 讲已学完',
                      style: TextStyle(
                        fontSize: 12,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              TextButton(
                onPressed: _chooseFolder,
                child: const Text('换文件夹'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: percent,
              minHeight: 6,
              backgroundColor: cs.surfaceContainerHighest,
            ),
          ),
        ],
      ),
    );
  }

  Widget _noticeBanner(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.orange.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          const Icon(Icons.info_outline, size: 18, color: Colors.orange),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(fontSize: 12.5, color: Colors.orange),
            ),
          ),
        ],
      ),
    );
  }

  Widget _continueCard(Library lib, int index, VideoFile v) {
    final cs = Theme.of(context).colorScheme;
    final e = _store.progressOf(v.path);
    final percent = e?.percent ?? 0;
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: () => _openVideo(lib, index),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          gradient: LinearGradient(
            colors: [
              cs.primary.withValues(alpha: 0.28),
              cs.primary.withValues(alpha: 0.10),
            ],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: cs.primary,
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.play_arrow_rounded,
                  color: Colors.white, size: 28),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '继续上次',
                    style: TextStyle(fontSize: 11.5, letterSpacing: 0.6),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    v.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: LinearProgressIndicator(
                      value: percent,
                      minHeight: 4,
                      backgroundColor: Colors.white24,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Text(
              percent > 0 ? '${(percent * 100).round()}%' : '未开始',
              style: const TextStyle(fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }

  Widget _chapterTile(Library lib, int chapterIndex, String? lastPath) {
    final chapter = lib.chapters[chapterIndex];
    final cs = Theme.of(context).colorScheme;
    final baseIndex = lib.indexOfPath(chapter.videos.first.path);
    final percent = _store.folderPercent(lib, chapter);
    final done = chapter.videos
        .where((v) => _store.progressOf(v.path)?.watched == true)
        .length;
    final expand = lastPath != null &&
        chapter.videos.any((v) => v.path == lastPath);

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
      ),
      clipBehavior: Clip.antiAlias,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: expand,
          tilePadding: const EdgeInsets.symmetric(horizontal: 14),
          childrenPadding: const EdgeInsets.only(bottom: 6),
          title: Text(
            chapter.title,
            style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 6, right: 8),
            child: Row(
              children: [
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: LinearProgressIndicator(
                      value: percent,
                      minHeight: 4,
                      backgroundColor: cs.surfaceContainerHighest,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  '$done/${chapter.videos.length}',
                  style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ),
          children: [
            for (var i = 0; i < chapter.videos.length; i++)
              _videoTile(lib, baseIndex + i, chapter.videos[i], i + 1),
          ],
        ),
      ),
    );
  }

  Widget _videoTile(Library lib, int index, VideoFile v, int no) {
    final cs = Theme.of(context).colorScheme;
    final e = _store.progressOf(v.path);
    final watched = e?.watched == true;
    final started = e != null && e.started && !watched;
    return InkWell(
      onTap: () => _openVideo(lib, index),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            SizedBox(
              width: 30,
              child: Text(
                '$no',
                style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    v.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      height: 1.35,
                      color: watched ? cs.onSurfaceVariant : cs.onSurface,
                    ),
                  ),
                  if (started) ...[
                    const SizedBox(height: 5),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: LinearProgressIndicator(
                        value: e.percent,
                        minHeight: 3,
                        backgroundColor: cs.surfaceContainerHighest,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 10),
            if (watched)
              const Icon(Icons.check_circle, size: 18, color: Color(0xFF4CAF8A))
            else if (started)
              Text(
                '${(e.percent * 100).round()}%',
                style: TextStyle(fontSize: 11.5, color: cs.primary),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _openSettings() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => AnimatedBuilder(
        animation: _store,
        builder: (c, _) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  '设置',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 18),
                const Text('默认倍速', style: TextStyle(fontSize: 13)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final s in [0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0])
                      ChoiceChip(
                        label: Text('${s}x'),
                        selected: (_store.speed - s).abs() < 0.001,
                        onSelected: (_) => _store.setSpeed(s),
                      ),
                  ],
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    const Text('字幕字号', style: TextStyle(fontSize: 13)),
                    const Spacer(),
                    Text(
                      _store.subtitleSize.round().toString(),
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(c).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                Slider(
                  value: _store.subtitleSize,
                  min: 14,
                  max: 34,
                  divisions: 20,
                  onChanged: _store.setSubtitleSize,
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _store.autoNext,
                  onChanged: _store.setAutoNext,
                  title: const Text('自动连播下一讲', style: TextStyle(fontSize: 14)),
                ),
                const Divider(height: 24),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.refresh),
                  title: const Text('重新扫描文件夹', style: TextStyle(fontSize: 14)),
                  onTap: () {
                    Navigator.pop(c);
                    _rescan();
                  },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.folder_open),
                  title: const Text('更换视频文件夹', style: TextStyle(fontSize: 14)),
                  onTap: () {
                    Navigator.pop(c);
                    _chooseFolder();
                  },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.delete_outline),
                  title: const Text('清除学习记录', style: TextStyle(fontSize: 14)),
                  onTap: () async {
                    final ok = await showDialog<bool>(
                      context: c,
                      builder: (d) => AlertDialog(
                        title: const Text('清除学习记录？'),
                        content: const Text('会清空所有课程的观看进度和书签，视频文件不受影响。'),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(d, false),
                            child: const Text('取消'),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(d, true),
                            child: const Text('清除'),
                          ),
                        ],
                      ),
                    );
                    if (ok == true) {
                      _store.clearAllProgress();
                      if (mounted) Navigator.of(context).pop();
                    }
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
