import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';

import 'main.dart';
import 'models.dart';
import 'store.dart';

/// 后台 / 锁屏听课件：只播声音，通知栏可控
class AudioPage extends StatefulWidget {
  const AudioPage({
    super.key,
    required this.urls,
    required this.keys,
    required this.titles,
    required this.albums,
    required this.index,
    required this.position,
    required this.speed,
  });

  /// 播放地址（本地文件路径或本地服务 URL）
  final List<String> urls;

  /// 学习进度使用的唯一键
  final List<String> keys;
  final List<String> titles;
  final List<String> albums;
  final int index;
  final Duration position;
  final double speed;

  @override
  State<AudioPage> createState() => _AudioPageState();
}

class _AudioPageState extends State<AudioPage> {
  final _store = AppStore.instance;
  int _index = 0;
  double _speed = 1.0;
  Timer? _saveTimer;
  StreamSubscription<int>? _indexSub;
  bool _dragging = false;
  double _dragMs = 0;

  String get _currentKey =>
      _index < widget.keys.length ? widget.keys[_index] : '';

  @override
  void initState() {
    super.initState();
    _index = widget.index;
    _speed = widget.speed;
    _indexSub = audioHandler.indexStream.listen((i) {
      if (!mounted) return;
      setState(() => _index = i);
      _store.markPlayed(_currentKey);
    });
    audioHandler.startQueue(
      urls: widget.urls,
      titles: widget.titles,
      albums: widget.albums,
      index: widget.index,
      position: widget.position,
      speed: widget.speed,
    );
    _saveTimer = Timer.periodic(const Duration(seconds: 5), (_) => _save());
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _indexSub?.cancel();
    _save();
    audioHandler.stop();
    super.dispose();
  }

  void _save() {
    final dur = audioHandler.duration;
    final pos = audioHandler.position;
    if (dur == null || dur <= Duration.zero) return;
    if (pos <= const Duration(seconds: 1)) return;
    if (_currentKey.isEmpty) return;
    _store.setProgress(
      _currentKey,
      posMs: pos.inMilliseconds,
      durMs: dur.inMilliseconds,
    );
  }

  Future<void> _seekBy(int seconds) async {
    var target = audioHandler.position + Duration(seconds: seconds);
    if (target < Duration.zero) target = Duration.zero;
    final dur = audioHandler.duration;
    if (dur != null && target > dur) target = dur;
    await audioHandler.seek(target);
    if (mounted) setState(() {});
  }

  void _back() {
    _save();
    Navigator.of(context).pop(audioHandler.position);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final title = _index < widget.titles.length ? widget.titles[_index] : '';
    final album = _index < widget.albums.length ? widget.albums[_index] : '';
    final dur = audioHandler.duration ?? Duration.zero;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            onPressed: _back,
            icon: const Icon(Icons.keyboard_arrow_down),
          ),
          title: const Text('后台听', style: TextStyle(fontSize: 16)),
        ),
        body: Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          child: Column(
            children: [
              const Spacer(),
              Container(
                width: 190,
                height: 190,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      cs.primary.withValues(alpha: 0.55),
                      cs.primary.withValues(alpha: 0.15),
                    ],
                  ),
                ),
                child: Icon(Icons.headphones_rounded,
                    size: 80, color: cs.onPrimaryContainer),
              ),
              const SizedBox(height: 28),
              Text(
                title,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '${_index + 1} / ${widget.urls.length}  ·  $album',
                style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
              ),
              const Spacer(),
              _slider(dur),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  IconButton(
                    iconSize: 32,
                    onPressed: audioHandler.skipToPrevious,
                    icon: const Icon(Icons.skip_previous_rounded),
                  ),
                  IconButton(
                    iconSize: 30,
                    onPressed: () => _seekBy(-15),
                    icon: const Icon(Icons.replay_10_rounded),
                  ),
                  StreamBuilder<PlaybackState>(
                    stream: audioHandler.playbackState,
                    builder: (context, snap) {
                      final playing = snap.data?.playing ?? false;
                      return Container(
                        width: 68,
                        height: 68,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: cs.primary,
                        ),
                        child: IconButton(
                          iconSize: 38,
                          color: cs.onPrimary,
                          onPressed: () {
                            playing
                                ? audioHandler.pause()
                                : audioHandler.play();
                          },
                          icon: Icon(playing
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded),
                        ),
                      );
                    },
                  ),
                  IconButton(
                    iconSize: 30,
                    onPressed: () => _seekBy(30),
                    icon: const Icon(Icons.forward_30_rounded),
                  ),
                  IconButton(
                    iconSize: 32,
                    onPressed: audioHandler.skipToNext,
                    icon: const Icon(Icons.skip_next_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              Wrap(
                spacing: 8,
                children: [
                  for (final v in [1.0, 1.25, 1.5, 1.75, 2.0])
                    ChoiceChip(
                      label: Text('${v}x'),
                      selected: (_speed - v).abs() < 0.001,
                      onSelected: (_) async {
                        setState(() => _speed = v);
                        await audioHandler.setSpeed(v);
                        _store.setSpeed(v);
                      },
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                '切到后台或锁屏也会继续播放，通知栏可以控制',
                style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
              ),
              const Spacer(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _slider(Duration dur) {
    final maxMs = dur.inMilliseconds == 0 ? 1 : dur.inMilliseconds;
    return StreamBuilder<Duration>(
      stream: audioHandler.positionStream,
      initialData: audioHandler.position,
      builder: (context, snap) {
        final pos =
            _dragging ? _dragMs : (snap.data ?? Duration.zero).inMilliseconds;
        return Column(
          children: [
            SliderTheme(
              data: SliderTheme.of(context).copyWith(trackHeight: 3),
              child: Slider(
                value: pos.toDouble().clamp(0, maxMs.toDouble()),
                max: maxMs.toDouble(),
                onChangeStart: (v) => setState(() {
                  _dragging = true;
                  _dragMs = v;
                }),
                onChanged: (v) => setState(() => _dragMs = v),
                onChangeEnd: (v) async {
                  await audioHandler.seek(Duration(milliseconds: v.round()));
                  if (mounted) setState(() => _dragging = false);
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    formatDuration(Duration(milliseconds: pos.round())),
                    style: const TextStyle(fontSize: 11.5),
                  ),
                  Text(
                    formatDuration(dur),
                    style: const TextStyle(fontSize: 11.5),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}
