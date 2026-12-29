import 'package:flutter/services.dart';

class LongVideoDownloadService {
  LongVideoDownloadService._();

  static const MethodChannel _channel = MethodChannel(
    'vidsave/long_video_download',
  );

  static Future<void> start({
    required String url,
    required Map<String, String> headers,
  }) async {
    await _channel.invokeMethod<void>('startDownload', {
      'url': url,
      'headers': headers,
    });
  }
}
