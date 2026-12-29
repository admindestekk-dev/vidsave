import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_localizations.dart';
import 'backend_media_resolver.dart';
import 'backend_settings.dart';
import 'batch_download_screen.dart';
import 'client_media_resolver.dart';
import 'clipboard_auto_download_service.dart';
import 'external_app_download_overlay.dart';
import 'download_exception_handler.dart';
import 'download_format_sheet.dart';
import 'download_item_model.dart';
import 'download_notification_service.dart';
import 'download_platforms.dart';
import 'downloads_screen.dart';
import 'media_downloader.dart';
import 'media_library.dart';
import 'more_screen.dart';
import 'music_player.dart';
import 'storage_service.dart';
import 'theme_service.dart';
import 'locale_service.dart';
import 'video_player_screen.dart';
import 'screens/browser_screen.dart';
import 'screens/onboarding_screen.dart';
import 'status_saver_screen.dart';
import 'remote_config_service.dart';
import 'home_screen.dart';
import 'admob_banner_widget.dart';
import 'admob_service.dart';
import 'services/download_manager.dart';
import 'services/long_video_download_service.dart';
import 'services/micro_toast.dart';
import 'services/review_service.dart';
import 'services/status_saver_service.dart';
import 'services/unified_download_engine.dart';
import 'firebase_notification_service.dart';
import 'services/app_update_service.dart';
import 'services/background_audio_service.dart';
import 'services/update_dialog.dart';
import 'widgets/pro_server_reward_card.dart';

const MethodChannel _externalShareDownloadChannel = MethodChannel(
  'vidsave/external_share_download',
);
@pragma('vm:entry-point')
void externalShareDownloadEntrypoint() {
  WidgetsFlutterBinding.ensureInitialized();
  unawaited(_runExternalShareDownloads());
}

Map<String, String> _downloadHeadersFrom(Object? value) {
  if (value is! Map) return const {};
  return value.map(
    (key, headerValue) => MapEntry(key.toString(), headerValue.toString()),
  );
}

Future<void> _runExternalShareDownloads() async {
  var succeeded = 0;
  var failed = 0;
  String? lastFileName;
  String? lastError;
  var lastProgressAt = DateTime.fromMillisecondsSinceEpoch(0);
  var lastProgressPercent = -1;

  try {
    while (true) {
      var item = await _externalShareDownloadChannel.invokeMethod<dynamic>(
        'takeNextUrl',
      );
      String? url;
      String? deduplicationKey;
      String? deduplicationToken;
      String downloadType = 'video';
      Map<String, String> downloadHeaders = const {};
      var deviceOnly = false;
      if (item is Map) {
        url = item['url']?.toString();
        downloadType = item['type']?.toString() ?? 'video';
        deduplicationKey = item['deduplicationKey']?.toString();
        deduplicationToken = item['deduplicationToken']?.toString();
        downloadHeaders = _downloadHeadersFrom(item['headers']);
        deviceOnly = item['deviceOnly'] == true;
      } else if (item is String) {
        url = item;
      }
      if (url == null || url.trim().isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 700));
        item = await _externalShareDownloadChannel.invokeMethod<dynamic>(
          'takeNextUrl',
        );
        if (item is Map) {
          url = item['url']?.toString();
          downloadType = item['type']?.toString() ?? 'video';
          deduplicationKey = item['deduplicationKey']?.toString();
          deduplicationToken = item['deduplicationToken']?.toString();
          downloadHeaders = _downloadHeadersFrom(item['headers']);
          deviceOnly = item['deviceOnly'] == true;
        } else if (item is String) {
          url = item;
        }
        if (url == null || url.trim().isEmpty) {
          final finished = await _externalShareDownloadChannel
              .invokeMethod<bool>('finishIfIdle', {
                'success': succeeded > 0,
                'succeeded': succeeded,
                'failed': failed,
                'fileName': lastFileName,
                'error': lastError,
              });
          if (finished == true) return;
          continue;
        }
      }

      final extracted = ClipboardAutoDownloadService.extractUrl(url);
      if (extracted != null && extracted.isNotEmpty) {
        url = extracted;
      }

      try {
        final file = await UnifiedDownloadEngine.instance.download(
          rawUrl: url,
          type: downloadType,
          deduplicationKey: deduplicationKey,
          deduplicationToken: deduplicationToken,
          downloadHeaders: downloadHeaders,
          deviceOnly: deviceOnly,
          showSystemNotifications: false,
          showDownloadInterstitial: false,
          onProgress: (_, _, progress, speed, _) {
            final percent = progress == null
                ? null
                : (progress * 100).round().clamp(0, 100);
            final now = DateTime.now();
            if (percent != 100 &&
                percent == lastProgressPercent &&
                now.difference(lastProgressAt).inMilliseconds < 700) {
              return;
            }
            if (percent != null) lastProgressPercent = percent;
            lastProgressAt = now;
            unawaited(
              _externalShareDownloadChannel
                  .invokeMethod<void>('updateProgress', {
                    'progress': percent,
                    'speed': speed,
                  })
                  .catchError((Object error) {
                    debugPrint(
                      'Paylaşılan indirme bildirimi güncellenemedi: $error',
                    );
                  }),
            );
          },
        );
        succeeded++;
        lastFileName = file.uri.pathSegments.last;
      } catch (error, stackTrace) {
        failed++;
        lastError = DownloadExceptionHandler.getFriendlyMessage(error, null);
        debugPrint('Paylaşılan bağlantı indirilemedi: $error\n$stackTrace');
      } finally {
        await _externalShareDownloadChannel.invokeMethod<void>(
          'completeCurrentUrl',
        );
      }
    }
  } catch (error, stackTrace) {
    debugPrint('Arka plan indirme motoru başlatılamadı: $error\n$stackTrace');
    try {
      await _externalShareDownloadChannel.invokeMethod<void>('finishIfIdle', {
        'success': false,
        'succeeded': succeeded,
        'failed': failed + 1,
        'error': DownloadExceptionHandler.getFriendlyMessage(error, null),
      });
    } catch (finishError) {
      debugPrint('Arka plan indirme sonucu bildirilemedi: $finishError');
    }
  }
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

  if (Platform.isAndroid) {
    try {
      await initializeBackgroundAudioService();
    } catch (error, stackTrace) {
      debugPrint('Arka plan medya servisi başlatılamadı: $error\n$stackTrace');
    }
  }

  // Olası beklenmeyen asenkron veya UI hatalarında uygulamanın beyaz ekranda donup kalmasını önle
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    debugPrint('VidSave FlutterError: ${details.exceptionAsString()}');
  };

  try {
    try {
      await SharedPreferences.getInstance();
    } catch (e) {
      debugPrint('SharedPreferences.getInstance hatası: $e');
    }

    unawaited(RemoteConfigService.instance.initialize().catchError((e) {
      debugPrint('RemoteConfigService init hatası: $e');
    }));
    unawaited(FirebaseNotificationService.instance.initialize().catchError((e) {
      debugPrint('FirebaseNotificationService init hatası: $e');
    }));
    unawaited(AdmobService.instance.initialize().catchError((e) {
      debugPrint('AdmobService init hatası: $e');
    }));
    unawaited(DownloadNotificationService.instance.initialize().catchError((e) {
      debugPrint('DownloadNotificationService init hatası: $e');
    }));
    unawaited(StorageService.getItems().catchError((e) {
      debugPrint('StorageService init hatası: $e');
      return <DownloadItemModel>[];
    }));
    unawaited(ThemeService.initialize().catchError((e) {
      debugPrint('ThemeService init hatası: $e');
    }));
    unawaited(LocaleService.initialize().catchError((e) {
      debugPrint('LocaleService init hatası: $e');
    }));
  } catch (e, stackTrace) {
    debugPrint('main başlatma sırasında yakalanan genel hata: $e\n$stackTrace');
  } finally {
    runApp(const MyApp());
  }
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  static const _notificationPermissionRequestedKey =
      'notification_permission_requested';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_requestNotificationPermission());
    });
  }

  Future<void> _requestNotificationPermission() async {
    if (!Platform.isAndroid) return;

    await AdmobService.instance.beginPermissionRequest();
    try {
      final preferences = await SharedPreferences.getInstance();
      if (preferences.getBool(_notificationPermissionRequestedKey) == true) {
        return;
      }

      final status = await Permission.notification.status;
      if (!status.isGranted) {
        await Permission.notification.request();
      }

      final saved = await preferences.setBool(
        _notificationPermissionRequestedKey,
        true,
      );
      if (!saved) {
        debugPrint('Bildirim izni isteği durumu kaydedilemedi.');
      }
    } catch (error, stackTrace) {
      debugPrint('Bildirim izni istenemedi: $error\n$stackTrace');
    } finally {
      AdmobService.instance.endPermissionRequest();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, currentThemeMode, _) {
        final isDark = currentThemeMode == ThemeMode.dark;
        final systemOverlayStyle = SystemUiOverlayStyle(
          statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
          statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
          systemNavigationBarIconBrightness: isDark
              ? Brightness.light
              : Brightness.dark,
        );

        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: systemOverlayStyle,
          child: ValueListenableBuilder<Locale?>(
            valueListenable: LocaleService.localeNotifier,
            builder: (context, currentLocale, _) {
              return MaterialApp(
                title: 'VidSave',
                debugShowCheckedModeBanner: false,
                themeMode: currentThemeMode,
                theme: ThemeService.lightTheme,
                darkTheme: ThemeService.darkTheme,
                locale: currentLocale,
                localizationsDelegates: const [
                  AppLocalizations.delegate,
                  GlobalMaterialLocalizations.delegate,
                  GlobalWidgetsLocalizations.delegate,
                  GlobalCupertinoLocalizations.delegate,
                ],
                supportedLocales: AppLocalizations.supportedLocales,
                localeResolutionCallback: (deviceLocale, supportedLocales) {
                  if (currentLocale != null) return currentLocale;
                  if (deviceLocale == null) return const Locale('en');
                  for (final supported in supportedLocales) {
                    if (supported.languageCode == deviceLocale.languageCode) {
                      return supported;
                    }
                  }
                  // Fallback olarak İngilizce ('en')
                  return const Locale('en');
                },
                home: const VidSaveHomePage(
                  promptExternalOverlayOnStartup: true,
                ),
              );
            },
          ),
        );
      },
    );
  }
}

class VidSaveHomePage extends StatefulWidget {
  const VidSaveHomePage({
    super.key,
    this.library,
    this.videoPlayerControllerFactory,
    this.mediaResolver,
    this.mediaDownloader,
    this.backendSettingsStore,
    this.musicPlayerFactory,
    this.musicSourceResolver,
    this.statusSaverRepository,
    this.promptExternalOverlayOnStartup = false,
  });

  final MediaLibrary? library;
  final VideoPlayerControllerFactory? videoPlayerControllerFactory;
  final AudioPlayerFactory? musicPlayerFactory;
  final AudioSourceResolver? musicSourceResolver;
  final bool promptExternalOverlayOnStartup;
  final MediaResolver? mediaResolver;
  final MediaDownloader? mediaDownloader;
  final BackendSettingsStore? backendSettingsStore;
  final StatusSaverRepository? statusSaverRepository;

  @override
  State<VidSaveHomePage> createState() => _VidSaveHomePageState();
}

