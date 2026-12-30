import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../admob_service.dart';
import '../backend_media_resolver.dart';
import '../backend_settings.dart';
import '../client_media_resolver.dart';
import '../clipboard_auto_download_service.dart';
import '../download_item_model.dart';
import '../download_notification_service.dart';
import '../ffmpeg_service.dart';
import '../media_downloader.dart';
import '../storage_service.dart';
import 'api_service.dart';
import 'download_manager.dart';
import '../youtube_restriction.dart';
import 'download_request_deduplicator.dart';
import 'pro_server_reward_service.dart';
import 'review_service.dart';

/// VidSave Evrensel Birleşik İndirme Motoru (Unified Download Engine)
///
/// 'HIZLI İNDİRME PANELİ'nin sıfır hata ile çalışan altyapısını
/// (Render Pro API + Dio Direct Download + Fallback Engine)
/// tüm platformlara (FB, IG, TT, VM, X, DM, Pinterest, MP3, Toplu İndirme)
/// ortak bir servis olarak sunar.
class UnifiedDownloadEngine {
  UnifiedDownloadEngine._();
  static final UnifiedDownloadEngine instance = UnifiedDownloadEngine._();
  final BackendMediaResolver _qualityResolver = BackendMediaResolver(
    settingsStore: SecureBackendSettingsStore(),
  );

  static const _audioExtensions = {
    'mp3',
    'm4a',
    'aac',
    'opus',
    'ogg',
    'wav',
    'flac',
    'weba',
    'webma',
  };

  String _instagramFileName({required bool isAudio}) =>
      'VidSave_IG_${DateTime.now().millisecondsSinceEpoch}.${isAudio ? 'mp3' : 'mp4'}';

  /// Verilen URL için önizleme veya kalite seçeneklerini çözer.
  ///
  /// Önce Render Pro ApiService üzerinden analiz dener.
  /// Başarısız olursa veya URL değilse yedek [fallbackResolver] veya [ClientMediaResolver]'a geçer.
  Future<MediaPreview> preview(
    String urlOrQuery,
    DownloadKind kind, {
    MediaResolver? fallbackResolver,
  }) async {
    ensureNotYouTubeUrl(urlOrQuery);
    final cleanUrl = evrenselTemizUrl(urlOrQuery);
    final isUrl =
        cleanUrl.startsWith('http://') || cleanUrl.startsWith('https://');
    final uri = Uri.tryParse(cleanUrl);
    final isInstagram = uri != null && isInstagramUrl(uri);

    final isCustomTestResolver =
        fallbackResolver != null &&
        fallbackResolver is! BackendMediaResolver &&
        fallbackResolver is! ClientMediaResolver;

    if (isUrl && !isCustomTestResolver) {
      try {
        final analyzeResult = await ApiService.instance.analyze(
          url: cleanUrl,
          type: kind == DownloadKind.audio ? 'mp3' : 'video',
        );

        final isAudio = kind == DownloadKind.audio;
        final qualities = isAudio
            ? const [
                VideoQuality(
                  height: 0,
                  label: 'MP3 Ses Dosyası (320 kbps - En Yüksek Kalite)',
                ),
                VideoQuality(
                  height: 192,
                  label: 'MP3 Standart Kalite (192 kbps)',
                ),
                VideoQuality(height: 128, label: 'MP3 Hızlı İndir (128 kbps)'),
              ]
            : const [
                VideoQuality(height: 1080, label: '1080p Full HD'),
                VideoQuality(height: 720, label: '720p HD'),
                VideoQuality(height: 480, label: '480p Standart'),
                VideoQuality(height: 360, label: '360p Hızlı İndir'),
              ];

        return MediaPreview(
          title: analyzeResult.title,
          duration: analyzeResult.duration != null
              ? Duration(seconds: analyzeResult.duration!)
              : null,
          qualities: qualities,
        );
      } catch (e) {
        if (isInstagram) rethrow;
        debugPrint(
          'UnifiedDownloadEngine: Sunucu önizlemesi yapılamadı ($e), yedek motora geçiliyor...',
        );
      }
    }

    final resolver = fallbackResolver ?? ClientMediaResolver();
    final effectiveUri = Uri.tryParse(cleanUrl) ?? Uri.parse(urlOrQuery);
    return resolver.preview(effectiveUri, kind);
  }

