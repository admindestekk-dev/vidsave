import 'dart:io';

import 'package:flutter/services.dart';

class RingtoneService {
  RingtoneService._();

  static const MethodChannel _channel = MethodChannel('vidsave/ringtone');

  static Future<bool> setAsRingtone({
    required File file,
    required String fileName,
  }) async {
    if (!Platform.isAndroid) {
      throw UnsupportedError(
        'Zil sesi ayarlama yalnızca Android’de desteklenir.',
      );
    }
    if (!await file.exists()) {
      throw FileSystemException('İndirilen MP3 dosyası bulunamadı.', file.path);
    }
    return await _channel.invokeMethod<bool>('setRingtone', {
          'sourcePath': file.path,
          'fileName': fileName,
        }) ??
        false;
  }
}
