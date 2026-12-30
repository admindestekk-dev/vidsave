import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vid_downloader_app/browser_input.dart';
import 'package:vid_downloader_app/screens/browser_screen.dart';

import 'support/fake_browser.dart';

void main() {
  test('valid HTTP URLs and encoded Google searches', () {
    expect(isHttpUrl('https://example.com/a'), isTrue);
    expect(isHttpUrl('http://example.com'), isTrue);
    expect(isHttpUrl('https://'), isFalse);
    expect(isHttpUrl('https://example.com/a b'), isFalse);
    expect(isHttpUrl('artist name'), isFalse);
    expect(googleSearchUri('Björk & jazz').queryParameters['q'], 'Björk & jazz');
  });

  late FakeBrowserPlatform platform;
  setUp(() {
    platform = FakeBrowserPlatform();
    InAppWebViewPlatform.instance = platform;
  });

  testWidgets('browser navigates to addresses and searches', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: BrowserScreen(onDownload: (_, _) async {})),
    ));
    await tester.pump();

    await tester.enterText(find.byType(TextField), 'http://example.com/video');
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pump();
    expect(platform.controller.url.toString(), 'http://example.com/video');

    await tester.enterText(find.byType(TextField), 'artist & song');
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pump();
    expect(platform.controller.url!.queryParameters['q'], 'artist & song');
    expect(platform.controller.url!.host, 'www.google.com');
  });

  testWidgets('shows the long-video playback hint when requested', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: BrowserScreen(
          showLongVideoHint: true,
          onDownload: (_, _) async {},
        ),
      ),
    ));

    expect(
      find.text(
        'Web sayfasında video oynatıldığında medya bağlantısı yakalanır ve indirme düğmesi etkinleşir',
      ),
      findsOneWidget,
    );
  });

  testWidgets('detects and downloads media with WebView headers', (
    tester,
  ) async {
    String? downloaded;
    Map<String, String>? downloadHeaders;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: BrowserScreen(onDownload: (url, headers) async {
        downloaded = url;
        downloadHeaders = headers;
      })),
    ));
    await tester.pump();
    platform.view.open('https://example.com/page');
    await tester.pump();
    expect(platform.controller.script, contains('window.fetch'));
    expect(
      platform.controller.script,
      contains('XMLHttpRequest.prototype.open'),
    );
    expect(platform.controller.script, contains('MutationObserver'));
    platform.controller.onVideoDetected!([
      'https://cdn.example/video.m3u8?token=webview',
    ]);
    await tester.pumpAndSettle();
    expect(find.text('Video algılandı, indirmeye hazır'), findsOneWidget);
    await tester.tap(find.text('İndir'));
    await tester.pumpAndSettle();
    expect(downloaded, 'https://cdn.example/video.m3u8?token=webview');
    expect(downloadHeaders, {
      'Referer': 'https://example.com/page',
      'User-Agent': 'FakeBrowser/1.0',
      'Cookie': 'session=webview-token',
    });
  });

  testWidgets('detects media from native resource loads and ignores TS chunks', (
    tester,
  ) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: BrowserScreen(onDownload: (_, _) async {})),
    ));
    await tester.pump();
    platform.view.open('https://example.com/page');
    platform.view.loadResource('https://cdn.example/segment.ts?token=webview');
    await tester.pump();
    expect(find.text('İndir'), findsNothing);

    platform.view.loadResource('https://cdn.example/movie.mp4?token=webview');
    await tester.pump();
    expect(find.text('Video algılandı, indirmeye hazır'), findsOneWidget);
    expect(find.text('İndir'), findsOneWidget);
  });

  testWidgets('non-media page URLs do not activate the download button', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: BrowserScreen(onDownload: (_, _) async {})),
    ));
    await tester.pump();
    for (final url in [
      'https://www.youtube.com/watch?v=1',
      'https://youtu.be/abc',
      'https://example.com/?next=youtube.com',
    ]) {
      platform.view.open(url);
      platform.controller.onVideoPlay!([url]);
      await tester.pumpAndSettle();
      expect(find.text('İndir'), findsNothing);
    }
    platform.view.open('https://example.com/new');
    platform.controller.onVideoPlay!(['https://example.com/old']);
    await tester.pumpAndSettle();
    expect(find.text('İndir'), findsNothing);
  });

  testWidgets('navigation clears a detected media download button', (tester) async {
    var downloaded = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: BrowserScreen(onDownload: (_, _) async {
        downloaded = true;
      })),
    ));
    await tester.pump();
    platform.view.open('https://example.com/page');
    platform.controller.onVideoDetected!(['https://cdn.example/video.mp4']);
    await tester.pumpAndSettle();
    expect(find.text('İndir'), findsOneWidget);
    platform.view.open('https://youtube.com/watch?v=1');
    await tester.pumpAndSettle();
    expect(find.text('İndir'), findsNothing);
    expect(downloaded, isFalse);
  });
}
