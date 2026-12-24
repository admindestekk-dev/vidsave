import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:audio_service/audio_service.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:chewie/chewie.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:share_plus/share_plus.dart';
import 'package:video_player/video_player.dart';

import 'music_player.dart';
import 'services/api_service.dart';
import 'services/background_audio_service.dart';

class PremiumPlayerScreen extends StatefulWidget {
  const PremiumPlayerScreen({
    super.key,
    this.file,
    this.videoUrl,
    this.title,
    this.audioPlayerFactory,
    this.httpHeaders,
  }) : assert(file != null || videoUrl != null, 'Either file or videoUrl must be provided.');

  final File? file;
  final String? videoUrl;
  final String? title;
  final AudioPlayerFactory? audioPlayerFactory;
  final Map<String, String>? httpHeaders;

  @override
  State<PremiumPlayerScreen> createState() => _PremiumPlayerScreenState();
}

class _PremiumPlayerScreenState extends State<PremiumPlayerScreen>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  static const Color _background = Color(0xFF10151B);
  static const Color _surface = Color(0xFF1B232C);
  static const Color _accent = Color(0xFFFF5436);
  static const List<String> _qualities = ['1080p', '720p', '480p'];

  File? _file;
  String? _videoUrl;
  late String _title;
  late final bool _isAudio;
  late final AnimationController _waveAnimation;

  VideoPlayerController? _videoController;
  ChewieController? _chewieController;
  MusicPlayerController? _audioPlayer;
  StreamSubscription<PlayerState>? _audioStateSubscription;
  StreamSubscription<Duration>? _audioPositionSubscription;
  StreamSubscription<Duration>? _audioDurationSubscription;
  StreamSubscription<void>? _audioCompleteSubscription;
  StreamSubscription<PlaybackState>? _backgroundPlaybackSubscription;
  StreamSubscription<MediaItem?>? _backgroundMediaItemSubscription;

  Duration _audioPosition = Duration.zero;
  Duration _audioDuration = Duration.zero;
  PlayerState _audioState = PlayerState.stopped;
  bool _backgroundPlaybackActive = false;
  bool _backgroundPlaying = false;
  double _dragValue = 0;
  bool _isDragging = false;
  bool _isSeeking = false;
  DateTime? _lastAudioSeekTime;
  Duration? _pendingAudioSeekTarget;
  bool _isLoading = true;
  bool _isRenaming = false;
  bool _isHandlingOrientation = false;
  bool _isPlaybackCommandPending = false;
  bool _isStartingBackgroundPlayback = false;
  String? _selectedQuality;
  Object? _error;

  bool get _isPlaying => _backgroundPlaybackActive
      ? _backgroundPlaying
      : _isAudio
      ? _audioState == PlayerState.playing
      : (_videoController?.value.isPlaying ?? false);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _file = widget.file;
    _videoUrl = widget.videoUrl?.trim();
    _title = widget.title?.trim().isNotEmpty == true
        ? widget.title!.trim()
        : (_file != null
            ? _file!.uri.pathSegments.last
            : 'Canlı Video');
    final extension = _file != null
        ? _file!.path.split('.').last.toLowerCase()
        : (_videoUrl?.split('?').first.split('.').last.toLowerCase() ?? 'mp4');
    _isAudio = _videoUrl == null && const {
      'mp3',
      'm4a',
      'aac',
      'wav',
      'ogg',
      'flac',
    }.contains(extension);
    _waveAnimation = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    );
    unawaited(_initialize());
  }

  Future<void> _initialize() async {
    try {
      if (_file != null && !_file!.existsSync()) {
        throw FileSystemException('Dosya bulunamadı.', _file!.path);
      }

      if (_isAudio) {
        await _initializeAudio();
      } else {
        await _initializeVideo();
      }

      if (mounted) setState(() => _isLoading = false);
    } catch (error, stackTrace) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'VidSave premium player',
          context: ErrorDescription('while opening ${_file?.path ?? _videoUrl}'),
        ),
      );
      if (!mounted) return;
      setState(() {
        _error = error;
        _isLoading = false;
      });
    }
  }

  Future<void> _initializeAudio() async {
    final backgroundHandler = _androidBackgroundHandler;
    if (backgroundHandler != null && _file != null) {
      await _startBackgroundPlayback(
        showMessage: false,
        wasPlaying: true,
        initialPosition: Duration.zero,
      );
      return;
    }

    final audioAsset = AssetEntity(
      id: _file?.path ?? _videoUrl ?? '',
      typeInt: AssetType.audio.index,
      width: 0,
      height: 0,
      duration: 0,
    );
    final player =
        widget.audioPlayerFactory?.call(audioAsset) ??
        createMusicPlayerController();
    _audioPlayer = player;
    _audioState = player.state;
    _audioStateSubscription = player.onPlayerStateChanged.listen((state) {
      if (!mounted) return;
      setState(() => _audioState = state);
      _updateWaveAnimation(state);
    });
    _audioPositionSubscription = player.onPositionChanged.listen((position) {
      if (!mounted || _isDragging || _isSeeking) {
        return;
      }

      // Android yerel MediaPlayer tamponundan gecikmeli gelen eski konumları yut
      if (_lastAudioSeekTime != null && _pendingAudioSeekTarget != null) {
        final elapsed = DateTime.now().difference(_lastAudioSeekTime!);
        if (elapsed < const Duration(milliseconds: 650)) {
          if ((position - _pendingAudioSeekTarget!).abs() > const Duration(seconds: 2)) {
            return;
          }
        }
      }

      if (_audioDuration <= Duration.zero) {
        player.getDuration().then((dur) {
          if (dur != null && dur > Duration.zero && mounted) {
            setState(() => _audioDuration = dur);
          }
        });
      }

      setState(() => _audioPosition = position);
    });
    _audioDurationSubscription = player.onDurationChanged.listen((duration) {
      if (!mounted || duration <= Duration.zero) return;
      setState(() => _audioDuration = duration);
    });
    _audioCompleteSubscription = player.onPlayerComplete.listen((_) {
      if (!mounted) return;
      setState(() {
        _audioPosition = _audioDuration;
        _audioState = PlayerState.completed;
      });
      _updateWaveAnimation(PlayerState.completed);
    });
    await player.setReleaseMode(ReleaseMode.stop);
    if (_file != null) {
      await player.setSource(DeviceFileSource(_file!.path));
    } else if (_videoUrl != null) {
      await player.setSource(UrlSource(_videoUrl!));
    }
    try {
      final initialDuration = await player.getDuration();
      if (initialDuration != null && initialDuration > Duration.zero && mounted) {
        setState(() => _audioDuration = initialDuration);
      }
    } catch (_) {}
    await player.resume();
  }

  void _updateWaveAnimation(PlayerState state) {
    if ((!_isAudio && !_backgroundPlaybackActive) ||
        (!_waveAnimation.isAnimating && state != PlayerState.playing)) {
      return;
    }
    if (state == PlayerState.playing) {
      if (!_waveAnimation.isAnimating) _waveAnimation.repeat();
    } else {
      _waveAnimation
        ..stop()
        ..value = 0;
    }
  }

  Future<void> _initializeVideo({
    Duration? initialPosition,
    bool autoPlay = true,
  }) async {
    VideoPlayerController controller;
    if (_videoUrl != null && _videoUrl!.isNotEmpty) {
      final parsedUri = Uri.parse(_videoUrl!);
      final headers = <String, String>{
        ...ApiService.buildPlayerHeaders(
          uri: parsedUri,
          extraHeaders: widget.httpHeaders,
        ),
        ...await ApiService.instance.headersForUrl(parsedUri),
      };
      try {
        controller = VideoPlayerController.networkUrl(
          parsedUri,
          httpHeaders: headers,
        );
        await controller.initialize();
      } catch (initialErr) {
        // Eğer özel başlıklarla 403 veya parse hatası verirse, başlık olmadan temiz dene
        debugPrint('[VidSave Player] Başlıklı akış başlatılamadı ($initialErr), başlıksız deneniyor...');
        controller = VideoPlayerController.networkUrl(parsedUri);
        await controller.initialize();
      }
    } else {
      controller = VideoPlayerController.file(_file!);
      await controller.initialize();
    }

    _videoController = controller;
    await controller.setLooping(false);
    if (initialPosition != null) {
      await controller.seekTo(initialPosition);
    }
    _chewieController = ChewieController(
      videoPlayerController: controller,
      autoPlay: autoPlay,
      allowFullScreen: true,
      deviceOrientationsOnEnterFullScreen: const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ],
      deviceOrientationsAfterFullScreen: const [DeviceOrientation.portraitUp],
      systemOverlaysOnEnterFullScreen: const [],
      systemOverlaysAfterFullScreen: SystemUiOverlay.values,
      materialProgressColors: ChewieProgressColors(
        playedColor: _accent,
        handleColor: _accent,
        bufferedColor: Colors.white30,
        backgroundColor: Colors.white12,
      ),
    );
    if (autoPlay) await controller.play();
  }

  VidSaveAudioHandler? get _androidBackgroundHandler {
    if (!Platform.isAndroid) return null;
    return backgroundAudioHandler;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if ((state != AppLifecycleState.inactive &&
            state != AppLifecycleState.paused) ||
        _isAudio ||
        _backgroundPlaybackActive ||
        _isStartingBackgroundPlayback ||
        _file == null ||
        !_isPlaying) {
      return;
    }
    unawaited(
      _startBackgroundPlayback(showMessage: false)
          .catchError((Object error, StackTrace stackTrace) {
            debugPrint('Arka plan oynatmaya geçilemedi: $error\n$stackTrace');
            if (mounted) _showMessage('Arka plan oynatma başlatılamadı.');
          }),
    );
  }

  Future<void> _startBackgroundPlayback({
    required bool showMessage,
    bool? wasPlaying,
    Duration? initialPosition,
  }) async {
    if (_backgroundPlaybackActive || _isStartingBackgroundPlayback) return;
    _isStartingBackgroundPlayback = true;
    try {
      final handler = _androidBackgroundHandler;
      final file = _file;
      if (handler == null || file == null) {
        throw StateError('Arka plan medya servisi kullanılamıyor.');
      }

      final startPosition =
          initialPosition ??
          (_isAudio
              ? _audioPosition
              : _videoController?.value.position ?? Duration.zero);
      final shouldPlay = wasPlaying ?? _isPlaying;
      await handler.loadFile(
        file,
        title: _title,
        initialPosition: startPosition,
      );

      final audioPlayer = _audioPlayer;
      if (audioPlayer != null) await audioPlayer.pause();
      final videoController = _videoController;
      if (videoController != null) await videoController.pause();
      if (shouldPlay) await handler.play();

      await _releaseLocalPlayback();
      _backgroundPlaybackActive = true;
      _backgroundPlaying = handler.isPlaying;
      _audioPosition = handler.currentPosition;
      _audioDuration = handler.currentDuration ?? Duration.zero;
      _audioState = _backgroundPlaying
          ? PlayerState.playing
          : PlayerState.paused;
      _backgroundPlaybackSubscription = handler.playbackState.listen(
        _updateBackgroundPlaybackState,
      );
      _backgroundMediaItemSubscription = handler.mediaItem.listen((item) {
        if (!mounted || item?.duration == null) return;
        setState(() => _audioDuration = item!.duration!);
      });
      _updateWaveAnimation(_audioState);
      if (mounted) setState(() {});
      if (showMessage && mounted) {
        _showMessage('Arka plan dinleme açıldı.');
      }
    } finally {
      _isStartingBackgroundPlayback = false;
    }
  }

  void _updateBackgroundPlaybackState(PlaybackState state) {
    if (!mounted) return;
    setState(() {
      _backgroundPlaying = state.playing;
      _audioPosition = state.updatePosition;
      _audioState = state.playing
          ? PlayerState.playing
          : state.processingState == AudioProcessingState.completed
          ? PlayerState.completed
          : PlayerState.paused;
    });
    _updateWaveAnimation(_audioState);
  }

  Future<void> _toggleBackgroundPlayback() async {
    if (_backgroundPlaybackActive) {
      if (!_isAudio) await _returnToVideoPlayback();
      return;
    }
    try {
      await _startBackgroundPlayback(showMessage: true, wasPlaying: _isPlaying);
    } catch (error, stackTrace) {
      debugPrint('Arka plan oynatma başlatılamadı: $error\n$stackTrace');
      if (mounted) _showMessage('Arka plan oynatma başlatılamadı.');
    }
  }

  Future<void> _returnToVideoPlayback() async {
    final handler = _androidBackgroundHandler;
    if (!_backgroundPlaybackActive || handler == null) return;
    final position = handler.currentPosition;
    final wasPlaying = handler.isPlaying;
    await _backgroundPlaybackSubscription?.cancel();
    await _backgroundMediaItemSubscription?.cancel();
    _backgroundPlaybackSubscription = null;
    _backgroundMediaItemSubscription = null;
    await handler.stop();
    _backgroundPlaybackActive = false;
    _backgroundPlaying = false;
    if (mounted) setState(() => _isLoading = true);
    try {
      await _initializeVideo(initialPosition: position, autoPlay: wasPlaying);
      if (mounted) setState(() => _isLoading = false);
    } catch (error, stackTrace) {
      debugPrint('Videoya dönülemedi: $error\n$stackTrace');
      if (!mounted) return;
      setState(() {
        _error = error;
        _isLoading = false;
      });
    }
  }

  @override
  void didChangeMetrics() {
    if (_isAudio || _isHandlingOrientation || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _isHandlingOrientation) return;
      final isLandscape =
          MediaQuery.orientationOf(context) == Orientation.landscape;
      final chewie = _chewieController;
      if (chewie == null || chewie.isFullScreen == isLandscape) return;
      _isHandlingOrientation = true;
      if (isLandscape) {
        chewie.enterFullScreen();
      } else {
        chewie.exitFullScreen();
      }
      _isHandlingOrientation = false;
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _waveAnimation.dispose();
    _audioStateSubscription?.cancel();
    _audioPositionSubscription?.cancel();
    _audioDurationSubscription?.cancel();
    _audioCompleteSubscription?.cancel();
    _backgroundPlaybackSubscription?.cancel();
    _backgroundMediaItemSubscription?.cancel();
    final audioPlayer = _audioPlayer;
    if (audioPlayer != null) unawaited(audioPlayer.dispose());
    _chewieController?.dispose();
    final videoController = _videoController;
    if (videoController != null) unawaited(videoController.dispose());
    unawaited(SystemChrome.setPreferredOrientations(DeviceOrientation.values));
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    super.dispose();
  }

  Future<void> _togglePlayback() async {
    if (_isPlaybackCommandPending) return;
    _isPlaybackCommandPending = true;
    try {
      if (_backgroundPlaybackActive) {
        final handler = _androidBackgroundHandler;
        if (handler == null) return;
        if (handler.isPlaying) {
          await handler.pause();
        } else {
          await handler.play();
        }
        return;
      }

      if (_isAudio) {
        final player = _audioPlayer;
        if (player == null) return;
        final wasCompleted = player.state == PlayerState.completed;
        await toggleMusicPlayback(player);
        if (wasCompleted && mounted) {
          setState(() => _audioPosition = Duration.zero);
        }
        return;
      }

      final controller = _videoController;
      if (controller == null) return;
      if (controller.value.isPlaying) {
        await controller.pause();
      } else {
        await controller.play();
      }
    } catch (error, stackTrace) {
      debugPrint('[VidSave Oynatıcı] Oynatma hatası: $error\n$stackTrace');
      if (mounted) {
        final player = _audioPlayer;
        if (_isAudio && player != null) {
          setState(() => _audioState = player.state);
          _updateWaveAnimation(player.state);
        }
        _showMessage('Oynatma işlemi başarısız oldu.');
      }
    } finally {
      _isPlaybackCommandPending = false;
    }
  }

  Future<void> _seekAudio(Duration position) async {
    final player = _audioPlayer;
    final backgroundHandler = _backgroundPlaybackActive
        ? _androidBackgroundHandler
        : null;
    if (player == null && backgroundHandler == null) return;
    _isSeeking = true;
    _pendingAudioSeekTarget = position;
    _lastAudioSeekTime = DateTime.now();

    setState(() {
      _audioPosition = position;
      _dragValue = position.inMilliseconds.toDouble();
    });

    try {
      if (backgroundHandler != null) {
        await backgroundHandler.seek(position);
      } else {
        await player!.seek(position);
      }
    } catch (e) {
      debugPrint('PremiumPlayer seekAudio error: $e');
    } finally {
      if (mounted) {
        setState(() {
          _isDragging = false;
          _isSeeking = false;
        });
      } else {
        _isDragging = false;
        _isSeeking = false;
      }
    }
  }

  Future<void> _seekAudioBy(int seconds) async {
    final effectiveDuration = _audioDuration > Duration.zero
        ? _audioDuration
        : const Duration(hours: 1);
    final target = _audioPosition + Duration(seconds: seconds);
    final boundedTarget = target < Duration.zero
        ? Duration.zero
        : target > effectiveDuration
        ? effectiveDuration
        : target;
    await _seekAudio(boundedTarget);
  }

  Future<void> _showQualityPicker() async {
    final selected = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: _surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white24,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              const Text(
                'Oynatma kalitesi',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Bu dosya cihazınızdaki yerel bir kopyadır. Kalite seçenekleri '
                'arayüz önizlemesidir; kaynak dosyanın çözünürlüğünü değiştirmez.',
                style: TextStyle(color: Colors.white60, height: 1.4),
              ),
              const SizedBox(height: 14),
              for (final quality in _qualities)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    quality == _selectedQuality
                        ? Icons.radio_button_checked
                        : Icons.radio_button_off,
                    color: quality == _selectedQuality
                        ? _accent
                        : Colors.white54,
                  ),
                  title: Text(
                    quality,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  onTap: () => Navigator.pop(context, quality),
                ),
            ],
          ),
        ),
      ),
    );
    if (selected != null && mounted) {
      setState(() => _selectedQuality = selected);
    }
  }

  Future<void> _showRenameDialog() async {
    if (_file == null) return;
    final currentName = _file!.uri.pathSegments.last;
    final extensionIndex = currentName.lastIndexOf('.');
    final extension = extensionIndex > 0
        ? currentName.substring(extensionIndex)
        : '';
    final initialName = extension.isEmpty
        ? currentName
        : currentName.substring(0, extensionIndex);
    final newName = await showDialog<String>(
      context: context,
      builder: (_) =>
          _RenameFileDialog(initialName: initialName, extension: extension),
    );
    if (newName == null || !mounted) return;
    await _renameFile(newName, extension);
  }

  Future<void> _renameFile(String enteredName, String extension) async {
    if (_file == null) return;
    final baseName = enteredName.trim();
    if (baseName.isEmpty ||
        baseName == '.' ||
        baseName == '..' ||
        baseName.contains('/') ||
        baseName.contains(r'\')) {
      _showMessage('Geçerli bir dosya adı girin.');
      return;
    }

    final fullName =
        extension.isEmpty ||
            baseName.toLowerCase().endsWith(extension.toLowerCase())
        ? baseName
        : '$baseName$extension';
    final target = File(
      '${_file!.parent.path}${Platform.pathSeparator}$fullName',
    );
    if (fullName == _file!.uri.pathSegments.last) return;
    if (target.existsSync()) {
      _showMessage('Bu adla bir dosya zaten var.');
      return;
    }

    setState(() => _isRenaming = true);
    try {
      await _releasePlayback();
      final renamedFile = _file!.renameSync(target.path);
      if (!mounted) return;
      setState(() {
        _file = renamedFile;
        _title = fullName;
        _error = null;
        _isLoading = true;
      });
      await _initialize();
    } on FileSystemException catch (error) {
      if (mounted) {
        setState(() {
          _error = null;
          _isLoading = true;
        });
        await _initialize();
        _showMessage('Dosya yeniden adlandırılamadı: ${error.message}');
      }
    } finally {
      if (mounted) setState(() => _isRenaming = false);
    }
  }

  Future<void> _releasePlayback() async {
    if (_backgroundPlaybackActive) {
      await _androidBackgroundHandler?.stop();
      _backgroundPlaybackActive = false;
      _backgroundPlaying = false;
    }
    await _backgroundPlaybackSubscription?.cancel();
    await _backgroundMediaItemSubscription?.cancel();
    _backgroundPlaybackSubscription = null;
    _backgroundMediaItemSubscription = null;
    await _releaseLocalPlayback();
  }

  Future<void> _releaseLocalPlayback() async {
    await _audioStateSubscription?.cancel();
    await _audioPositionSubscription?.cancel();
    await _audioDurationSubscription?.cancel();
    await _audioCompleteSubscription?.cancel();
    _audioStateSubscription = null;
    _audioPositionSubscription = null;
    _audioDurationSubscription = null;
    _audioCompleteSubscription = null;

    final audioPlayer = _audioPlayer;
    _audioPlayer = null;
    if (audioPlayer != null) await audioPlayer.dispose();

    final chewie = _chewieController;
    _chewieController = null;
    chewie?.dispose();
    final videoController = _videoController;
    _videoController = null;
    if (videoController != null) await videoController.dispose();
  }

  Future<void> _shareFile() async {
    if (_file == null || !await _file!.exists()) {
      if (_videoUrl != null) {
        await SharePlus.instance.share(
          ShareParams(text: _videoUrl!, title: _title, subject: _title),
        );
        return;
      }
      _showMessage('Paylaşılacak dosya bulunamadı.');
      return;
    }
    try {
      await SharePlus.instance.share(
        ShareParams(files: [XFile(_file!.path)], title: _title, subject: _title),
      );
    } catch (error) {
      debugPrint('[VidSave Oynatıcı] Dosya paylaşımı başarısız: $error');
      if (mounted) _showMessage('Dosya paylaşılırken bir hata oluştu.');
    }
  }

  Future<void> _toggleFullScreen() async {
    if (_isAudio) {
      final isLandscape =
          MediaQuery.orientationOf(context) == Orientation.landscape;
      await SystemChrome.setPreferredOrientations(
        isLandscape
            ? const [DeviceOrientation.portraitUp]
            : const [
                DeviceOrientation.landscapeLeft,
                DeviceOrientation.landscapeRight,
              ],
      );
      return;
    }

    final chewie = _chewieController;
    if (chewie == null) return;
    if (chewie.isFullScreen) {
      chewie.exitFullScreen();
    } else {
      chewie.enterFullScreen();
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
          backgroundColor: _surface,
        ),
      );
  }

  String _formatDuration(Duration duration) {
    final minutes = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
    if (duration.inHours > 0) {
      return '${duration.inHours}:$minutes:$seconds';
    }
    return '$minutes:$seconds';
  }

  @override
  Widget build(BuildContext context) {
    final isLandscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    return Scaffold(
      backgroundColor: _background,
      appBar: isLandscape
          ? null
          : AppBar(
              backgroundColor: _background,
              foregroundColor: Colors.white,
              title: Text(
                _title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              actions: [
                if (_file != null)
                  IconButton(
                    key: const Key('premium_player_rename'),
                    tooltip: 'Yeniden adlandır',
                    onPressed: _isRenaming ? null : _showRenameDialog,
                    icon: const Icon(Icons.edit_rounded),
                  ),
              ],
            ),
      body: SafeArea(
        top: !isLandscape,
        child: _isLoading
            ? const Center(child: CircularProgressIndicator(color: _accent))
            : _error != null
            ? _buildError()
            : _isAudio || _backgroundPlaybackActive
            ? _buildAudioPlayer()
            : _buildVideoPlayer(),
      ),
    );
  }

  Widget _buildError() => Center(
    child: Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.error_outline_rounded, color: _accent, size: 48),
          const SizedBox(height: 16),
          const Text(
            'Medya açılamadı',
            style: TextStyle(
              color: Colors.white,
              fontSize: 18,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '$_error',
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white60),
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: _shareFile,
            icon: const Icon(Icons.share_rounded),
            label: const Text('Paylaş dosya'),
          ),
        ],
      ),
    ),
  );

  Widget _buildVideoPlayer() {
    final chewie = _chewieController;
    final controller = _videoController;
    if (chewie == null || controller == null) {
      return const Center(child: CircularProgressIndicator(color: _accent));
    }
    return Column(
      children: [
        Expanded(
          child: Center(
            child: AspectRatio(
              aspectRatio: controller.value.aspectRatio,
              child: Chewie(controller: chewie),
            ),
          ),
        ),
        if (MediaQuery.orientationOf(context) != Orientation.landscape)
          _buildActionBar(),
      ],
    );
  }

  Widget _buildAudioPlayer() {
    final effectiveDuration = _audioDuration > Duration.zero
        ? _audioDuration
        : (_audioPosition > Duration.zero
            ? _audioPosition + const Duration(minutes: 1)
            : const Duration(minutes: 3));
    final maxMilliseconds = math.max(1000, effectiveDuration.inMilliseconds);
    final position = _isDragging
        ? _dragValue.clamp(0.0, maxMilliseconds.toDouble())
        : _audioPosition.inMilliseconds
            .clamp(0, maxMilliseconds)
            .toDouble();
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
      child: Column(
        children: [
          Expanded(
            child: Center(
              child: AspectRatio(
                aspectRatio: 1,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    AnimatedBuilder(
                      animation: _waveAnimation,
                      builder: (context, child) => CustomPaint(
                        painter: _WaveformPainter(_waveAnimation.value),
                        child: const SizedBox.expand(),
                      ),
                    ),
                    Container(
                      width: 190,
                      height: 190,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: _surface,
                        border: Border.all(color: Colors.white12),
                        boxShadow: [
                          BoxShadow(
                            color: _accent.withValues(alpha: 0.18),
                            blurRadius: 48,
                            spreadRadius: 8,
                          ),
                        ],
                      ),
                      child: const Icon(
                        Icons.music_note_rounded,
                        size: 84,
                        color: _accent,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Text(
            _title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 21,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 18),
          Slider(
            value: position,
            max: maxMilliseconds.toDouble(),
            activeColor: _accent,
            inactiveColor: Colors.white24,
            onChangeStart: (value) => setState(() {
              _isDragging = true;
              _dragValue = value;
            }),
            onChanged: (value) => setState(() {
              _isDragging = true;
              _dragValue = value;
            }),
            onChangeEnd: (value) =>
                _seekAudio(Duration(milliseconds: value.round())),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                Text(
                  _formatDuration(
                    _isDragging
                        ? Duration(milliseconds: _dragValue.round())
                        : _audioPosition,
                  ),
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                ),
                const Spacer(),
                Text(
                  _formatDuration(_audioDuration),
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                key: const Key('premium_player_seek_backward'),
                tooltip: '10 saniye geri',
                onPressed: () => _seekAudioBy(-10),
                icon: const Icon(Icons.replay_10_rounded),
                color: Colors.white,
                iconSize: 32,
              ),
              const SizedBox(width: 20),
              IconButton.filled(
                key: const Key('premium_player_play_pause'),
                onPressed: _togglePlayback,
                style: IconButton.styleFrom(
                  backgroundColor: _accent,
                  foregroundColor: Colors.white,
                  fixedSize: const Size(68, 68),
                ),
                iconSize: 34,
                icon: Icon(
                  _isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                ),
              ),
              const SizedBox(width: 20),
              IconButton(
                key: const Key('premium_player_seek_forward'),
                tooltip: '10 saniye ileri',
                onPressed: () => _seekAudioBy(10),
                icon: const Icon(Icons.forward_10_rounded),
                color: Colors.white,
                iconSize: 32,
              ),
            ],
          ),
          const SizedBox(height: 20),
          _buildActionBar(),
        ],
      ),
    );
  }

  Widget _buildActionBar() => Row(
    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
    children: [
      if (Platform.isAndroid && _file != null)
        _PlayerAction(
          key: const Key('premium_player_background_audio'),
          icon: _backgroundPlaybackActive && !_isAudio
              ? Icons.ondemand_video_rounded
              : Icons.headphones_rounded,
          label: _backgroundPlaybackActive && !_isAudio
              ? 'Videoya dön'
              : _backgroundPlaybackActive
              ? 'Arka Plan Aktif'
              : 'Arka Planda Dinle',
          onPressed: _backgroundPlaybackActive && _isAudio
              ? null
              : _toggleBackgroundPlayback,
        ),
      _PlayerAction(
        key: const Key('premium_player_quality'),
        icon: Icons.settings_rounded,
        label: _selectedQuality ?? 'Kalite',
        onPressed: _showQualityPicker,
      ),
      _PlayerAction(
        key: const Key('premium_player_share'),
        icon: Icons.share_rounded,
        label: 'Paylaş',
        onPressed: _shareFile,
      ),
      _PlayerAction(
        key: const Key('premium_player_fullscreen'),
        icon: Icons.fullscreen_rounded,
        label: 'Tam ekran',
        onPressed: _toggleFullScreen,
      ),
    ],
  );
}

class _PlayerAction extends StatelessWidget {
  const _PlayerAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: onPressed,
    style: TextButton.styleFrom(foregroundColor: Colors.white70),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 23),
        const SizedBox(height: 5),
        Text(label, style: const TextStyle(fontSize: 11)),
      ],
    ),
  );
}

