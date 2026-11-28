import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../admob_service.dart';
import '../backend_media_resolver.dart';
import '../client_media_resolver.dart';
import '../clipboard_auto_download_service.dart';
import '../download_item_model.dart';
import '../download_notification_service.dart';
import '../ffmpeg_service.dart';
import '../media_downloader.dart';
import '../storage_service.dart';
import '../subscription_screen.dart';
import 'api_service.dart';
import 'android_video_watermarker.dart';
import 'download_manager.dart';
import '../youtube_restriction.dart';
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

    final isCustomTestResolver =
        fallbackResolver != null &&
        fallbackResolver is! BackendMediaResolver &&
        fallbackResolver is! ClientMediaResolver;

    final parsedUri = Uri.tryParse(cleanUrl);
    final isDirectMedia =
        parsedUri != null && isDirectMediaUrlForKind(parsedUri, kind);

    if (isUrl && !isDirectMedia && !isCustomTestResolver) {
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
        if (e is ApiException &&
            (e.isAccessRestricted ||
                (kind == DownloadKind.video &&
                    e.code == 'INSTAGRAM_LOGIN_REQUIRED'))) {
          rethrow;
        }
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
  /// 3. Sunucuya ulaşılamazsa veya manifest (.m3u8) geldiyse cihaz içi motor ile tamamlar.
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
    bool applyWatermark = true,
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
    MediaDownloader? fallbackDownloader,
    bool showSystemNotifications = true,
    bool countForInterstitial = true,
    bool showInterstitialOnCompletion = true,
    bool allowInstagramBrowserFallback = false,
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
    final isVideo = !isAudio && !isPhoto;
    final requestedKind = isAudio
        ? DownloadKind.audio
        : (isPhoto ? DownloadKind.photo : DownloadKind.video);
    final isPremium = isVideo
        ? await SubscriptionScreen.readPremiumStatus()
        : false;
    if (isVideo && !applyWatermark && !isPremium) {
      throw StateError('Filigransız indirme Premium aboneliği gerektirir.');
    }
    final shouldWatermark =
        Platform.isAndroid && isVideo && applyWatermark && !isPremium;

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

    final taskId = DateTime.now().millisecondsSinceEpoch.toString();
    DownloadManager.instance.startTask(
      id: taskId,
      title: defaultTitle,
      url: targetUrl,
      type: normalizedType,
    );

    onStatus?.call('İndiriliyor…');

    try {
      // -----------------------------------------------------------------------
      // 1. AŞAMA: HIZLI İNDİRME PANELİ SUNUCU ALTYAPISI (ApiService Render Pro)
      // -----------------------------------------------------------------------
      final isCustomTestResolver =
          fallbackResolver != null &&
          fallbackResolver is! BackendMediaResolver &&
          fallbackResolver is! ClientMediaResolver;
      final targetUri = Uri.tryParse(targetUrl);
      final isDirectInput =
          targetUri != null &&
          isDirectMediaUrlForKind(targetUri, requestedKind);

      AnalyzeResult? analyzeResult;
      if (!isCustomTestResolver && !isDirectInput) {
        try {
          analyzeResult = await ApiService.instance.analyze(
            url: targetUrl,
            type: normalizedType,
          );
        } catch (serverErr) {
          if (allowInstagramBrowserFallback &&
              serverErr is ApiException &&
              serverErr.code == 'INSTAGRAM_LOGIN_REQUIRED') {
            rethrow;
          }
          if (serverErr is ApiException && serverErr.isAccessRestricted) {
            rethrow;
          }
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

          var uniqueName = safeName;
          var copyIndex = 1;
          while (File('${appDir.path}${Platform.pathSeparator}$uniqueName')
              .existsSync()) {
            final dot = safeName.lastIndexOf('.');
            uniqueName = dot > 0
                ? '${safeName.substring(0, dot)}_$copyIndex${safeName.substring(dot)}'
                : '${safeName}_$copyIndex';
            copyIndex++;
          }
          final savePath = '${appDir.path}${Platform.pathSeparator}$uniqueName';

          var finalFileName = uniqueName;
          var downloadedFile = await ApiService.instance.downloadFile(
            downloadUrl: analyzeResult.downloadUrl,
            savePath: savePath,
            headers: analyzeResult.headers,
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
              debugPrint(
                'UnifiedDownloadEngine Stage 1 MP3 conversion failed: $convErr',
              );
              rethrow;
            }
          }

          if (shouldWatermark) {
            downloadedFile = await _applyVideoWatermark(downloadedFile);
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

          // Keep the file available to other apps, including the phone's
          // shared Downloads folder, as well as in VidSave's own library.
          await MediaDownloader.publishToMediaStore(downloadedFile);

          // İndirme bitince sesli onay bildirimi fırlat
          if (showSystemNotifications) {
            await notifService.showCompleted(
              id: notificationId,
              title: activeTitle,
              fileName: finalFileName,
            );
          }

          await ProServerRewardService.instance.consumeCredit();

          // İlk indirme tamamlandıktan 2 saniye sonra In-App Review değerlendirme penceresini tetikle
          unawaited(ReviewService.instance.requestReviewIfNeeded());

          if (countForInterstitial) {
            await AdmobService.instance.recordSuccessfulOperation(
              showInterstitial: showInterstitialOnCompletion,
            );
          }
          return downloadedFile;
        } catch (serverStreamErr) {
          if (serverStreamErr is _WatermarkProcessingException) {
            rethrow;
          }
          if (serverStreamErr is ApiException &&
              serverStreamErr.isAccessRestricted) {
            rethrow;
          }
          debugPrint(
            'UnifiedDownloadEngine: Sunucu akış indirmesi başarısız oldu ($serverStreamErr). Cihaz içi emniyet motoruna geçiliyor...',
          );
        }
      }

      // -----------------------------------------------------------------------
      // 2. AŞAMA: CİHAZ İÇİ EMNİYET MOTORU (ClientMediaResolver & MediaDownloader)
      // -----------------------------------------------------------------------
      final effectiveUri = Uri.tryParse(targetUrl) ?? Uri.parse(rawUrl);

      final resolver =
          (fallbackResolver != null &&
              fallbackResolver is! BackendMediaResolver)
          ? fallbackResolver
          : ClientMediaResolver();
      final media = await resolver.resolve(
        effectiveUri,
        requestedKind,
        height: height,
        startTime: startTime,
        endTime: endTime,
        audioEffect: audioEffect,
      );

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
      final needsStage2AudioConversion =
          isAudio &&
          (!isStage2RealMp3 ||
              !targetDownloadedFile.path.toLowerCase().endsWith('.mp3') ||
              (startTime != null && startTime > 0) ||
              (endTime != null && endTime > 0) ||
              (audioEffect != null && audioEffect != 'normal'));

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
          debugPrint(
            'UnifiedDownloadEngine Stage 2 MP3 conversion failed: $convErr',
          );
          rethrow;
        }
      }

      if (shouldWatermark) {
        targetDownloadedFile = await _applyVideoWatermark(targetDownloadedFile);
      }

      await MediaDownloader.publishToMediaStore(targetDownloadedFile);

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

      if (showSystemNotifications) {
        await notifService.showCompleted(
          id: notificationId,
          title: displayTitle,
          fileName: finalFileName,
        );
      }

      await ProServerRewardService.instance.consumeCredit();

      // İlk indirme tamamlandıktan 2 saniye sonra In-App Review değerlendirme penceresini tetikle
      unawaited(ReviewService.instance.requestReviewIfNeeded());

      if (countForInterstitial) {
        await AdmobService.instance.recordSuccessfulOperation(
          showInterstitial: showInterstitialOnCompletion,
        );
      }
      return targetDownloadedFile;
    } catch (e) {
      DownloadManager.instance.failTask(taskId);
      debugPrint('UnifiedDownloadEngine download hatası: $e');
      if (showSystemNotifications &&
          !(allowInstagramBrowserFallback &&
              e is ApiException &&
              e.code == 'INSTAGRAM_LOGIN_REQUIRED')) {
        unawaited(
          notifService.showError(
            id: notificationId,
            title: defaultTitle,
            error: e.toString(),
          ),
        );
      }
      rethrow;
    }
  }

  Future<File> _applyVideoWatermark(File source) async {
    try {
      final watermarked = await AndroidVideoWatermarker.apply(source);
      if (watermarked.path != source.path && await source.exists()) {
        await source.delete();
      }
      return watermarked;
    } catch (error) {
      throw _WatermarkProcessingException(error);
    }
  }
}

class _WatermarkProcessingException implements Exception {
  const _WatermarkProcessingException(this.cause);

  final Object cause;

  @override
  String toString() => 'Video filigranı uygulanamadı: $cause';
}