class _VidSaveHomePageState extends State<VidSaveHomePage>
    with WidgetsBindingObserver {
  int _selectedIndex = 1;
  bool _isCheckingClipboard = false;
  bool _isClipboardPromptShowing = false;
  bool _browserTabInitialized = false;
  bool _longVideoBrowserMode = false;
  bool _statusSaverTabInitialized = false;
  String? _browserSearch;
  int _browserSearchId = 0;
  final _browserScreenKey = GlobalKey<BrowserScreenState>();
  late final MediaLibrary _library =
      widget.library ?? PhotoManagerMediaLibrary();
  late final BackendSettingsStore _backendSettingsStore =
      widget.backendSettingsStore ?? SecureBackendSettingsStore();
  late final BackendMediaResolver _backendResolver = BackendMediaResolver(
    settingsStore: _backendSettingsStore,
  );
  late final ClientMediaResolver _clientResolver = ClientMediaResolver();
  late final MediaResolver _mediaResolver =
      widget.mediaResolver ?? _clientResolver;
  late final MediaDownloader _mediaDownloader =
      widget.mediaDownloader ?? MediaDownloader();

  Timer? _clipboardPollingTimer;
  bool _showingResumeTransition = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ReviewService.instance.initializeForeground();
    _requestMediaPermission();
    // Uygulama açılışında panoyu ve yeni güncellemeleri kontrol et
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkClipboard(checkOverlayRequest: true);
      _checkForAppUpdatesSilently();
      unawaited(ReviewService.instance.requestPendingReview());
      unawaited(_handleResume());
    });
    // Kullanıcı uygulama içindeyken (tarayıcıda veya başka sekmedeyken)
    // yeni bir bağlantıyı kopyaladığı an indirme penceresinin hemen açılabilmesi için
    // düzenli pano kontrolü başlat (test ortamı haricinde)
    if (!AdmobService.instance.isRunningInTest) {
      _clipboardPollingTimer = Timer.periodic(
        const Duration(milliseconds: 1200),
        (_) {
          if (mounted &&
              WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
            _checkClipboard(checkOverlayRequest: false);
          }
        },
      );
    }
  }

  @override
  void dispose() {
    _clipboardPollingTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _clientResolver.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_handleResume());
    }
  }

  Future<void> _handleResume() async {
    if (!mounted) return;
    setState(() => _showingResumeTransition = true);
    try {
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) await AdmobService.instance.showAppOpenAdIfAvailable();
    } finally {
      if (mounted) setState(() => _showingResumeTransition = false);
    }
    if (!mounted) return;
    await _checkClipboard(checkOverlayRequest: true);
    if (mounted) await ReviewService.instance.requestPendingReview();
  }

  bool _hasCheckedUpdateThisSession = false;

  Future<void> _checkForAppUpdatesSilently() async {
    if (_hasCheckedUpdateThisSession || AdmobService.instance.isRunningInTest) {
      return;
    }
    _hasCheckedUpdateThisSession = true;

    try {
      // Remote config fetch bitişi ve UI çizimini beklemek için kısa gecikme
      await Future<void>.delayed(const Duration(seconds: 3));
      if (!mounted) return;

      final updateResult = await AppUpdateService.instance.checkForUpdate();
      if (!mounted) return;

      if (updateResult.hasUpdate) {
        await UpdateDialog.show(context, updateResult: updateResult);
      }
    } catch (e) {
      debugPrint('Açılış güncelleme kontrolü uyarısı: $e');
    }
  }

  /// Pano içeriğini ve dış overlay isteğini kontrol eder.
  Future<void> _checkClipboard({bool checkOverlayRequest = false}) async {
    if (_isCheckingClipboard ||
        _isClipboardPromptShowing ||
        _showingResumeTransition ||
        AdmobService.instance.isShowingFullScreenAd) {
      return;
    }
    _isCheckingClipboard = true;
    try {
      // 1. Dış overlay butonundan gelen doğrudan bir bağlantı var mı?
      // Yalnızca uygulama ilk açıldığında veya öne getirildiğinde kontrol edilir.
      String? url;
      var openDownloadFromOverlay = false;
      if (checkOverlayRequest && Platform.isAndroid) {
        try {
          final pendingRequest =
              await ExternalAppDownloadOverlay.getPendingDownloadRequest();
          openDownloadFromOverlay = pendingRequest?.openDownload ?? false;
          final pendingUrl = pendingRequest?.url;
          if (pendingUrl != null && pendingUrl.trim().isNotEmpty) {
            url =
                ClipboardAutoDownloadService.extractUrl(pendingUrl.trim()) ??
                pendingUrl.trim();
          }
        } catch (error) {
          debugPrint('Dış uygulama indirme isteği alınamadı: $error');
        }
      }

      // 2. Yoksa panodaki kopyalanmış desteklenen URL'yi kontrol et
      url ??= await ClipboardAutoDownloadService.checkClipboardForDownloadUrl();

      if ((url != null || openDownloadFromOverlay) && mounted) {
        await _showClipboardPrompt(
          url,
          allowUrlInput: openDownloadFromOverlay,
          returnToSourceApp: openDownloadFromOverlay,
        );
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Bağlantı algılama durumu kaydedilemedi: $error'),
        ),
      );
    } finally {
      _isCheckingClipboard = false;
    }
  }

  /// Kullanıcıya ekran ortasında açılan eski 'VidSave Algıladı' popup'ı yerine,
  /// doğrudan alttan şık içerik bilgileri ve format seçenekleriyle açılan 'İndirme formatı' Modal Bottom Sheet penceresi.
  Future<void> _showClipboardPrompt(
    String? url, {
    bool allowUrlInput = false,
    bool returnToSourceApp = false,
    Map<String, String> downloadHeaders = const {},
  }) async {
    if (_isClipboardPromptShowing) return;
    _isClipboardPromptShowing = true;
    final targetUrl = url;

    try {
      await DownloadFormatBottomSheet.show(
        context: context,
        url: targetUrl ?? '',
        allowUrlInput: allowUrlInput,
        resolver: _mediaResolver,
        onFormatSelected: (kind, selectedUrl) async {
          if (!mounted) return;
          await _executeDownloadFromFormatSheet(
            selectedUrl: selectedUrl,
            kind: kind,
            returnToSourceApp: returnToSourceApp,
            downloadHeaders: downloadHeaders,
          );
        },
      );
    } finally {
      _isClipboardPromptShowing = false;
      // Kullanıcı pencereyi 'X' veya dışa dokunarak kapattıysa
      // aynı URL'nin tekrar tekrar art arda açılmasını engelle
      if (targetUrl != null && targetUrl.isNotEmpty) {
        await ClipboardAutoDownloadService.markUrlAsHandled(targetUrl);
      }
    }
  }

  Future<void> _executeDownloadFromFormatSheet({
    required String selectedUrl,
    required DownloadKind kind,
    required bool returnToSourceApp,
    Map<String, String> downloadHeaders = const {},
  }) async {
    final invalidMediaMessage = downloadHeaders.isNotEmpty
        ? AppLocalizations.of(context)
              .text('browser_media_protected_unsupported')
        : null;
    var lastReportedProgress = -1;
    void finishOverlayDownload({required bool success, String? message}) {
      if (!returnToSourceApp || !Platform.isAndroid) return;
      ExternalAppDownloadOverlay.finishBackgroundDownload(
        success: success,
        message: message,
      ).catchError((Object error) {
        debugPrint('Dış uygulama indirme durumu güncellenemedi: $error');
      });
    }

    try {
      if (returnToSourceApp && Platform.isAndroid) {
        await ExternalAppDownloadOverlay.beginBackgroundDownload();
      }
      if (mounted) {
        showMicroToast(
          context,
          message: 'İndirme başlatılıyor…',
          isLoading: true,
        );
      }

      String? galleryExportError;
      final file = await UnifiedDownloadEngine.instance.download(
        rawUrl: selectedUrl,
        type: kind == DownloadKind.audio
            ? 'mp3'
            : (kind == DownloadKind.photo ? 'photo' : 'video'),
        downloadHeaders: downloadHeaders,
        minimumDownloadBytes: downloadHeaders.isNotEmpty ? 10 * 1024 : null,
        invalidMediaMessage: invalidMediaMessage,
        onGalleryExportError: (err) {
          galleryExportError = err;
        },
        onProgress: returnToSourceApp && Platform.isAndroid
            ? (received, total, progress, speed, status) {
                final percent = ((progress ?? 0) * 100).floor().clamp(0, 100);
                if (percent == lastReportedProgress) return;
                lastReportedProgress = percent;
                ExternalAppDownloadOverlay.updateDownloadProgress(
                  progress: percent.toDouble(),
                  speed: speed,
                ).catchError((Object error) {
                  debugPrint(
                    'Dış uygulama indirme ilerlemesi güncellenemedi: $error',
                  );
                });
              }
            : null,
        fallbackResolver: _mediaResolver,
        fallbackDownloader: _mediaDownloader,
      );

      finishOverlayDownload(
        success: true,
        message:
            'İndirildi: ${file.path.split(Platform.pathSeparator).last}',
      );

      if (!mounted) return;
      final isAudio = kind == DownloadKind.audio;
      final fileName = file.path.split(Platform.pathSeparator).last;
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
                  builder: (_) => DownloadsScreen(
                    initialFilter: isAudio ? 'audio' : 'video',
                  ),
                ),
              );
            },
          ),
        );
      } else {
        showMicroToast(
          context,
          message: 'Başarıyla indirildi ve galeriye aktarıldı: $fileName',
          isSuccess: true,
          action: SnackBarAction(
            label: 'GÖRÜNTÜLE',
            textColor: Colors.white,
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => DownloadsScreen(
                    initialFilter: isAudio ? 'audio' : 'video',
                  ),
                ),
              );
            },
          ),
        );
      }
    } catch (error) {
      final friendlyMsg = DownloadExceptionHandler.getFriendlyMessage(error, null);
      finishOverlayDownload(success: false, message: friendlyMsg);
      if (!mounted) return;
      DownloadExceptionHandler.showErrorSnackBar(context, error);
    }
  }

  Future<void> _requestMediaPermission() async {
    await AdmobService.instance.beginPermissionRequest();
    try {
      await _library.requestPermission();
    } catch (error, stackTrace) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'VidSave media access',
          context: ErrorDescription('while requesting media library access'),
        ),
      );
    } finally {
      AdmobService.instance.endPermissionRequest();
    }
  }

  void _onDestinationSelected(int index) {
    setState(() {
      if (index != _browserIndex) _longVideoBrowserMode = false;
      if (index == _browserIndex) _browserTabInitialized = true;
      if (index == _statusSaverIndex) _statusSaverTabInitialized = true;
      _selectedIndex = index;
    });
  }

  void _openLongVideoBrowser() {
    setState(() {
      _longVideoBrowserMode = true;
      _browserTabInitialized = true;
      _selectedIndex = _browserIndex;
    });
  }

  Future<void> _startLongVideoDownload(
    String url,
    Map<String, String> headers,
  ) async {
    try {
      if (Platform.isAndroid) {
        await LongVideoDownloadService.start(url: url, headers: headers);
      } else {
        final file = await UnifiedDownloadEngine.instance.download(
          rawUrl: url,
          type: 'video',
          downloadHeaders: headers,
          deviceOnly: true,
        );
        if (mounted) {
          showMicroToast(
            context,
            message:
                'Başarıyla indirildi: ${file.path.split(Platform.pathSeparator).last}',
            isSuccess: true,
          );
        }
        return;
      }
      if (mounted) {
        showMicroToast(
          context,
          message: 'Uzun video indirmesi başladı.',
          isLoading: true,
        );
      }
    } catch (error, stackTrace) {
      debugPrint('Uzun video ön plan servisi başlatılamadı: $error\n$stackTrace');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('İndirme başlatılamadı: $error')),
        );
      }
    }
  }

  void _searchInBrowser(String query) {
    setState(() {
      _browserSearch = query;
      _browserSearchId++;
      _browserTabInitialized = true;
      _selectedIndex = _browserIndex;
    });
  }

  static const int _browserIndex = 0;
  static const int _statusSaverIndex = 3;
  static const int _moreIndex = 4;

  /// The tab the app starts on; the back button returns here before exiting.
  static const int _homeIndex = 1;

  /// Handles the Android hardware/gesture back button.
  ///
  /// Without this the app exits as soon as the user presses back from any tab,
  /// because the home page is the only route on the stack. Instead we walk the
  /// user back to the İndir tab first and only leave the app when they are
  /// already there.
  Future<void> _handlePop(bool didPop, Object? result) async {
    if (didPop) return;
    if (_selectedIndex == _browserIndex &&
        await (_browserScreenKey.currentState?.handleSystemBack() ?? false)) {
      return;
    }
    if (_selectedIndex != _homeIndex) {
      _onDestinationSelected(_homeIndex);
      return;
    }
    SystemNavigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: _handlePop,
      child: Stack(
        children: [
          _buildScaffold(context),
          if (_showingResumeTransition)
            const Positioned.fill(
              child: ColoredBox(
                color: Color(0xFF0D1117),
                child: Center(child: CircularProgressIndicator()),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildScaffold(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return Scaffold(
      appBar: (_selectedIndex == _homeIndex || _selectedIndex == _moreIndex)
          ? AppBar(
              backgroundColor: Colors.transparent,
              elevation: 0,
              scrolledUnderElevation: 0,
              centerTitle: false,
              title: const VidSaveBrandTitle(),
              actions: [
                IconButton(
                  tooltip: l10n.text('usage_guide'),
                  style: IconButton.styleFrom(
                    foregroundColor: const Color(0xFFFF5436),
                    backgroundColor: const Color(0x1AFF5436),
                  ),
                  icon: const Icon(Icons.menu_book_rounded),
                  onPressed: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (guideContext) => OnboardingScreen(
                          onCompleted: () => Navigator.of(guideContext).pop(),
                        ),
                      ),
                    );
                  },
                ),
                const SizedBox(width: 8),
              ],
            )
          : null,
      body: IndexedStack(
        index: _selectedIndex,
        children: [
          _browserTabInitialized
              ? BrowserScreen(
                  key: _browserScreenKey,
                  searchQuery: _browserSearch,
                  searchId: _browserSearchId,
                  isActive: _selectedIndex == _browserIndex,
                  showLongVideoHint: _longVideoBrowserMode,
                  onDownload: (url, headers) => _longVideoBrowserMode
                      ? _startLongVideoDownload(url, headers)
                      : _showClipboardPrompt(url, downloadHeaders: headers),
                )
              : const SizedBox.shrink(),
          _DownloadPage(
            resolver: _mediaResolver,
            qualityResolver: widget.mediaResolver ?? _backendResolver,
            downloader: _mediaDownloader,
            onSearch: _searchInBrowser,
            onLongVideoDownload: _openLongVideoBrowser,
            musicPlayerFactory: widget.musicPlayerFactory,
            videoPlayerControllerFactory: widget.videoPlayerControllerFactory,
          ),
          BatchDownloadScreen(
            resolver: _mediaResolver,
            downloader: _mediaDownloader,
          ),
          _statusSaverTabInitialized
              ? StatusSaverScreen(repository: widget.statusSaverRepository)
              : const SizedBox.shrink(),
          MoreScreen(
            store: _backendSettingsStore,
            resolver: _backendResolver,
            promptExternalOverlayOnStartup:
                widget.promptExternalOverlayOnStartup,
          ),
        ],
      ),
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (AdmobService.enableAds && _selectedIndex != _browserIndex)
            const AdBannerWidget(),
          LayoutBuilder(
            builder: (context, constraints) {
              final items = [
                BottomNavigationBarItem(
                  icon: const Icon(Icons.public),
                  label: l10n.text('nav_browser'),
                ),
                BottomNavigationBarItem(
                  icon: const Icon(Icons.download_outlined),
                  activeIcon: const Icon(Icons.download_rounded),
                  label: l10n.text('nav_download'),
                ),
                BottomNavigationBarItem(
                  icon: const Icon(Icons.layers_outlined),
                  activeIcon: const Icon(Icons.layers_rounded),
                  label: l10n.text('nav_bulk_download'),
                ),
                BottomNavigationBarItem(
                  icon: const Icon(Icons.bookmark_border_rounded),
                  activeIcon: const Icon(Icons.bookmark_rounded),
                  label: l10n.text('nav_status_saver'),
                ),
                BottomNavigationBarItem(
                  icon: const Icon(Icons.grid_view_rounded),
                  activeIcon: const Icon(Icons.grid_view_rounded),
                  label: l10n.text('nav_more'),
                ),
              ];
              var maxLabelWidth = 0.0;
              for (final item in items) {
                final painter = TextPainter(
                  text: TextSpan(
                    text: item.label,
                    style: DefaultTextStyle.of(context).style.copyWith(fontSize: 12),
                  ),
                  textDirection: Directionality.of(context),
                )..layout();
                if (painter.width > maxLabelWidth) {
                  maxLabelWidth = painter.width;
                }
                painter.dispose();
              }
              final fontSize = maxLabelWidth > 0
                  ? (12 * (constraints.maxWidth / items.length - 4) / maxLabelWidth)
                        .clamp(1.0, 12.0)
                  : 12.0;
              return BottomNavigationBar(
                currentIndex: _selectedIndex,
                onTap: _onDestinationSelected,
                type: BottomNavigationBarType.fixed,
                selectedItemColor: Theme.of(context).primaryColor,
                unselectedItemColor: const Color(0xFF87949D),
                selectedFontSize: fontSize,
                unselectedFontSize: fontSize,
                items: items,
              );
            },
          ),
        ],
      ),
    );
  }
}

