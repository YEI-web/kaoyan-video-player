import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';
import 'package:video_player/video_player.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'audio_page.dart';
import 'media_server.dart';
import 'models.dart';
import 'store.dart';
import 'subtitle.dart';

class PlayerPage extends StatefulWidget {
  const PlayerPage({
    super.key,
    required this.library,
    required this.startIndex,
  });

  final Library library;
  final int startIndex;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  final _store = AppStore.instance;

  VideoPlayerController? _c;
  int _index = 0;
  bool _ready = false;
  bool _switching = false;
  bool _advancing = false;

  bool _uiVisible = true;
  Timer? _hideTimer;

  Timer? _saveTimer;
  Timer? _feedbackTimer;
  String? _feedback;

  bool _boosting = false;
  double? _speedBeforeBoost;
  double _speed = 1.0;

  SubtitleTrack? _track;
  String _subtitleText = '';
  bool _subtitleOn = true;

  bool _dragging = false;
  double _dragMs = 0;
  double _lastDoubleTapX = 0;

  @override
  void initState() {
    super.initState();
    _index = widget.startIndex.clamp(0, widget.library.flat.length - 1);
    _speed = _store.speed;
    _subtitleOn = _store.subtitlesEnabled;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    WidgetsBinding.instance.addPostFrameCallback((_) => _open(_index));
    _saveTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _saveProgress(),
    );
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _hideTimer?.cancel();
    _feedbackTimer?.cancel();
    _saveProgress();
    WakelockPlus.disable();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    final c = _c;
    _c = null;
    if (c != null) {
      c.removeListener(_onTick);
      c.dispose();
    }
    super.dispose();
  }

  VideoFile get _current => widget.library.flat[_index];

  // ---------------- 播放控制 ----------------

  Future<void> _open(int index, {Duration? startAt}) async {
    if (_switching || index < 0 || index >= widget.library.flat.length) return;
    _switching = true;
    _saveProgress();

    final old = _c;
    _c = null;
    setState(() {
      _ready = false;
      _index = index;
      _track = null;
      _subtitleText = '';
    });
    if (old != null) {
      old.removeListener(_onTick);
      await old.pause();
      await old.dispose();
    }

    final v = widget.library.flat[index];
    VideoPlayerController c;
    try {
      if (v.inZip) {
        final uri = await MediaHub.instance.uriFor(v);
        c = VideoPlayerController.networkUrl(uri);
      } else {
        c = VideoPlayerController.file(File(v.path));
      }
    } catch (e) {
      _switching = false;
      if (mounted) _toast('打不开这个文件：$e');
      return;
    }
    _c = c;
    try {
      await c.initialize();
    } catch (e) {
      _switching = false;
      if (mounted) {
        _toast('无法播放这个文件：${p.basename(v.fileName)}');
      }
      return;
    }
    await c.setPlaybackSpeed(_speed);

    var start = startAt ?? Duration.zero;
    if (startAt == null) {
      final pr = _store.progressOf(v.path);
      if (pr != null &&
          pr.posMs > 3000 &&
          pr.durMs > 0 &&
          pr.posMs < pr.durMs * 0.95) {
        start = Duration(milliseconds: pr.posMs);
      }
    }
    final duration = c.value.duration;
    if (duration > Duration.zero && start > duration) start = duration;
    if (start > Duration.zero) {
      await c.seekTo(start);
    }
    c.addListener(_onTick);

    if (!mounted) {
      await c.dispose();
      return;
    }
    _store.markPlayed(v.path);
    setState(() => _ready = true);
    await c.play();
    WakelockPlus.enable();
    _loadSubtitle(v);
    _advancing = false;
    _switching = false;
    _showUiTemporarily();
  }

  void _onTick() {
    final c = _c;
    if (c == null || !c.value.isInitialized) return;
    final v = c.value;
    final t = _track?.textAt(v.position);
    if (t != _subtitleText) {
      setState(() => _subtitleText = t ?? '');
    }
    if (!_advancing &&
        v.duration > Duration.zero &&
        v.position >= v.duration - const Duration(milliseconds: 400) &&
        !v.isPlaying) {
      _onCompleted();
    }
  }

  Future<void> _onCompleted() async {
    if (_advancing) return;
    _advancing = true;
    final c = _c;
    final dur = c?.value.duration ?? Duration.zero;
    _store.setProgress(
      _current.path,
      posMs: dur.inMilliseconds,
      durMs: dur.inMilliseconds,
      watched: true,
    );
    if (_store.autoNext && _index + 1 < widget.library.flat.length) {
      await _open(_index + 1);
    } else {
      _advancing = false;
      _toast('这一组课程已经学完啦');
      if (mounted) setState(() {});
    }
  }

  void _saveProgress() {
    final c = _c;
    if (c == null || !c.value.isInitialized) return;
    final pos = c.value.position;
    final dur = c.value.duration;
    if (dur <= Duration.zero || pos <= const Duration(seconds: 2)) return;
    _store.setProgress(
      _current.path,
      posMs: pos.inMilliseconds,
      durMs: dur.inMilliseconds,
    );
  }

  Future<void> _togglePlay() async {
    final c = _c;
    if (c == null || !_ready) return;
    if (c.value.isPlaying) {
      await c.pause();
      WakelockPlus.disable();
      _saveProgress();
      _showUiTemporarily();
    } else {
      if (c.value.position >= c.value.duration - const Duration(milliseconds: 500)) {
        await c.seekTo(Duration.zero);
      }
      await c.play();
      WakelockPlus.enable();
      _hideUiSoon();
    }
  }

  Future<void> _seekRelative(int seconds) async {
    final c = _c;
    if (c == null || !c.value.isInitialized) return;
    var target = c.value.position + Duration(seconds: seconds);
    if (target < Duration.zero) target = Duration.zero;
    if (target > c.value.duration) target = c.value.duration;
    await c.seekTo(target);
    _flash(seconds > 0 ? '快进 ${seconds}s' : '后退 ${-seconds}s');
  }

  Future<void> _next() async {
    if (_index + 1 >= widget.library.flat.length) {
      _toast('已经是最后一讲了');
      return;
    }
    await _open(_index + 1);
  }

  Future<void> _prev() async {
    if (_index == 0) {
      _toast('已经是第一讲了');
      return;
    }
    await _open(_index - 1);
  }

  Future<void> _startBoost() async {
    final c = _c;
    if (c == null || _boosting) return;
    _boosting = true;
    _speedBeforeBoost = c.value.playbackSpeed;
    await c.setPlaybackSpeed(_store.boostSpeed);
    _flash('${_store.boostSpeed}x 加速中', persist: true);
  }

  Future<void> _endBoost() async {
    final c = _c;
    if (c == null || !_boosting) return;
    _boosting = false;
    await c.setPlaybackSpeed(_speedBeforeBoost ?? _speed);
    if (mounted) {
      _feedbackTimer?.cancel();
      setState(() => _feedback = null);
    }
  }

  // ---------------- UI 辅助 ----------------

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
    );
  }

  void _flash(String text, {bool persist = false}) {
    if (!mounted) return;
    _feedbackTimer?.cancel();
    setState(() => _feedback = text);
    if (!persist) {
      _feedbackTimer = Timer(const Duration(milliseconds: 700), () {
        if (mounted) setState(() => _feedback = null);
      });
    }
  }

  void _toggleUi() {
    setState(() => _uiVisible = !_uiVisible);
    if (_uiVisible) _hideUiSoon();
  }

  void _showUiTemporarily() {
    setState(() => _uiVisible = true);
    _hideUiSoon();
  }

  void _hideUiSoon() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && (_c?.value.isPlaying ?? false) && !_dragging) {
        setState(() => _uiVisible = false);
      }
    });
  }

  Future<void> _loadSubtitle(VideoFile v) async {
    SubtitleTrack? t;
    try {
      t = v.inZip
          ? await findZipSubtitle(v.zipPath!, v.zipEntry!)
          : await findSubtitle(v.path);
    } catch (_) {
      t = null;
    }
    if (!mounted) return;
    setState(() {
      _track = t;
      _subtitleText = t?.textAt(_c?.value.position ?? Duration.zero) ?? '';
    });
  }

  // ---------------- 构建 ----------------

  @override
  Widget build(BuildContext context) {
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _saveProgress();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          children: [
            Positioned.fill(child: _videoLayer()),
            Positioned.fill(child: _gestureLayer()),
            _subtitleLayer(),
            _feedbackLayer(),
            _controlsLayer(),
          ],
        ),
      ),
    );
  }

  Widget _videoLayer() {
    final c = _c;
    if (c == null || !_ready) {
      return const Center(
        child: CircularProgressIndicator(color: Colors.white70),
      );
    }
    final ar = c.value.aspectRatio <= 0 ? 16 / 9 : c.value.aspectRatio;
    return Center(
      child: AspectRatio(aspectRatio: ar, child: VideoPlayer(c)),
    );
  }

  Widget _gestureLayer() {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _toggleUi,
      onDoubleTapDown: (d) => _lastDoubleTapX = d.localPosition.dx,
      onDoubleTap: () {
        final w = MediaQuery.of(context).size.width;
        _seekRelative(_lastDoubleTapX < w / 2 ? -10 : 30);
      },
      onLongPressStart: (_) => _startBoost(),
      onLongPressEnd: (_) => _endBoost(),
      child: const SizedBox.expand(),
    );
  }

  Widget _subtitleLayer() {
    if (!_subtitleOn || _subtitleText.isEmpty) return const SizedBox.shrink();
    final bottom = MediaQuery.of(context).padding.bottom;
    return Positioned(
      left: 24,
      right: 24,
      bottom: bottom + (_uiVisible ? 132 : 56),
      child: IgnorePointer(
        child: Text(
          _subtitleText,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Colors.white,
            fontSize: _store.subtitleSize,
            height: 1.32,
            fontWeight: FontWeight.w600,
            shadows: const [
              Shadow(color: Colors.black, blurRadius: 6, offset: Offset(0, 1)),
              Shadow(color: Colors.black87, blurRadius: 14),
            ],
          ),
        ),
      ),
    );
  }

  Widget _feedbackLayer() {
    if (_feedback == null) return const SizedBox.shrink();
    return Center(
      child: IgnorePointer(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
          decoration: BoxDecoration(
            color: Colors.black54,
            borderRadius: BorderRadius.circular(24),
          ),
          child: Text(
            _feedback!,
            style: const TextStyle(color: Colors.white, fontSize: 15),
          ),
        ),
      ),
    );
  }

  Widget _controlsLayer() {
    return AnimatedOpacity(
      opacity: _uiVisible ? 1 : 0,
      duration: const Duration(milliseconds: 180),
      child: IgnorePointer(
        ignoring: !_uiVisible,
        child: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Colors.black87, Colors.transparent, Colors.black],
              stops: [0, 0.32, 1],
            ),
          ),
          child: SafeArea(
            child: Column(
              children: [
                _topBar(),
                const Spacer(),
                _bottomBar(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _topBar() {
    final v = _current;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 2, 4, 2),
      child: Row(
        children: [
          IconButton(
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.arrow_back, color: Colors.white),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  v.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  '${_index + 1}/${widget.library.flat.length}  ·  ${v.chapterTitle}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white60, fontSize: 11.5),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '字幕',
            onPressed: () {
              setState(() => _subtitleOn = !_subtitleOn);
              _store.setSubtitlesEnabled(_subtitleOn);
              if (_subtitleOn && _track == null) {
                _toast('这个视频没有找到同名字幕文件');
              }
              _showUiTemporarily();
            },
            icon: Icon(
              _subtitleOn ? Icons.closed_caption : Icons.closed_caption_off,
              color: _subtitleOn ? Colors.white : Colors.white54,
            ),
          ),
          IconButton(
            tooltip: '添加书签',
            onPressed: _addBookmark,
            icon: const Icon(Icons.bookmark_add_outlined, color: Colors.white),
          ),
          IconButton(
            tooltip: '后台听',
            onPressed: _switchToAudioMode,
            icon: const Icon(Icons.headphones, color: Colors.white),
          ),
        ],
      ),
    );
  }

  Widget _bottomBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _progressRow(),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              _iconBtn(Icons.skip_previous_rounded, '上一讲', _prev),
              _iconBtn(Icons.replay_10_rounded, '后退10秒', () => _seekRelative(-10)),
              _playButton(),
              _iconBtn(Icons.forward_30_rounded, '快进30秒', () => _seekRelative(30)),
              _iconBtn(Icons.skip_next_rounded, '下一讲', _next),
            ],
          ),
          Row(
            children: [
              _speedChip(),
              const Spacer(),
              TextButton.icon(
                onPressed: _openDirectory,
                icon: const Icon(Icons.format_list_bulleted,
                    size: 18, color: Colors.white),
                label: const Text('目录', style: TextStyle(color: Colors.white)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _iconBtn(IconData icon, String tip, VoidCallback onTap) {
    return IconButton(
      tooltip: tip,
      onPressed: () {
        onTap();
        _showUiTemporarily();
      },
      iconSize: 30,
      color: Colors.white,
      icon: Icon(icon),
    );
  }

  Widget _playButton() {
    final c = _c;
    if (c == null || !_ready) {
      return const SizedBox(
        width: 64,
        height: 64,
        child: Center(
          child: SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white70),
          ),
        ),
      );
    }
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: c,
      builder: (context, value, _) => IconButton(
        onPressed: _togglePlay,
        iconSize: 52,
        color: Colors.white,
        icon: Icon(
          value.isPlaying ? Icons.pause_circle_filled : Icons.play_circle_fill,
        ),
      ),
    );
  }

  Widget _progressRow() {
    final c = _c;
    if (c == null || !_ready) {
      return const SizedBox(height: 36);
    }
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: c,
      builder: (context, value, _) {
        final durMs = value.duration.inMilliseconds;
        final posMs = _dragging
            ? _dragMs.round()
            : value.position.inMilliseconds.clamp(0, durMs == 0 ? 1 : durMs);
        final maxMs = durMs == 0 ? 1 : durMs;
        return Row(
          children: [
            Text(
              formatDuration(Duration(milliseconds: posMs)),
              style: const TextStyle(color: Colors.white70, fontSize: 11.5),
            ),
            Expanded(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 3,
                  thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                  overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
                  activeTrackColor: Colors.white,
                  inactiveTrackColor: Colors.white24,
                  thumbColor: Colors.white,
                ),
                child: Slider(
                  value: posMs.toDouble().clamp(0, maxMs.toDouble()),
                  max: maxMs.toDouble(),
                  onChangeStart: (v) {
                    setState(() {
                      _dragging = true;
                      _dragMs = v;
                    });
                    _hideTimer?.cancel();
                  },
                  onChanged: (v) => setState(() => _dragMs = v),
                  onChangeEnd: (v) async {
                    await c.seekTo(Duration(milliseconds: v.round()));
                    if (mounted) {
                      setState(() => _dragging = false);
                      _hideUiSoon();
                    }
                  },
                ),
              ),
            ),
            Text(
              formatDuration(value.duration),
              style: const TextStyle(color: Colors.white70, fontSize: 11.5),
            ),
          ],
        );
      },
    );
  }

  Widget _speedChip() {
    return TextButton(
      onPressed: _pickSpeed,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: Colors.white24,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(
          '${_speed}x',
          style: const TextStyle(color: Colors.white, fontSize: 13),
        ),
      ),
    );
  }

  Future<void> _pickSpeed() async {
    _hideTimer?.cancel();
    final s = await showModalBottomSheet<double>(
      context: context,
      showDragHandle: true,
      backgroundColor: const Color(0xFF161A22),
      builder: (c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('播放速度',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final v in [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0])
                    ChoiceChip(
                      label: Text('${v}x'),
                      selected: (_speed - v).abs() < 0.001,
                      onSelected: (_) => Navigator.pop(c, v),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              const Text(
                '长按画面可以临时 3x 快进，松手恢复',
                style: TextStyle(fontSize: 12, color: Colors.white54),
              ),
            ],
          ),
        ),
      ),
    );
    if (s == null) return;
    setState(() => _speed = s);
    await _c?.setPlaybackSpeed(s);
    _store.setSpeed(s);
    _showUiTemporarily();
  }

  Future<void> _openDirectory() async {
    _hideTimer?.cancel();
    final lib = widget.library;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: const Color(0xFF161A22),
      builder: (sheetContext) => SizedBox(
        height: MediaQuery.of(context).size.height * 0.75,
        child: ListView.builder(
          padding: const EdgeInsets.only(bottom: 24),
          itemCount: lib.chapters.length,
          itemBuilder: (context, ci) {
            final ch = lib.chapters[ci];
            final baseIndex = lib.indexOfPath(ch.videos.first.path);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
                  child: Text(
                    ch.title,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: Colors.white54,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                for (var i = 0; i < ch.videos.length; i++)
                  Builder(
                    builder: (context) {
                      final gi = baseIndex + i;
                      final v = ch.videos[i];
                      final selected = gi == _index;
                      final watched =
                          _store.progressOf(v.path)?.watched == true;
                      return ListTile(
                        dense: true,
                        selected: selected,
                        selectedTileColor: Colors.white10,
                        leading: SizedBox(
                          width: 24,
                          child: Text(
                            '${i + 1}',
                            style: TextStyle(
                              fontSize: 12,
                              color: selected ? Colors.white : Colors.white38,
                            ),
                          ),
                        ),
                        title: Text(
                          v.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            color: selected ? Colors.white : Colors.white70,
                          ),
                        ),
                        trailing: watched
                            ? const Icon(Icons.check_circle,
                                size: 16, color: Color(0xFF4CAF8A))
                            : null,
                        onTap: () {
                          Navigator.pop(sheetContext);
                          if (gi != _index) _open(gi);
                        },
                      );
                    },
                  ),
              ],
            );
          },
        ),
      ),
    );
    _showUiTemporarily();
  }

  Future<void> _addBookmark() async {
    _hideTimer?.cancel();
    final c = _c;
    if (c == null || !c.value.isInitialized) return;
    final pos = c.value.position;
    final ctrl = TextEditingController();
    final note = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('在 ${formatDuration(pos)} 加个书签'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLines: 2,
          decoration: const InputDecoration(hintText: '记点什么（可以留空）'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(d, ctrl.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (note == null) return;
    _store.addBookmark(_current.path, pos.inMilliseconds, note);
    _toast('书签已保存');
    _showUiTemporarily();
  }

  Future<void> _switchToAudioMode() async {
    final c = _c;
    if (c == null || !c.value.isInitialized) return;
    final navigator = Navigator.of(context);
    final pos = c.value.position;
    await c.pause();
    _saveProgress();
    if (Platform.isAndroid && !await Permission.notification.isGranted) {
      await Permission.notification.request();
    }
    if (!mounted) return;

    final urls = <String>[];
    final albums = <String>[];
    for (final f in widget.library.flat) {
      albums.add(f.chapterTitle);
      try {
        urls.add(f.inZip
            ? (await MediaHub.instance.uriFor(f)).toString()
            : f.path);
      } catch (_) {
        urls.add('');
      }
    }

    final result = await navigator.push<Duration>(
      MaterialPageRoute(
        builder: (_) => AudioPage(
          urls: urls,
          keys: widget.library.flat.map((e) => e.path).toList(),
          titles: widget.library.flat.map((e) => e.title).toList(),
          albums: albums,
          index: _index,
          position: pos,
          speed: _speed,
        ),
      ),
    );
    if (!mounted) return;
    if (result != null && _c != null) {
      await _c!.seekTo(result);
      await _c!.play();
      _showUiTemporarily();
    }
  }
}
