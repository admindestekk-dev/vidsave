import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vid_downloader_app/media_downloader.dart';
import 'package:vid_downloader_app/quick_download_dialog.dart';

class _FakeMediaResolver implements MediaResolver {
  final Completer<ResolvedMedia> completer = Completer<ResolvedMedia>();

  @override
  Future<MediaPreview> preview(Uri source, DownloadKind kind) async {
    return const MediaPreview(title: 'Test Video');
  }

  @override
  Future<ResolvedMedia> resolve(
    Uri source,
    DownloadKind kind, {
    int? height,
    double? startTime,
    double? endTime,
    String? audioEffect,
  }) async {
    return completer.future;
  }

  @override
  Future<List<SearchResultItem>> search(String query) async => const [];
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
    'all users can start a download directly without an ad consent dialog',
    (tester) async {
      final fakeResolver = _FakeMediaResolver();
      var backgroundDownloadStarted = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: QuickDownloadDialog(
              videoTitle: 'https://example.com/test.mp4',
              resolver: fakeResolver,
              downloader: MediaDownloader(),
              onDownloadStarted: () async {
                backgroundDownloadStarted = true;
              },
            ),
          ),
        ),
      );

      await tester.tap(find.text('Video İndir'));
      await tester.pump();

      expect(find.text('Ücretsiz İndirme Hakkı Kazan!'), findsNothing);
      expect(find.text('Video İndir'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.textContaining('İndiriliyor... %0'), findsOneWidget);
      expect(backgroundDownloadStarted, isTrue);
    },
  );

  testWidgets('starts the selected format automatically when preselected', (
    tester,
  ) async {
    final fakeResolver = _FakeMediaResolver();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: QuickDownloadDialog(
            videoTitle: 'https://example.com/test-preselected.mp4',
            initialDownloadKind: DownloadKind.video,
            resolver: fakeResolver,
            downloader: MediaDownloader(),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Video İndir'), findsNothing);
    expect(find.text('MP3 İndir'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
  });
}
