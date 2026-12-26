import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

import 'services/ad_shield_service.dart';
import 'services/download_manager.dart';

class _AdLoadSchedule {
  Duration? lastRequest;
  Duration? retryNotBefore;
  int failures = 0;
  int generation = 0;
  bool scheduled = false;
}

/// VidSave AdMob manager.
class AdmobService {
  AdmobService._()
    : _testLoadTime = null,
      _interstitialLoader = null,
      _rewardedLoader = null,
      _appOpenLoader = null;

  @visibleForTesting
  AdmobService.forTesting(
    this._testLoadTime,
    this._interstitialLoader,
    this._rewardedLoader,
    this._appOpenLoader,
  ) {
    _isInitialized = true;
    _canRequestAds = true;
  }

  static final AdmobService instance = AdmobService._();

  static const bool enableAds = true;

  static const String androidBannerAdUnitId =
      'ca-app-pub-1211474549569251/3960817222';
  static const String _testBannerAdUnitId =
      'ca-app-pub-3940256099942544/6300978111';
  static const String androidInterstitialAdUnitId =
      'ca-app-pub-1211474549569251/6471376590';
  static const String androidRewardedAdUnitId =
      'ca-app-pub-1211474549569251/9158742971';
  static const String androidAppOpenAdUnitId =
      'ca-app-pub-1211474549569251/1051528957';
  static const Duration _appOpenAdCooldown = Duration(minutes: 2);
  static const Duration _minimumLoadInterval = Duration(seconds: 15);

  static const String umpTestDeviceId = String.fromEnvironment(
    'VIDSAVE_UMP_TEST_DEVICE_ID',
  );
  static const String umpDebugGeography = String.fromEnvironment(
    'VIDSAVE_UMP_DEBUG_GEOGRAPHY',
  );

  static DebugGeography? debugGeographyFor(String value) => switch (value) {
    'eea' => DebugGeography.debugGeographyEea,
    'regulated-us' => DebugGeography.debugGeographyRegulatedUsState,
    'other' => DebugGeography.debugGeographyOther,
    _ => null,
  };

  static String get bannerAdUnitId =>
      kReleaseMode ? androidBannerAdUnitId : _testBannerAdUnitId;
  static String get interstitialAdUnitId => androidInterstitialAdUnitId;
  static String get rewardedAdUnitId => androidRewardedAdUnitId;
  static String get appOpenAdUnitId => androidAppOpenAdUnitId;
  static bool get supportsAds => !kIsWeb && Platform.isAndroid;

  RewardedAd? _rewardedAd;
  InterstitialAd? _interstitialAd;
  AppOpenAd? _appOpenAd;
  DateTime? _appOpenLoadTime;
  DateTime? _lastShownTime;
  bool _appOpenRequested = false;
  bool _isShowingAd = false;

  bool _isRewardedLoading = false;
  bool _isInterstitialLoading = false;
  bool _isAppOpenLoading = false;
  bool _disposed = false;
  final Stopwatch _loadClock = Stopwatch()..start();
  final Duration Function()? _testLoadTime;
  final Future<void> Function(InterstitialAdLoadCallback)? _interstitialLoader;
  final Future<void> Function(RewardedAdLoadCallback)? _rewardedLoader;
  final Future<void> Function(AppOpenAdLoadCallback)? _appOpenLoader;
  final _interstitialSchedule = _AdLoadSchedule();
  final _rewardedSchedule = _AdLoadSchedule();
  final _appOpenSchedule = _AdLoadSchedule();
  bool _isShowingFullScreenAd = false;
  Completer<void>? _fullScreenAdDone;
  bool _fullScreenRequestInProgress = false;
  int _permissionRequests = 0;
  int _activeBatches = 0;
  bool _isInitialized = false;
  Future<void>? _initialization;
  Future<void>? _consentUpdate;
  bool _consentGathered = false;
  bool _canRequestAds = false;
  final List<VoidCallback> _pendingLoadedCallbacks = [];
  final List<VoidCallback> _pendingFailedCallbacks = [];

  bool get isInitialized => _isInitialized;
  bool get canRequestAds => _canRequestAds;
  bool get isShowingFullScreenAd =>
      _isShowingFullScreenAd || _fullScreenRequestInProgress;
  bool get canAttemptAppOpen =>
      _isInitialized && _canRequestAds && _appOpenAd != null;

