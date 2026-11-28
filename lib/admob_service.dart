import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'services/ad_frequency_policy.dart';
import 'services/ad_shield_service.dart';
import 'services/download_manager.dart';
import 'services/pro_server_reward_service.dart';
import 'subscription_screen.dart';

/// VidSave AdMob rewarded-ad manager.
///
/// Uses Google's official demo ad units, which always serve test ads. Replace
/// them with the app's own ad unit IDs only when configuring a production
/// release; never click live ads while testing.
class AdmobService {
  AdmobService._() {
    SubscriptionScreen.premiumStatusChanges.addListener(_onPremiumStatusChanged);
  }
  static final AdmobService instance = AdmobService._();

  static const bool enableAds = false;

  /// Google Resmi Android Test Reklam Birimi Kimlikleri (Ad Unit IDs)
  static const String androidBannerAdUnitId =
      'ca-app-pub-3940256099942544/6300978111';
  static const String androidInterstitialAdUnitId =
      'ca-app-pub-3940256099942544/1033173712';
  static const String androidRewardedAdUnitId =
      'ca-app-pub-3940256099942544/5224354917';
  static const String androidNativeAdUnitId =
      'ca-app-pub-3940256099942544/2247696110';
  static const String androidAppOpenAdUnitId =
      'ca-app-pub-3940256099942544/9257395921';

  /// Official Google demo ad units, used only for testing.
  static const Map<String, Map<String, String>> testAdUnitIds = {
    'android': {
      'banner': androidBannerAdUnitId,
      'interstitial': androidInterstitialAdUnitId,
      'rewarded': androidRewardedAdUnitId,
      'native': androidNativeAdUnitId,
      'appOpen': androidAppOpenAdUnitId,
    },
    'ios': {
      'banner': 'ca-app-pub-3940256099942544/2934735716',
      'interstitial': 'ca-app-pub-3940256099942544/4411468910',
      'rewarded': 'ca-app-pub-3940256099942544/1712485313',
      'native': 'ca-app-pub-3940256099942544/3986624511',
      'appOpen': 'ca-app-pub-3940256099942544/5575463023',
    },
  };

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

  static String testAdUnitId(String format) {
    if (kIsWeb) return '';
    final platform = Platform.isIOS ? 'ios' : 'android';
    final adUnitId = testAdUnitIds[platform]?[format];
    if (adUnitId == null) {
      throw ArgumentError.value(format, 'format', 'Unsupported test ad format');
    }
    return adUnitId;
  }

  static String get bannerAdUnitId => testAdUnitId('banner');
  static String get interstitialAdUnitId => testAdUnitId('interstitial');
  static String get rewardedAdUnitId => testAdUnitId('rewarded');
  static String get nativeAdUnitId => testAdUnitId('native');
  static String get appOpenAdUnitId => testAdUnitId('appOpen');

  RewardedAd? _rewardedAd;
  InterstitialAd? _interstitialAd;
  AppOpenAd? _appOpenAd;
  DateTime? _appOpenLoadTime;
  DateTime? _lastInterstitialShownTime;
  DateTime? _lastAppOpenShownTime;
  final Stopwatch _sessionClock = Stopwatch();
  Future<void>? _counterUpdate;
  static const _counterChannel = MethodChannel('vidsave/ad_operation_counter');
  static const _operationCountKey = 'ad_successful_operations';
  static const _interstitialTimeKey = 'ad_last_interstitial_shown';
  static const _appOpenTimeKey = 'ad_last_app_open_shown';

  bool _isLoading = false;
  bool _isLoadingInterstitial = false;
  bool _isLoadingAppOpen = false;
  bool _isShowingFullScreenAd = false;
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
  bool get isShowingFullScreenAd => _isShowingFullScreenAd;

