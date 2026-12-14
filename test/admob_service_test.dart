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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AdmobService Architecture Tests', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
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

    testWidgets('AdmobBannerWidget renders SizedBox.shrink in test environment', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(child: AdmobBannerWidget()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(AdmobBannerWidget), findsOneWidget);
      expect(find.byType(AdWidget), findsNothing);
      expect(tester.getSize(find.byType(AdmobBannerWidget)), Size.zero);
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