  Future<void> beginPermissionRequest() async {
    _permissionRequests++;
    await initialize();
    final activeAd = _fullScreenAdDone;
    if (activeAd != null) await activeAd.future;
  }

  void endPermissionRequest() => _permissionRequests--;
  void _setFullScreenAdShowing(bool showing) {
    _isShowingFullScreenAd = showing;
    if (showing) {
      _fullScreenAdDone = Completer<void>();
    } else {
      final done = _fullScreenAdDone;
      _fullScreenAdDone = null;
      if (done != null && !done.isCompleted) done.complete();
    }
  }

  bool get _isForeground =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  bool get _hasActiveDownloads =>
      _activeBatches > 0 ||
      DownloadManager.instance.activeTasks.any(
        (task) => task.isDownloading || task.isPaused,
      );
  void beginBatch() => _activeBatches++;
  void endBatch() => _activeBatches--;

  Duration get _loadTime => _testLoadTime?.call() ?? _loadClock.elapsed;

  bool _startLoad(_AdLoadSchedule schedule, Future<void> Function() retry) {
    final now = _loadTime;
    final lastRequest = schedule.lastRequest;
    var allowedAt =
        lastRequest == null ? null : lastRequest + _minimumLoadInterval;
    final retryAt = schedule.retryNotBefore;
    if (retryAt != null && (allowedAt == null || retryAt > allowedAt)) {
      allowedAt = retryAt;
    }
    if (allowedAt != null && now < allowedAt) {
      _scheduleLoad(schedule, allowedAt - now, retry);
      return false;
    }
    schedule.lastRequest = now;
    schedule.scheduled = false;
    schedule.generation++;
    return true;
  }

  void _scheduleLoad(
    _AdLoadSchedule schedule,
    Duration delay,
    Future<void> Function() retry,
  ) {
    if (_disposed || schedule.scheduled) return;
    schedule.scheduled = true;
    final generation = ++schedule.generation;
    unawaited(Future<void>.delayed(delay, () {
      if (_disposed || schedule.generation != generation) return;
      schedule.scheduled = false;
      unawaited(retry());
    }));
  }

  void _loadFailed(_AdLoadSchedule schedule, Future<void> Function() retry) {
    if (_disposed) return;
    if (schedule.failures < 3) schedule.failures++;
    final delay = Duration(seconds: 30 << (schedule.failures - 1));
    schedule.retryNotBefore = _loadTime + delay;
    schedule.scheduled = false;
    schedule.generation++;
    _scheduleLoad(schedule, delay, retry);
  }

  void _loadSucceeded(_AdLoadSchedule schedule) {
    schedule.failures = 0;
    schedule.retryNotBefore = null;
    schedule.scheduled = false;
    schedule.generation++;
  }

  /// Shows an interstitial for a user-initiated download.
  Future<bool> showDownloadInterstitial() => showInterstitialAd();

  /// AdMob SDK başlatma metodu (main.dart veya ilk ihtiyaçta çağrılır)
  Future<void> initialize() async {
    if (_disposed ||
        !enableAds ||
        kIsWeb ||
        !supportsAds ||
        isRunningInTest) {
      return;
    }
    if (!kReleaseMode && umpTestDeviceId.isEmpty) {
      debugPrint('AdmobService: Test cihazı kimliği olmadan debug reklamları kapalı.');
      return;
    }
    final existingInitialization = _initialization;
    if (existingInitialization != null) {
      await existingInitialization;
      return;
    }
    if (_isInitialized) return;

    final initialization = _initializeSdk();
    _initialization = initialization;
    await initialization;
  }

  Future<void> _initializeSdk() async {
    try {
      await WidgetsBinding.instance.endOfFrame;
      await gatherConsentIfRequired();
      if (!_canRequestAds) {
        debugPrint('AdmobService: Reklam isteği için rıza henüz uygun değil.');
        return;
      }

      await MobileAds.instance.updateRequestConfiguration(
        RequestConfiguration(
          testDeviceIds: !kReleaseMode && umpTestDeviceId.isNotEmpty
              ? <String>[umpTestDeviceId]
              : const <String>[],
        ),
      );
      await MobileAds.instance.initialize();
      _isInitialized = true;
      unawaited(loadRewardedAd());
      unawaited(loadInterstitialAd());
      unawaited(loadAppOpenAd());
    } catch (e) {
      _isInitialized = false;
      debugPrint('AdmobService: MobileAds initialize error: $e');
    } finally {
      _initialization = null;
    }
  }