/// Mutable per-square download state: a square resolves and downloads its own
/// link without touching the shared İndir button or the other squares.
class _TileDownloadState {
  bool busy = false;
  double? progress;
  String? status;
}

class _DownloadPage extends StatefulWidget {
  const _DownloadPage({
    required this.resolver,
    required this.qualityResolver,
    required this.downloader,
    required this.onSearch,
    required this.onLongVideoDownload,
    this.musicPlayerFactory,
    this.videoPlayerControllerFactory,
  });

  final MediaResolver resolver;
  final MediaResolver qualityResolver;
  final MediaDownloader downloader;
  final ValueChanged<String> onSearch;
  final VoidCallback onLongVideoDownload;
  final AudioPlayerFactory? musicPlayerFactory;
  final VideoPlayerControllerFactory? videoPlayerControllerFactory;

  @override
  State<_DownloadPage> createState() => _DownloadPageState();
}

class _DownloadPageState extends State<_DownloadPage> {
  DownloadPlatform? _selectedPlatform;
  String? _message;
  bool _messageIsError = false;

  // --- Per-tile (square) downloads -----------------------------------------
  //
  // Every square downloads independently: its own URL, its own progress and its
  // own status line.
  final _tileUrlControllers = <String, TextEditingController>{};
  final _tileFocusNodes = <String, FocusNode>{};
  final _tileState = <String, _TileDownloadState>{};

  @override
  void initState() {
    super.initState();
    for (final platform in kDownloadPlatforms) {
      _tileUrlControllers[platform.id] = TextEditingController();
      _tileFocusNodes[platform.id] = FocusNode();
    }
  }

