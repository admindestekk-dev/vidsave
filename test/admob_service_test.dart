import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vid_downloader_app/admob_banner_widget.dart';
import 'package:vid_downloader_app/admob_native_ad_widget.dart';
import 'package:vid_downloader_app/admob_service.dart';
import 'package:vid_downloader_app/services/pro_server_reward_service.dart';
import 'package:vid_downloader_app/widgets/pro_server_reward_card.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AdmobService Architecture Tests', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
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
      expect(await ProServerRewardService.instance.isProServerActive(), isFalse);

      final added = await ProServerRewardService.instance.addCredits(3);
      expect(added, 3);
      expect(await ProServerRewardService.instance.getCredits(), 3);
      expect(await ProServerRewardService.instance.isProServerActive(), isTrue);

      // 1 kredi harca
      final consumed = await ProServerRewardService.instance.consumeCredit();
      expect(consumed, isTrue);
      expect(await ProServerRewardService.instance.getCredits(), 2);

      await ProServerRewardService.instance.consumeCredit();
      await ProServerRewardService.instance.consumeCredit();
      expect(await ProServerRewardService.instance.getCredits(), 0);
      expect(await ProServerRewardService.instance.isProServerActive(), isFalse);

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
      expect(find.text('Reklam izle, 3 başarılı indirme boyunca geçiş reklamı görme!'), findsOneWidget);
      expect(find.byKey(const ValueKey('watch_pro_reward_button')), findsOneWidget);

      // Butona dokun ve ödülü kazan
      await tester.tap(find.byKey(const ValueKey('watch_pro_reward_button')));
      await tester.pumpAndSettle();

      expect(await ProServerRewardService.instance.getCredits(), 3);
      expect(find.text('Geçiş reklamı muafiyeti • Kalan: 3 indirme'), findsOneWidget);
    });
  });
}