  Future<void> loadInterstitialAd() async {
    if (_disposed ||
        !enableAds ||
        !_isInitialized ||
        !_canRequestAds ||
        _isInterstitialLoading ||
        _interstitialAd != null) {
      return;
    }
    if (!_startLoad(_interstitialSchedule, loadInterstitialAd)) return;

    _isInterstitialLoading = true;
    var completed = false;
    void fail() {
      if (completed) return;
      completed = true;
      _isInterstitialLoading = false;
      _loadFailed(_interstitialSchedule, loadInterstitialAd);
    }

    final callback = InterstitialAdLoadCallback(
      onAdLoaded: (ad) {
        if (completed || _disposed) {
          ad.dispose();
          return;
        }
        completed = true;
        _interstitialAd = ad;
        _isInterstitialLoading = false;
        _loadSucceeded(_interstitialSchedule);
      },
      onAdFailedToLoad: (error) {
        debugPrint('AdmobService: Interstitial yüklenemedi: $error');
        fail();
      },
    );
    try {
      final loader = _interstitialLoader;
      if (loader != null) {
        await loader(callback);
      } else {
        await InterstitialAd.load(
          adUnitId: interstitialAdUnitId,
          request: const AdRequest(),
          adLoadCallback: callback,
        );
      }
    } catch (error, stackTrace) {
      debugPrint(
        'AdmobService: Interstitial yükleme hatası: $error\n$stackTrace',
      );
      fail();
    }
  }

  Future<bool> showInterstitialAd() async {
    if (_fullScreenRequestInProgress || _isShowingFullScreenAd) return false;
    _fullScreenRequestInProgress = true;
    try {
      return await _showInterstitialAd();
    } finally {
      _fullScreenRequestInProgress = false;
    }
  }

  Future<bool> _showInterstitialAd() async {
    if (!enableAds ||
        isRunningInTest ||
        kIsWeb ||
        !_isForeground ||
        _permissionRequests > 0 ||
        _consentUpdate != null) {
      return false;
    }
    // Tıklama kalkanı / sahtekarlık engeli kontrolü
    if (await AdShieldService.instance.isAdBlocked()) {
      debugPrint('AdmobService: Cihaz reklam engeli altında, Interstitial atlandı.');
      return false;
    }
    if (_isShowingFullScreenAd) return false;
    if (!_isInitialized || !_canRequestAds) return false;
    if (!_isForeground ||
        _isShowingFullScreenAd ||
        _permissionRequests > 0 ||
        _consentUpdate != null) {
      return false;
    }

    final ad = _interstitialAd;
    if (ad == null) {
      unawaited(loadInterstitialAd());
      return false;
    }

    _interstitialAd = null;
    _setFullScreenAdShowing(true);
    unawaited(loadInterstitialAd());

    ad.fullScreenContentCallback = FullScreenContentCallback<InterstitialAd>(
      onAdClicked: (ad) {
        debugPrint('AdmobService: Interstitial tıklandı, AdShieldService kaydı alınıyor.');
        unawaited(AdShieldService.instance.registerAdClick());
      },
      onAdDismissedFullScreenContent: (ad) {
        _setFullScreenAdShowing(false);
        ad.dispose();
        unawaited(loadInterstitialAd());
      },
      onAdFailedToShowFullScreenContent: (ad, error) {
        _setFullScreenAdShowing(false);
        debugPrint('AdmobService: Interstitial gösterilemedi: $error');
        ad.dispose();
        unawaited(loadInterstitialAd());
      },
    );
    try {
      await ad.show();
      return true;
    } catch (error, stackTrace) {
      _setFullScreenAdShowing(false);
      debugPrint('Interstitial gösterilemedi: $error\n$stackTrace');
      ad.dispose();
      unawaited(loadInterstitialAd());
      return false;
    }
  }