  @override
  void dispose() {
    for (final controller in _tileUrlControllers.values) {
      controller.dispose();
    }
    for (final node in _tileFocusNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  _TileDownloadState _stateOf(DownloadPlatform platform) =>
      _tileState.putIfAbsent(platform.id, _TileDownloadState.new);

  /// Downloads whatever URL was typed into [platform]'s own field.
  ///
  /// The tile's kind (video/MP3) is taken from [DownloadPlatform.isAudio], so a
  /// square never depends on the Video/Ses selector above.
  Future<void> _downloadFromTile(DownloadPlatform platform) async {
    final controller = _tileUrlControllers[platform.id];
    final rawText = controller?.text.trim() ?? '';
    if (rawText.isEmpty) {
      setState(() {
        _stateOf(platform).status = AppLocalizations.of(context)
            .text('input_enter_link');
      });
      _tileFocusNodes[platform.id]?.requestFocus();
      return;
    }

    final text = evrenselTemizUrl(rawText);
    final parsed = Uri.tryParse(text);
    final looksLikeUrl =
        parsed != null &&
        parsed.host.isNotEmpty &&
        (parsed.isScheme('http') || parsed.isScheme('https'));

    if (checkAndShowYouTubeRestriction(context, text)) return;

    // Platform doğrulama kontrolü: Her platform yalnızca kendi linkini indirebilir
    if (looksLikeUrl && !platform.matchesUrl(text)) {
      setState(() {
        _stateOf(platform).status = AppLocalizations.of(context)
            .text('platform_mismatch');
      });
      _tileFocusNodes[platform.id]?.requestFocus();
      return;
    }

    final source = looksLikeUrl ? parsed : Uri(path: text);
    final kind = platform.isAudio ? DownloadKind.audio : DownloadKind.video;

    _tileFocusNodes[platform.id]?.unfocus();

    if (!mounted) return;
    await _executeDownloadFromTile(
      platform: platform,
      source: source,
      kind: kind,
    );
  }

  Future<void> _executeDownloadFromTile({
    required DownloadPlatform platform,
    required Uri source,
    required DownloadKind kind,
  }) async {
    final l10n = AppLocalizations.of(context);
    setState(() {
      _stateOf(platform)
        ..busy = true
        ..progress = null
        ..status = l10n.text('status_resolving');
    });

    final notifTitle =
        '${platform.localizedLabel(context)} ${l10n.text('nav_download')}';

    String? galleryExportError;
    try {
      final file = await UnifiedDownloadEngine.instance.download(
        rawUrl: source.toString(),
        type: platform.isAudio ? 'mp3' : 'video',
        preferredTitle: notifTitle,
        onGalleryExportError: (err) {
          galleryExportError = err;
        },
        onProgress: (received, total, progress, speed, status) {
          if (!mounted) return;
          setState(() {
            _stateOf(platform)
              ..progress = progress
              ..status = status;
          });
        },
        fallbackResolver: widget.resolver,
        fallbackDownloader: widget.downloader,
      );

      final fileName = file.path.split(Platform.pathSeparator).last;
      if (!mounted) return;
      setState(() {
        _stateOf(platform)
          ..busy = false
          ..progress = null
          ..status = galleryExportError != null
              ? '$fileName (Galeriye aktarılamadı)'
              : '${l10n.text('status_downloaded')}$fileName';
      });
      if (galleryExportError != null) {
        showMicroToast(
          context,
          message: 'İndirildi ancak galeriye aktarılamadı: $galleryExportError',
          icon: Icons.warning_amber_rounded,
        );
      }
    } catch (error, stack) {
      debugPrint('Tile download error: $error\n$stack');
      final errorMsg = DownloadExceptionHandler.getFriendlyMessage(
        error,
        context,
      );
      if (!mounted) return;
      setState(() {
        _stateOf(platform)
          ..busy = false
          ..progress = null
          ..status = errorMsg;
      });
      DownloadExceptionHandler.showErrorSnackBar(context, error);
    }
  }

  void _openPlatformModal(DownloadPlatform platform) {
    unawaited(AdmobService.instance.preloadRewardedAd());
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => PlatformSearchDownloadModal(
        platform: platform,
        resolver: widget.resolver,
        qualityResolver: widget.qualityResolver,
        downloader: widget.downloader,
      ),
    );
  }

  /// Highlights the tapped platform tile and fills the URL field.
  ///
  /// A tile only labels the field: the backend resolves whatever URL is pasted,
  /// so tapping a tile can never send a request on its own. Tapping the tile a
  /// second time clears the selection.
  void _selectPlatform(DownloadPlatform platform) {
    _openPlatformModal(platform);
    final isSamePlatform = _selectedPlatform?.id == platform.id;
    final l10n = AppLocalizations.of(context);
    setState(() {
      _selectedPlatform = isSamePlatform ? null : platform;
      _message = isSamePlatform
          ? l10n.text('section_tap_hint')
          : '${platform.localizedLabel(context)} · ${l10n.text('section_tap_hint')}';
      _messageIsError = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 28),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            QuickDownloadWindow(onSearch: widget.onSearch),
            const SizedBox(height: 16),
            LongVideoDownloadCard(onTap: widget.onLongVideoDownload),
            // Aktif olarak devam eden indirmeler varsa doğrudan Ana Ekranda canlı göster
            ValueListenableBuilder<List<ActiveDownloadTask>>(
              valueListenable: DownloadManager.instance.activeTasksNotifier,
              builder: (context, activeTasks, _) {
                if (activeTasks.isEmpty) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(top: 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Row(
                            children: [
                              Container(
                                width: 9,
                                height: 9,
                                decoration: const BoxDecoration(
                                  color: Color(0xFFFF5436),
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 8),
                              const Text(
                                'AKTİF İNDİRMELER',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: 0.8,
                                  color: Color(0xFFFF5436),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                '(${activeTasks.length})',
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w800,
                                  color: Color(0xFFFF5436),
                                ),
                              ),
                            ],
                          ),
                          TextButton(
                            onPressed: () {
                              Navigator.push(
                                context,
                                MaterialPageRoute<void>(
                                  builder: (_) => const DownloadsScreen(),
                                ),
                              );
                            },
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              foregroundColor: const Color(0xFFFF5436),
                            ),
                            child: const Text(
                              'TÜMÜNÜ GÖR',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      for (final task in activeTasks) ...[
                        ActiveDownloadTaskCard(
                          task: task,
                          onTap: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute<void>(
                                builder: (_) => const DownloadsScreen(),
                              ),
                            );
                          },
                        ),
                        const SizedBox(height: 10),
                      ],
                    ],
                  ),
                );
              },
            ),
            const SizedBox(height: 20),
            Text(
              l10n.text('section_which_platform'),
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: Color(0xFF172B3A),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              l10n.text('section_tap_hint'),
              style: const TextStyle(fontSize: 12.5, color: Color(0xFF87949D)),
            ),
            const SizedBox(height: 14),
            _PlatformGrid(
              selected: _selectedPlatform,
              enabled: true,
              onSelected: _selectPlatform,
              controllers: _tileUrlControllers,
              focusNodes: _tileFocusNodes,
              states: _tileState,
              onDownload: _downloadFromTile,
            ),
            if (_message != null) ...[
              const SizedBox(height: 18),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: _messageIsError
                      ? const Color(0xFFFFF0EF)
                      : const Color(0xFFE5F3F4),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  _message!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: _messageIsError
                        ? const Color(0xFF9C2F29)
                        : const Color(0xFF17656D),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  l10n.text('section_downloads'),
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.2,
                    color: Color(0xFF172B3A),
                  ),
                ),
                TextButton.icon(
                  onPressed: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const DownloadsScreen(),
                      ),
                    );
                  },
                  icon: const Icon(Icons.download_done_rounded, size: 18),
                  label: Text(l10n.text('section_downloads')),
                  style: TextButton.styleFrom(
                    foregroundColor: Theme.of(context).primaryColor,
                    textStyle: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              l10n.text('section_downloads_hint'),
              style: const TextStyle(fontSize: 12.5, color: Color(0xFF87949D)),
            ),
            const SizedBox(height: 14),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: SizedBox(
                    height: 168,
                    child: DownloadCategoryCard(
                      key: const ValueKey('video_category_card'),
                      category: kVideoCategory,
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => DownloadsScreen(
                              initialFilter: 'video',
                              musicPlayerFactory: widget.musicPlayerFactory,
                              videoPlayerControllerFactory:
                                  widget.videoPlayerControllerFactory,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: SizedBox(
                    height: 168,
                    child: DownloadCategoryCard(
                      key: const ValueKey('audio_category_card'),
                      category: kAudioCategory,
                      onTap: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => DownloadsScreen(
                              initialFilter: 'audio',
                              musicPlayerFactory: widget.musicPlayerFactory,
                              videoPlayerControllerFactory:
                                  widget.videoPlayerControllerFactory,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
            if (AdmobService.enableAds) ...[
              const SizedBox(height: 16),
              const ProServerRewardCard(),
            ],
            const SizedBox(height: 20),
            Text(
              '© ${DateTime.now().year} VidSave. All rights reserved.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Color(0xFF87949D),
                fontSize: 12,
                fontWeight: FontWeight.w500,
                letterSpacing: 0.3,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BackendSettingsPage extends StatefulWidget {
  const _BackendSettingsPage({required this.store, required this.resolver});

  final BackendSettingsStore store;
  final BackendMediaResolver resolver;

  @override
  State<_BackendSettingsPage> createState() => _BackendSettingsPageState();
}

class _BackendSettingsPageState extends State<_BackendSettingsPage> {
  final _formKey = GlobalKey<FormState>();
  final _baseUrlController = TextEditingController();
  final _apiKeyController = TextEditingController();
  bool _loading = true;
  bool _busy = false;
  bool _obscureApiKey = true;
  String? _message;
  bool _messageIsError = false;

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  @override
  void dispose() {
    _baseUrlController.dispose();
    _apiKeyController.dispose();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    try {
      final settings = await widget.store.load();
      if (!mounted) return;
      _baseUrlController.text = settings.baseUrl;
      _apiKeyController.text = settings.apiKey;
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _message = 'Ayarlar okunamadı: $error';
        _messageIsError = true;
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  BackendSettings? _settingsFromForm() {
    if (!_formKey.currentState!.validate()) return null;
    try {
      return BackendSettings.fromInput(
        baseUrl: _baseUrlController.text,
        apiKey: _apiKeyController.text,
      );
    } on FormatException catch (error) {
      setState(() {
        _message = error.message;
        _messageIsError = true;
      });
      return null;
    }
  }

  Future<void> _saveSettings({bool testConnection = false}) async {
    final settings = _settingsFromForm();
    if (settings == null) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _message = testConnection ? 'Backend bağlantısı sınanıyor…' : null;
      _messageIsError = false;
    });
    try {
      if (testConnection) {
        await widget.resolver.testConnection(settings: settings);
      }
      await widget.store.save(settings);
      if (!mounted) return;
      _baseUrlController.text = settings.baseUrl;
      setState(() {
        _message = testConnection
            ? 'Bağlantı başarılı; ayarlar güvenli biçimde kaydedildi.'
            : 'Ayarlar güvenli biçimde kaydedildi.';
        _messageIsError = false;
        _busy = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _message = error is MediaResolverException
            ? error.message
            : 'Ayarlar kaydedilemedi: $error';
        _messageIsError = true;
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Backend bağlantısı',
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  color: const Color(0xFF172B3A),
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'VidSave sunucunun adresini ve gerekiyorsa API anahtarını kullanır.',
                style: TextStyle(color: Color(0xFF74838D)),
              ),
              const SizedBox(height: 24),
              TextFormField(
                controller: _baseUrlController,
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.next,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: 'Backend adresi',
                  hintText: BackendSettings.defaultBaseUrl,
                  prefixIcon: Icon(Icons.dns_outlined),
                  border: OutlineInputBorder(),
                ),
                validator: (value) {
                  if (value == null || value.trim().isEmpty) {
                    return 'Backend adresini girin.';
                  }
                  try {
                    BackendSettings.fromInput(
                      baseUrl: value,
                      apiKey: _apiKeyController.text,
                    );
                  } on FormatException catch (error) {
                    return error.message;
                  }
                  return null;
                },
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _apiKeyController,
                obscureText: _obscureApiKey,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: 'API anahtarı (isteğe bağlı)',
                  prefixIcon: const Icon(Icons.key_outlined),
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    tooltip: _obscureApiKey
                        ? 'Anahtarı göster'
                        : 'Anahtarı gizle',
                    onPressed: () =>
                        setState(() => _obscureApiKey = !_obscureApiKey),
                    icon: Icon(
                      _obscureApiKey ? Icons.visibility : Icons.visibility_off,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                'Emülatör: http://10.0.2.2:8787 · Gerçek telefon: '
                'http://bilgisayarın-LAN-IP:8787. Android yayın sürümünde '
                'HTTP yerine HTTPS gerekir.',
                style: TextStyle(color: Color(0xFF74838D), fontSize: 12),
              ),
              const SizedBox(height: 10),
              const Text(
                'API anahtarı cihazın şifreli güvenli deposunda tutulur. Uygulama sahibinin cihaz erişimi varsa anahtar yine çıkarılabilir; üretimde kullanıcıya özel kısa ömürlü kimlik bilgisi tercih edin.',
                style: TextStyle(color: Color(0xFF74838D), fontSize: 12),
              ),
              if (_message != null) ...[
                const SizedBox(height: 20),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: _messageIsError
                        ? const Color(0xFFFFF0EF)
                        : const Color(0xFFE5F3F4),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text(
                    _message!,
                    style: TextStyle(
                      color: _messageIsError
                          ? const Color(0xFF9C2F29)
                          : const Color(0xFF17656D),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: _busy
                    ? null
                    : () => _saveSettings(testConnection: true),
                icon: _busy
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.wifi_tethering_rounded),
                label: const Text('Bağlantıyı Sına ve Kaydet'),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: _busy ? null : _saveSettings,
                icon: const Icon(Icons.save_outlined),
                label: const Text('Sadece Kaydet'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MediaItemEntry {
  _MediaItemEntry.fromAsset(AssetEntity assetEntity)
    : asset = assetEntity,
      id = assetEntity.id,
      title = null,
      file = null,
      fileSizeInBytes = null,
      durationSeconds = assetEntity.duration,
      dateTime = assetEntity.createDateTime.toLocal(),
      isVideo = assetEntity.type == AssetType.video;

  _MediaItemEntry.fromDownload(DownloadItemModel item, File f)
    : id = item.id,
      title = item.name,
      file = f,
      fileSizeInBytes = item.sizeInBytes,
      durationSeconds = 0,
      dateTime = item.downloadedAt.toLocal(),
      asset = null,
      isVideo = item.type == 'video';

  _MediaItemEntry.fromFile(File targetFile, {required this.isVideo})
    : file = targetFile,
      id = targetFile.path,
      title = targetFile.uri.pathSegments.last,
      fileSizeInBytes = targetFile.existsSync() ? targetFile.lengthSync() : 0,
      durationSeconds = 0,
      dateTime = targetFile.existsSync()
          ? targetFile.lastModifiedSync().toLocal()
          : DateTime.now(),
      asset = null;

  final String id;
  final String? title;
  final File? file;
  final int? fileSizeInBytes;
  final int durationSeconds;
  final DateTime dateTime;
  final AssetEntity? asset;
  final bool isVideo;
}

class _MediaLibraryPage extends StatefulWidget {
  const _MediaLibraryPage({
    required this.title,
    required this.type,
    required this.library,
    required this.permissionState,
    required this.permissionLoading,
    required this.permissionError,
    required this.onRetryPermission,
    required this.videoPlayerControllerFactory,
    required this.musicPlayerFactory,
    required this.musicSourceResolver,
  });

  final String title;
  final RequestType type;
  final MediaLibrary library;
  final PermissionState? permissionState;
  final bool permissionLoading;
  final Object? permissionError;
  final VoidCallback onRetryPermission;
  final VideoPlayerControllerFactory? videoPlayerControllerFactory;
  final AudioPlayerFactory? musicPlayerFactory;
  final AudioSourceResolver? musicSourceResolver;

  @override
  State<_MediaLibraryPage> createState() => _MediaLibraryPageState();
}

class _MediaLibraryPageState extends State<_MediaLibraryPage> {
  static const _pageSize = 60;

  final _scrollController = ScrollController();
  final List<_MediaItemEntry> _entries = [];
  final Set<String> _knownPathsAndIds = {};
  int _page = 0;
  bool _loading = false;
  bool _hasMore = true;
  Object? _loadError;

  bool get _hasPermission => widget.permissionState?.hasAccess ?? false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_loadWhenNearEnd);
    if (_hasPermission) {
      _resetAndLoad();
    }
  }

  @override
  void didUpdateWidget(covariant _MediaLibraryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previouslyAuthorized = oldWidget.permissionState?.hasAccess ?? false;
    if (_hasPermission && !previouslyAuthorized) {
      _resetAndLoad();
    } else if (!_hasPermission && previouslyAuthorized) {
      setState(() {
        _entries.clear();
        _knownPathsAndIds.clear();
        _page = 0;
        _hasMore = true;
        _loadError = null;
      });
    }
  }

  @override
  void dispose() {
    _scrollController
      ..removeListener(_loadWhenNearEnd)
      ..dispose();
    super.dispose();
  }

  void _loadWhenNearEnd() {
    if (_loading || !_hasMore) return;
    if (_scrollController.hasClients &&
        _scrollController.position.extentAfter < 320) {
      _loadNextPage();
    }
  }

  void _resetAndLoad() {
    setState(() {
      _entries.clear();
      _knownPathsAndIds.clear();
      _page = 0;
      _hasMore = true;
      _loadError = null;
    });
    _loadNextPage();
  }

  void reload() {
    widget.library.invalidateCache();
    _resetAndLoad();
    if (_hasPermission) {
      Future<void>.delayed(const Duration(milliseconds: 600), () {
        if (mounted && _hasPermission) {
          widget.library.invalidateCache();
          _resetAndLoad();
        }
      });
      Future<void>.delayed(const Duration(milliseconds: 1500), () {
        if (mounted && _hasPermission) {
          widget.library.invalidateCache();
          _resetAndLoad();
        }
      });
    }
  }

  void _openEntry(_MediaItemEntry entry) {
    if (entry.isVideo) {
      if (entry.asset != null) {
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (context) => VideoPlayerScreen(
              asset: entry.asset,
              controllerFactory: widget.videoPlayerControllerFactory,
            ),
          ),
        );
      } else if (entry.file != null) {
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (context) => VideoPlayerScreen(
              file: entry.file,
              title: entry.title,
              controllerFactory: widget.videoPlayerControllerFactory,
            ),
          ),
        );
      }
    } else {
      if (entry.asset != null) {
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (context) => MusicPlayerScreen(
              asset: entry.asset,
              playerFactory: widget.musicPlayerFactory,
              sourceResolver: widget.musicSourceResolver,
            ),
          ),
        );
      } else if (entry.file != null) {
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (context) => MusicPlayerScreen(
              file: entry.file,
              title: entry.title,
              playerFactory: widget.musicPlayerFactory,
              sourceResolver: widget.musicSourceResolver,
            ),
          ),
        );
      }
    }
  }

  Future<void> _loadNextPage() async {
    if (_loading || !_hasMore) return;

    setState(() {
      _loading = true;
      _loadError = null;
    });

    try {
      final isAudioType = widget.type == RequestType.audio;

      // 1. İlk sayfada yerel indirmeleri (StorageService + disk dizini) yükle
      if (_page == 0) {
        final downloadedItems = await StorageService.getItems();
        for (final item in downloadedItems) {
          final isMatchingType = isAudioType
              ? item.type == 'audio'
              : item.type == 'video';
          if (!isMatchingType) continue;

          final file = File(item.filePath);
          if (file.existsSync() &&
              !_knownPathsAndIds.contains(file.path) &&
              !_knownPathsAndIds.contains(item.id)) {
            _knownPathsAndIds.add(file.path);
            _knownPathsAndIds.add(item.id);
            _entries.add(_MediaItemEntry.fromDownload(item, file));
          }
        }

        // İndirme dizinlerini tara
        if (Platform.isAndroid) {
          try {
            final targetExtensions = isAudioType
                ? const {'.mp3', '.m4a', '.aac', '.opus', '.wav'}
                : const {'.mp4', '.mov', '.webm', '.mkv'};

            for (final p in const [
              '/storage/emulated/0/Download/VidSave/Video',
              '/storage/emulated/0/Download/VidSave/Mp3',
              '/storage/emulated/0/VidSave/Video',
              '/storage/emulated/0/VidSave/Mp3',
              '/storage/emulated/0/Download/VidSave',
              '/storage/emulated/0/Download',
              '/storage/emulated/0/Movies/VidSave',
              '/storage/emulated/0/Music/VidSave',
              '/storage/emulated/0/Music',
            ]) {
              final d = Directory(p);
              if (!d.existsSync()) continue;
              try {
                final entities = d.listSync(recursive: false);
                for (final entity in entities) {
                  if (entity is! File) continue;
                  final name = entity.path.toLowerCase();
                  final matchesExt = targetExtensions.any(
                    (ext) => name.endsWith(ext),
                  );
                  if (matchesExt && !_knownPathsAndIds.contains(entity.path)) {
                    _knownPathsAndIds.add(entity.path);
                    _entries.add(
                      _MediaItemEntry.fromFile(entity, isVideo: !isAudioType),
                    );
                  }
                }
              } catch (_) {}
            }
          } catch (_) {}
        }
      }

      // 2. Galeri izni varsa PhotoManager asset'lerini de sayfalı olarak çek
      var assetCount = 0;
      if (_hasPermission) {
        final nextAssets = await widget.library.loadPage(
          type: widget.type,
          page: _page,
          pageSize: _pageSize,
        );
        assetCount = nextAssets.length;
        for (final asset in nextAssets) {
          if (!_knownPathsAndIds.contains(asset.id)) {
            _knownPathsAndIds.add(asset.id);
            _entries.add(_MediaItemEntry.fromAsset(asset));
          }
        }
      }

      // 3. Kronolojik sıralama (en yeni en üstte)
      _entries.sort((a, b) => b.dateTime.compareTo(a.dateTime));

      if (!mounted) return;
      setState(() {
        _page++;
        _hasMore = _hasPermission ? (assetCount == _pageSize) : false;
        _loading = false;
      });
    } catch (error, stackTrace) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'VidSave media library',
          context: ErrorDescription('while loading ${widget.title}'),
        ),
      );
      if (!mounted) return;
      setState(() {
        _loadError = error;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.permissionLoading && _entries.isEmpty) {
      return const _LibraryStatus(
        icon: Icons.lock_outline_rounded,
        message: 'Galeri erişim izni bekleniyor…',
        showProgress: true,
      );
    }

    if (widget.permissionError case final error? when _entries.isEmpty) {
      return _LibraryStatus(
        icon: Icons.error_outline_rounded,
        message: 'Galeri izni alınamadı: $error',
        actionLabel: 'Tekrar Dene',
        onAction: widget.onRetryPermission,
      );
    }

    if (!_hasPermission && _entries.isEmpty) {
      return _LibraryStatus(
        icon: Icons.photo_library_outlined,
        message:
            'Cihazınızdaki ${widget.title.toLowerCase()}ı göstermek için '
            'galeri erişim izni gerekiyor.',
        actionLabel: 'İzin Ver',
        onAction: widget.onRetryPermission,
        secondaryActionLabel: 'Ayarları Aç',
        onSecondaryAction: PhotoManager.openSetting,
      );
    }

    if (_entries.isEmpty && _loading) {
      return const _LibraryStatus(
        icon: Icons.photo_library_outlined,
        message: 'Cihaz medyası taranıyor…',
        showProgress: true,
      );
    }

    if (_entries.isEmpty && _loadError != null) {
      return _LibraryStatus(
        icon: Icons.error_outline_rounded,
        message: 'Medya yüklenemedi: $_loadError',
        actionLabel: 'Tekrar Dene',
        onAction: _loadNextPage,
      );
    }

    if (_entries.isEmpty && !_hasMore) {
      return _LibraryStatus(
        icon: widget.type == RequestType.video
            ? Icons.video_library_outlined
            : Icons.music_off_rounded,
        message:
            'Cihazda gösterilecek ${widget.title.toLowerCase()} bulunamadı.',
      );
    }

    final rows = _buildRows();
    return ListView.builder(
      controller: _scrollController,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
      itemCount: rows.length + (_loading || _loadError != null ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == rows.length) {
          if (_loadError != null) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Column(
                children: [
                  Text('Daha fazla medya yüklenemedi: $_loadError'),
                  TextButton(
                    onPressed: _loadNextPage,
                    child: const Text('Tekrar Dene'),
                  ),
                ],
              ),
            );
          }
          return const Padding(
            padding: EdgeInsets.all(20),
            child: Center(child: CircularProgressIndicator()),
          );
        }

        final row = rows[index];
        if (row.dateLabel != null) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(4, 18, 4, 10),
            child: Text(
              row.dateLabel!,
              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                color: const Color(0xFF52636E),
                fontWeight: FontWeight.w700,
              ),
            ),
          );
        }
        return _MediaAssetTile(
          entry: row.entry!,
          isVideo: widget.type == RequestType.video,
          onTap: () => _openEntry(row.entry!),
        );
      },
    );
  }

  List<_MediaListRow> _buildRows() {
    final groups = <DateTime, List<_MediaItemEntry>>{};
    for (final entry in _entries) {
      final createdAt = entry.dateTime;
      final date = DateTime(createdAt.year, createdAt.month, createdAt.day);
      groups.putIfAbsent(date, () => []).add(entry);
    }

    final dates = groups.keys.toList()..sort((a, b) => b.compareTo(a));
    return [
      for (final date in dates) ...[
        _MediaListRow.header(_formatDate(date)),
        for (final entry in groups[date]!) _MediaListRow.media(entry),
      ],
    ];
  }

  String _formatDate(DateTime date) {
    const months = [
      'Ocak',
      '�?ubat',
      'Mart',
      'Nisan',
      'Mayıs',
      'Haziran',
      'Temmuz',
      'Ağustos',
      'Eylül',
      'Ekim',
      'Kasım',
      'Aralık',
    ];
    final today = DateTime.now();
    final localToday = DateTime(today.year, today.month, today.day);
    if (date == localToday) return 'Bugün';
    if (date == localToday.subtract(const Duration(days: 1))) return 'Dün';
    return '${date.day} ${months[date.month - 1]} ${date.year}';
  }
}

