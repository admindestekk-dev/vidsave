import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vid_downloader_app/download_exception_handler.dart';
import 'package:vid_downloader_app/media_downloader.dart';

void main() {
  group('FFmpeg ve Platform Sansür / Siber Kalkan Testleri', () {
    test('Vimeo network failures are not reported as legal restrictions', () {
      const error = MediaDownloadException(
        'İndirme yarıda kaldı: Failed host lookup: vod-adaptive-ak.vimeocdn.com',
      );
      expect(
        DownloadExceptionHandler.getFriendlyMessage(error, null),
        error.message,
      );
    });

    test('DownloadExceptionHandler distinguishes processing and access errors', () {
      const processingMessage =
          'Medya işlenemedi veya dönüştürülemedi. Lütfen tekrar deneyin.';
      const accessMessage =
          'Platform erişimi geçici olarak kısıtladı. Lütfen daha sonra tekrar deneyin.';

      final ffmpegErr = Exception(
        'FFmpeg MP3 dönüştürme başarısız oldu (rc: 1). failTrace output',
      );
      final rateLimitErr = Exception(
        'Rate Limit / IP Block detected from platform',
      );
      final botErr = Exception('Platform bot algılama duvarı devrede');

      expect(
        DownloadExceptionHandler.getFriendlyMessage(ffmpegErr, null),
        processingMessage,
      );
      expect(
        DownloadExceptionHandler.getFriendlyMessage(rateLimitErr, null),
        accessMessage,
      );
      expect(
        DownloadExceptionHandler.getFriendlyMessage(botErr, null),
        accessMessage,
      );
    });

    testWidgets(
      'hata bildiriminde teknik FFmpeg logu yerine kullanıcı mesajı gösterilir',
      (tester) async {
        const processingMessage =
            'Medya işlenemedi veya dönüştürülemedi. Lütfen tekrar deneyin.';

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () => DownloadExceptionHandler.showErrorSnackBar(
                    context,
                    Exception('FFmpeg MP3 dönüştürme başarısız oldu (rc: 1)'),
                  ),
                  child: const Text('Hata göster'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Hata göster'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.text(processingMessage), findsAtLeastNWidgets(1));
        expect(find.textContaining('rc: 1'), findsNothing);
        expect(find.textContaining('FFmpeg'), findsNothing);
      },
    );
  });
}
