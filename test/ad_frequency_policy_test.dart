import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vid_downloader_app/admob_service.dart';
import 'package:vid_downloader_app/services/ad_frequency_policy.dart';
import 'package:vid_downloader_app/services/unified_download_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime.utc(2026, 1, 1, 12);

  test('interstitial starts on the second request and respects 90 seconds', () {
    bool allowed(int count, DateTime? last, {bool hasRewardExemption = false}) =>
        AdFrequencyPolicy.canShowInterstitial(
          startedOperations: count,
          hasRewardExemption: hasRewardExemption,
          now: now,
          lastShown: last,
        );

    expect(allowed(1, null), isFalse);
    expect(allowed(2, null), isTrue);
    expect(allowed(2, null, hasRewardExemption: true), isFalse);
    expect(allowed(3, null), isFalse);
    expect(allowed(4, now.subtract(const Duration(seconds: 89))), isFalse);
    expect(allowed(4, now.subtract(const Duration(seconds: 90))), isTrue);
    expect(allowed(2, now.add(const Duration(seconds: 1))), isFalse);
  });

  test('app open cooldown includes exactly four hours', () {
    expect(AdFrequencyPolicy.canShowAppOpen(now, null), isTrue);
    expect(
      AdFrequencyPolicy.canShowAppOpen(
        now,
        now.subtract(const Duration(hours: 4)).add(const Duration(seconds: 1)),
      ),
      isFalse,
    );
    expect(
      AdFrequencyPolicy.canShowAppOpen(
        now,
        now.subtract(const Duration(hours: 4)),
      ),
      isTrue,
    );
    expect(
      AdFrequencyPolicy.canShowAppOpen(
        now,
        now.add(const Duration(seconds: 1)),
      ),
      isFalse,
    );
  });

  test(
    'a background transition during permission suppresses the next resume',
    () async {
      final service = AdmobService.instance;
      await service.beginPermissionRequest();
      service.noteAppBackgrounded();
      service.endPermissionRequest();
      expect(service.consumeResumeAdSuppression(), isTrue);
      expect(service.consumeResumeAdSuppression(), isFalse);
    },
  );

  test(
    'started operation count persists and concurrent updates are serialized',
    () async {
      SharedPreferences.setMockInitialValues({});
      final service = AdmobService.instance;
      final counts = await Future.wait(
        List.generate(
          6,
          (_) => service.recordDownloadStart(showInterstitial: false),
        ),
      );
      expect(counts, [1, 2, 3, 4, 5, 6]);
      expect(
        (await SharedPreferences.getInstance()).getInt('ad_started_operations'),
        6,
      );
      expect(await service.recordDownloadStart(showInterstitial: false), 7);
    },
  );

  test('the operation count resumes from persisted state', () async {
    SharedPreferences.setMockInitialValues({'ad_started_operations': 2});
    expect(
      await AdmobService.instance.recordDownloadStart(showInterstitial: false),
      3,
    );
  });

  test(
    'a rejected download does not increment the operation counter',
    () async {
      SharedPreferences.setMockInitialValues({});
      await expectLater(
        UnifiedDownloadEngine.instance.download(
          rawUrl: 'https://www.youtube.com/watch?v=example',
          type: 'video',
        ),
        throwsA(isA<Exception>()),
      );
      expect(
        (await SharedPreferences.getInstance()).getInt('ad_started_operations'),
        isNull,
      );
      expect(
        (await SharedPreferences.getInstance()).getInt(
          'review_pending_downloads',
        ),
        isNull,
      );
    },
  );
}