class _MediaListRow {
  const _MediaListRow.header(this.dateLabel) : entry = null;
  const _MediaListRow.media(this.entry) : dateLabel = null;

  final String? dateLabel;
  final _MediaItemEntry? entry;
}

class _MediaAssetTile extends StatefulWidget {
  const _MediaAssetTile({
    required this.entry,
    required this.isVideo,
    this.onTap,
  });

  final _MediaItemEntry entry;
  final bool isVideo;
  final VoidCallback? onTap;

  @override
  State<_MediaAssetTile> createState() => _MediaAssetTileState();
}

class _MediaAssetTileState extends State<_MediaAssetTile> {
  late Future<String> _titleFuture;
  late Future<int> _fileSizeFuture;

  @override
  void initState() {
    super.initState();
    _initFutures();
  }

  @override
  void didUpdateWidget(covariant _MediaAssetTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry.id != widget.entry.id) {
      _initFutures();
    }
  }

  void _initFutures() {
    final entry = widget.entry;
    if (entry.asset != null) {
      _titleFuture = entry.asset!.titleAsync;
      _fileSizeFuture = entry.asset!.fileSize;
    } else {
      _titleFuture = Future.value(
        entry.title ?? entry.file?.uri.pathSegments.last ?? 'Adsız Medya',
      );
      _fileSizeFuture = Future.value(
        entry.fileSizeInBytes ??
            (entry.file?.existsSync() == true ? entry.file!.lengthSync() : 0),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final durationSeconds = entry.durationSeconds;

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      color: Colors.white,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: Color(0xFFE7ECEF)),
      ),
      child: InkWell(
        onTap: widget.onTap,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: const Color(0xFFE5F3F4),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  widget.isVideo
                      ? Icons.play_circle_outline_rounded
                      : Icons.music_note_rounded,
                  color: const Color(0xFF087E8B),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (entry.asset != null)
                      FutureBuilder<String>(
                        future: _titleFuture,
                        builder: (context, snapshot) {
                          final title = snapshot.hasError
                              ? 'Ad okunamadı: ${snapshot.error}'
                              : snapshot.data ??
                                    (snapshot.connectionState ==
                                            ConnectionState.waiting
                                        ? 'Medya adı yükleniyor…'
                                        : 'Adsız medya');
                          return Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Color(0xFF263943),
                              fontWeight: FontWeight.w600,
                            ),
                          );
                        },
                      )
                    else
                      Text(
                        entry.title ??
                            entry.file?.uri.pathSegments.last ??
                            'Adsız medya',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFF263943),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 10,
                      runSpacing: 4,
                      children: [
                        if (durationSeconds > 0)
                          _MetadataText(_formatDuration(durationSeconds)),
                        if (widget.isVideo && entry.asset != null)
                          _MetadataText(
                            '${entry.asset!.width} × ${entry.asset!.height}',
                          ),
                        if (entry.asset != null)
                          FutureBuilder<int>(
                            future: _fileSizeFuture,
                            builder: (context, snapshot) {
                              if (snapshot.hasError) {
                                return _MetadataText(
                                  'Boyut okunamadı: ${snapshot.error}',
                                );
                              }
                              if (!snapshot.hasData) {
                                return const _MetadataText('Boyut yükleniyor…');
                              }
                              return _MetadataText(
                                '${(snapshot.data! / (1024 * 1024)).toStringAsFixed(2)} MB',
                              );
                            },
                          )
                        else if (entry.fileSizeInBytes != null &&
                            entry.fileSizeInBytes! > 0)
                          _MetadataText(
                            '${(entry.fileSizeInBytes! / (1024 * 1024)).toStringAsFixed(2)} MB',
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _formatDuration(int seconds) {
    final duration = Duration(seconds: seconds);
    final hours = duration.inHours;
    final minutes = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
    final remainingSeconds = duration.inSeconds
        .remainder(60)
        .toString()
        .padLeft(2, '0');
    if (hours > 0) {
      return '$hours:$minutes:$remainingSeconds';
    }
    return '$minutes:$remainingSeconds';
  }
}

class _MetadataText extends StatelessWidget {
  const _MetadataText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: const TextStyle(color: Color(0xFF74838D), fontSize: 12),
    );
  }
}