  /// Tüm indirme noktalarının kullandığı ortak, kararlı ve hatasız indirme fonksiyonu.
  ///
  /// 'HIZLI İNDİRME PANELİ'nin kanıtlanmış akışını çalıştırır:
  /// 1. [ApiService.instance.analyze] ile Render Pro sunucusunda linki çözer.
  /// 2. Doğrudan akış adresi geldiyse [ApiService.instance.downloadFile] (Dio) ile telefona indirir.
  /// 3. .m3u8 kaynaklarını önce backend'e yönlendirir; yerel indirme yalnızca
  ///    doğrudan medya akışları için kullanılır.
  /// 4. Telefonun üst bildirim çubuğunu, canlı hızı ve yüzdeyi eş zamanlı günceller.
  /// 5. Veritabanına ([StorageService]) ve Galeri/Medya deposuna otomatik kaydeder.
  Future<File> download({
    required String rawUrl,
    required String type, // 'video' veya 'mp3'
    String? preferredTitle,
    int? height,
    double? startTime,
    double? endTime,
    String? audioEffect,
    Map<String, String> downloadHeaders = const {},
    int? minimumDownloadBytes,
    String? invalidMediaMessage,
    bool deviceOnly = false,
    void Function(
      int received,
      int? total,
      double? progress,
      String speed,
      String status,
    )?
    onProgress,
    void Function(String status)? onStatus,
    MediaResolver? fallbackResolver,
    MediaResolver? qualityResolver,
    MediaDownloader? fallbackDownloader,
    bool showSystemNotifications = true,
    bool showDownloadInterstitial = true,
    bool usePriorityCredits = true,
    String? deduplicationKey,
    String? deduplicationToken,
    void Function(String errorMessage)? onGalleryExportError,
  }) async {
    final extractedUrl = ClipboardAutoDownloadService.extractUrl(rawUrl);
    final urlToDownload = (extractedUrl != null && extractedUrl.isNotEmpty)
        ? extractedUrl
        : rawUrl.trim();
    ensureNotYouTubeUrl(urlToDownload);
    final cleanUrl = evrenselTemizUrl(urlToDownload);
    final targetUrl = cleanUrl.isNotEmpty ? cleanUrl : urlToDownload;
    final isAudio =
        type.toLowerCase() == 'mp3' || type.toLowerCase() == 'audio';
    final isPhoto =
        type.toLowerCase() == 'photo' ||
        type.toLowerCase() == 'image' ||
        type.toLowerCase() == 'picture' ||
        type.toLowerCase() == 'foto';
    final normalizedType = isAudio ? 'mp3' : (isPhoto ? 'photo' : 'video');
    final targetUri = Uri.tryParse(targetUrl);
    final isSegmentedManifestUrl =
        targetUri != null &&
        (isHlsManifestUrl(targetUri) || isDashManifestUrl(targetUri));
    final requestLease = await DownloadRequestDeduplicator.instance.tryStart(
      targetUrl,
      normalizedType,
      nativeKey: deduplicationKey,
      queueToken: deduplicationToken,
    );
    if (requestLease == null) {
      throw const DuplicateDownloadRequestException();
    }

    final notifService = DownloadNotificationService.instance;
    final notificationId = notifService.allocateNotificationId();
    final defaultTitle =
        preferredTitle ??
        (isAudio
            ? 'MP3 İndirme'
            : (isPhoto ? 'Görsel İndirme' : 'Video İndirme'));
    int lastNotifPercent = -1;

    DateTime? lastProgressTime;
    int? lastReceivedBytes;
    String downloadSpeed = '0 KB/s';

    final taskId = DateTime.now().microsecondsSinceEpoch.toString();
    late final int? effectiveHeight;
    try {
      if (showDownloadInterstitial) {
        await AdmobService.instance.showDownloadInterstitial();
      }
      final hasPriorityCredit = height == null && usePriorityCredits &&
          await ProServerRewardService.instance.hasPriorityCredits();
      effectiveHeight = hasPriorityCredit ? 0 : height;
      DownloadManager.instance.startTask(
        id: taskId,
        title: defaultTitle,
        url: targetUrl,
        type: normalizedType,
      );
      onStatus?.call('İndiriliyor…');

      // -----------------------------------------------------------------------
      // 1. AŞAMA: HIZLI İNDİRME PANELİ SUNUCU ALTYAPISI (ApiService Render Pro)
      // -----------------------------------------------------------------------
      final isCustomTestResolver =
          fallbackResolver != null &&
          fallbackResolver is! BackendMediaResolver &&
          fallbackResolver is! ClientMediaResolver;
      final isInstagram = targetUri != null && isInstagramUrl(targetUri);
      final hasSelectedQuality =
          !isPhoto && effectiveHeight != null && effectiveHeight > 0;

      AnalyzeResult? analyzeResult;
      if (!deviceOnly &&
          !hasSelectedQuality &&
          !isCustomTestResolver &&
          (isInstagram ||
              isSegmentedManifestUrl ||
              targetUri == null ||
              !isDirectMediaUrl(targetUri))) {
        try {
          analyzeResult = await ApiService.instance.analyze(
            url: targetUrl,
            type: normalizedType,
          );
          if (normalizedType != 'mp3' && analyzeResult.isAudio) {
            throw const ApiException(
              'Sunucu video yerine ses dosyası döndürdü.',
            );
          }
          if (!isPhoto && analyzeResult.isImage) {
            throw const ApiException(
              'Sunucu medya akışı yerine bir görsel döndürdü.',
            );
          }
        } catch (serverErr) {
          if (isInstagram || isSegmentedManifestUrl) rethrow;
          analyzeResult = null;
          debugPrint(
            'UnifiedDownloadEngine: Sunucu analizi yapılamadı ($serverErr), cihaz içi lokal motora geçiliyor...',
          );
        }
      }

      final isSegmentedManifest =
          analyzeResult != null &&
          (analyzeResult.downloadUrl.toLowerCase().contains('.m3u8') ||
              analyzeResult.downloadUrl.toLowerCase().contains('.mpd'));

      // DURUM A: Sunucudan doğrudan oynatılabilir ve indirilebilir MP4/MP3 akış linki geldi
      if (analyzeResult != null && !isSegmentedManifest) {
        try {
          final activeTitle = analyzeResult.title.isNotEmpty
              ? analyzeResult.title
              : defaultTitle;

          if (showSystemNotifications) {
            unawaited(
              notifService.showProgress(
                id: notificationId,
                title: activeTitle,
                percent: null,
              ),
            );
          }

          final appDir = await getApplicationDocumentsDirectory();
          final rawFileName = analyzeResult.filename;
          final cleanFileName = rawFileName
              .replaceAll(RegExp(r'[\\/:*?"<>|\r\n\t]+'), '_')
              .trim();
          final safeName = cleanFileName.isNotEmpty
              ? cleanFileName
              : 'vidsave_media.${normalizedType == 'mp3' ? 'mp3' : (isPhoto ? 'jpg' : 'mp4')}';
          final downloadFileName = isInstagram && !isPhoto
              ? _instagramFileName(isAudio: isAudio)
              : safeName;

          var uniqueName = downloadFileName;
          var copyIndex = 1;
          while (File('${appDir.path}${Platform.pathSeparator}$uniqueName')
              .existsSync()) {
            final dot = downloadFileName.lastIndexOf('.');
            uniqueName = dot > 0
                ? '${downloadFileName.substring(0, dot)}_$copyIndex${downloadFileName.substring(dot)}'
                : '${downloadFileName}_$copyIndex';
            copyIndex++;
          }
          final savePath = '${appDir.path}${Platform.pathSeparator}$uniqueName';

          var finalFileName = uniqueName;
          var downloadedFile = await ApiService.instance.downloadFile(
            downloadUrl: analyzeResult.downloadUrl,
            savePath: savePath,
            headers: analyzeResult.headers,
            minimumBytes: minimumDownloadBytes,
            invalidResponseMessage: invalidMediaMessage,
            onProgress: (received, total) {
              final now = DateTime.now();
              if (lastProgressTime != null && lastReceivedBytes != null) {
                final diffMs = now.difference(lastProgressTime!).inMilliseconds;
                if (diffMs >= 500) {
                  final bytesDiff = received - lastReceivedBytes!;
                  final bytesPerSec = (bytesDiff * 1000) ~/ diffMs;
                  downloadSpeed = '${formatBytes(bytesPerSec)}/s';
                  lastProgressTime = now;
                  lastReceivedBytes = received;
                }
              } else {
                lastProgressTime = now;
                lastReceivedBytes = received;
              }

              final percent = downloadPercent(received, total);
              final status = percent != null
                  ? '%$percent İndiriliyor…'
                  : 'İndiriliyor…';
              final normProgress = (total > 0)
                  ? (received / total)
                  : (percent != null ? percent / 100.0 : null);

              onProgress?.call(
                received,
                total > 0 ? total : null,
                normProgress,
                downloadSpeed,
                status,
              );

              DownloadManager.instance.updateProgress(
                id: taskId,
                received: received,
                total: total > 0 ? total : null,
                progress: normProgress,
                speed: downloadSpeed,
              );

              if (showSystemNotifications &&
                  percent != null &&
                  percent != lastNotifPercent) {
                lastNotifPercent = percent;
                unawaited(
                  notifService.showProgress(
                    id: notificationId,
                    title: activeTitle,
                    percent: percent,
                    speed: downloadSpeed,
                  ),
                );
              }
            },
          );

          final isRealMp3 = await MediaDownloader.isGenuineMp3File(
            downloadedFile,
          );
          final needsAudioConversion =
              isAudio &&
              (!isRealMp3 ||
                  analyzeResult.ext.toLowerCase() != 'mp3' ||
                  !uniqueName.toLowerCase().endsWith('.mp3') ||
                  (startTime != null && startTime > 0) ||
                  (endTime != null && endTime > 0) ||
                  (audioEffect != null && audioEffect != 'normal'));
          if (needsAudioConversion) {
            final fileBaseName = uniqueName.replaceFirst(
              RegExp(r'\.[^.]+$'),
              '',
            );
            final mp3BaseName = fileBaseName.isEmpty
                ? 'vidsave_media'
                : fileBaseName;
            final mp3Path = '${appDir.path}${Platform.pathSeparator}';
            final mp3FileName = '$mp3BaseName.mp3';
            var mp3TargetName = mp3FileName;
            var mp3CopyIndex = 1;
            while (File('$mp3Path$mp3TargetName').existsSync()) {
              mp3TargetName = '${mp3BaseName}_$mp3CopyIndex.mp3';
              mp3CopyIndex++;
            }

            try {
              final convertedFile = await LocalFFmpegService.instance
                  .convertToMp3(
                    inputFile: downloadedFile,
                    outputFile: File('$mp3Path$mp3TargetName'),
                    startTime: startTime,
                    endTime: endTime,
                    audioEffect: audioEffect,
                  );
              if (downloadedFile.path != convertedFile.path &&
                  await downloadedFile.exists()) {
                await downloadedFile.delete();
              }
              downloadedFile = convertedFile;
              finalFileName = convertedFile.path
                  .split(Platform.pathSeparator)
                  .last;
            } catch (convErr) {
              try {
                final failedMp3 = File('$mp3Path$mp3TargetName');
                if (await failedMp3.exists()) await failedMp3.delete();
                if (await downloadedFile.exists()) {
                  await downloadedFile.delete();
                }
              } catch (cleanupErr) {
                debugPrint(
                  'UnifiedDownloadEngine Stage 1 MP3 cleanup failed: $cleanupErr',
                );
              }
              debugPrint(
                'UnifiedDownloadEngine Stage 1 MP3 conversion failed: $convErr',
              );
              throw MediaResolverException(
                'İndirilen ses MP3 biçimine dönüştürülemedi: $convErr',
              );
            }
          }

          // Veritabanına kaydet
          int fileSize = 0;
          try {
            fileSize = downloadedFile.lengthSync();
          } catch (_) {}

          await StorageService.addItem(
            DownloadItemModel(
              id: DateTime.now().millisecondsSinceEpoch.toString(),
              name: finalFileName,
              type: normalizedType == 'mp3'
                  ? 'audio'
                  : (isPhoto ? 'photo' : 'video'),
              sizeInBytes: fileSize,
              filePath: downloadedFile.path,
              downloadedAt: DateTime.now(),
              sourceUrl: targetUrl,
              thumbnailUrl: analyzeResult.thumbnail,
            ),
          );

          DownloadManager.instance.completeTask(taskId);

          // Ortak galeriye (Movies/VidSave veya Music/VidSave) aktarım akışı
          String? exportError;
          final exported = await MediaDownloader.exportToPublicGallery(
            downloadedFile,
            customFileName: finalFileName,
            mediaType: isAudio ? 'audio' : (isPhoto ? 'image' : 'video'),
            isInstagram: isInstagram && !isPhoto,
            onError: (err) {
              exportError = err;
              onGalleryExportError?.call(err);
            },
          );
          if (!exported) {
            debugPrint(
              'UnifiedDownloadEngine (Stage 1): Galeriye aktarım uyarısı: $exportError',
            );
          }

          // İndirme bitince sesli onay bildirimi fırlat
          if (showSystemNotifications) {
            await notifService.showCompleted(
              id: notificationId,
              title: activeTitle,
              fileName: exported ? finalFileName : '$finalFileName (İndirilenler Listesinde)',
            );
          }

          if (usePriorityCredits && height == null) {
            await ProServerRewardService.instance.consumeCredit();
          }

          await ReviewService.instance.recordSuccessfulDownload();

          return downloadedFile;
        } catch (serverStreamErr) {
          if (isInstagram || isSegmentedManifestUrl) rethrow;
          debugPrint(
            'UnifiedDownloadEngine: Sunucu akış indirmesi başarısız oldu ($serverStreamErr). Cihaz içi emniyet motoruna geçiliyor...',
          );
        }
      }

      if (!deviceOnly && isSegmentedManifestUrl && !hasSelectedQuality) {
        throw const ApiException(
          'Backend HLS/DASH akışını indirilebilir videoya dönüştüremedi.',
        );
      }

      // -----------------------------------------------------------------------
      // 2. AŞAMA: CİHAZ İÇİ EMNİYET MOTORU (ClientMediaResolver & MediaDownloader)
      // -----------------------------------------------------------------------
      final kind = isAudio
          ? DownloadKind.audio
          : (isPhoto ? DownloadKind.photo : DownloadKind.video);
      final effectiveUri = Uri.tryParse(targetUrl) ?? Uri.parse(rawUrl);
      final isDirectLocalMedia =
          isDirectMediaUrl(effectiveUri) ||
          isHlsManifestUrl(effectiveUri) ||
          isDashManifestUrl(effectiveUri);
      if (deviceOnly && !isDirectLocalMedia) {
        throw const MediaResolverException(
          'Oynatıcıdan doğrudan medya akışı algılanamadı. Videoyu oynatıp tekrar deneyin.',
        );
      }

      final MediaResolver resolver;
      if (hasSelectedQuality) {
        resolver = qualityResolver ??
            (fallbackResolver is BackendMediaResolver || isCustomTestResolver
                ? fallbackResolver!
                : _qualityResolver);
      } else {
        resolver = (fallbackResolver != null &&
                fallbackResolver is! BackendMediaResolver)
            ? fallbackResolver
            : ClientMediaResolver();
      }
      final directFileName = effectiveUri.pathSegments.isEmpty
          ? 'uzun_video_${DateTime.now().millisecondsSinceEpoch}.mp4'
          : effectiveUri.pathSegments.last;
      final resolvedMedia = deviceOnly
          ? ResolvedMedia(
              url: effectiveUri,
              fileName:
                  (isHlsManifestUrl(effectiveUri) ||
                      isDashManifestUrl(effectiveUri))
                  ? directFileName.replaceFirst(
                      RegExp(r'\.(m3u8|mpd)$', caseSensitive: false),
                      '.mp4',
                    )
                  : directFileName,
              mimeType:
                  (isHlsManifestUrl(effectiveUri) ||
                      isDashManifestUrl(effectiveUri))
                  ? 'video/mp4'
                  : null,
              downloadHeaders: downloadHeaders,
            )
          : await resolver.resolve(
              effectiveUri,
              kind,
              height: effectiveHeight,
              startTime: startTime,
              endTime: endTime,
              audioEffect: audioEffect,
            );
      final resolvedDownloadHeaders = {
        ...resolvedMedia.downloadHeaders,
        ...downloadHeaders,
      };
      final sourceUri = Uri.tryParse(targetUrl);
      if (sourceUri == null || sourceUri.origin != resolvedMedia.url.origin) {
        resolvedDownloadHeaders.removeWhere(
          (name, _) => name.toLowerCase() == 'cookie',
        );
      }
      final media = ResolvedMedia(
        url: resolvedMedia.url,
        fileName: isInstagram && !isPhoto
            ? _instagramFileName(isAudio: isAudio)
            : resolvedMedia.fileName,
        mimeType: resolvedMedia.mimeType,
        fileSizeInBytes: resolvedMedia.fileSizeInBytes,
        downloadHeaders: resolvedDownloadHeaders,
        audioUrl: resolvedMedia.audioUrl,
        audioFileSizeInBytes: resolvedMedia.audioFileSizeInBytes,
        startTime: resolvedMedia.startTime,
        endTime: resolvedMedia.endTime,
        audioEffect: resolvedMedia.audioEffect,
        byteStreamProvider: resolvedMedia.byteStreamProvider,
        audioByteStreamProvider: resolvedMedia.audioByteStreamProvider,
        minimumDownloadBytes: minimumDownloadBytes,
        invalidMediaMessage: invalidMediaMessage,
      );

      final resolvedExtension = media.fileName
          .split(RegExp(r'[\\/]'))
          .last
          .split('.')
          .last
          .toLowerCase();
      if (!isAudio &&
          !isPhoto &&
          (_audioExtensions.contains(resolvedExtension) ||
              (media.mimeType?.toLowerCase().startsWith('audio/') ?? false))) {
        throw const MediaResolverException(
          'Video yerine ses akışı bulundu. Lütfen video bağlantısını kontrol edip tekrar deneyin.',
        );
      }

      final displayTitle = media.fileName.trim().isNotEmpty
          ? media.fileName.trim()
          : defaultTitle;

      if (showSystemNotifications) {
        unawaited(
          notifService.showProgress(
            id: notificationId,
            title: displayTitle,
            percent: null,
          ),
        );
      }

      final downloader = fallbackDownloader ?? MediaDownloader();
      final downloadedFile = await downloader.download(
        media,
        publishToMediaStore: false,
        onProgress: (received, total) {
          final now = DateTime.now();
          if (lastProgressTime != null && lastReceivedBytes != null) {
            final diffMs = now.difference(lastProgressTime!).inMilliseconds;
            if (diffMs >= 500) {
              final bytesDiff = received - lastReceivedBytes!;
              final bytesPerSec = (bytesDiff * 1000) ~/ diffMs;
              downloadSpeed = '${formatBytes(bytesPerSec)}/s';
              lastProgressTime = now;
              lastReceivedBytes = received;
            }
          } else {
            lastProgressTime = now;
            lastReceivedBytes = received;
          }

          final percent = downloadPercent(received, total);
          final status = percent != null
              ? '%$percent İndiriliyor…'
              : 'İndiriliyor…';
          final normProgress = (total != null && total > 0)
              ? (received / total)
              : (percent != null ? percent / 100.0 : null);

          onProgress?.call(
            received,
            total,
            normProgress,
            downloadSpeed,
            status,
          );

          DownloadManager.instance.updateProgress(
            id: taskId,
            received: received,
            total: total != null && total > 0 ? total : null,
            progress: normProgress,
            speed: downloadSpeed,
          );

          if (showSystemNotifications &&
              percent != null &&
              percent != lastNotifPercent) {
            lastNotifPercent = percent;
            unawaited(
              notifService.showProgress(
                id: notificationId,
                title: displayTitle,
                percent: percent,
                speed: downloadSpeed,
              ),
            );
          }
        },
      );

      var targetDownloadedFile = downloadedFile;
      final isStage2RealMp3 = await MediaDownloader.isGenuineMp3File(
        targetDownloadedFile,
      );
      final selectedBackendAudio =
          isAudio && hasSelectedQuality && resolver is BackendMediaResolver;
      if (selectedBackendAudio &&
          (!isStage2RealMp3 ||
              !targetDownloadedFile.path.toLowerCase().endsWith('.mp3'))) {
        throw const FormatException(
          'Sunucu seçilen ses kalitesinde geçerli bir MP3 döndürmedi.',
        );
      }
      final needsStage2AudioConversion =
          isAudio &&
          (!isStage2RealMp3 ||
              !targetDownloadedFile.path.toLowerCase().endsWith('.mp3') ||
              (!selectedBackendAudio &&
                  ((startTime != null && startTime > 0) ||
                      (endTime != null && endTime > 0) ||
                      (audioEffect != null && audioEffect != 'normal'))));

      if (needsStage2AudioConversion) {
        final appDir = await getApplicationDocumentsDirectory();
        final rawBase = targetDownloadedFile.path
            .split(RegExp(r'[\\/]'))
            .last
            .replaceAll(RegExp(r'\.[^.]+$'), '')
            .trim();
        final safeBase = rawBase.isNotEmpty ? rawBase : 'vidsave_media';
        final mp3Path = '${appDir.path}${Platform.pathSeparator}';
        var mp3FileName = '$safeBase.mp3';
        var mp3CopyIndex = 1;
        while (File('$mp3Path$mp3FileName').existsSync()) {
          mp3FileName = '${safeBase}_$mp3CopyIndex.mp3';
          mp3CopyIndex++;
        }

        try {
          final converted = await LocalFFmpegService.instance.convertToMp3(
            inputFile: targetDownloadedFile,
            outputFile: File('$mp3Path$mp3FileName'),
            startTime: startTime,
            endTime: endTime,
            audioEffect: audioEffect,
          );
          if (targetDownloadedFile.path != converted.path &&
              await targetDownloadedFile.exists()) {
            try {
              await targetDownloadedFile.delete();
            } catch (_) {}
          }
          targetDownloadedFile = converted;
        } catch (convErr) {
          try {
            final failedMp3 = File('$mp3Path$mp3FileName');
            if (await failedMp3.exists()) await failedMp3.delete();
            if (await targetDownloadedFile.exists()) {
              await targetDownloadedFile.delete();
            }
          } catch (cleanupErr) {
            debugPrint(
              'UnifiedDownloadEngine Stage 2 MP3 cleanup failed: $cleanupErr',
            );
          }
          debugPrint(
            'UnifiedDownloadEngine Stage 2 MP3 conversion failed: $convErr',
          );
          throw MediaResolverException(
            'İndirilen ses MP3 biçimine dönüştürülemedi: $convErr',
          );
        }
      }

      final finalFileName = targetDownloadedFile.path
          .split(RegExp(r'[\\/]'))
          .last;
      int fileSize = 0;
      try {
        fileSize = targetDownloadedFile.lengthSync();
      } catch (_) {}

      await StorageService.addItem(
        DownloadItemModel(
          id: DateTime.now().millisecondsSinceEpoch.toString(),
          name: finalFileName,
          type: normalizedType == 'mp3'
              ? 'audio'
              : (isPhoto ? 'photo' : 'video'),
          sizeInBytes: fileSize,
          filePath: targetDownloadedFile.path,
          downloadedAt: DateTime.now(),
          sourceUrl: targetUrl,
        ),
      );

      DownloadManager.instance.completeTask(taskId);

      // Ortak galeriye (Movies/VidSave veya Music/VidSave) aktarım akışı
      String? exportError;
      final exported = await MediaDownloader.exportToPublicGallery(
        targetDownloadedFile,
        customFileName: finalFileName,
        mediaType: isAudio ? 'audio' : (isPhoto ? 'image' : 'video'),
        isInstagram: isInstagram && !isPhoto,
        onError: (err) {
          exportError = err;
          onGalleryExportError?.call(err);
        },
      );
      if (!exported) {
        debugPrint(
          'UnifiedDownloadEngine (Stage 2): Galeriye aktarım uyarısı: $exportError',
        );
      }

      if (showSystemNotifications) {
        await notifService.showCompleted(
          id: notificationId,
          title: displayTitle,
          fileName: exported ? finalFileName : '$finalFileName (İndirilenler Listesinde)',
        );
      }

      if (usePriorityCredits && height == null) {
        await ProServerRewardService.instance.consumeCredit();
      }

      await ReviewService.instance.recordSuccessfulDownload();

      return targetDownloadedFile;
    } catch (e) {
      DownloadManager.instance.failTask(taskId);
      debugPrint('UnifiedDownloadEngine download hatası: $e');
      if (showSystemNotifications) {
        unawaited(
          notifService.showError(
            id: notificationId,
            title: defaultTitle,
            error: e.toString(),
          ),
        );
      }
      rethrow;
    } finally {
      await requestLease.release();
    }
  }
}