  /// App Open (Uygulama Açılış) reklamını önceden yükler
  Future<void> loadAppOpenAd() async {
    if (_disposed ||
        !enableAds ||
        !_isInitialized ||
        !_canRequestAds ||
        _isAppOpenLoading ||
        _appOpenAd != null) {
      return;
    }
    if (!_startLoad(_appOpenSchedule, loadAppOpenAd)) return;

    _isAppOpenLoading = true;
    var completed = false;
    void fail() {
      if (completed) return;
      completed = true;
      _isAppOpenLoading = false;
      _loadFailed(_appOpenSchedule, loadAppOpenAd);
    }

    final callback = AppOpenAdLoadCallback(
      onAdLoaded: (ad) {
        if (completed || _disposed) {
          ad.dispose();
          return;
        }
        completed = true;
        _appOpenAd = ad;
        _appOpenLoadTime = DateTime.now();
        _isAppOpenLoading = false;
        _loadSucceeded(_appOpenSchedule);
        debugPrint('AdmobService: App Open reklam yüklendi.');
        if (_appOpenRequested) {
          unawaited(showAppOpenAdIfAvailable());
        }
      },
      onAdFailedToLoad: (error) {
        debugPrint('AdmobService: App Open reklam yüklenemedi: $error');
        fail();
      },
    );
    try {
      final loader = _appOpenLoader;
      if (loader != null) {
        await loader(callback);
      } else {
        await AppOpenAd.load(
          adUnitId: appOpenAdUnitId,
          request: const AdRequest(),
          adLoadCallback: callback,
        );
      }
    } catch (error, stackTrace) {
      debugPrint('AdmobService: loadAppOpenAd exception: $error\n$stackTrace');
      fail();
    }
  }

  /// Uygulama arka plandan ön plana geldiğinde App Open reklamını gösterir.
  Future<bool> showAppOpenAdIfAvailable() async {
    if (_isShowingAd ||
        _fullScreenRequestInProgress ||
        _isShowingFullScreenAd) {
      return false;
    }
    if (_isInAppOpenAdCooldown) {
      _appOpenRequested = false;
      return false;
    }
    _appOpenRequested = true;
    _fullScreenRequestInProgress = true;
    try {
      await initialize();
      return await _showAppOpenAdIfAvailable();
    } finally {
      _fullScreenRequestInProgress = false;
    }
  }

  bool get _isInAppOpenAdCooldown =>
      _lastShownTime != null &&
      DateTime.now().difference(_lastShownTime!) < _appOpenAdCooldown;

  Future<bool> _showAppOpenAdIfAvailable() async {
    if (!enableAds ||
        isRunningInTest ||
        kIsWeb ||
        !_isForeground ||
        _permissionRequests > 0 ||
        _consentUpdate != null) {
      return false;
    }
    if (_isShowingAd || _isInAppOpenAdCooldown) {
      _appOpenRequested = false;
      return false;
    }
    // Tıklama kalkanı / sahtekarlık engeli kontrolü
    if (await AdShieldService.instance.isAdBlocked()) {
      debugPrint('AdmobService: Cihaz reklam engeli altında, App Open atlandı.');
      return false;
    }
    if (_isShowingFullScreenAd) return false;
    if (!_isInitialized || !_canRequestAds) return false;
    if (!_isForeground || _isShowingFullScreenAd ||
        _permissionRequests > 0 || _consentUpdate != null) {
      return false;
    }

    final ad = _appOpenAd;
    if (ad == null) {
      unawaited(loadAppOpenAd());
      return false;
    }

    // Google AdMob politikası: Açılış reklamları maksimum 4 saat geçerlidir
    if (_appOpenLoadTime == null ||
        DateTime.now().difference(_appOpenLoadTime!) >=
            const Duration(hours: 4)) {
      ad.dispose();
      _appOpenAd = null;
      unawaited(loadAppOpenAd());
      return false;
    }

    _appOpenAd = null;
    _appOpenLoadTime = null;
    _appOpenRequested = false;
    _isShowingAd = true;
    _setFullScreenAdShowing(true);
    var didFinishShowing = false;
    void finishShowing({required bool dismissed}) {
      if (didFinishShowing) return;
      didFinishShowing = true;
      if (dismissed) _lastShownTime = DateTime.now();
      _isShowingAd = false;
      _setFullScreenAdShowing(false);
      ad.dispose();
      unawaited(loadAppOpenAd());
    }

    ad.fullScreenContentCallback = FullScreenContentCallback<AppOpenAd>(
      onAdClicked: (ad) {
        debugPrint(
          'AdmobService: App Open tıklandı, AdShieldService kaydı alınıyor.',
        );
        unawaited(AdShieldService.instance.registerAdClick());
      },
      onAdDismissedFullScreenContent: (ad) {
        finishShowing(dismissed: true);
      },
      onAdFailedToShowFullScreenContent: (ad, error) {
        debugPrint('AdmobService: App Open gösterilemedi: $error');
        finishShowing(dismissed: false);
      },
    );
    try {
      await ad.show();
      return true;
    } catch (error, stackTrace) {
      debugPrint('App Open gösterilemedi: $error\n$stackTrace');
      finishShowing(dismissed: false);
      return false;
    }
  }

