import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

VidSaveAudioHandler? _backgroundAudioHandler;

VidSaveAudioHandler? get backgroundAudioHandler => _backgroundAudioHandler;

Future<void> initializeBackgroundAudioService() async {
  final handler = VidSaveAudioHandler();
  await AudioService.init(
    builder: () => handler,
    config: const AudioServiceConfig(
      androidNotificationChannelId: 'dev.admindestekk.vidsave.audio',
      androidNotificationChannelName: 'VidSave medya oynatma',
      androidNotificationOngoing: true,
    ),
  );
  _backgroundAudioHandler = handler;
}

class VidSaveAudioHandler extends BaseAudioHandler with SeekHandler {
  VidSaveAudioHandler({AudioPlayer? player})
    : _player = player ?? AudioPlayer() {
    _player.playbackEventStream.listen(
      (_) => _broadcastState(),
      onError: (Object error, StackTrace stackTrace) {
        debugPrint('Arka plan oynatma akışı hatası: $error\n$stackTrace');
      },
    );
    _player.positionStream.listen((_) => _broadcastState());
    _player.durationStream.listen(_updateDuration);
  }

  final AudioPlayer _player;
  MediaItem? _currentItem;

  bool get isPlaying => _player.playing;

  Duration get currentPosition => _player.position;

  Duration? get currentDuration => _player.duration;

  Future<void> loadFile(
    File file, {
    required String title,
    required Duration initialPosition,
  }) async {
    if (!await file.exists()) {
      throw FileSystemException('Oynatılacak dosya bulunamadı.', file.path);
    }

    await _player.setAudioSource(
      AudioSource.file(file.path),
      initialPosition: initialPosition,
    );
    _currentItem = MediaItem(
      id: file.uri.toString(),
      title: title,
      duration: _player.duration,
    );
    mediaItem.add(_currentItem);
    _broadcastState();
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> stop() async {
    await _player.stop();
    _currentItem = null;
    mediaItem.add(null);
  }

  void _updateDuration(Duration? duration) {
    final item = _currentItem;
    if (item == null || duration == null || item.duration == duration) return;
    _currentItem = item.copyWith(duration: duration);
    mediaItem.add(_currentItem);
  }

  void _broadcastState() {
    final processingState = switch (_player.processingState) {
      ProcessingState.idle => AudioProcessingState.idle,
      ProcessingState.loading => AudioProcessingState.loading,
      ProcessingState.buffering => AudioProcessingState.buffering,
      ProcessingState.ready => AudioProcessingState.ready,
      ProcessingState.completed => AudioProcessingState.completed,
    };
    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.rewind,
          if (_player.playing) MediaControl.pause else MediaControl.play,
          MediaControl.fastForward,
        ],
        systemActions: const {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
        },
        androidCompactActionIndices: const [0, 1, 2],
        processingState: processingState,
        playing: _player.playing,
        updatePosition: _player.position,
        bufferedPosition: _player.bufferedPosition,
        speed: _player.speed,
        queueIndex: _player.currentIndex,
      ),
    );
  }
}
