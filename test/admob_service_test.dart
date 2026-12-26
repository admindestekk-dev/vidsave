import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vid_downloader_app/admob_banner_widget.dart';
import 'package:vid_downloader_app/admob_native_ad_widget.dart';
import 'package:vid_downloader_app/admob_service.dart';
import 'package:vid_downloader_app/services/pro_server_reward_service.dart';
import 'package:vid_downloader_app/services/unified_download_engine.dart';
import 'package:vid_downloader_app/widgets/pro_server_reward_card.dart';

class _LoadError extends Fake implements LoadAdError {}

class _Interstitial extends Fake implements InterstitialAd {
  @override
  FullScreenContentCallback<InterstitialAd>? fullScreenContentCallback;

  @override
  Future<void> show() async {}

  @override
  Future<void> dispose() async {}
}

class _Rewarded extends Fake implements RewardedAd {
  bool disposed = false;

  @override
  FullScreenContentCallback<RewardedAd>? fullScreenContentCallback;

  @override
  Future<void> show({required OnUserEarnedRewardCallback onUserEarnedReward}) async {}

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

class _AppOpen extends Fake implements AppOpenAd {
  bool disposed = false;

  @override
  FullScreenContentCallback<AppOpenAd>? fullScreenContentCallback;

  @override
  Future<void> show() async {}

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

class _TestAdmobService extends AdmobService {
  _TestAdmobService(super.now, super.interstitial, super.rewarded, super.appOpen)
      : super.forTesting();

  @override
  bool get isRunningInTest => false;
}

class _LoadHarness {
  Duration now = Duration.zero;
  final interstitial = <InterstitialAdLoadCallback>[];
  final rewarded = <RewardedAdLoadCallback>[];
  final appOpen = <AppOpenAdLoadCallback>[];
  late final AdmobService service = _TestAdmobService(
    () => now,
    (callback) async => interstitial.add(callback),
    (callback) async => rewarded.add(callback),
    (callback) async => appOpen.add(callback),
  );

  Future<void> loadAll() async {
    await service.loadInterstitialAd();
    await service.loadRewardedAd();
    await service.loadAppOpenAd();
  }

  void failAll() {
    final error = _LoadError();
    interstitial.last.onAdFailedToLoad(error);
    rewarded.last.onAdFailedToLoad(error);
    appOpen.last.onAdFailedToLoad(error);
  }

  Future<void> advance(WidgetTester tester, int seconds) async {
    now += Duration(seconds: seconds);
    await tester.pump(Duration(seconds: seconds));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AdmobService Architecture Tests', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
    });

    test('debug banner requests the official Google test unit', () {
      expect(
        AdmobService.bannerAdUnitId,
        'ca-app-pub-3940256099942544/6300978111',
      );
    });

    testWidgets('deduplicates in-flight and already loaded requests per ad type', (
      tester,
    ) async {
      final harness = _LoadHarness();
      await harness.loadAll();
      await harness.loadAll();
      expect(harness.interstitial, hasLength(1));
      expect(harness.rewarded, hasLength(1));
      expect(harness.appOpen, hasLength(1));

      harness.interstitial.single.onAdLoaded(_Interstitial());
      harness.rewarded.single.onAdLoaded(_Rewarded());
      harness.appOpen.single.onAdLoaded(_AppOpen());
      await harness.loadAll();
      expect(harness.interstitial, hasLength(1));
      expect(harness.rewarded, hasLength(1));
      expect(harness.appOpen, hasLength(1));
      harness.service.dispose();
    });

    testWidgets('retries each ad after 30, 60 and at most 120 seconds', (
      tester,
    ) async {
      final harness = _LoadHarness();
      await harness.service.loadInterstitialAd();
      harness.interstitial.single.onAdFailedToLoad(_LoadError());
      await harness.service.loadRewardedAd();
      await harness.service.loadAppOpenAd();
      harness.rewarded.single.onAdFailedToLoad(_LoadError());
      harness.appOpen.single.onAdFailedToLoad(_LoadError());

      for (final (delay, count) in [(30, 2), (60, 3), (120, 4), (120, 5)]) {
        await harness.loadAll();
        await harness.advance(tester, delay - 1);
        await harness.loadAll();
        expect(harness.interstitial, hasLength(count - 1));
        expect(harness.rewarded, hasLength(count - 1));
        expect(harness.appOpen, hasLength(count - 1));
        await harness.advance(tester, 1);
        expect(harness.interstitial, hasLength(count));
        expect(harness.rewarded, hasLength(count));
        expect(harness.appOpen, hasLength(count));
        if (count < 5) harness.failAll();
      }
      harness.service.dispose();
    });

