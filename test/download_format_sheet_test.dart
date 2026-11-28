import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vid_downloader_app/download_format_sheet.dart';
import 'package:vid_downloader_app/media_downloader.dart';

class _PreviewResolver extends Fake implements MediaResolver {
  @override
  Future<MediaPreview> preview(Uri source, DownloadKind kind) async =>
      const MediaPreview(title: 'Preview');
}

void main() {
  group('DownloadFormatBottomSheet Tests', () {
    testWidgets(
      'shows content info and format options, triggers callback on selection',
      (WidgetTester tester) async {
        DownloadKind? selectedKind;
        String? selectedUrl;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () {
                    DownloadFormatBottomSheet.show(
                      context: context,
                      url: 'https://www.instagram.com/reel/C8xyz123/',
                      initialTitle: 'Komik Kedi Videosu',
                      resolver: _PreviewResolver(),
                      onFormatSelected: (kind, url) {
                        selectedKind = kind;
                        selectedUrl = url;
                      },
                    );
                  },
                  child: const Text('Open Sheet'),
                ),
              ),
            ),
          ),
        );

        // Tap to open bottom sheet
        await tester.tap(find.text('Open Sheet'));
        await tester.pumpAndSettle();

        // 1. Verify sheet title
        expect(find.text('İndirme formatı'), findsOneWidget);

        // 2. Verify content info card displays platform badge and title
        expect(find.text('Instagram • Reel / Post'), findsOneWidget);
        expect(find.text('Komik Kedi Videosu'), findsOneWidget);

        // 3. Verify format option buttons exist
        expect(
          find.byKey(const ValueKey('browser_download_video_option')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('browser_download_audio_option')),
          findsOneWidget,
        );
        expect(find.text('Video (MP4)'), findsOneWidget);
        expect(find.text('Ses (MP3)'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('browser_watch_video_option')),
          findsOneWidget,
        );
        expect(find.text('Videoyu İzle'), findsOneWidget);
        expect(find.text('İndirmeden önce canlı ön izle'), findsOneWidget);

        // 4. Select Video (MP4)
        await tester.tap(
          find.byKey(const ValueKey('browser_download_video_option')),
        );
        await tester.pumpAndSettle();

        expect(selectedKind, DownloadKind.video);
        expect(selectedUrl, 'https://www.instagram.com/reel/C8xyz123/');

        // Verify bottom sheet dismissed
        expect(find.text('İndirme formatı'), findsNothing);
      },
    );

    testWidgets(
      'shows Pinterest photo option when Pinterest URL is provided, selecting photo triggers DownloadKind.photo',
      (WidgetTester tester) async {
        DownloadKind? selectedKind;
        String? selectedUrl;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () {
                    DownloadFormatBottomSheet.show(
                      context: context,
                      url: 'https://www.pinterest.com/pin/123456789/',
                      initialTitle: 'Pinterest Tasarım Postu',
                      resolver: _PreviewResolver(),
                      onFormatSelected: (kind, url) {
                        selectedKind = kind;
                        selectedUrl = url;
                      },
                    );
                  },
                  child: const Text('Open Pinterest Sheet'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open Pinterest Sheet'));
        await tester.pumpAndSettle();

        // 1. Verify Pinterest badge
        expect(find.text('Pinterest • Pin'), findsOneWidget);
        expect(find.text('Pinterest Tasarım Postu'), findsOneWidget);

        // 2. Verify photo option exists specifically for Pinterest
        final photoOption = find.byKey(const ValueKey('browser_download_photo_option'));
        expect(photoOption, findsOneWidget);
        expect(find.text('Görsel / Fotoğraf (Orijinal HD)'), findsOneWidget);

        // 3. Select Photo option
        await tester.tap(photoOption);
        await tester.pumpAndSettle();

        expect(selectedKind, DownloadKind.photo);
        expect(selectedUrl, 'https://www.pinterest.com/pin/123456789/');
        expect(find.text('İndirme formatı'), findsNothing);
      },
    );

    testWidgets(
      'tapping Videoyu İzle keeps sheet open without triggering onFormatSelected',
      (WidgetTester tester) async {
        DownloadKind? selectedKind;
        String? selectedUrl;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () {
                    DownloadFormatBottomSheet.show(
                      context: context,
                      url: 'https://www.sample.com/video.mp4',
                      initialTitle: 'Doğrudan Video',
                      resolver: _PreviewResolver(),
                      onFormatSelected: (kind, url) {
                        selectedKind = kind;
                        selectedUrl = url;
                      },
                    );
                  },
                  child: const Text('Open Direct Video Sheet'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open Direct Video Sheet'));
        await tester.pumpAndSettle();

        final watchOption = find.byKey(const ValueKey('browser_watch_video_option'));
        expect(watchOption, findsOneWidget);

        await tester.tap(watchOption);
        await tester.pumpAndSettle();

        // Sheet remains available when returning from the video player.
        expect(find.text('İndirme formatı'), findsOneWidget);
        expect(selectedKind, isNull);
        expect(selectedUrl, isNull);
      },
    );
  });
}