  void startSession() {
    if (!_sessionClock.isRunning) _sessionClock.start();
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

  void _onPremiumStatusChanged() {
    if (SubscriptionScreen.premiumStatusChanges.value == true) {
      dispose();
    } else {
      unawaited(() async {
        await initialize();
        if (_isInitialized && _canRequestAds) {
          unawaited(loadRewardedAd());
          unawaited(loadInterstitialAd());
          unawaited(loadAppOpenAd());
        }
      }());
    }
  }

  Future<bool> hasActiveSubscription() async {
    try {
      return await SubscriptionScreen.readPremiumStatus();
    } catch (error, stackTrace) {
      debugPrint('Premium durumu okunamadı: $error\n$stackTrace');
      return true;
    }
  }

  Future<int> _recordOperationCount() async {
    if (!kIsWeb && Platform.isAndroid && !isRunningInTest) {
      final count = await _counterChannel.invokeMethod<int>('recordSuccess');
      if (count == null) throw StateError('Operation counter returned no value');
      return count;
    }
    final previous = _counterUpdate;
    final done = Completer<void>();
    _counterUpdate = done.future;
    try {
      if (previous != null) await previous;
      final prefs = await SharedPreferences.getInstance();
      final count = (prefs.getInt(_operationCountKey) ?? 0) + 1;
      if (!await prefs.setInt(_operationCountKey, count)) {
        throw StateError('Could not persist successful operation count');
      }
      return count;
    } finally {
      if (identical(_counterUpdate, done.future)) _counterUpdate = null;
      done.complete();
    }
  }

  /// Records a completed operation even if the app is in the background.
  Future<int?> recordSuccessfulOperation({bool showInterstitial = true}) async {
    try {
      final count = await _recordOperationCount();
      final eligible = count % 3 == 0;
      if (eligible && showInterstitial && _isForeground) {
        unawaited(showInterstitialAd(successfulOperations: count));
      }
      return count;
    } catch (error, stackTrace) {
      debugPrint('Reklam işlem sayacı kaydedilemedi: $error\n$stackTrace');
      return null;
    }
  }

  Future<int> _readOperationCount() async {
    if (!kIsWeb && Platform.isAndroid && !isRunningInTest) {
      final count = await _counterChannel.invokeMethod<int>('getCount');
      if (count == null) throw StateError('Operation counter returned no value');
      return count;
    }
    final pendingUpdate = _counterUpdate;
    if (pendingUpdate != null) await pendingUpdate;
    return (await SharedPreferences.getInstance()).getInt(_operationCountKey) ?? 0;
  }

  Future<DateTime?> _readShownTime(String key) async {
    final prefs = await SharedPreferences.getInstance();
    final milliseconds = prefs.getInt(key);
    return milliseconds == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(milliseconds);
  }

  Future<void> _saveShownTime(String key, DateTime time) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!await prefs.setInt(key, time.millisecondsSinceEpoch)) {
        throw StateError('Could not persist ad impression time');
      }
    } catch (error, stackTrace) {
      debugPrint('Reklam gösterim zamanı kaydedilemedi: $error\n$stackTrace');
    }
  }

  /// AdMob SDK başlatma metodu (main.dart veya ilk ihtiyaçta çağrılır)
  Future<void> initialize() async {
    if (!enableAds ||
        kIsWeb ||
        (!Platform.isAndroid && !Platform.isIOS) ||
        isRunningInTest) {
      return;
    }
    if (await hasActiveSubscription()) return;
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
      // Apply request configuration before SDK initialization and before the
      // first ad request.
      await MobileAds.instance.updateRequestConfiguration(
        RequestConfiguration(
          testDeviceIds: kDebugMode && umpTestDeviceId.isNotEmpty
              ? <String>[umpTestDeviceId]
              : const <String>[],
        ),
      );
      if (await hasActiveSubscription()) return;
      await MobileAds.instance.initialize();
      _isInitialized = true;
      await gatherConsentIfRequired();
      if (_canRequestAds && !await hasActiveSubscription()) {
        unawaited(loadRewardedAd());
        unawaited(loadInterstitialAd());
        unawaited(loadAppOpenAd());
      }
    } catch (e) {
      _isInitialized = false;
      debugPrint('AdmobService: MobileAds initialize error: $e');
    } finally {
      _initialization = null;
    }
  }

  Future<void> loadInterstitialAd() async {
    if (!enableAds ||
        !_isInitialized ||
        !_canRequestAds ||
        _isLoadingInterstitial ||
        _interstitialAd != null) {
      return;
    }

    _isLoadingInterstitial = true;
    try {
      if (await hasActiveSubscription()) {
        _isLoadingInterstitial = false;
        return;
      }
      InterstitialAd.load(
        adUnitId: testAdUnitId('interstitial'),
        request: const AdRequest(),
        adLoadCallback: InterstitialAdLoadCallback(
          onAdLoaded: (ad) async {
            if (await hasActiveSubscription()) {
              ad.dispose();
            } else {
              _interstitialAd = ad;
            }
            _isLoadingInterstitial = false;
          },
          onAdFailedToLoad: (error) {
            _isLoadingInterstitial = false;
            debugPrint('AdmobService: Interstitial yüklenemedi: $error');
          },
        ),
      );
    } catch (error, stackTrace) {
      _isLoadingInterstitial = false;
      debugPrint(
        'AdmobService: Interstitial yükleme hatası: $error\n$stackTrace',
      );
    }
  }

  Future<bool> showInterstitialAd({int successfulOperations = 0}) async {
    if (!enableAds ||
        isRunningInTest ||
        kIsWeb ||
        !_isForeground ||
        !_sessionClock.isRunning ||
        await checkIsPremium()) {
      return false;
    }
    // Tıklama kalkanı / sahtekarlık engeli kontrolü
    if (await AdShieldService.instance.isAdBlocked()) {
      debugPrint('AdmobService: Cihaz reklam engeli altında, Interstitial atlandı.');
      return false;
    }
    if (_isShowingFullScreenAd) return false;
    if (!_isInitialized || !_canRequestAds) return false;
    try {
      _lastInterstitialShownTime ??= await _readShownTime(_interstitialTimeKey);
    } catch (error, stackTrace) {
      debugPrint('Interstitial zamanı okunamadı: $error\n$stackTrace');
      return false;
    }
    if (!AdFrequencyPolicy.canShowInterstitial(
      successfulOperations: successfulOperations,
      sinceLaunch: _sessionClock.elapsed,
      now: DateTime.now(),
      lastShown: _lastInterstitialShownTime,
    )) {
      return false;
    }
    if (await checkIsPremium()) return false;
    try {
      if (await _readOperationCount() != successfulOperations) return false;
    } catch (error, stackTrace) {
      debugPrint('Reklam işlem sayacı okunamadı: $error\n$stackTrace');
      return false;
    }
    if (!_isForeground || _isShowingFullScreenAd || _hasActiveDownloads) {
      return false;
    }

    final ad = _interstitialAd;
    if (ad == null) {
      unawaited(loadInterstitialAd());
      return false;
    }

    _interstitialAd = null;
    _isShowingFullScreenAd = true;
    final completer = Completer<bool>();

    ad.fullScreenContentCallback = FullScreenContentCallback<InterstitialAd>(
      onAdShowedFullScreenContent: (ad) {
        final now = DateTime.now();
        _lastInterstitialShownTime = now;
        unawaited(_saveShownTime(_interstitialTimeKey, now));
      },
      onAdClicked: (ad) {
        debugPrint('AdmobService: Interstitial tıklandı, AdShieldService kaydı alınıyor.');
        unawaited(AdShieldService.instance.registerAdClick());
      },
      onAdDismissedFullScreenContent: (ad) {
        _isShowingFullScreenAd = false;
        ad.dispose();
        unawaited(loadInterstitialAd());
        if (!completer.isCompleted) completer.complete(true);
      },
      onAdFailedToShowFullScreenContent: (ad, error) {
        _isShowingFullScreenAd = false;
        debugPrint('AdmobService: Interstitial gösterilemedi: $error');
        ad.dispose();
        unawaited(loadInterstitialAd());
        if (!completer.isCompleted) completer.complete(false);
      },
    );
    try {
      await ad.show();
    } catch (error, stackTrace) {
      _isShowingFullScreenAd = false;
      debugPrint('Interstitial gösterilemedi: $error\n$stackTrace');
      ad.dispose();
      unawaited(loadInterstitialAd());
      if (!completer.isCompleted) completer.complete(false);
    }
    return completer.future;
  }

  /// App Open (Uygulama Açılış) reklamını önceden yükler
  Future<void> loadAppOpenAd() async {
    if (!enableAds ||
        !_isInitialized ||
        !_canRequestAds ||
        _isLoadingAppOpen ||
        _appOpenAd != null) {
      return;
    }

    _isLoadingAppOpen = true;
    try {
      if (await hasActiveSubscription()) {
        _isLoadingAppOpen = false;
        return;
      }
      AppOpenAd.load(
        adUnitId: testAdUnitId('appOpen'),
        request: const AdRequest(),
        adLoadCallback: AppOpenAdLoadCallback(
          onAdLoaded: (ad) async {
            if (await hasActiveSubscription()) {
              ad.dispose();
            } else {
              _appOpenAd = ad;
              _appOpenLoadTime = DateTime.now();
            }
            _isLoadingAppOpen = false;
            debugPrint('AdmobService: App Open reklam yüklendi.');
          },
          onAdFailedToLoad: (error) {
            _isLoadingAppOpen = false;
            _appOpenAd = null;
            debugPrint('AdmobService: App Open reklam yüklenemedi: $error');
          },
        ),
      );
    } catch (e) {
      _isLoadingAppOpen = false;
      debugPrint('AdmobService: loadAppOpenAd exception: $e');
    }
  }

  /// Uygulama arka plandan ön plana geldiğinde App Open reklamını gösterir.
  Future<bool> showAppOpenAdIfAvailable() async {
    if (!enableAds ||
        isRunningInTest ||
        kIsWeb ||
        !_isForeground ||
        await checkIsPremium()) {
      return false;
    }
    // Tıklama kalkanı / sahtekarlık engeli kontrolü
    if (await AdShieldService.instance.isAdBlocked()) {
      debugPrint('AdmobService: Cihaz reklam engeli altında, App Open atlandı.');
      return false;
    }
    if (_isShowingFullScreenAd) return false;
    if (!_isInitialized || !_canRequestAds) return false;
    try {
      _lastAppOpenShownTime ??= await _readShownTime(_appOpenTimeKey);
    } catch (error, stackTrace) {
      debugPrint('App Open zamanı okunamadı: $error\n$stackTrace');
      return false;
    }
    if (!AdFrequencyPolicy.canShowAppOpen(DateTime.now(), _lastAppOpenShownTime)) {
      return false;
    }
    if (await checkIsPremium()) return false;
    if (!_isForeground || _isShowingFullScreenAd || _hasActiveDownloads) {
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
    _isShowingFullScreenAd = true;
    final completer = Completer<bool>();

    ad.fullScreenContentCallback = FullScreenContentCallback<AppOpenAd>(
      onAdShowedFullScreenContent: (ad) {
        final now = DateTime.now();
        _lastAppOpenShownTime = now;
        unawaited(_saveShownTime(_appOpenTimeKey, now));
      },
      onAdClicked: (ad) {
        debugPrint('AdmobService: App Open tıklandı, AdShieldService kaydı alınıyor.');
        unawaited(AdShieldService.instance.registerAdClick());
      },
      onAdDismissedFullScreenContent: (ad) {
        _isShowingFullScreenAd = false;
        ad.dispose();
        unawaited(loadAppOpenAd());
        if (!completer.isCompleted) completer.complete(true);
      },
      onAdFailedToShowFullScreenContent: (ad, error) {
        _isShowingFullScreenAd = false;
        debugPrint('AdmobService: App Open gösterilemedi: $error');
        ad.dispose();
        unawaited(loadAppOpenAd());
        if (!completer.isCompleted) completer.complete(false);
      },
    );
    try {
      await ad.show();
    } catch (error, stackTrace) {
      _isShowingFullScreenAd = false;
      debugPrint('App Open gösterilemedi: $error\n$stackTrace');
      ad.dispose();
      unawaited(loadAppOpenAd());
      if (!completer.isCompleted) completer.complete(false);
    }
    return completer.future;
  }

  /// Avrupa Birliği (GDPR) ve UMP SDK Kullanıcı Rızası (Consent Form) Yönetimi
  ///
  /// Kullanıcı AB/AEA veya rıza gerektiren bir bölgedeyse Google'ın resmi
  /// onay formunu (Consent Form) ekrana getirir. Onay alındıktan sonra
  /// reklam motorunun başlatılmasını ve ödüllü reklamın güvenle yüklenmesini sağlar.
  Future<void> gatherConsentIfRequired() async {
    if (!enableAds || _consentGathered) return;
    final pendingUpdate = _consentUpdate;
    if (pendingUpdate != null) {
      await pendingUpdate;
      return;
    }
    if (isRunningInTest || kIsWeb) {
      _consentGathered = true;
      _canRequestAds = true;
      return;
    }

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
              await ConsentForm.loadAndShowConsentFormIfRequired((formError) {
                if (formError != null) {
                  debugPrint(
                    'AdmobService: UMP Form gösterim uyarısı: ${formError.message}',
                  );
                }
              });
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
    try {
      _canRequestAds = await ConsentInformation.instance.canRequestAds();
    } catch (error, stackTrace) {
      _canRequestAds = false;
      debugPrint(
        'AdmobService: UMP consent durumu okunamadı: $error\n$stackTrace',
      );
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
    try {
      await ConsentForm.showPrivacyOptionsForm((formError) {
        if (formError != null) {
          debugPrint(
            'AdmobService: Gizlilik tercihleri formu açılamadı: ${formError.message}',
          );
        }
        unawaited(() async {
          await _refreshConsentStatus();
          if (_canRequestAds) unawaited(loadRewardedAd());
          if (!completer.isCompleted) completer.complete();
        }());
      });
    } catch (error, stackTrace) {
      debugPrint(
        'AdmobService: Gizlilik tercihleri açılamadı: $error\n$stackTrace',
      );
      if (!completer.isCompleted) completer.completeError(error, stackTrace);
    }
    await completer.future;
  }

  Future<bool> isPrivacyOptionsRequired() async {
    if (!enableAds ||
        kIsWeb ||
        (!Platform.isAndroid && !Platform.isIOS) ||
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
    if (!enableAds || !_isInitialized || !_canRequestAds) {
      onFailed?.call();
      return;
    }
    if (_rewardedAd != null) {
      onLoaded?.call();
      return;
    }
    if (_isLoading) {
      if (onLoaded != null) _pendingLoadedCallbacks.add(onLoaded);
      if (onFailed != null) _pendingFailedCallbacks.add(onFailed);
      return;
    }
    _isLoading = true;
    if (onLoaded != null) _pendingLoadedCallbacks.add(onLoaded);
    if (onFailed != null) _pendingFailedCallbacks.add(onFailed);

    try {
      if (await hasActiveSubscription()) {
        _isLoading = false;
        final callbacks = List<VoidCallback>.from(_pendingFailedCallbacks);
        _pendingLoadedCallbacks.clear();
        _pendingFailedCallbacks.clear();
        for (final cb in callbacks) {
          cb();
        }
        return;
      }
      RewardedAd.load(
        adUnitId: rewardedAdUnitId,
        request: const AdRequest(),
        rewardedAdLoadCallback: RewardedAdLoadCallback(
          onAdLoaded: (ad) async {
            if (await hasActiveSubscription()) {
              ad.dispose();
              _isLoading = false;
              final callbacks = List<VoidCallback>.from(_pendingFailedCallbacks);
              _pendingLoadedCallbacks.clear();
              _pendingFailedCallbacks.clear();
              for (final cb in callbacks) {
                cb();
              }
              return;
            }
            _rewardedAd = ad;
            _isLoading = false;
            debugPrint('AdmobService: Ödüllü reklam başarıyla yüklendi.');
            final callbacks = List<VoidCallback>.from(_pendingLoadedCallbacks);
            _pendingLoadedCallbacks.clear();
            _pendingFailedCallbacks.clear();
            for (final cb in callbacks) {
              cb();
            }
          },
          onAdFailedToLoad: (error) {
            _rewardedAd = null;
            _isLoading = false;
            debugPrint('AdmobService: Ödüllü reklam yükleme hatası: $error');
            final callbacks = List<VoidCallback>.from(_pendingFailedCallbacks);
            _pendingLoadedCallbacks.clear();
            _pendingFailedCallbacks.clear();
            for (final cb in callbacks) {
              cb();
            }
          },
        ),
      );
    } catch (e) {
      _isLoading = false;
      debugPrint('AdmobService: loadRewardedAd exception: $e');
      final callbacks = List<VoidCallback>.from(_pendingFailedCallbacks);
      _pendingLoadedCallbacks.clear();
      _pendingFailedCallbacks.clear();
      for (final cb in callbacks) {
        cb();
      }
    }
  }

  /// Kullanıcının aktif Premium üyeliği veya Pro indirme kredisi olup olmadığını sorgular
  Future<bool> checkIsPremium() async {
    try {
      final isSubscribed = await SubscriptionScreen.readPremiumStatus();
      if (isSubscribed) return true;
      final credits = await ProServerRewardService.instance.getCredits();
      return credits > 0;
    } catch (error, stackTrace) {
      debugPrint('Premium / Pro kredi durumu okunamadı: $error\n$stackTrace');
      return true;
    }
  }

  /// Premium Filtreli İndirme Tetikleyicisi
  ///
  /// - `isPremium == true` ise: AdMob'u tamamen bypass ederek doğrudan `onRewardEarned` callback'ini çağırır.
  /// - `isPremium == false` ise: Ödüllü reklamı gösterir. Kullanıcı reklamı sonuna kadar izlediğinde
  ///   (`onUserEarnedReward`), indirmeyi başlatır.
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

    final isPremium = await checkIsPremium();

    // 1. PREMIUM VEYA TIKLAMA KALKANI BYPASS:
    // Ücretli abone ise VEYA 1 saatte 3 kez tıklama yaptığı için cihaz 3 saat ceza kalkanındaysa reklamı tamamen atla
    final isShieldBlocked = await AdShieldService.instance.isAdBlocked();
    if (isPremium || isShieldBlocked) {
      debugPrint(
        'AdmobService: ${isPremium ? 'Premium aktif' : 'AdShield kalkanı aktif (3 saat engel)'}. AdMob bypass edildi, indirme başlatılıyor.',
      );
      await onRewardEarned();
      return;
    }

    await initialize();
    if (!_isInitialized) {
      await onRewardEarned();
      return;
    }

    // 2. ÜCRETSİZ / GİRİŞ YAPMAMIŞ KULLANICI:
    // GDPR / UMP kullanıcı rızası henüz alınmadıysa öncelikle rıza formunu tamamla
    if (!_consentGathered) {
      await gatherConsentIfRequired();
    }

    if (_rewardedAd == null) {
      // Reklam önceden yüklenmemişse yüklemeyi dene (azami 4 sn bekle)
      // Kullanıcı deneyimi için zaman aşımına uğrarsa indirmeye devam et
      final completer = Completer<void>();
      loadRewardedAd(
        onLoaded: () {
          if (!completer.isCompleted) {
            completer.complete();
            unawaited(_presentRewardedAd(
              onRewardEarned: onRewardEarned,
              onAdDismissedWithoutReward: onAdDismissedWithoutReward,
                ));
          }
        },
        onFailed: () async {
          if (!completer.isCompleted) {
            completer.complete();
            debugPrint(
              'AdmobService: Reklam yüklenemedi, kullanıcı bekletilmeden indirmeye devam ediliyor.',
            );
            await onRewardEarned();
          }
        },
      );

      // Maksimum 4 saniye bekle; eğer ağ yavaşsa ve reklam yüklenemezse kullanıcıyı kilitleme
      unawaited(
        Future.delayed(const Duration(seconds: 4), () async {
          if (!completer.isCompleted) {
            completer.complete();
            debugPrint(
              'AdmobService: Reklam yükleme zaman aşımı (4 sn), indirme başlatılıyor.',
            );
            await onRewardEarned();
          }
        }),
      );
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
    if (await checkIsPremium() ||
        !_isForeground ||
        _isShowingFullScreenAd ||
        _hasActiveDownloads) {
      await onRewardEarned();
      return;
    }
    final ad = _rewardedAd;
    if (ad == null) {
      await onRewardEarned();
      return;
    }

    bool earnedReward = false;
    _rewardedAd = null;
    _isShowingFullScreenAd = true;

    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdClicked: (ad) {
        debugPrint('AdmobService: Rewarded reklam tıklandı, AdShieldService kaydı alınıyor.');
        unawaited(AdShieldService.instance.registerAdClick());
      },
      onAdDismissedFullScreenContent: (ad) {
        _isShowingFullScreenAd = false;
        ad.dispose();
        _rewardedAd = null;
        unawaited(loadRewardedAd());
        if (!earnedReward) {
          onAdDismissedWithoutReward?.call();
        }
      },
      onAdFailedToShowFullScreenContent: (ad, error) {
        _isShowingFullScreenAd = false;
        debugPrint('AdmobService: Reklam gösterilemedi: $error');
        ad.dispose();
        _rewardedAd = null;
        unawaited(loadRewardedAd());
        // Reklam gösterim hatasında da indirmeyi bloke etme
        onRewardEarned();
      },
    );

    ad.show(
      onUserEarnedReward: (AdWithoutView ad, RewardItem reward) async {
        debugPrint(
          'AdmobService: Kullanıcı reklamı sonuna kadar izledi, indirme başlatılıyor.',
        );
        earnedReward = true;
        await onRewardEarned();
      },
    );
  }

  /// Kullanıcı "1 Kısa Video İzle, 3 İndirme Boyunca Pro Sunucuyu Aktif Et!" butonuna
  /// bastığında ödüllü reklamı gösterir. Kullanıcı videoyu sonuna kadar izlediğinde
  /// [onRewardEarned] geri çağrısını çalıştırır.
  Future<bool> showProServerRewardAd({
    required VoidCallback onRewardEarned,
    VoidCallback? onAdDismissedWithoutReward,
    VoidCallback? onAdFailedToLoad,
  }) async {
    if (!enableAds) return false;
    if (isRunningInTest || kIsWeb) {
      debugPrint(
        'AdmobService: Test ortamında ödüllü reklam simüle edildi, Pro hak verildi.',
      );
      onRewardEarned();
      return true;
    }

    if (await hasActiveSubscription()) return false;
    // Tıklama kalkanı kontrolü: Cihaz kalkan altındaysa kullanıcıyı bekletmeden Pro hak tanı
    if (await AdShieldService.instance.isAdBlocked()) {
      debugPrint('AdmobService: AdShield aktif, Pro sunucu ödülü doğrudan verildi.');
      onRewardEarned();
      return true;
    }

    await initialize();
    if (!_isInitialized) {
      onAdFailedToLoad?.call();
      return false;
    }

    if (!_consentGathered) {
      await gatherConsentIfRequired();
    }

    if (await hasActiveSubscription() ||
        !_isForeground ||
        _isShowingFullScreenAd ||
        _hasActiveDownloads) {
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
    );
  }

  Future<bool> _presentProServerRewardedAd({
    required VoidCallback onRewardEarned,
    VoidCallback? onAdDismissedWithoutReward,
  }) async {
    if (await hasActiveSubscription() ||
        !_isForeground ||
        _isShowingFullScreenAd ||
        _hasActiveDownloads) {
      return false;
    }
    final ad = _rewardedAd;
    if (ad == null) return false;

    final completer = Completer<bool>();
    bool earnedReward = false;
    _rewardedAd = null;
    _isShowingFullScreenAd = true;

    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdClicked: (ad) {
        debugPrint('AdmobService: ProServer Rewarded tıklandı, AdShieldService kaydı alınıyor.');
        unawaited(AdShieldService.instance.registerAdClick());
      },
      onAdDismissedFullScreenContent: (ad) {
        _isShowingFullScreenAd = false;
        ad.dispose();
        _rewardedAd = null;
        unawaited(loadRewardedAd());
        if (!earnedReward) {
          onAdDismissedWithoutReward?.call();
        }
        if (!completer.isCompleted) completer.complete(earnedReward);
      },
      onAdFailedToShowFullScreenContent: (ad, error) {
        _isShowingFullScreenAd = false;
        debugPrint('AdmobService: Rewarded reklam gösterilemedi: $error');
        ad.dispose();
        _rewardedAd = null;
        unawaited(loadRewardedAd());
        if (!completer.isCompleted) completer.complete(false);
      },
    );

    ad.show(
      onUserEarnedReward: (AdWithoutView ad, RewardItem reward) {
        debugPrint(
          'AdmobService: Kullanıcı ödüllü videoyu sonuna kadar izledi, Pro ödülü onaylandı.',
        );
        earnedReward = true;
        onRewardEarned();
      },
    );

    return completer.future;
  }

  /// Bellek yönetimi: Kaynakları temizle
  void dispose() {
    _rewardedAd?.dispose();
    _rewardedAd = null;
    _interstitialAd?.dispose();
    _interstitialAd = null;
    _appOpenAd?.dispose();
    _appOpenAd = null;
  }
}
