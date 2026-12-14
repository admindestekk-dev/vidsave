import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vid_downloader_app/external_app_download_overlay.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('vidsave/external_app_download_overlay');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('reads overlay and usage access status', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'getStatus');
          return {
            'canDrawOverlays': true,
            'hasUsageAccess': true,
            'enabled': true,
            'notificationsEnabled': true,
          };
        });

    final status = await ExternalAppDownloadOverlay.getStatus();

    expect(status.canDrawOverlays, isTrue);
    expect(status.hasUsageAccess, isTrue);
    expect(status.enabled, isTrue);
    expect(status.notificationsEnabled, isTrue);
    expect(status.hasRequiredPermissions, isTrue);
  });

  test('calls native overlay and battery settings methods', () async {
    final methods = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          methods.add(call.method);
          if (call.method == 'isIgnoringBatteryOptimizations') return true;
          return null;
        });

    await ExternalAppDownloadOverlay.requestNextPermission();
    expect(
      await ExternalAppDownloadOverlay.isIgnoringBatteryOptimizations(),
      isTrue,
    );
    await ExternalAppDownloadOverlay.openBatteryOptimizationSettings();
    await ExternalAppDownloadOverlay.openNotificationSettings();
    await ExternalAppDownloadOverlay.start();
    await ExternalAppDownloadOverlay.stop();

    expect(methods, [
      'requestNextPermission',
      'isIgnoringBatteryOptimizations',
      'openBatteryOptimizationSettings',
      'openNotificationSettings',
      'start',
      'stop',
    ]);
  });

  test('sends background download progress to the native overlay', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return null;
        });

    await ExternalAppDownloadOverlay.beginBackgroundDownload();
    await ExternalAppDownloadOverlay.updateDownloadProgress(
      progress: 42,
      speed: '1.2 MB/s',
    );
    await ExternalAppDownloadOverlay.finishBackgroundDownload(
      success: true,
      message: 'İndirildi: video.mp4',
    );

    expect(calls.map((call) => call.method), [
      'beginBackgroundDownload',
      'updateDownloadProgress',
      'finishBackgroundDownload',
    ]);
    expect(calls[1].arguments, {'progress': 42.0, 'speed': '1.2 MB/s'});
    expect(calls[2].arguments, {
      'success': true,
      'message': 'İndirildi: video.mp4',
    });
  });

  test('reads pending download url from overlay action', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'getPendingDownloadUrl') {
            return 'https://www.instagram.com/reel/Cx12345/';
          }
          return null;
        });

    final url = await ExternalAppDownloadOverlay.getPendingDownloadUrl();
    expect(url, 'https://www.instagram.com/reel/Cx12345/');
  });

  test('reads download action even when there is no copied link', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'getPendingDownloadRequest');
          return {'openDownload': true, 'url': null};
        });

    final request =
        await ExternalAppDownloadOverlay.getPendingDownloadRequest();

    expect(request?.openDownload, isTrue);
    expect(request?.url, isNull);
  });
}