    testWidgets('success resets retry delay and consumed ads wait 15 seconds', (
      tester,
    ) async {
      final previousState = tester.binding.lifecycleState;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      addTearDown(() {
        if (previousState != null) {
          tester.binding.handleAppLifecycleStateChanged(previousState);
        }
      });
      final harness = _LoadHarness();
      await harness.service.loadInterstitialAd();
      harness.interstitial.last.onAdFailedToLoad(_LoadError());
      await harness.advance(tester, 30);
      harness.interstitial.last.onAdFailedToLoad(_LoadError());
      await harness.advance(tester, 60);
      final ad = _Interstitial();
      harness.interstitial.last.onAdLoaded(ad);

      final shown = harness.service.showInterstitialAd();
      await tester.pump();
      expect(await shown, isTrue);
      ad.fullScreenContentCallback!.onAdDismissedFullScreenContent!(ad);
      await harness.advance(tester, 14);
      expect(harness.interstitial, hasLength(3));
      await harness.advance(tester, 1);
      expect(harness.interstitial, hasLength(4));

      harness.interstitial.last.onAdFailedToLoad(_LoadError());
      await harness.advance(tester, 29);
      expect(harness.interstitial, hasLength(4));
      await harness.advance(tester, 1);
      expect(harness.interstitial, hasLength(5));
      harness.service.dispose();
    });

    testWidgets('rewarded callers fail promptly during backoff', (tester) async {
      final harness = _LoadHarness();
      var failures = 0;
      await harness.service.loadRewardedAd(onFailed: () => failures++);
      await harness.service.loadRewardedAd(onFailed: () => failures++);
      expect(harness.rewarded, hasLength(1));
      harness.rewarded.single.onAdFailedToLoad(_LoadError());
      expect(failures, 2);

      await harness.service.loadRewardedAd(onFailed: () => failures++);
      expect(failures, 3);
      expect(harness.rewarded, hasLength(1));
      await harness.advance(tester, 30);
      expect(harness.rewarded, hasLength(2));
      harness.service.dispose();
    });

    testWidgets('an asynchronous load exception also observes backoff', (
      tester,
    ) async {
      var now = Duration.zero;
      var requests = 0;
      var failures = 0;
      final service = _TestAdmobService(
        () => now,
        (_) async {},
        (_) async {
          requests++;
          throw StateError('Load failed');
        },
        (_) async {},
      );
      await service.loadRewardedAd(onFailed: () => failures++);
      await service.loadRewardedAd(onFailed: () => failures++);
      expect(requests, 1);
      expect(failures, 2);
      now += const Duration(seconds: 29);
      await tester.pump(const Duration(seconds: 29));
      expect(requests, 1);
      now += const Duration(seconds: 1);
      await tester.pump(const Duration(seconds: 1));
      expect(requests, 2);
      service.dispose();
      await tester.pump(const Duration(seconds: 60));
    });

    testWidgets('app-open display lock survives scheduled reloads', (
      tester,
    ) async {
      final previousState = tester.binding.lifecycleState;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      addTearDown(() {
        if (previousState != null) {
          tester.binding.handleAppLifecycleStateChanged(previousState);
        }
      });
      final harness = _LoadHarness();
      await harness.service.loadAppOpenAd();
      final ad = _AppOpen();
      harness.appOpen.single.onAdLoaded(ad);
      final shown = harness.service.showAppOpenAdIfAvailable();
      await tester.pump();
      expect(await shown, isTrue);
      expect(await harness.service.showAppOpenAdIfAvailable(), isFalse);
      ad.fullScreenContentCallback!.onAdDismissedFullScreenContent!(ad);
      await harness.advance(tester, 14);
      expect(harness.appOpen, hasLength(1));
      await harness.advance(tester, 1);
      expect(harness.appOpen, hasLength(2));
      harness.service.dispose();
    });

    testWidgets('consumed rewarded ads wait 15 seconds before reloading', (
      tester,
    ) async {
      final previousState = tester.binding.lifecycleState;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      addTearDown(() {
        if (previousState != null) {
          tester.binding.handleAppLifecycleStateChanged(previousState);
        }
      });
      final harness = _LoadHarness();
      await harness.service.loadRewardedAd();
      final ad = _Rewarded();
      harness.rewarded.single.onAdLoaded(ad);
      var downloads = 0;
      final shown = harness.service.showRewardedAdOrBypass(
        onRewardEarned: () => downloads++,
      );
      await tester.pump();
      ad.fullScreenContentCallback!.onAdDismissedFullScreenContent!(ad);
      await shown;
      expect(downloads, 0);
      await harness.advance(tester, 14);
      expect(harness.rewarded, hasLength(1));
      await harness.advance(tester, 1);
      expect(harness.rewarded, hasLength(2));
      harness.service.dispose();
    });

