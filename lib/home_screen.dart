import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'admob_banner_widget.dart';
import 'admob_service.dart';
import 'media_downloader.dart';
import 'download_exception_handler.dart';
import 'downloads_screen.dart';
import 'services/api_service.dart';
import 'services/micro_toast.dart';
import 'services/unified_download_engine.dart';
import 'widgets/pro_server_reward_card.dart';
import 'app_localizations.dart';
import 'l10n/l10n_extension.dart';
import 'youtube_restriction.dart' as youtube_restriction;
import 'browser_input.dart';

/// Standart HomeScreen arayüzü
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        title: const VidSaveBrandTitle(),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const QuickDownloadWindow(),
              if (AdmobService.enableAds) ...[
                const SizedBox(height: 16),
                const ProServerRewardCard(),
              ],
            ],
          ),
        ),
      ),
      bottomNavigationBar: AdmobService.enableAds
          ? const SafeArea(
              top: false,
              bottom: false,
              child: AdBannerWidget(respectBottomSafeArea: true),
            )
          : null,
    );
  }
}

/// Verilen metnin YouTube platformuna ait olup olmadığını tespit eder.
bool isYouTubeUrl(String text) {
  return youtube_restriction.isYouTubeUrl(text);
}

/// Google Play Store Hizmet Şartları ve Telif Hakları Politikalarına %100 uyum
/// sağlayan, koyu temalı (Color(0xff1e1e1e)) yasal uyarı dialogu.
Future<void> showYouTubeRestrictionDialog(BuildContext context) {
  return youtube_restriction.showYouTubeRestrictionDialog(context);
}

/// YouTube yasal kontrol kalkanı: Metin YouTube bağlantısı içeriyorsa
/// indirmeyi sunucuya gitmeden havada keser ve yasal AlertDialog fırlatır.
/// YouTube linki tespit edilirse `true` döner; aksi halde `false` döner.
bool checkAndShowYouTubeRestriction(BuildContext context, String text) {
  return youtube_restriction.checkAndShowYouTubeRestriction(context, text);
}

/// VidSave Otomatik Algılama - Sunucu Tabanlı Hızlı İndirme Penceresi
class QuickDownloadWindow extends StatefulWidget {
  const QuickDownloadWindow({
    super.key,
    this.initialUrl,
    this.autoDismissOnStart = false,
    this.onDownloadStarted,
    this.onDownloadCompleted,
    this.onPreviewResolved,
    this.onSearch,
  });

  final String? initialUrl;
  final bool autoDismissOnStart;
  final VoidCallback? onDownloadStarted;
  final void Function(File file, String type)? onDownloadCompleted;
  final void Function(String? title, String? thumbnail, int? duration)?
  onPreviewResolved;
  final ValueChanged<String>? onSearch;

  @override
  State<QuickDownloadWindow> createState() => _QuickDownloadWindowState();
}

class _QuickDownloadWindowState extends State<QuickDownloadWindow> {
  late final TextEditingController _controller;
  final FocusNode _focusNode = FocusNode();

  // 1. Dinamik Değişken Tesisatı: Sunucudan dönecek verileri tutar
  String? _videoTitle;
  String? _videoThumbnail;
  int? _videoDuration;

  bool _isAnalyzing = false;
  bool _isDownloading = false;
  double _downloadProgress = 0.0;
  String _downloadSpeed = '0 KB/s';
  String _statusMessage = '';
  String? _errorMessage;
  String? _activeTitle;

