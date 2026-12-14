import 'package:flutter/services.dart';

class ExternalAppDownloadOverlayStatus {
  const ExternalAppDownloadOverlayStatus({
    required this.canDrawOverlays,
    required this.hasUsageAccess,
    required this.enabled,
    required this.notificationsEnabled,
  });

  final bool canDrawOverlays;
  final bool hasUsageAccess;
  final bool enabled;
  final bool notificationsEnabled;

  bool get hasRequiredPermissions => canDrawOverlays;

  factory ExternalAppDownloadOverlayStatus.fromMap(
    Map<Object?, Object?> value,
  ) {
    return ExternalAppDownloadOverlayStatus(
      canDrawOverlays: value['canDrawOverlays'] == true,
      hasUsageAccess: value['hasUsageAccess'] == true,
      enabled: value['enabled'] == true,
      notificationsEnabled: value['notificationsEnabled'] == true,
    );
  }
}

class ExternalAppDownloadRequest {
  const ExternalAppDownloadRequest({required this.openDownload, this.url});

  final bool openDownload;
  final String? url;

  factory ExternalAppDownloadRequest.fromMap(Map<Object?, Object?> value) {
    return ExternalAppDownloadRequest(
      openDownload: value['openDownload'] == true,
      url: value['url'] as String?,
    );
  }
}

class ExternalAppDownloadOverlay {
  ExternalAppDownloadOverlay._();

  static const MethodChannel _channel = MethodChannel(
    'vidsave/external_app_download_overlay',
  );

  static Future<ExternalAppDownloadOverlayStatus> getStatus() async {
    final result = await _channel.invokeMapMethod<Object?, Object?>(
      'getStatus',
    );
    if (result == null) {
      throw PlatformException(
        code: 'missing_status',
        message: 'Dış uygulama indirme durumu alınamadı.',
      );
    }
    return ExternalAppDownloadOverlayStatus.fromMap(result);
  }

  static Future<void> requestNextPermission() async {
    await _channel.invokeMethod<void>('requestNextPermission');
  }

  static Future<void> openNotificationSettings() async {
    await _channel.invokeMethod<void>('openNotificationSettings');
  }

  static Future<bool> isIgnoringBatteryOptimizations() async {
    final result = await _channel.invokeMethod<bool>(
      'isIgnoringBatteryOptimizations',
    );
    if (result == null) {
      throw PlatformException(
        code: 'missing_battery_status',
        message: 'Pil optimizasyonu durumu alınamadı.',
      );
    }
    return result;
  }

  static Future<void> openBatteryOptimizationSettings() async {
    await _channel.invokeMethod<void>('openBatteryOptimizationSettings');
  }

  static Future<void> start() async {
    await _channel.invokeMethod<void>('start');
  }

  static Future<void> stop() async {
    await _channel.invokeMethod<void>('stop');
  }

  static Future<void> beginBackgroundDownload() async {
    await _channel.invokeMethod<void>('beginBackgroundDownload');
  }

  static Future<void> updateDownloadProgress({
    required double progress,
    required String speed,
  }) async {
    await _channel.invokeMethod<void>('updateDownloadProgress', {
      'progress': progress,
      'speed': speed,
    });
  }

  static Future<void> finishBackgroundDownload({
    required bool success,
    String? message,
  }) async {
    await _channel.invokeMethod<void>('finishBackgroundDownload', {
      'success': success,
      'message': message,
    });
  }

  /// Dış uygulamadaki VidSave overlay indirme butonuna basıldığında
  /// iletilen bekleyen indirme bağlantısını döner (varsa).
  static Future<String?> getPendingDownloadUrl() async {
    return _channel.invokeMethod<String>('getPendingDownloadUrl');
  }

  static Future<ExternalAppDownloadRequest?> getPendingDownloadRequest() async {
    final result = await _channel.invokeMapMethod<Object?, Object?>(
      'getPendingDownloadRequest',
    );
    if (result == null) return null;
    return ExternalAppDownloadRequest.fromMap(result);
  }
}