    testWidgets('dispose prevents delayed retries and disposes late ads', (
      tester,
    ) async {
      final harness = _LoadHarness();
      await harness.loadAll();
      harness.interstitial.last.onAdFailedToLoad(_LoadError());
      harness.service.dispose();
      final rewarded = _Rewarded();
      final appOpen = _AppOpen();
      harness.rewarded.last.onAdLoaded(rewarded);
      harness.appOpen.last.onAdLoaded(appOpen);
      expect(rewarded.disposed, isTrue);
      expect(appOpen.disposed, isTrue);
      await harness.advance(tester, 120);
      expect(harness.interstitial, hasLength(1));
      expect(harness.rewarded, hasLength(1));
      expect(harness.appOpen, hasLength(1));
    });

    test('lets UMP decide whether a consent form is required', () async {
      const channel = MethodChannel('plugins.flutter.io/google_mobile_ads/ump');
      final calls = <String>[];
      final messenger = TestDefaultBinaryMessengerBinding
          .instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method ==
            'UserMessagingPlatform#loadAndShowConsentFormIfRequired') {
          return null;
        }
        fail('Unexpected UMP method: ${call.method}');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      await AdmobService.instance.showConsentFormIfAvailable();

      expect(calls, ['UserMessagingPlatform#loadAndShowConsentFormIfRequired']);
    });

    test('waits for the available consent form to close', () async {
      const channel = MethodChannel('plugins.flutter.io/google_mobile_ads/ump');
      final formOpened = Completer<void>();
      final formClosed = Completer<void>();
      final messenger = TestDefaultBinaryMessengerBinding
          .instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'UserMessagingPlatform#loadAndShowConsentFormIfRequired':
            formOpened.complete();
            await formClosed.future;
            return null;
          default:
            fail('Unexpected UMP method: ${call.method}');
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      var completed = false;
      final result = AdmobService.instance.showConsentFormIfAvailable().then(
        (_) => completed = true,
      );
      await formOpened.future;
      expect(completed, isFalse);
      formClosed.complete();
      await result;
      expect(completed, isTrue);
    });

    test(
      'UMP debug geography supports EEA, regulated US, and other regions',
      () {
        expect(
          AdmobService.debugGeographyFor('eea'),
          DebugGeography.debugGeographyEea,
        );
        expect(
          AdmobService.debugGeographyFor('regulated-us'),
          DebugGeography.debugGeographyRegulatedUsState,
        );
        expect(
          AdmobService.debugGeographyFor('other'),
          DebugGeography.debugGeographyOther,
        );
        expect(AdmobService.debugGeographyFor('unknown'), isNull);
      },
    );

    test('showInterstitialAd and showAppOpenAd bypass in test environment safely', () async {
      final interstitialShown = await AdmobService.instance.showInterstitialAd();
      expect(interstitialShown, isFalse);

      final appOpenShown = await AdmobService.instance.showAppOpenAdIfAvailable();
      expect(appOpenShown, isFalse);
    });

    test('each download can request an interstitial without a frequency counter', () async {
      final service = AdmobService.instance;

      await service.showDownloadInterstitial();
      await service.showDownloadInterstitial();

      final preferences = await SharedPreferences.getInstance();
      expect(preferences.getInt('ad_started_operations'), isNull);
    });

    test('a rejected download does not increment the review counter', () async {
      SharedPreferences.setMockInitialValues({});

      await expectLater(
        UnifiedDownloadEngine.instance.download(
          rawUrl: 'https://www.youtube.com/watch?v=example',
          type: 'video',
        ),
        throwsA(isA<Exception>()),
      );
      expect(
        (await SharedPreferences.getInstance()).getInt(
          'review_pending_downloads',
        ),
        isNull,
      );
    });

    test('disabled ads bypass downloads without granting Pro rewards', () async {
      final service = AdmobService.instance;
      var downloads = 0;
      var rewards = 0;
      var loadFailed = false;

      await service.initialize();
      await service.gatherConsentIfRequired();
      await service.loadInterstitialAd();
      await service.loadAppOpenAd();
      await service.loadRewardedAd(onFailed: () => loadFailed = true);
      await service.showRewardedAdOrBypass(onRewardEarned: () => downloads++);
      final rewarded = await service.showProServerRewardAd(
        onRewardEarned: () => rewards++,
      );

      expect(service.isInitialized, isFalse);
      expect(service.canRequestAds, isFalse);
      expect(await service.isPrivacyOptionsRequired(), isFalse);
      expect(loadFailed, isTrue);
      expect(await service.showInterstitialAd(), isFalse);
      expect(await service.showAppOpenAdIfAvailable(), isFalse);
      expect(downloads, 1);
      expect(rewarded, isFalse);
      expect(rewards, 0);
    }, skip: AdmobService.enableAds);

