import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vid_downloader_app/services/review_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late bool foreground;
  late bool available;
  late int requests;
  late ReviewService service;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    foreground = true;
    available = true;
    requests = 0;
    service = ReviewService.forTesting(
      isForeground: () => foreground,
      isAvailable: () async => available,
      requestReview: () async => requests++,
    );
  });

  test('requests after three successes and again after three more', () async {
    for (var i = 1; i <= 6; i++) {
      await service.recordSuccessfulDownload();
      await service.requestPendingReview();
      expect(requests, i ~/ 3);
    }
  });

  test('third foreground download automatically starts a review request', () async {
    final requested = Completer<void>();
    service = ReviewService.forTesting(
      isForeground: () => foreground,
      isAvailable: () async => true,
      requestReview: () async => requested.complete(),
    );
    service.initializeForeground();
    await service.recordSuccessfulDownload();
    await service.recordSuccessfulDownload();
    expect(requested.isCompleted, isFalse);
    await service.recordSuccessfulDownload();
    await requested.future.timeout(const Duration(seconds: 1));
  });

  test(
    'background downloads wait for foreground and survive a new service',
    () async {
      foreground = false;
      await Future.wait(
        List.generate(5, (_) => service.recordSuccessfulDownload()),
      );
      await service.requestPendingReview();
      expect(requests, 0);

      final nextSession = ReviewService.forTesting(
        isForeground: () => foreground,
        isAvailable: () async => available,
        requestReview: () async => requests++,
      );
      foreground = true;
      await nextSession.requestPendingReview();
      expect(requests, 1);
      await nextSession.recordSuccessfulDownload();
      await nextSession.requestPendingReview();
      expect(requests, 1);
    },
  );

  test(
    'unavailable review remains pending until it can be requested',
    () async {
      available = false;
      for (var i = 0; i < 3; i++) {
        await service.recordSuccessfulDownload();
      }
      await service.requestPendingReview();
      expect(requests, 0);
      available = true;
      await service.requestPendingReview();
      expect(requests, 1);
    },
  );

  test('leaving during the availability check keeps the request pending', () async {
    service = ReviewService.forTesting(
      isForeground: () => foreground,
      isAvailable: () async {
        foreground = false;
        return true;
      },
      requestReview: () async => requests++,
    );
    for (var i = 0; i < 3; i++) {
      await service.recordSuccessfulDownload();
    }
    await service.requestPendingReview();
    expect(requests, 0);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt('review_pending_downloads'), 3);
  });

  test('a failed store request restores the counter', () async {
    var fail = true;
    service = ReviewService.forTesting(
      isForeground: () => foreground,
      isAvailable: () async => true,
      requestReview: () async {
        if (fail) throw StateError('store unavailable');
        requests++;
      },
    );
    for (var i = 0; i < 3; i++) {
      await service.recordSuccessfulDownload();
    }
    await service.requestPendingReview();
    fail = false;
    await service.requestPendingReview();
    expect(requests, 1);
  });

  test('concurrent attempts cannot show duplicate review flows', () async {
    final gate = Completer<void>();
    service = ReviewService.forTesting(
      isForeground: () => foreground,
      isAvailable: () async => true,
      requestReview: () async {
        requests++;
        await gate.future;
      },
    );
    for (var i = 0; i < 3; i++) {
      await service.recordSuccessfulDownload();
    }
    final first = service.requestPendingReview();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await service.requestPendingReview();
    expect(requests, 1);
    gate.complete();
    await first;
  });

  test('old request flag is not treated as proof of a review', () async {
    SharedPreferences.setMockInitialValues({'has_requested_review': true});
    for (var i = 0; i < 3; i++) {
      await service.recordSuccessfulDownload();
    }
    await service.requestPendingReview();
    expect(requests, 1);
  });
}