  @visibleForTesting
  Future<void> showConsentFormIfAvailable() async {
    await ConsentForm.loadAndShowConsentFormIfRequired((formError) {
      if (formError != null) {
        debugPrint(
          'AdmobService: UMP Form gösterim uyarısı: ${formError.message}',
        );
      }
    });
  }

  /// UMP consent is updated before the ads SDK is initialized.
  Future<void> gatherConsentIfRequired() async {
    if (!enableAds || _consentGathered) return;
    final pendingUpdate = _consentUpdate;
    if (pendingUpdate != null) {
      await pendingUpdate;
      return;
    }
    if (isRunningInTest) {
      _consentGathered = true;
      _canRequestAds = true;
      return;
    }
    if (!supportsAds) return;

    final completer = Completer<void>();
    _consentUpdate = completer.future;
    final debugGeography = debugGeographyFor(umpDebugGeography);
    final debugSettings =
        kDebugMode && umpTestDeviceId.isNotEmpty && debugGeography != null
        ? ConsentDebugSettings(
            testIdentifiers: <String>[umpTestDeviceId],
            debugGeography: debugGeography,
          )
        : null;
    final params = ConsentRequestParameters(
      consentDebugSettings: debugSettings,
    );

    try {
      ConsentInformation.instance.requestConsentInfoUpdate(
        params,
        () {
          unawaited(() async {
            try {
              await showConsentFormIfAvailable();
              await _refreshConsentStatus();
            } catch (error, stackTrace) {
              debugPrint(
                'AdmobService: UMP form işlemi başarısız: $error\n$stackTrace',
              );
              await _refreshConsentStatus();
            } finally {
              _consentGathered = true;
              if (!completer.isCompleted) completer.complete();
              _consentUpdate = null;
            }
          }());
        },
        (FormError error) {
          debugPrint(
            'AdmobService: UMP Consent Info güncelleme hatası: ${error.message}',
          );
          unawaited(() async {
            try {
              await _refreshConsentStatus();
            } finally {
              _consentGathered = true;
              if (!completer.isCompleted) completer.complete();
              _consentUpdate = null;
            }
          }());
        },
      );
    } catch (e, stackTrace) {
      debugPrint('AdmobService: UMP SDK çalıştırma hatası: $e\n$stackTrace');
      await _refreshConsentStatus();
      _consentGathered = true;
      _consentUpdate = null;
      if (!completer.isCompleted) completer.complete();
    }

    await completer.future;
  }

  Future<void> _refreshConsentStatus() async {
    final previouslyAllowed = _canRequestAds;
    try {
      _canRequestAds = await ConsentInformation.instance.canRequestAds();
    } catch (error, stackTrace) {
      _canRequestAds = false;
      debugPrint(
        'AdmobService: UMP consent durumu okunamadı: $error\n$stackTrace',
      );
    }
    if (!_disposed && _isInitialized && !previouslyAllowed && _canRequestAds) {
      unawaited(loadInterstitialAd());
      unawaited(loadRewardedAd());
      unawaited(loadAppOpenAd());
    }

    try {
      final requirement = await ConsentInformation.instance
          .getPrivacyOptionsRequirementStatus();
      privacyOptionsRequired.value =
          requirement == PrivacyOptionsRequirementStatus.required;
    } catch (error, stackTrace) {
      debugPrint(
        'AdmobService: UMP gizlilik seçeneği durumu okunamadı: $error\n$stackTrace',
      );
    }
  }

  final ValueNotifier<bool> privacyOptionsRequired = ValueNotifier<bool>(false);