class _RenameFileDialog extends StatefulWidget {
  const _RenameFileDialog({required this.initialName, required this.extension});

  final String initialName;
  final String extension;

  @override
  State<_RenameFileDialog> createState() => _RenameFileDialogState();
}

class _RenameFileDialogState extends State<_RenameFileDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialName);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    backgroundColor: const Color(0xFF1B232C),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    title: const Text(
      'Dosya adını düzenle',
      style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
    ),
    content: TextField(
      controller: _controller,
      autofocus: true,
      style: const TextStyle(color: Colors.white),
      decoration: InputDecoration(
        suffixText: widget.extension,
        suffixStyle: const TextStyle(color: Colors.white54),
        hintText: 'Dosya adı',
        hintStyle: const TextStyle(color: Colors.white38),
        enabledBorder: const UnderlineInputBorder(
          borderSide: BorderSide(color: Colors.white24),
        ),
        focusedBorder: const UnderlineInputBorder(
          borderSide: BorderSide(color: Color(0xFFFF5436)),
        ),
      ),
      onSubmitted: (value) => Navigator.pop(context, value),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('İPTAL', style: TextStyle(color: Colors.white70)),
      ),
      FilledButton(
        style: FilledButton.styleFrom(backgroundColor: const Color(0xFFFF5436)),
        onPressed: () => Navigator.pop(context, _controller.text),
        child: const Text('KAYDET'),
      ),
    ],
  );
}

class _WaveformPainter extends CustomPainter {
  const _WaveformPainter(this.progress);

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final paint = Paint()
      ..color = const Color(0xFFFF5436).withValues(alpha: 0.42)
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    final count = 48;
    final radius = size.shortestSide * 0.34;
    for (var index = 0; index < count; index++) {
      final angle = 2 * math.pi * index / count;
      final wave = (math.sin(index * 0.75 + progress * 2 * math.pi) + 1) / 2;
      final inner = radius + wave * 4;
      final outer = inner + 8 + wave * 20;
      canvas.drawLine(
        Offset(
          center.dx + math.cos(angle) * inner,
          center.dy + math.sin(angle) * inner,
        ),
        Offset(
          center.dx + math.cos(angle) * outer,
          center.dy + math.sin(angle) * outer,
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _WaveformPainter oldDelegate) =>
      oldDelegate.progress != progress;
}