    testWidgets('AdBannerWidget renders SizedBox.shrink in test environment', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(child: AdBannerWidget()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(AdBannerWidget), findsOneWidget);
      expect(find.byType(AdWidget), findsNothing);
      expect(tester.getSize(find.byType(AdBannerWidget)), Size.zero);
    });

    test('banner size fits the strip without shrinking the ad', () {
      const adaptive = AdSize(width: 360, height: 50);
      const tooTall = AdSize(width: 360, height: 90);
      expect(selectBannerSize(adaptive, 360, 50), same(adaptive));
      expect(selectBannerSize(tooTall, 360, 50), AdSize.banner);
      expect(selectBannerSize(tooTall, 300, 50), isNull);
      expect(selectBannerSize(tooTall, 360, 49), isNull);
      expect(selectBannerSize(const AdSize(width: 360, height: 0), 360, 50), AdSize.banner);
    });

    testWidgets('loaded banner content stays within 65 pixels', (tester) async {
      const adKey = ValueKey('test-banner');
      final bannerAd = BannerAd(
        adUnitId: 'test',
        size: AdSize.banner,
        request: const AdRequest(),
        listener: BannerAdListener(),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: const SizedBox.expand(),
            bottomNavigationBar: LayoutBuilder(
              builder: (context, constraints) => buildBannerContent(
                bannerAd: bannerAd,
                margin: EdgeInsets.zero,
                showBadge: true,
                isDark: false,
                child: const ColoredBox(key: adKey, color: Colors.blue),
              ),
            ),
          ),
        ),
      );
      final ad = find.byKey(adKey);
      expect(tester.getSize(ad), const Size(320, 50));
      final footer = find.byType(LayoutBuilder);
      expect(tester.getSize(footer).height, 65);
      expect(tester.getBottomLeft(find.byType(Scaffold)).dy,
          tester.getBottomLeft(footer).dy);
      expect(tester.takeException(), isNull);
    });

    testWidgets('AdmobNativeAdWidget renders SizedBox.shrink in test environment', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(child: AdmobNativeAdWidget()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(AdmobNativeAdWidget), findsOneWidget);
      expect(find.byType(AdWidget), findsNothing);
      expect(tester.getSize(find.byType(AdmobNativeAdWidget)), Size.zero);
    });

    test('ProServerRewardService adds and consumes credits correctly', () async {
      await ProServerRewardService.instance.clearCredits();
      expect(await ProServerRewardService.instance.getCredits(), 0);
      expect(await ProServerRewardService.instance.hasPriorityCredits(), isFalse);

      final added = await ProServerRewardService.instance.addCredits(3);
      expect(added, 3);
      expect(await ProServerRewardService.instance.getCredits(), 3);
      expect(await ProServerRewardService.instance.hasPriorityCredits(), isTrue);

      // 1 kredi harca
      final consumed = await ProServerRewardService.instance.consumeCredit();
      expect(consumed, isTrue);
      expect(await ProServerRewardService.instance.getCredits(), 2);

      await ProServerRewardService.instance.consumeCredit();
      await ProServerRewardService.instance.consumeCredit();
      expect(await ProServerRewardService.instance.getCredits(), 0);
      expect(await ProServerRewardService.instance.hasPriorityCredits(), isFalse);

      // 0 iken tekrar harcanamaz
      expect(await ProServerRewardService.instance.consumeCredit(), isFalse);
    });

    testWidgets('Pro reward card follows the ad switch', (tester) async {
      await ProServerRewardService.instance.clearCredits();

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ProServerRewardCard(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      if (!AdmobService.enableAds) {
        expect(find.byKey(const ValueKey('pro_server_reward_card')), findsNothing);
        expect(find.byKey(const ValueKey('watch_pro_reward_button')), findsNothing);
        expect(await ProServerRewardService.instance.getCredits(), 0);
        return;
      }

      expect(find.byKey(const ValueKey('pro_server_reward_card')), findsOneWidget);
      expect(find.text('Reklam izle, sonraki 3 indirmede en iyi kalite önceliği kazan!'), findsOneWidget);
      expect(find.byKey(const ValueKey('watch_pro_reward_button')), findsOneWidget);

      // Butona dokun ve ödülü kazan
      await tester.tap(find.byKey(const ValueKey('watch_pro_reward_button')));
      await tester.pumpAndSettle();

      expect(await ProServerRewardService.instance.getCredits(), 3);
      expect(find.text('En iyi kalite önceliği • Kalan: 3 indirme'), findsOneWidget);
    });
  });
}