  Future<void> showPrivacyOptionsForm() async {
    if (!enableAds) return;
    await initialize();
    if (!privacyOptionsRequired.value) return;

    final completer = Completer<void>();
    await beginPermissionRequest();
    try {
      await ConsentForm.showPrivacyOptionsForm((formError) {
        if (formError != null) {
          debugPrint(
            'AdmobService: Gizlilik tercihleri formu açılamadı: ${formError.message}',
          );
        }
        unawaited(() async {
          try {
            await _refreshConsentStatus();
            if (_canRequestAds) await initialize();
          } finally {
            if (!completer.isCompleted) completer.complete();
          }
        }());
      });
    } catch (error, stackTrace) {
      debugPrint(
        'AdmobService: Gizlilik tercihleri açılamadı: $error\n$stackTrace',
      );
      if (!completer.isCompleted) completer.completeError(error, stackTrace);
    }
    try {
      await completer.future;
    } finally {
      endPermissionRequest();
    }
  }

  Future<bool> isPrivacyOptionsRequired() async {
    if (!enableAds ||
        kIsWeb ||
        !supportsAds ||
        isRunningInTest) {
      return false;
    }
    await initialize();
    if (!_consentGathered) await gatherConsentIfRequired();
    await _refreshConsentStatus();
    return privacyOptionsRequired.value;
  }

  /// Ödüllü reklamı önceden belleğe yükler (Pre-load)
  Future<void> loadRewardedAd({VoidCallback? onLoaded, VoidCallback? onFailed}) async {
    if (_disposed || !enableAds || !_isInitialized || !_canRequestAds) {
      onFailed?.call();
      return;
    }
    if (_rewardedAd != null) {
      onLoaded?.call();
      return;
    }
    if (_isRewardedLoading) {
      if (onLoaded != null) _pendingLoadedCallbacks.add(onLoaded);
      if (onFailed != null) _pendingFailedCallbacks.add(onFailed);
      return;
    }
    if (!_startLoad(_rewardedSchedule, loadRewardedAd)) {
      onFailed?.call();
      return;
    }
    _isRewardedLoading = true;
    if (onLoaded != null) _pendingLoadedCallbacks.add(onLoaded);
    if (onFailed != null) _pendingFailedCallbacks.add(onFailed);

    var completed = false;
    void fail() {
      if (completed) return;
      completed = true;
      _isRewardedLoading = false;
      _loadFailed(_rewardedSchedule, loadRewardedAd);
      _notifyRewardedFailure();
    }

    final callback = RewardedAdLoadCallback(
      onAdLoaded: (ad) {
        if (completed || _disposed) {
          ad.dispose();
          return;
        }
        completed = true;
        _rewardedAd = ad;
        _isRewardedLoading = false;
        _loadSucceeded(_rewardedSchedule);
        debugPrint('AdmobService: Ödüllü reklam başarıyla yüklendi.');
        final callbacks = List<VoidCallback>.from(_pendingLoadedCallbacks);
        _pendingLoadedCallbacks.clear();
        _pendingFailedCallbacks.clear();
        for (final cb in callbacks) {
          cb();
        }
      },
      onAdFailedToLoad: (error) {
        debugPrint('AdmobService: Ödüllü reklam yükleme hatası: $error');
        fail();
      },
    );
    try {
      final loader = _rewardedLoader;
      if (loader != null) {
        await loader(callback);
      } else {
        await RewardedAd.load(
          adUnitId: rewardedAdUnitId,
          request: const AdRequest(),
          rewardedAdLoadCallback: callback,
        );
      }
    } catch (error, stackTrace) {
      debugPrint('AdmobService: loadRewardedAd exception: $error\n$stackTrace');
      fail();
    }
  }

  void _notifyRewardedFailure() {
    final callbacks = List<VoidCallback>.from(_pendingFailedCallbacks);
    _pendingLoadedCallbacks.clear();
    _pendingFailedCallbacks.clear();
    for (final cb in callbacks) {
      cb();
    }
  }

  Future<void> preloadRewardedAd() async {
    await initialize();
    await loadRewardedAd();
  }

  /// Rewarded-ad download callback.
  ///
  /// - AdShield aktifse reklamı atlayıp indirmeyi sürdürür.
  /// - Aksi hâlde ödüllü reklam tamamlandığında indirmeyi başlatır.
  /// - Test ortamlarında ve web platformunda indirmeyi doğrudan güvenle çalıştırır.
  bool disableAdsForTesting = false;

  /// Test veya widget ortamı tespiti (headless testlerde reklam beklemesini engeller)
  bool get isRunningInTest {
    if (disableAdsForTesting) return true;
    try {
      final binding = WidgetsBinding.instance;
      final typeStr = binding.runtimeType.toString().toLowerCase();
      if (typeStr.contains('test') ||
          typeStr.contains('automated') ||
          typeStr.contains('fake')) {
        return true;
      }
    } catch (_) {}
    return false;
  }