class _LibraryStatus extends StatelessWidget {
  const _LibraryStatus({
    required this.icon,
    required this.message,
    this.showProgress = false,
    this.actionLabel,
    this.onAction,
    this.secondaryActionLabel,
    this.onSecondaryAction,
  });

  final IconData icon;
  final String message;
  final bool showProgress;
  final String? actionLabel;
  final VoidCallback? onAction;
  final String? secondaryActionLabel;
  final VoidCallback? onSecondaryAction;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showProgress)
              const CircularProgressIndicator()
            else
              Icon(icon, size: 48, color: const Color(0xFF087E8B)),
            const SizedBox(height: 16),
            Text(message, textAlign: TextAlign.center),
            if (actionLabel != null) ...[
              const SizedBox(height: 12),
              FilledButton(onPressed: onAction, child: Text(actionLabel!)),
            ],
            if (secondaryActionLabel != null)
              TextButton(
                onPressed: onSecondaryAction,
                child: Text(secondaryActionLabel!),
              ),
          ],
        ),
      ),
    );
  }
}

/// Rounded-square shortcut tiles for the supported platforms.
///
/// Every square owns a URL field and an İNDİR button, so each one downloads on
/// its own.
class _PlatformGrid extends StatelessWidget {
  const _PlatformGrid({
    required this.selected,
    required this.enabled,
    required this.onSelected,
    required this.controllers,
    required this.focusNodes,
    required this.states,
    required this.onDownload,
  });

  final DownloadPlatform? selected;
  final bool enabled;
  final ValueChanged<DownloadPlatform> onSelected;
  final Map<String, TextEditingController> controllers;
  final Map<String, FocusNode> focusNodes;
  final Map<String, _TileDownloadState> states;
  final ValueChanged<DownloadPlatform> onDownload;

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.zero,
      itemCount: kDownloadPlatforms.length,
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        childAspectRatio: 1.15,
      ),
      itemBuilder: (context, index) {
        final platform = kDownloadPlatforms[index];
        final tileState = states[platform.id];
        return _PlatformTile(
          key: ValueKey('platform_tile_${platform.id}'),
          platform: platform,
          enabled: enabled,
          selected: platform == selected,
          downloading: tileState?.busy ?? false,
          progress: tileState?.progress,
          statusLabel: tileState?.status,
          onTap: () => onSelected(platform),
          onDownload: () => onSelected(platform),
        );
      },
    );
  }
}

/// One square in the platform grid: a logo, label and its own İNDİR button.
class _PlatformTile extends StatelessWidget {
  const _PlatformTile({
    super.key,
    required this.platform,
    required this.onDownload,
    this.onTap,
    this.enabled = true,
    this.selected = false,
    this.downloading = false,
    this.progress,
    this.statusLabel,
  });

  final DownloadPlatform platform;
  final VoidCallback onDownload;
  final VoidCallback? onTap;
  final bool enabled;
  final bool selected;
  final bool downloading;
  final double? progress;
  final String? statusLabel;

  @override
  Widget build(BuildContext context) {
    return PlatformButton(
      platform: platform,
      enabled: enabled,
      selected: selected,
      downloading: downloading,
      progress: progress,
      statusLabel: statusLabel,
      onTap: onTap,
      onDownload: onDownload,
    );
  }
}

/// Platform search & download bottom sheet modal:
/// Opens when a platform card (FB, IG, TT, etc.) is tapped.
/// Users can search or paste a link specifically for that platform,
/// fetch preview, and see all available qualities each with an INDIR button.
class PlatformSearchDownloadModal extends StatefulWidget {
  const PlatformSearchDownloadModal({
    super.key,
    required this.platform,
    required this.resolver,
    required this.downloader,
    this.qualityResolver,
    this.onDownloaded,
    this.showRewardedAd,
  });

  final DownloadPlatform platform;
  final MediaResolver resolver;
  final MediaResolver? qualityResolver;
  final MediaDownloader downloader;
  final ValueChanged<DownloadKind>? onDownloaded;
  final Future<void> Function(FutureOr<void> Function() onRewardEarned)?
  showRewardedAd;

  @override
  State<PlatformSearchDownloadModal> createState() =>
      _PlatformSearchDownloadModalState();
}

