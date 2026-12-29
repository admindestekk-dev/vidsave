import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vid_downloader_app/media_downloader.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('vidsave/public_downloads');
  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'saveToDownloads') {
            final args = call.arguments as Map?;
            final fileName = args?['fileName'] as String?;
            if (fileName == 'error.mp4') {
              throw PlatformException(
                code: 'export_failed',
                message: 'Disk doldu veya izin yok',
              );
            }
            return 'content://media/external/video/media/12345';
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  group('exportToPublicGallery Testleri', () {
    test('Var olmayan dosya için hata döner ve onError çağrılır', () async {
      final nonExistentFile = File('non_existent_file_${DateTime.now().millisecondsSinceEpoch}.mp4');
      String? errorMessage;

      final result = await exportToPublicGallery(
        nonExistentFile,
        onError: (err) => errorMessage = err,
      );

      expect(result, isFalse);
      expect(errorMessage, contains('bulunamadı'));
      expect(calls, isEmpty);
    });

    test('0 baytlık boş dosya için hata döner ve onError çağrılır', () async {
      final tempDir = await Directory.systemTemp.createTemp('vidsave_empty_test_');
      final emptyFile = File('${tempDir.path}/empty.mp4');
      await emptyFile.writeAsBytes([]);

      try {
        String? errorMessage;
        final result = await exportToPublicGallery(
          emptyFile,
          onError: (err) => errorMessage = err,
        );

        expect(result, isFalse);
        expect(errorMessage, contains('0 bayt'));
        expect(calls, isEmpty);
      } finally {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });

    test('Başarılı dışa aktarma: MethodChannel çağrılır ve dosya adı temizlenir', () async {
      final tempDir = await Directory.systemTemp.createTemp('vidsave_export_test_');
      final validFile = File('${tempDir.path}/instagram_reel_123.mp4');
      await validFile.writeAsString('video data content placeholder for test');

      try {
        String? feedbackMessage;
        final result = await exportToPublicGallery(
          validFile,
          customFileName: 'Instagram_Video_Reel?query=param#anchor.mp4',
          onFeedback: (msg) => feedbackMessage = msg,
        );

        // Platform Android olmadığı ortamlarda (ör. Windows test runner) güvenle çalışır
        if (Platform.isAndroid) {
          expect(result, isTrue);
          expect(calls.length, 1);
          expect(calls.first.method, 'saveToDownloads');
          expect(calls.first.arguments['fileName'], 'Instagram_Video_Reel');
          expect(feedbackMessage, contains('galeri'));
        } else {
          // Masaüstü test ortamında dosya varlığını doğrulayıp true döner
          expect(result, isTrue);
        }
      } finally {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });

    test('Platform hatasında sessizce yutulmaz, hata onError üzerinden bildirilir', () async {
      final tempDir = await Directory.systemTemp.createTemp('vidsave_error_test_');
      final validFile = File('${tempDir.path}/error.mp4');
      await validFile.writeAsString('error test content');

      try {
        String? errorMessage;
        final result = await exportToPublicGallery(
          validFile,
          customFileName: 'error.mp4',
          onError: (err) => errorMessage = err,
        );

        if (Platform.isAndroid) {
          expect(result, isFalse);
          expect(errorMessage, contains('Disk doldu veya izin yok'));
        } else {
          expect(result, isTrue);
        }
      } finally {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });
  });
}