  Future<void> showRewardedAdOrBypass({
    required FutureOr<void> Function() onRewardEarned,
    VoidCallback? onAdDismissedWithoutReward,
  }) async {
    if (!enableAds) {
      await onRewardEarned();
      return;
    }
    // Test veya widget ortamı kontrolü
    if (isRunningInTest || kIsWeb) {
      debugPrint('AdmobService: Test ortamı tespit edildi. Reklam atlandı.');
      await onRewardEarned();
      return;
    }

    if (!_isInitialized || !_canRequestAds || _rewardedAd == null) {
      debugPrint('AdmobService: Ödüllü reklam hazır değil; indirme başlatılıyor.');
      unawaited(preloadRewardedAd());
      await onRewardEarned();
      return;
    }

    final isShieldBlocked = await AdShieldService.instance.isAdBlocked();
    if (isShieldBlocked) {
      debugPrint('AdmobService: AdShield aktif; indirme reklamsız sürdürülüyor.');
      await onRewardEarned();
      return;
    }

    await _presentRewardedAd(
      onRewardEarned: onRewardEarned,
      onAdDismissedWithoutReward: onAdDismissedWithoutReward,
    );
  }

  Future<void> _presentRewardedAd({
    required FutureOr<void> Function() onRewardEarned,
    VoidCallback? onAdDismissedWithoutReward,
  }) async {
    if (!_isForeground ||
        _isShowingFullScreenAd ||
        _fullScreenRequestInProgress ||
        _permissionRequests > 0 ||
        _consentUpdate != null) {
      debugPrint('AdmobService: Ödüllü reklam gösterilemiyor; indirme başlatılıyor.');
      await onRewardEarned();
      return;
    }
    final ad = _rewardedAd;
    if (ad == null) {
      await onRewardEarned();
      return;
    }

    bool earnedReward = false;
    bool finished = false;
    final completer = Completer<void>();
    Future<void>? download;

    void startDownload() {
      download ??= Future<void>.sync(onRewardEarned);
    }

    void finish({required bool failed}) {
      if (finished) return;
      finished = true;
      _setFullScreenAdShowing(false);
      ad.dispose();
      unawaited(loadRewardedAd());
      if (failed) {
        startDownload();
      } else if (!earnedReward) {
        onAdDismissedWithoutReward?.call();
      }
      final pendingDownload = download;
      if (pendingDownload == null) {
        completer.complete();
      } else {
        completer.complete(pendingDownload);
      }
    }

    _rewardedAd = null;
    _setFullScreenAdShowing(true);

    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdClicked: (ad) {
        debugPrint('AdmobService: Rewarded reklam tıklandı, AdShieldService kaydı alınıyor.');
        unawaited(AdShieldService.instance.registerAdClick());
      },
      onAdDismissedFullScreenContent: (ad) {
        finish(failed: false);
      },
      onAdFailedToShowFullScreenContent: (ad, error) {
        debugPrint('AdmobService: Reklam gösterilemedi: $error');
        finish(failed: true);
      },
    );

