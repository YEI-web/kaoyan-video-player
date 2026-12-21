import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

/// 后台/锁屏听课时使用的音频播放器
class KaoyanAudioHandler extends BaseAudioHandler with SeekHandler {
  KaoyanAudioHandler() {
    _player.playbackEventStream.listen(
      _broadcast,
      onError: (Object e, StackTrace st) => debugPrint('音频播放出错: $e'),
    );
    _player.processingStateStream.listen((state) {
      if (state == ProcessingState.completed && !_switching) {
        _autoAdvance();
      }
    });
    _player.durationStream.listen((d) {
      if (d != null) _pushMediaItem(d);
    });
  }

  final AudioPlayer _player = AudioPlayer();
  final StreamController<int> _indexCtrl = StreamController<int>.broadcast();
  final StreamController<String?> _errorCtrl = StreamController<String?>.broadcast();

  List<String> _urls = const [];
  List<String> _titles = const [];
  List<String> _albums = const [];
  int _index = 0;
  bool _switching = false;

  Stream<int> get indexStream => _indexCtrl.stream;
  Stream<String?> get errorStream => _errorCtrl.stream;
  Stream<Duration> get positionStream => _player.positionStream;
  Duration get position => _player.position;
  Duration? get duration => _player.duration;
  bool get playing => _player.playing;
  double get currentSpeed => _player.speed;
  int get currentIndex => _index;
  int get total => _urls.length;
  List<String> get titles => _titles;

  bool get hasQueue => _urls.isNotEmpty;

  Future<void> startQueue({
    required List<String> urls,
    required List<String> titles,
    List<String> albums = const [],
    required int index,
    Duration position = Duration.zero,
    double speed = 1.0,
  }) async {
    _urls = urls;
    _titles = titles;
    _albums = albums;
    if (urls.isEmpty) return;
    _index = index.clamp(0, urls.length - 1);
    await _switchTo(_index, position, speed);
  }

  Future<void> _switchTo(int i, Duration pos, double speed) async {
    if (_urls.isEmpty) return;
    _switching = true;
    try {
      _index = i;
      final url = _urls[i];
      if (url.isEmpty) throw StateError('这个文件读不出来');
      final uri = Uri.parse(url);
      await _player.setAudioSource(
        uri.scheme == 'file' || uri.scheme.isEmpty
            ? AudioSource.uri(Uri.file(uri.scheme.isEmpty ? url : uri.toFilePath()))
            : AudioSource.uri(uri),
      );
      if (pos > Duration.zero) await _player.seek(pos);
      await _player.setSpeed(speed <= 0 ? 1.0 : speed);
      _pushMediaItem(_player.duration);
      _indexCtrl.add(i);
      await _player.play();
    } catch (e) {
      _errorCtrl.add('无法播放：$e');
    } finally {
      _switching = false;
    }
  }

  Future<void> _autoAdvance() async {
    if (_index + 1 < _urls.length) {
      await _switchTo(_index + 1, Duration.zero, _player.speed);
    } else {
      await stop();
    }
  }

  void _pushMediaItem(Duration? d) {
    final title = _index < _titles.length ? _titles[_index] : '';
    final album = _index < _albums.length ? _albums[_index] : '';
    mediaItem.add(
      MediaItem(
        id: _urls.isEmpty ? 'none' : _urls[_index],
        title: title,
        album: album,
        duration: d,
      ),
    );
  }

  void _broadcast(PlaybackEvent event) {
    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          if (_player.playing) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
          MediaAction.setSpeed,
        },
        androidCompactActionIndices: const [0, 1, 2],
        processingState: const {
          ProcessingState.idle: AudioProcessingState.idle,
          ProcessingState.loading: AudioProcessingState.loading,
          ProcessingState.buffering: AudioProcessingState.buffering,
          ProcessingState.ready: AudioProcessingState.ready,
          ProcessingState.completed: AudioProcessingState.completed,
        }[_player.processingState] ?? AudioProcessingState.idle,
        playing: _player.playing,
        updatePosition: _player.position,
        bufferedPosition: _player.bufferedPosition,
        speed: _player.speed,
        queueIndex: _index,
      ),
    );
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> fastForward() => _player.seek(
        position + const Duration(seconds: 30),
      );

  @override
  Future<void> rewind() => _player.seek(
        position - const Duration(seconds: 15),
      );

  @override
  Future<void> setSpeed(double speed) =>
      _player.setSpeed(speed.clamp(0.5, 3.0));

  @override
  Future<void> skipToNext() async {
    if (_urls.isEmpty) return;
    if (_index + 1 >= _urls.length) {
      await stop();
      return;
    }
    await _switchTo(_index + 1, Duration.zero, _player.speed);
  }

  @override
  Future<void> skipToPrevious() async {
    if (_urls.isEmpty) return;
    if (_player.position > const Duration(seconds: 5) || _index == 0) {
      await _player.seek(Duration.zero);
      return;
    }
    await _switchTo(_index - 1, Duration.zero, _player.speed);
  }

  @override
  Future<void> stop() async {
    await _player.stop();
    await super.stop();
  }

  Future<void> disposePlayer() async {
    await _player.dispose();
    await _indexCtrl.close();
    await _errorCtrl.close();
  }
}
