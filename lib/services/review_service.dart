import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:in_app_review/in_app_review.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Requests the store's review flow after three successful downloads.
class ReviewService {
  ReviewService._({
    bool Function()? isForeground,
    Future<bool> Function()? isAvailable,
    Future<void> Function()? requestReview,
    this._delay = const Duration(seconds: 2),
  }) : _isForeground =
           isForeground ??
           (() =>
               WidgetsBinding.instance.lifecycleState ==
               AppLifecycleState.resumed),
       _isAvailable = isAvailable ?? InAppReview.instance.isAvailable,
       _requestReview = requestReview ?? InAppReview.instance.requestReview;

  @visibleForTesting
  ReviewService.forTesting({
    required bool Function() isForeground,
    required Future<bool> Function() isAvailable,
    required Future<void> Function() requestReview,
  }) : this._(
         isForeground: isForeground,
         isAvailable: isAvailable,
         requestReview: requestReview,
         delay: Duration.zero,
       );

  static final ReviewService instance = ReviewService._();
  static const _channel = MethodChannel('vidsave/review_download_counter');
  static const _countKey = 'review_pending_downloads';
  static const _threshold = 3;

  final bool Function() _isForeground;
  final Future<bool> Function() _isAvailable;
  final Future<void> Function() _requestReview;
  final Duration _delay;
  Future<void>? _counterUpdate;
  bool _foregroundInitialized = false;
  bool _requesting = false;

  bool get _useNativeCounter =>
      !kIsWeb &&
      Platform.isAndroid &&
      !Platform.environment.containsKey('FLUTTER_TEST');

  /// Called only by the UI engine; background engines record downloads without
  /// trying to show a review dialog.
  void initializeForeground() {
    if (_foregroundInitialized) return;
    _foregroundInitialized = true;
    if (_useNativeCounter) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'reviewEligible') {
          unawaited(requestPendingReview());
        }
      });
    }
  }

  Future<T> _withLocalCounter<T>(
    Future<T> Function(SharedPreferences) action,
  ) async {
    final previous = _counterUpdate;
    final done = Completer<void>();
    _counterUpdate = done.future;
    try {
      if (previous != null) await previous;
      return await action(await SharedPreferences.getInstance());
    } finally {
      if (identical(_counterUpdate, done.future)) _counterUpdate = null;
      done.complete();
    }
  }

  Future<int> _updateLocalCount(int Function(int) update) =>
      _withLocalCounter((prefs) async {
        final count = update(prefs.getInt(_countKey) ?? 0);
        if (!await prefs.setInt(_countKey, count)) {
          throw StateError('Could not persist review download count');
        }
        return count;
      });

  Future<int> _nativeCount(String method, [Map<String, int>? arguments]) async {
    final count = await _channel.invokeMethod<int>(method, arguments);
    if (count == null) throw StateError('Review counter returned no value');
    return count;
  }

  Future<int> _getCount() => _useNativeCounter
      ? _nativeCount('getCount')
      : _withLocalCounter((prefs) async => prefs.getInt(_countKey) ?? 0);

  Future<int> _claim() => _useNativeCounter
      ? _nativeCount('claim')
      : _withLocalCounter((prefs) async {
          final count = prefs.getInt(_countKey) ?? 0;
          if (count < _threshold) return 0;
          if (!await prefs.setInt(_countKey, 0)) {
            throw StateError('Could not persist review download count');
          }
          return count;
        });

  Future<void> _restore(int count) async {
    if (_useNativeCounter) {
      await _nativeCount('restore', {'count': count});
    } else {
      await _updateLocalCount((current) => current + count);
    }
  }

  Future<void> recordSuccessfulDownload() async {
    try {
      final count = _useNativeCounter
          ? await _nativeCount('recordSuccess')
          : await _updateLocalCount((current) => current + 1);
      if (count >= _threshold && _foregroundInitialized) {
        unawaited(requestPendingReview());
      }
    } catch (error, stack) {
      debugPrint('ReviewService: İndirme sayacı kaydedilemedi: $error\n$stack');
    }
  }

  Future<void> requestPendingReview() async {
    if (_requesting || !_isForeground()) return;
    _requesting = true;
    var claimed = 0;
    try {
      if (await _getCount() < _threshold) return;
      await Future<void>.delayed(_delay);
      if (!_isForeground() || !await _isAvailable() || !_isForeground()) return;
      claimed = await _claim();
      if (claimed == 0) return;
      if (!_isForeground()) {
        await _restore(claimed);
        claimed = 0;
        return;
      }
      await _requestReview();
      claimed = 0;
    } catch (error, stack) {
      if (claimed > 0) {
        try {
          await _restore(claimed);
        } catch (restoreError, restoreStack) {
          debugPrint(
            'ReviewService: Sayaç geri yüklenemedi: $restoreError\n$restoreStack',
          );
        }
      }
      debugPrint(
        'ReviewService: Değerlendirme isteği başarısız: $error\n$stack',
      );
    } finally {
      _requesting = false;
    }
  }
}