    try {
      await ad.show(
        onUserEarnedReward: (AdWithoutView ad, RewardItem reward) {
          if (finished || earnedReward) return;
          earnedReward = true;
          startDownload();
        },
      );
    } catch (error, stackTrace) {
      debugPrint('AdmobService: Reklam gösterilemedi: $error\n$stackTrace');
      finish(failed: true);
    }
    await completer.future;
  }

  /// Shows the optional reward ad and grants the reward only on completion.
  Future<bool> showProServerRewardAd({
    required VoidCallback onRewardEarned,
    VoidCallback? onAdDismissedWithoutReward,
    VoidCallback? onAdFailedToLoad,
  }) async {
    if (!enableAds) return false;
    if (isRunningInTest) {
      debugPrint(
        'AdmobService: Test ortamında ödüllü reklam simüle edildi, Pro hak verildi.',
      );
      onRewardEarned();
      return true;
    }

    if (await AdShieldService.instance.isAdBlocked()) {
      debugPrint('AdmobService: AdShield aktif, ödüllü reklam kullanılamıyor.');
      onAdFailedToLoad?.call();
      return false;
    }

    await initialize();
    if (!_isInitialized) {
      onAdFailedToLoad?.call();
      return false;
    }

    if (!_consentGathered) {
      await gatherConsentIfRequired();
    }

    if (!_isForeground ||
        _isShowingFullScreenAd ||
        _fullScreenRequestInProgress ||
        _permissionRequests > 0 ||
        _consentUpdate != null ||
        _hasActiveDownloads) {
      onAdFailedToLoad?.call();
      return false;
    }
    final ad = _rewardedAd;
    if (ad == null) {
      final completer = Completer<bool>();
      loadRewardedAd(
        onLoaded: () {
          if (!completer.isCompleted) {
            completer.complete(
              _presentProServerRewardedAd(
                onRewardEarned: onRewardEarned,
                onAdDismissedWithoutReward: onAdDismissedWithoutReward,
                onAdFailedToLoad: onAdFailedToLoad,
              ),
            );
          }
        },
        onFailed: () {
          if (!completer.isCompleted) {
            completer.complete(false);
            onAdFailedToLoad?.call();
          }
        },
      );
      unawaited(
        Future.delayed(const Duration(seconds: 5), () {
          if (!completer.isCompleted) {
            completer.complete(false);
            onAdFailedToLoad?.call();
          }
        }),
      );
      return completer.future;
    }

    return _presentProServerRewardedAd(
      onRewardEarned: onRewardEarned,
      onAdDismissedWithoutReward: onAdDismissedWithoutReward,
      onAdFailedToLoad: onAdFailedToLoad,
    );
  }

  Future<bool> _presentProServerRewardedAd({
    required VoidCallback onRewardEarned,
    VoidCallback? onAdDismissedWithoutReward,
    VoidCallback? onAdFailedToLoad,
  }) async {
    if (!_isForeground ||
        _isShowingFullScreenAd ||
        _fullScreenRequestInProgress ||
        _permissionRequests > 0 ||
        _consentUpdate != null ||
        _hasActiveDownloads) {
      onAdFailedToLoad?.call();
      return false;
    }
    final ad = _rewardedAd;
    if (ad == null) {
      onAdFailedToLoad?.call();
      return false;
    }

    final completer = Completer<bool>();
    bool earnedReward = false;
    _rewardedAd = null;
    _setFullScreenAdShowing(true);

    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdClicked: (ad) {
        debugPrint('AdmobService: ProServer Rewarded tıklandı, AdShieldService kaydı alınıyor.');
        unawaited(AdShieldService.instance.registerAdClick());
      },
      onAdDismissedFullScreenContent: (ad) {
        _setFullScreenAdShowing(false);
        ad.dispose();
        unawaited(loadRewardedAd());
        if (!earnedReward) {
          onAdDismissedWithoutReward?.call();
        }
        if (!completer.isCompleted) completer.complete(earnedReward);
      },
      onAdFailedToShowFullScreenContent: (ad, error) {
        _setFullScreenAdShowing(false);
        debugPrint('AdmobService: Rewarded reklam gösterilemedi: $error');
        ad.dispose();
        unawaited(loadRewardedAd());
        onAdFailedToLoad?.call();
        if (!completer.isCompleted) completer.complete(false);
      },
    );

    try {
      await ad.show(
        onUserEarnedReward: (AdWithoutView ad, RewardItem reward) {
          debugPrint('AdmobService: Ödüllü reklam tamamlandı.');
          earnedReward = true;
          onRewardEarned();
        },
      );
    } catch (error, stackTrace) {
      debugPrint('Ödüllü reklam gösterilemedi: $error\n$stackTrace');
      if (!completer.isCompleted) {
        _setFullScreenAdShowing(false);
        ad.dispose();
        unawaited(loadRewardedAd());
        onAdFailedToLoad?.call();
        completer.complete(false);
      }
    }

    return completer.future;
  }

  /// Bellek yönetimi: Kaynakları temizle
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final schedule in [
      _interstitialSchedule,
      _rewardedSchedule,
      _appOpenSchedule,
    ]) {
      schedule.generation++;
      schedule.scheduled = false;
    }
    _notifyRewardedFailure();
    _rewardedAd?.dispose();
    _rewardedAd = null;
    _interstitialAd?.dispose();
    _interstitialAd = null;
    _appOpenAd?.dispose();
    _appOpenAd = null;
  }
}