class _PlatformSearchDownloadModalState
    extends State<PlatformSearchDownloadModal> {
  final _controller = TextEditingController();
  final _focusNode = FocusNode();
  bool _searching = false;
  bool _downloading = false;
  bool _selectingQuality = false;
  int? _downloadingHeight;
  List<SearchResultItem> _searchResults = [];
  String? _downloadingUrl;
  double? _downloadProgress;
  String? _statusMessage;
  bool _statusIsError = false;
  MediaPreview? _preview;

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  String _formatDuration(Duration? d) {
    if (d == null) return '';
    final minutes = d.inMinutes;
    final seconds = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  List<VideoQuality> _qualitiesFor(MediaPreview preview) {
    if (widget.platform.isAudio) {
      return const [
        VideoQuality(
          height: 0,
          label: 'MP3 Ses Dosyası (320 kbps - En Yüksek Kalite)',
        ),
        VideoQuality(height: 192, label: 'MP3 Standart Kalite (192 kbps)'),
        VideoQuality(height: 128, label: 'MP3 Hızlı İndir (128 kbps)'),
      ];
    }
    if (preview.qualities.isNotEmpty) {
      return [
        const VideoQuality(height: 0, label: 'En İyi Kalite (Önerilen)'),
        ...preview.qualities.where((quality) => !quality.isBest),
      ];
    }
    return const [
      VideoQuality(height: 0, label: 'En İyi Kalite (Önerilen)'),
      VideoQuality(height: 1080, label: '1080p Full HD'),
      VideoQuality(height: 720, label: '720p HD'),
      VideoQuality(height: 480, label: '480p Standart'),
      VideoQuality(height: 360, label: '360p Düşük'),
    ];
  }

  Future<void> _handleSearch() async {
    final rawText = _controller.text.trim();
    if (rawText.isEmpty) {
      setState(() {
        _statusMessage = AppLocalizations.of(context)
            .text('quick_download_empty_url');
        _statusIsError = true;
      });
      return;
    }

    final text = evrenselTemizUrl(rawText);
    final parsed = Uri.tryParse(text);
    final isUrl =
        parsed != null &&
        parsed.host.isNotEmpty &&
        (parsed.isScheme('http') || parsed.isScheme('https'));

    if (isUrl && checkAndShowYouTubeRestriction(context, text)) {
      return;
    }

    _focusNode.unfocus();
    final l10n = AppLocalizations.of(context);
    setState(() {
      _searching = true;
      _statusMessage = isUrl
          ? l10n.text('quick_download_fetching_info')
          : (widget.platform.isAudio
                ? l10n.text('input_music_search')
                : l10n.text('quick_download_fetching_info'));
      _statusIsError = false;
      _preview = null;
      _searchResults = [];
    });

    // Platform doğrulama kontrolü: Her platform yalnızca kendi linkini indirebilir
    if (isUrl && !widget.platform.matchesUrl(text)) {
      setState(() {
        _searching = false;
        _statusMessage = l10n.text('platform_mismatch');
        _statusIsError = true;
      });
      return;
    }

    final kind = widget.platform.isAudio
        ? DownloadKind.audio
        : DownloadKind.video;

    // MP3 aramasında bir URL değilse önce /api/ara üzerinden liste araması yap
    if (widget.platform.isAudio && !isUrl) {
      try {
        final results = await widget.resolver.search(text);
        if (!mounted) return;
        if (results.isNotEmpty) {
          setState(() {
            _searching = false;
            _searchResults = results;
            _statusMessage = null;
            _statusIsError = false;
          });
          return;
        }
      } catch (_) {
        // Doğrudan preview'a fallback yap
      }
    }

    try {
      final preview = await UnifiedDownloadEngine.instance.preview(
        text,
        kind,
        fallbackResolver: widget.resolver,
      );
      if (!mounted) return;
      setState(() {
        _searching = false;
        _preview = preview;
        _statusMessage = null;
        _statusIsError = false;
      });
    } catch (e) {
      if (!mounted) return;
      final errMsg = switch (e) {
        MediaResolverException(:final message) => message,
        _ => 'Arama başarısız oldu veya video bulunamadı: $e',
      };
      setState(() {
        _searching = false;
        _statusMessage = errMsg;
        _statusIsError = true;
        // Eğer doğrudan bir URL girildiyse ve MP3 indirilmek isteniyorsa,
        // önizleme başarısız olsa bile doğrudan MP3 indirme butonlarını göster.
        if (isUrl && widget.platform.isAudio) {
          _preview = MediaPreview(
            title: text,
            qualities: const [
              VideoQuality(
                height: 0,
                label: 'MP3 Ses Dosyası (320 kbps - En Yüksek Kalite)',
              ),
              VideoQuality(
                height: 192,
                label: 'MP3 Standart Kalite (192 kbps)',
              ),
              VideoQuality(height: 128, label: 'MP3 Hızlı İndir (128 kbps)'),
            ],
          );
        }
      });
    }
  }

  Future<void> _startDownloadMusicItem(SearchResultItem item) async {
    if (checkAndShowYouTubeRestriction(context, item.url)) return;

    await _executeDownloadMusicItem(item);
  }

  Future<void> _executeDownloadMusicItem(SearchResultItem item) async {
    final cleanUrl = evrenselTemizUrl(item.url);
    if (checkAndShowYouTubeRestriction(context, cleanUrl)) return;

    // Diyalogları Otomatik Kapat (Auto-Dismiss UI)
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }

    _controller.clear();

    // Profesyonel Mikro Bildirim (Micro Toast): 2 saniyelik minimal bildirim
    showMicroToast(
      context,
      message: '${item.baslik} MP3 olarak indiriliyor…',
      isLoading: true,
    );

    setState(() {
      _downloading = true;
      _downloadingUrl = item.id.isNotEmpty ? item.id : item.url;
      _downloadProgress = null;
      _statusMessage = '${item.baslik} MP3 olarak indiriliyor…';
      _statusIsError = false;
    });

    final itemTitle = item.baslik.isNotEmpty ? item.baslik : 'MP3 İndirme';

    String? galleryExportError;
    try {
      final file = await UnifiedDownloadEngine.instance.download(
        rawUrl: cleanUrl.isNotEmpty ? cleanUrl : item.baslik,
        type: 'mp3',
        preferredTitle: itemTitle,
        onGalleryExportError: (err) {
          galleryExportError = err;
        },
        onProgress: (received, total, progress, speed, status) {
          if (!mounted) return;
          final speedText = speed.isNotEmpty ? ' ($speed)' : '';
          setState(() {
            _downloadProgress = progress;
            _statusMessage = '${item.baslik} indiriliyor…$speedText';
          });
        },
        fallbackResolver: widget.resolver,
        fallbackDownloader: widget.downloader,
      );
      widget.onDownloaded?.call(DownloadKind.audio);
      final fileName = file.path.split(Platform.pathSeparator).last;
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _downloadingUrl = null;
        _downloadProgress = null;
        _statusMessage = galleryExportError != null
            ? 'İndirildi (Galeriye aktarılamadı): $fileName'
            : 'Başarıyla indirildi: $fileName';
        _statusIsError = galleryExportError != null;
      });

      if (galleryExportError != null) {
        showMicroToast(
          context,
          message: 'İndirildi ancak galeriye aktarılamadı: $galleryExportError',
          icon: Icons.warning_amber_rounded,
        );
      } else {
        showMicroToast(
          context,
          message: 'Başarıyla indirildi ve galeriye aktarıldı: $fileName',
          isSuccess: true,
          action: SnackBarAction(
            label: 'GÖRÜNTÜLE',
            textColor: Colors.white,
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => const DownloadsScreen(
                    initialFilter: 'audio',
                  ),
                ),
              );
            },
          ),
        );
      }
    } catch (error) {
      final errorMsg = DownloadExceptionHandler.getFriendlyMessage(
        error,
        context,
      );
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _downloadingUrl = null;
        _downloadProgress = null;
        _statusMessage = errorMsg;
        _statusIsError = true;
      });
      DownloadExceptionHandler.showErrorSnackBar(context, error);
    }
  }

  int _freeQualityIndex(List<VideoQuality> qualities) {
    var lowestIndex = -1;
    for (var i = 0; i < qualities.length; i++) {
      if (qualities[i].height > 0 &&
          (lowestIndex < 0 ||
              qualities[i].height < qualities[lowestIndex].height)) {
        lowestIndex = i;
      }
    }
    return lowestIndex < 0 ? 0 : lowestIndex;
  }

  Future<void> _startDownloadQuality(
    VideoQuality quality, {
    required bool requiresAd,
  }) async {
    if (_selectingQuality || _downloading) return;
    final rawText = _controller.text.trim();
    if (rawText.isEmpty) return;

    final text = evrenselTemizUrl(rawText);
    final parsed = Uri.tryParse(text);
    final isUrl =
        parsed != null &&
        parsed.host.isNotEmpty &&
        (parsed.isScheme('http') || parsed.isScheme('https'));

    if (isUrl && checkAndShowYouTubeRestriction(context, text)) {
      return;
    }

    // Platform doğrulama kontrolü: Her platform yalnızca kendi linkini indirebilir
    if (isUrl && !widget.platform.matchesUrl(text)) {
      setState(() {
        _statusMessage = AppLocalizations.of(context).text('platform_mismatch');
        _statusIsError = true;
      });
      return;
    }

    if (!requiresAd) {
      await _executeDownloadQuality(quality, text, parsed, isUrl);
      return;
    }

    setState(() => _selectingQuality = true);
    try {
      Future<void> startDownload() async {
        if (!mounted) return;
        await _executeDownloadQuality(quality, text, parsed, isUrl);
      }

      final showRewardedAd = widget.showRewardedAd;
      if (showRewardedAd != null) {
        await showRewardedAd(startDownload);
      } else {
        await AdmobService.instance.showRewardedAdOrBypass(
          onRewardEarned: startDownload,
        );
      }
    } finally {
      if (mounted) setState(() => _selectingQuality = false);
    }
  }

  Future<void> _executeDownloadQuality(
    VideoQuality quality,
    String text,
    Uri? parsed,
    bool isUrl,
  ) async {
    final cleanText = evrenselTemizUrl(text);
    final kind = widget.platform.isAudio
        ? DownloadKind.audio
        : DownloadKind.video;

    // Diyalogları Otomatik Kapat (Auto-Dismiss UI)
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }

    _controller.clear();

    // Profesyonel Mikro Bildirim (Micro Toast): 2 saniyelik minimal bildirim
    showMicroToast(
      context,
      message: '${quality.label} hazırlanıyor…',
      isLoading: true,
    );

    setState(() {
      _downloading = true;
      _downloadingHeight = quality.height;
      _downloadProgress = null;
      _statusMessage = '${quality.label} hazırlanıyor…';
      _statusIsError = false;
    });

    final modalDisplayTitle = _preview?.title.trim().isNotEmpty == true
        ? _preview!.title.trim()
        : '${widget.platform.localizedLabel(context)} (${quality.label})';

    String? galleryExportError;
    try {
      final height = quality.height > 0
          ? quality.height
          : (widget.platform.isAudio ? 320 : null);
      final file = await UnifiedDownloadEngine.instance.download(
        rawUrl: cleanText,
        type: widget.platform.isAudio ? 'mp3' : 'video',
        preferredTitle: modalDisplayTitle,
        height: height,
        showDownloadInterstitial: false,
        usePriorityCredits: false,
        onGalleryExportError: (err) {
          galleryExportError = err;
        },
        onProgress: (received, total, progress, speed, status) {
          if (!mounted) return;
          final speedText = speed.isNotEmpty ? ' ($speed)' : '';
          setState(() {
            _downloadProgress = progress;
            _statusMessage = '${quality.label} indiriliyor…$speedText';
          });
        },
        fallbackResolver: widget.resolver,
        qualityResolver: widget.qualityResolver,
        fallbackDownloader: widget.downloader,
      );
      widget.onDownloaded?.call(kind);
      final fileName = file.path.split(Platform.pathSeparator).last;
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _downloadingHeight = null;
        _downloadProgress = null;
        _statusMessage = galleryExportError != null
            ? 'İndirildi (Galeriye aktarılamadı): $fileName'
            : 'Başarıyla indirildi: $fileName';
        _statusIsError = galleryExportError != null;
      });

      if (galleryExportError != null) {
        showMicroToast(
          context,
          message: 'İndirildi ancak galeriye aktarılamadı: $galleryExportError',
          icon: Icons.warning_amber_rounded,
        );
      } else {
        showMicroToast(
          context,
          message: 'Başarıyla indirildi ve galeriye aktarıldı: $fileName',
          isSuccess: true,
          action: SnackBarAction(
            label: 'GÖRÜNTÜLE',
            textColor: Colors.white,
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => DownloadsScreen(
                    initialFilter: kind == DownloadKind.audio ? 'audio' : 'video',
                  ),
                ),
              );
            },
          ),
        );
      }
    } catch (error) {
      final errorMsg = DownloadExceptionHandler.getFriendlyMessage(
        error,
        context,
      );
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _downloadingHeight = null;
        _downloadProgress = null;
        _statusMessage = errorMsg;
        _statusIsError = true;
      });
      DownloadExceptionHandler.showErrorSnackBar(context, error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = widget.platform.gradient;
    final primaryColor = colors.last;
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.88,
      ),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.fromLTRB(20, 16, 20, 24 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 44,
                height: 4,
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Row(
              children: [
                PlatformLogo(platform: widget.platform, size: 44),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.platform.localizedLabel(context),
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF172B3A),
                        ),
                      ),
                      Text(
                        widget.platform.isAudio
                            ? l10n.text('input_music_search')
                            : l10n.text('input_search_or_paste'),
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFF87949D),
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  key: const ValueKey('platform_modal_close_button'),
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(
                    Icons.close_rounded,
                    color: Color(0xFF87949D),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            // Search / Link Input
            TextField(
              controller: _controller,
              focusNode: _focusNode,
              enabled: !_downloading,
              keyboardType: TextInputType.text,
              textInputAction: TextInputAction.search,
              autocorrect: false,
              enableSuggestions: true,
              onSubmitted: (_) =>
                  _searching || _downloading ? null : _handleSearch(),
              decoration: InputDecoration(
                labelText: widget.platform.isAudio
                    ? l10n.text('input_music_search')
                    : l10n.text('input_search_or_paste'),
                hintText: widget.platform.isAudio
                    ? l10n.text('input_enter_link')
                    : widget.platform.hint,
                prefixIcon: Icon(Icons.search_rounded, color: primaryColor),
                suffixIcon: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_controller.text.isNotEmpty)
                      IconButton(
                        icon: const Icon(Icons.clear_rounded, size: 18),
                        onPressed: () {
                          _controller.clear();
                          setState(() {
                            _preview = null;
                            _statusMessage = null;
                          });
                        },
                      ),
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: FilledButton(
                        onPressed: _searching || _downloading
                            ? null
                            : _handleSearch,
                        style: FilledButton.styleFrom(
                          backgroundColor: primaryColor,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        child: _searching
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Text(
                                'ARA',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                      ),
                    ),
                  ],
                ),
                filled: true,
                fillColor: const Color(0xFFF6F8F9),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 14,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide.none,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: const BorderSide(color: Color(0xFFE7ECEF)),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(color: primaryColor, width: 1.5),
                ),
              ),
            ),
            if (_searching) ...[
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: primaryColor.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: primaryColor,
                      ),
                    ),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Text(
                        'İçerik ve çözünürlükler alınıyor…',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (_downloading) ...[
              const SizedBox(height: 16),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: _downloadProgress,
                  minHeight: 6,
                  backgroundColor: primaryColor.withValues(alpha: 0.18),
                  valueColor: AlwaysStoppedAnimation<Color>(primaryColor),
                ),
              ),
            ],
            if (_statusMessage != null) ...[
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: _statusIsError
                      ? const Color(0xFFFFF0EF)
                      : primaryColor.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  _statusMessage!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: _statusIsError
                        ? const Color(0xFF9C2F29)
                        : primaryColor,
                  ),
                ),
              ),
            ],
            // Multi-item Search Results (e.g. MP3 /api/ara response list)
            if (_searchResults.isNotEmpty) ...[
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'ARAMA SONUÇLARI',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.8,
                      color: Color(0xFF74838D),
                    ),
                  ),
                  Text(
                    '${_searchResults.length} sonuç',
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF87949D),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              const Text(
                'İndirmek istediğiniz şarkının kartına veya İNDİR butonuna dokunun',
                style: TextStyle(fontSize: 11.5, color: Color(0xFF87949D)),
              ),
              const SizedBox(height: 12),
              ListView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: _searchResults.length,
                itemBuilder: (context, index) {
                  final item = _searchResults[index];
                  final isItemDownloading =
                      _downloading &&
                      (_downloadingUrl == item.id ||
                          _downloadingUrl == item.url);

                  return Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: isItemDownloading
                            ? primaryColor
                            : const Color(0xFFE2E8EC),
                        width: isItemDownloading ? 1.5 : 1.0,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.03),
                          blurRadius: 8,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: _downloading
                          ? null
                          : () => _startDownloadMusicItem(item),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 42,
                              height: 42,
                              decoration: BoxDecoration(
                                color: primaryColor.withValues(alpha: 0.10),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: isItemDownloading
                                  ? Center(
                                      child: SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: primaryColor,
                                        ),
                                      ),
                                    )
                                  : Icon(
                                      Icons.music_note_rounded,
                                      size: 24,
                                      color: primaryColor,
                                    ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    item.baslik,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                      color: Color(0xFF172B3A),
                                      height: 1.25,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Row(
                                    children: [
                                      if (item.kanal.isNotEmpty) ...[
                                        const Icon(
                                          Icons.person_outline_rounded,
                                          size: 13,
                                          color: Color(0xFF87949D),
                                        ),
                                        const SizedBox(width: 3),
                                        Flexible(
                                          child: Text(
                                            item.kanal,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 11.5,
                                              color: Color(0xFF87949D),
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                      ],
                                      if (item.sure.isNotEmpty) ...[
                                        const Icon(
                                          Icons.timer_outlined,
                                          size: 13,
                                          color: Color(0xFF87949D),
                                        ),
                                        const SizedBox(width: 3),
                                        Text(
                                          item.sure,
                                          style: const TextStyle(
                                            fontSize: 11.5,
                                            color: Color(0xFF87949D),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 10),
                            isItemDownloading
                                ? Column(
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      SizedBox(
                                        width: 80,
                                        child: ClipRRect(
                                          borderRadius: BorderRadius.circular(
                                            4,
                                          ),
                                          child: LinearProgressIndicator(
                                            value: _downloadProgress,
                                            minHeight: 6,
                                            backgroundColor: primaryColor
                                                .withValues(alpha: 0.2),
                                            valueColor:
                                                AlwaysStoppedAnimation<Color>(
                                                  primaryColor,
                                                ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        _downloadProgress != null
                                            ? '%${(_downloadProgress! * 100).round()}'
                                            : '…',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.bold,
                                          color: primaryColor,
                                        ),
                                      ),
                                    ],
                                  )
                                : FilledButton.icon(
                                    onPressed: _downloading
                                        ? null
                                        : () => _startDownloadMusicItem(item),
                                    style: FilledButton.styleFrom(
                                      backgroundColor: primaryColor,
                                      foregroundColor: Colors.white,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 8,
                                      ),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                    ),
                                    icon: const Icon(
                                      Icons.download_rounded,
                                      size: 16,
                                    ),
                                    label: const Text(
                                      'İNDİR',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w800,
                                        letterSpacing: 0.3,
                                      ),
                                    ),
                                  ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ],
            // Content Preview & Resolutions with INDIR buttons beside each
            if (_preview != null) ...[
              const SizedBox(height: 20),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFFF1F5F7),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFFE2E8EC)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _preview!.title.isEmpty
                          ? 'İçerik bulundu'
                          : _preview!.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF172B3A),
                      ),
                    ),
                    if (_preview!.duration != null ||
                        _preview!.uploader != null) ...[
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          if (_preview!.duration != null) ...[
                            const Icon(
                              Icons.timer_outlined,
                              size: 14,
                              color: Color(0xFF87949D),
                            ),
                            const SizedBox(width: 4),
                            Text(
                              _formatDuration(_preview!.duration),
                              style: const TextStyle(
                                fontSize: 12,
                                color: Color(0xFF87949D),
                              ),
                            ),
                            const SizedBox(width: 12),
                          ],
                          if (_preview!.uploader != null) ...[
                            const Icon(
                              Icons.person_outline,
                              size: 14,
                              color: Color(0xFF87949D),
                            ),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                _preview!.uploader!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: Color(0xFF87949D),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                    if (widget.platform.isAudio) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1DB954)
                              .withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Row(
                          children: [
                            Icon(
                              Icons.audiotrack_rounded,
                              size: 15,
                              color: Color(0xFF0E7C4B),
                            ),
                            SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                'Video algılandı · Otomatik olarak MP3 sese dönüştürülüp indirilecek',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: Color(0xFF0E7C4B),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Text(
                widget.platform.isAudio
                    ? 'MP3 SES DÖNÜŞTÜRME SEÇENEKLERİ'
                    : 'ÇÖZÜNÜRLÜK SEÇENEKLERİ',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.8,
                  color: Color(0xFF74838D),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                widget.platform.isAudio
                    ? 'Video içeriği doğrudan MP3 ses dosyası olarak dönüştürülüp indirilir'
                    : 'İstediğiniz kalitenin yanındaki İNDİR butonuna basarak indirebilirsiniz',
                style: const TextStyle(
                  fontSize: 11.5,
                  color: Color(0xFF87949D),
                ),
              ),
              const SizedBox(height: 12),
              ..._qualitiesFor(_preview!).asMap().entries.map((entry) {
                final quality = entry.value;
                final requiresAd =
                    entry.key != _freeQualityIndex(_qualitiesFor(_preview!));
                final isCurrentDownloading =
                    _downloading && _downloadingHeight == quality.height;
                final sizeStr =
                    quality.sizeInBytes != null && quality.sizeInBytes! > 0
                    ? ' · ${formatBytes(quality.sizeInBytes!)}'
                    : '';

                return Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: isCurrentDownloading
                          ? primaryColor
                          : const Color(0xFFE2E8EC),
                      width: isCurrentDownloading ? 1.5 : 1.0,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.03),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: primaryColor.withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(
                          widget.platform.isAudio
                              ? Icons.music_note_rounded
                              : (quality.isBest
                                    ? Icons.star_rounded
                                    : Icons.video_settings_rounded),
                          size: 20,
                          color: primaryColor,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    quality.label,
                                    style: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                      color: Color(0xFF172B3A),
                                    ),
                                  ),
                                ),
                                if (quality.isBest) ...[
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: primaryColor,
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: const Text(
                                      'ÖNERİLEN',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 9,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            if (sizeStr.isNotEmpty)
                              Text(
                                'Yaklaşık boyut$sizeStr',
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  color: Color(0xFF87949D),
                                ),
                              ),
                            if (requiresAd)
                              const Row(
                                children: [
                                  Icon(Icons.ondemand_video_rounded, size: 14),
                                  SizedBox(width: 4),
                                  Text(
                                    'Reklam İzle',
                                    style: TextStyle(fontSize: 11),
                                  ),
                                ],
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      isCurrentDownloading
                          ? Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                SizedBox(
                                  width: 80,
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(4),
                                    child: LinearProgressIndicator(
                                      value: _downloadProgress,
                                      minHeight: 6,
                                      backgroundColor: primaryColor.withValues(
                                        alpha: 0.2,
                                      ),
                                      valueColor: AlwaysStoppedAnimation<Color>(
                                        primaryColor,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  _downloadProgress != null
                                      ? '%${(_downloadProgress! * 100).round()}'
                                      : '…',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                    color: primaryColor,
                                  ),
                                ),
                              ],
                            )
                          : FilledButton.icon(
                              key: ValueKey('quality_${quality.height}'),
                              onPressed: _downloading || _selectingQuality
                                  ? null
                                  : () => _startDownloadQuality(
                                      quality,
                                      requiresAd: requiresAd,
                                    ),
                              style: FilledButton.styleFrom(
                                backgroundColor: primaryColor,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 8,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                              icon: const Icon(
                                Icons.download_rounded,
                                size: 16,
                              ),
                              label: Text(
                                widget.platform.isAudio ? 'MP3 İNDİR' : 'İNDİR',
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.3,
                                ),
                              ),
                            ),
                    ],
                  ),
                );
              }),
            ],
          ],
        ),
      ),
    );
  }
}