  int _receivedBytes = 0;
  int? _totalBytes;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialUrl ?? '');
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isNotEmpty) {
      setState(() {
        _controller.text = text;
        _errorMessage = null;
      });
    }
  }

  String _formatDuration(int seconds) {
    final d = Duration(seconds: seconds);
    final hours = d.inHours;
    final minutes = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final remainingSeconds = d.inSeconds
        .remainder(60)
        .toString()
        .padLeft(2, '0');
    if (hours > 0) {
      return '$hours:$minutes:$remainingSeconds';
    }
    return '$minutes:$remainingSeconds';
  }

  Future<void> _handleDownloadPressed(String type) async {
    final rawUrl = _controller.text.trim();
    if (rawUrl.isEmpty) {
      setState(() {
        _errorMessage = context.tr('quick_download_empty_url');
      });
      return;
    }

    if (!isHttpUrl(rawUrl)) {
      if (startsWithHttpScheme(rawUrl) || widget.onSearch == null) {
        setState(() {
          _errorMessage = context.tr('quick_download_empty_url');
        });
      } else {
        _focusNode.unfocus();
        setState(() => _errorMessage = null);
        widget.onSearch!(rawUrl);
      }
      return;
    }

    // Google Play Store Hizmet Şartları ve Telif Hakları Yasal Kalkanı
    if (checkAndShowYouTubeRestriction(context, rawUrl)) {
      return;
    }

    setState(() {
      _errorMessage = null;
    });

    _focusNode.unfocus();

    try {
      if (!mounted) return;
      await _executeServerDownload(rawUrl, type);
    } catch (e) {
      debugPrint('QuickDownloadWindow execution error: $e');
      if (!mounted) return;
      final friendlyMsg = DownloadExceptionHandler.getFriendlyMessage(e, context);
      setState(() {
        _isAnalyzing = false;
        _isDownloading = false;
        _errorMessage = friendlyMsg;
      });
      DownloadExceptionHandler.showErrorSnackBar(context, e);
    }
  }

  Future<void> _executeServerDownload(String rawUrl, String type) async {
    final l10n = AppLocalizations.of(context);
    setState(() {
      _isAnalyzing = true;
      _isDownloading = false;
      _downloadProgress = 0.0;
      _downloadSpeed = '0 KB/s';
      _statusMessage = l10n.text('quick_download_fetching_info');
      _errorMessage = null;
      _receivedBytes = 0;
      _totalBytes = null;
    });

    // 2. API Veri Eşitlemesi: Sunucumuzdan /api/analyze ile title, thumbnail ve duration verilerini çek ve eşitle
    final normalizedType =
        (type.toLowerCase() == 'mp3' || type.toLowerCase() == 'audio')
        ? 'mp3'
        : 'video';
    try {
      final analyzeResult = await ApiService.instance.analyze(
        url: rawUrl,
        type: normalizedType,
      );

      if (mounted) {
        setState(() {
          _videoTitle = analyzeResult.title.isNotEmpty
              ? analyzeResult.title
              : null;
          _videoThumbnail =
              (analyzeResult.thumbnail != null &&
                  analyzeResult.thumbnail!.isNotEmpty)
              ? analyzeResult.thumbnail
              : null;
          _videoDuration = analyzeResult.duration;
          _activeTitle = _videoTitle;
        });
        widget.onPreviewResolved?.call(
          _videoTitle,
          _videoThumbnail,
          _videoDuration,
        );
      }
    } catch (analyzeErr) {
      debugPrint('QuickDownloadWindow analiz ön denemesi: $analyzeErr');
    }

    if (!mounted) return;

    // Diyalogları Otomatik Kapat (Auto-Dismiss UI):
    // İndirme tetiklendiği anda açık modal/pop-up diyalogunu derhal kapat
    if (widget.autoDismissOnStart && Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
    widget.onDownloadStarted?.call();

    _controller.clear();
    _videoTitle = null;
    _videoThumbnail = null;
    _videoDuration = null;
    _activeTitle = null;

    setState(() {
      _isAnalyzing = false;
      _isDownloading = true;
      _statusMessage = (normalizedType == 'mp3')
          ? l10n.text('quick_download_downloading_audio')
          : l10n.text('quick_download_downloading_video');
    });

    // Profesyonel Mikro Bildirim (Micro Toast): İndirme başlangıcını 2 saniyelik minimal toast ile bildir
    showMicroToast(
      context,
      message: (normalizedType == 'mp3')
          ? l10n.text('quick_download_downloading_audio')
          : l10n.text('quick_download_downloading_video'),
      isLoading: true,
    );

    String? galleryExportError;
    try {
      final downloadedFile = await UnifiedDownloadEngine.instance.download(
        rawUrl: rawUrl,
        type: type,
        preferredTitle: _videoTitle,
        onGalleryExportError: (err) {
          galleryExportError = err;
        },
        onProgress: (received, total, progress, speed, status) {
          if (!mounted) return;
          setState(() {
            _receivedBytes = received;
            _totalBytes = total;
            _downloadProgress = progress != null
                ? (progress * 100).clamp(0.0, 100.0)
                : 0.0;
            _downloadSpeed = speed;
            _statusMessage = status;
          });
        },
      );

      final targetFileName = downloadedFile.path
          .split(Platform.pathSeparator)
          .last;
      widget.onDownloadCompleted?.call(downloadedFile, type);

      if (!mounted) return;

      if (galleryExportError != null) {
        showMicroToast(
          context,
          message: 'İndirildi ancak galeriye aktarılamadı: $galleryExportError',
          icon: Icons.warning_amber_rounded,
          duration: const Duration(seconds: 4),
          action: SnackBarAction(
            label: 'İNDİRİLENLER',
            textColor: Colors.white,
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => const DownloadsScreen(),
                ),
              );
            },
          ),
        );
      } else {
        showMicroToast(
          context,
          message: '${context.tr('quick_download_success')}$targetFileName',
          isSuccess: true,
          action: SnackBarAction(
            label: 'GÖRÜNTÜLE',
            textColor: Colors.white,
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => const DownloadsScreen(),
                ),
              );
            },
          ),
        );
      }

      // Panel durumunu temizle
      setState(() {
        _isDownloading = false;
        _isAnalyzing = false;
        _downloadProgress = 0.0;
        _downloadSpeed = '0 KB/s';
        _statusMessage = '';
        _controller.clear();
      });
    } catch (e) {
      debugPrint('QuickDownloadWindow download error: $e');

      if (!mounted) return;

      final friendlyMsg = DownloadExceptionHandler.getFriendlyMessage(e, context);

      setState(() {
        _isAnalyzing = false;
        _isDownloading = false;
        _errorMessage = friendlyMsg;
      });

      DownloadExceptionHandler.showErrorSnackBar(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Container(
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1E2630) : Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.12),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
        border: Border.all(
          color: isDark ? Colors.white12 : const Color(0xFFE2E8F0),
          width: 1,
        ),
      ),
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Başlık
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFFFF5436).withValues(alpha: 0.15),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.bolt_rounded,
                  color: Color(0xFFFF5436),
                  size: 22,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  context.tr('quick_download_title'),
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.2,
                    color: isDark ? Colors.white : const Color(0xFF172B3A),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),

          // URL Giriş Alanı
          TextField(
            controller: _controller,
            focusNode: _focusNode,
            enabled: !_isAnalyzing && !_isDownloading,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _handleDownloadPressed('video'),
            style: TextStyle(
              fontSize: 14,
              color: isDark ? Colors.white : const Color(0xFF172B3A),
            ),
            decoration: InputDecoration(
              hintText: context.tr('quick_download_hint'),
              hintStyle: TextStyle(
                fontSize: 13.5,
                color: isDark ? Colors.white38 : const Color(0xFF9AA8B4),
              ),
              prefixIcon: const Icon(
                Icons.link_rounded,
                color: Color(0xFFFF5436),
                size: 20,
              ),
              suffixIcon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_controller.text.isNotEmpty &&
                      !_isAnalyzing &&
                      !_isDownloading)
                    IconButton(
                      icon: const Icon(Icons.clear_rounded, size: 18),
                      onPressed: () {
                        setState(() {
                          _controller.clear();
                          _errorMessage = null;
                        });
                      },
                    ),
                  if (!_isAnalyzing && !_isDownloading)
                    IconButton(
                      icon: const Icon(Icons.content_paste_rounded, size: 18),
                      tooltip: context.tr('btn_paste'),
                      onPressed: _pasteFromClipboard,
                    ),
                ],
              ),
              filled: true,
              fillColor: isDark
                  ? const Color(0xFF141A22)
                  : const Color(0xFFF8FAFC),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 12,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide(
                  color: isDark ? Colors.white12 : const Color(0xFFCBD5E1),
                ),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide(
                  color: isDark ? Colors.white12 : const Color(0xFFE2E8F0),
                ),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: const BorderSide(
                  color: Color(0xFFFF5436),
                  width: 1.8,
                ),
              ),
            ),
          ),

          // Hata Mesajı
          if (_errorMessage != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.redAccent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                _errorMessage!,
                style: const TextStyle(
                  color: Colors.redAccent,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],

          // 3. Şık Önizleme Kartı Tasarımı (Media Preview Card)
          if (_videoThumbnail != null) ...[
            const SizedBox(height: 14),
            Container(
              decoration: BoxDecoration(
                color: Colors.grey[900],
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: const Color(0xFFFF5436).withValues(alpha: 0.35),
                  width: 1.2,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.35),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Kapak Resmi ve Üzerindeki Video Süresi Rozeti
                    Stack(
                      children: [
                        AspectRatio(
                          aspectRatio: 16 / 9,
                          child: Image.network(
                            _videoThumbnail!,
                            fit: BoxFit.cover,
                            errorBuilder: (context, error, stackTrace) =>
                                Container(
                                  color: Colors.black54,
                                  child: const Center(
                                    child: Icon(
                                      Icons.movie_rounded,
                                      color: Colors.white38,
                                      size: 42,
                                    ),
                                  ),
                                ),
                            loadingBuilder: (context, child, loadingProgress) {
                              if (loadingProgress == null) return child;
                              return Container(
                                color: Colors.black45,
                                child: const Center(
                                  child: SizedBox(
                                    width: 24,
                                    height: 24,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      valueColor: AlwaysStoppedAnimation<Color>(
                                        Color(0xFFFF5436),
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                        // Sağ altta şık video süresi rozeti
                        if (_videoDuration != null && _videoDuration! > 0)
                          Positioned(
                            bottom: 8,
                            right: 8,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.8),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: Colors.white24,
                                  width: 0.8,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.timer_outlined,
                                    color: Colors.white70,
                                    size: 11,
                                  ),
                                  const SizedBox(width: 3),
                                  Text(
                                    _formatDuration(_videoDuration!),
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: 0.3,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                    // Başlık ve Turuncu İlerleme Çubuğu Bölümü
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_videoTitle != null &&
                              _videoTitle!.isNotEmpty) ...[
                            Text(
                              _videoTitle!,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                height: 1.25,
                              ),
                            ),
                            const SizedBox(height: 8),
                          ],
                          // Hemen altında parlayan turuncu ilerleme çubuğu
                          ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: LinearProgressIndicator(
                              value: _downloadProgress > 0
                                  ? (_downloadProgress / 100).clamp(0.0, 1.0)
                                  : (_isDownloading ? null : 0.0),
                              minHeight: 6,
                              backgroundColor: Colors.white12,
                              valueColor: const AlwaysStoppedAnimation<Color>(
                                Color(0xFFFF5436),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],

          const SizedBox(height: 16),

          // İndirme Sırasında Butonlar Gizlenir, Şık ve Parlayan Turuncu LinearProgressIndicator Odaklanır
          if (_isDownloading) ...[
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: isDark
                    ? const Color(0xFF141A22)
                    : const Color(0xFFF1F5F9),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: const Color(0xFFFF5436).withValues(alpha: 0.25),
                  width: 1.2,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_activeTitle != null) ...[
                    Text(
                      _activeTitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: isDark ? Colors.white : const Color(0xFF1E293B),
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],

                  // Şık, Parlayan Turuncu LinearProgressIndicator (Glow Shadow)
                  Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFFFF5436)
                              .withValues(alpha: 0.45),
                          blurRadius: 10,
                          spreadRadius: 1,
                          offset: const Offset(0, 1),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: LinearProgressIndicator(
                        value: _downloadProgress > 0
                            ? _downloadProgress / 100
                            : null,
                        minHeight: 10,
                        backgroundColor: isDark
                            ? Colors.white12
                            : const Color(0xFFE2E8F0),
                        valueColor: const AlwaysStoppedAnimation<Color>(
                          Color(0xFFFF5436),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Canlı İlerleme ve İndirme Hızı
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        _downloadProgress > 0
                            ? '%${_downloadProgress.toStringAsFixed(0)} İndiriliyor…'
                            : (_statusMessage.isNotEmpty
                                  ? _statusMessage
                                  : 'İndiriliyor…'),
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFFFF5436),
                        ),
                      ),
                      Text(
                        '${context.tr('quick_download_speed')}$_downloadSpeed',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: isDark
                              ? Colors.white70
                              : const Color(0xFF475569),
                        ),
                      ),
                    ],
                  ),

                  if (_totalBytes != null && _totalBytes! > 0) ...[
                    const SizedBox(height: 4),
                    Text(
                      '${formatBytes(_receivedBytes)} / ${formatBytes(_totalBytes!)}',
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        fontSize: 11,
                        color: isDark
                            ? Colors.white38
                            : const Color(0xFF94A3B8),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ]
          // Normal Butonlar (Video İndir & MP3 İndir)
          else ...[
            Row(
              children: [
                // Video İndir Butonu
                Expanded(
                  child: SizedBox(
                    height: 46,
                    child: ElevatedButton.icon(
                      key: const Key('download_search_button'),
                      onPressed: () => _handleDownloadPressed('video'),
                      icon: const Icon(Icons.videocam_rounded, size: 20),
                      label: Text(
                        context.tr('download_video_btn'),
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.3,
                        ),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFFF5436),
                        foregroundColor: Colors.white,
                        elevation: 2,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),

                // MP3 İndir Butonu
                Expanded(
                  child: SizedBox(
                    height: 46,
                    child: ElevatedButton.icon(
                      onPressed: () => _handleDownloadPressed('mp3'),
                      icon: const Icon(Icons.music_note_rounded, size: 20),
                      label: Text(
                        context.tr('download_audio_btn'),
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.3,
                        ),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF20B8C5),
                        foregroundColor: Colors.white,
                        elevation: 2,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// Herhangi bir ekrandan hızlı indirme modal penceresini açar.
Future<void> showQuickDownloadDialog(
  BuildContext context, {
  String? initialUrl,
  bool autoDismissOnStart = true,
  VoidCallback? onDownloadStarted,
  void Function(File file, String type)? onDownloadCompleted,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) => Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      child: QuickDownloadWindow(
        initialUrl: initialUrl,
        autoDismissOnStart: autoDismissOnStart,
        onDownloadStarted: () {
          if (autoDismissOnStart && Navigator.of(ctx).canPop()) {
            Navigator.of(ctx).pop();
          }
          onDownloadStarted?.call();
        },
        onDownloadCompleted: (file, type) {
          if (Navigator.of(ctx).canPop()) {
            Navigator.of(ctx).pop();
          }
          onDownloadCompleted?.call(file, type);
        },
      ),
    ),
  );
}

/// VidSave sol üst köşe logo ve çekici marka tipografisi başlığı
class VidSaveBrandTitle extends StatelessWidget {
  const VidSaveBrandTitle({super.key});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFF087E8B).withValues(alpha: 0.28),
                blurRadius: 8,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Image.asset(
              'assets/app_icon.png',
              height: 36,
              width: 36,
              fit: BoxFit.cover,
              filterQuality: FilterQuality.high,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(
              'Vid',
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w900,
                letterSpacing: -0.5,
                color: isDark ? Colors.white : const Color(0xFF172B3A),
              ),
            ),
            ShaderMask(
              shaderCallback: (bounds) => const LinearGradient(
                colors: [Color(0xFF087E8B), Color(0xFF20B8C5)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ).createShader(bounds),
              child: const Text(
                'Save',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w900,
                  letterSpacing: -0.5,
                  color: Colors.white,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
