import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vid_downloader_app/download_exception_handler.dart';

void main() {
  group('FFmpeg ve Platform Sansür / Siber Kalkan Testleri', () {
    test('DownloadExceptionHandler FFmpeg rc: 1 ve rate limit hatalarını kurumsal metinle sansürler', () {
      const corporateMessage =
          'Yasal kısıtlamalar ve telif hakları politikaları gereği, ilgili platforma ait medyaların indirilmesi kısıtlanmıştır. VidSave; TikTok, Instagram ve Facebook platformlarında Pro bulut gücüyle 7/24 hizmet sunmaya devam etmektedir.';

      final ffmpegErr = Exception(
        'FFmpeg MP3 dönüştürme başarısız oldu (rc: 1). failTrace output',
      );
      final rateLimitErr = Exception(
        'Rate Limit / IP Block detected from platform',
      );
      final botErr = Exception('Platform bot algılama duvarı devrede');

      expect(
        DownloadExceptionHandler.getFriendlyMessage(ffmpegErr, null),
        corporateMessage,
      );
      expect(
        DownloadExceptionHandler.getFriendlyMessage(rateLimitErr, null),
        corporateMessage,
      );
      expect(
        DownloadExceptionHandler.getFriendlyMessage(botErr, null),
        corporateMessage,
      );
    });

    testWidgets(
      'hata bildiriminde teknik FFmpeg logu yerine kurumsal metin gösterilir',
      (tester) async {
        const corporateMessage =
            'Yasal kısıtlamalar ve telif hakları politikaları gereği, ilgili platforma ait medyaların indirilmesi kısıtlanmıştır. VidSave; TikTok, Instagram ve Facebook platformlarında Pro bulut gücüyle 7/24 hizmet sunmaya devam etmektedir.';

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

        expect(find.text(corporateMessage), findsAtLeastNWidgets(1));
        expect(find.textContaining('rc: 1'), findsNothing);
        expect(find.textContaining('FFmpeg'), findsNothing);
      },
    );
  });
}
