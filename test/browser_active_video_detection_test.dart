import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:vid_downloader_app/screens/browser_screen.dart';
import 'package:vid_downloader_app/media_downloader.dart';
import 'package:vid_downloader_app/social_webview_policy.dart';

void main() {
  group('Browser Active Video Detection Tests', () {
    for (final entry in {
      'https://www.facebook.com/reel/12345/':
          'https://video.xx.fbcdn.net/video.mp4?sig=abc',
      'https://www.tiktok.com/@user/video/12345':
          'https://v1.tiktokcdn.com/video.mp4?sig=abc',
      'https://www.tiktok.com/@user/video/123456':
          'https://v16-webapp-prime.tiktok.com/video.mp4?sig=abc',
    }.entries) {
      testWidgets('captures only a trusted active video for ${entry.key}', (
        tester,
      ) async {
        final captured = <String>[];
        await tester.pumpWidget(MaterialApp(
          home: InAppMediaBrowserScreen(
            initialUrl: entry.key,
            automaticSocialKind: DownloadKind.audio,
            watchClipboard: false,
            webViewBuilder: _testWebViewBuilder,
            onAutomaticMediaDownload: (url) async => captured.add(url),
          ),
        ));
        final state = tester.state<InAppMediaBrowserScreenState>(
          find.byType(InAppMediaBrowserScreen),
        );
        void send(String media, String page) {
          state.handleIncomingDetectorMessage(jsonEncode({
            'type': 'video_active',
            'mediaType': 'video',
            'mediaUrl': media,
            'pageUrl': page,
          }));
        }
        send('https://fbcdn.net.attacker.test/video.mp4', entry.key);
        send(entry.value, entry.key.replaceFirst('12345', '54321'));
        expect(captured, isEmpty);
        send(entry.value, entry.key);
        send(entry.value, entry.key);
        expect(captured, [entry.value]);
      });
    }

    test('social routing rejects spoofed hosts and credentials', () {
      expect(socialWebPlatform('https://facebook.com.attacker.test/reel/123'), isNull);
      expect(socialWebPlatform('https://user@tiktok.com/@user/video/123'), isNull);
      expect(normalizeSocialWebUrl('http://www.tiktok.com/@u/video/123'),
          'https://www.tiktok.com/@u/video/123');
      expect(isSocialMediaCdn('https://evil.test/tiktokcdn.com/x.mp4',
          SocialWebPlatform.tiktok), isFalse);
      expect(isSocialMediaCdn('https://v.tiktokcdn.com/x.mp4?bytestart=1',
          SocialWebPlatform.tiktok), isFalse);
      expect(isSocialMediaCdn('https://v16-webapp-prime.tiktok.com/x.mp4',
          SocialWebPlatform.tiktok), isTrue);
      expect(isSocialMediaCdn('https://v16-webapp-prime.tiktok.com.evil.test/x',
          SocialWebPlatform.tiktok), isFalse);
      expect(isSocialMediaCdn('https://www.tiktok.com/x',
          SocialWebPlatform.tiktok), isFalse);
    });

    test('WebView stream reads chunks and cancels its reader', () async {
      final calls = <String>[];
      final chunks = [
        {'done': false, 'data': base64Encode([1, 2])},
        {'done': false, 'data': base64Encode([3])},
        {'done': true},
      ];
      final bytes = await downloadCapturedWebViewStream(
        Uri.parse('https://v16-webapp-prime.tiktok.com/video'),
        Uri.parse('https://www.tiktok.com/@user/video/123'),
        SocialWebPlatform.tiktok,
        currentPage: () async => 'https://www.tiktok.com/@user/video/123',
        execute: (body, args) async {
          if (body.contains('fetch(url')) {
            calls.add('start');
            return true;
          }
          if (body.contains('reader.read()')) {
            calls.add('read');
            return chunks.removeAt(0);
          }
          calls.add('cancel');
          return true;
        },
      ).expand((chunk) => chunk).toList();
      expect(bytes, [1, 2, 3]);
      expect(calls, ['start', 'read', 'read', 'read', 'cancel']);
    });

    test('WebView stream stops and cleans up when the post changes', () async {
      var checks = 0;
      var cancelled = false;
      await expectLater(
        downloadCapturedWebViewStream(
          Uri.parse('https://v16-webapp-prime.tiktok.com/video'),
          Uri.parse('https://www.tiktok.com/@user/video/123'),
          SocialWebPlatform.tiktok,
          currentPage: () async => checks++ == 0
              ? 'https://www.tiktok.com/@user/video/123'
              : 'https://www.tiktok.com/@user/video/456',
          execute: (body, args) async {
            if (body.contains('reader.cancel()')) cancelled = true;
            return true;
          },
        ).toList(),
        throwsA(isA<MediaDownloadException>()),
      );
      expect(cancelled, isTrue);
    });

    test('WebView stream rejects malformed chunks and cleans up', () async {
      var cancelled = false;
      await expectLater(
        downloadCapturedWebViewStream(
          Uri.parse('https://v16-webapp-prime.tiktok.com/video'),
          Uri.parse('https://www.tiktok.com/@user/video/123'),
          SocialWebPlatform.tiktok,
          currentPage: () async => 'https://www.tiktok.com/@user/video/123',
          execute: (body, args) async {
            if (body.contains('fetch(url')) return true;
            if (body.contains('reader.read()')) return {'done': false, 'data': ''};
            cancelled = true;
            return true;
          },
        ).toList(),
        throwsA(isA<MediaDownloadException>()),
      );
      expect(cancelled, isTrue);
    });

    test('captured stream sends cookies only to its CDN and rejects redirects', () async {
      final source = Uri.parse('https://v1.tiktokcdn.com/video.mp4?sig=123');
      final page = Uri.parse('https://www.tiktok.com/@user/video/123');
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        expect(request.url, source);
        expect(request.followRedirects, isFalse);
        expect(request.headers['Cookie'], 'session=test');
        expect(request.headers['Referer'], 'https://www.tiktok.com/');
        return http.Response('', 302, headers: {'location': 'https://evil.test/'});
      });
      await expectLater(
        downloadCapturedSocialStream(
          source,
          page,
          SocialWebPlatform.tiktok,
          'session=test',
          clientFactory: () => client,
        ).toList(),
        throwsA(isA<MediaDownloadException>()),
      );
      expect(requests, 1);
    });

    test('captured stream accepts complete MP4 without changing its signed URL', () async {
      final source = Uri.parse('https://v1.tiktokcdn.com/video.mp4?a=1&sig=a%2Fb');
      final client = MockClient((request) async {
        expect(request.url.toString(), source.toString());
        return http.Response.bytes([0, 0, 0, 12, 102, 116, 121, 112],
            200, headers: {'content-type': 'video/mp4'});
      });
      final bytes = await downloadCapturedSocialStream(
        source,
        Uri.parse('https://www.tiktok.com/@user/video/123'),
        SocialWebPlatform.tiktok,
        '',
        clientFactory: () => client,
      ).expand((chunk) => chunk).toList();
      expect(bytes, [0, 0, 0, 12, 102, 116, 121, 112]);
    });

    testWidgets('automatic Instagram capture accepts only the requested post and trusted CDN', (
      tester,
    ) async {
      final captured = <String>[];
      const post = 'https://www.instagram.com/reel/abc/';
      await tester.pumpWidget(
        MaterialApp(
          home: InAppMediaBrowserScreen(
            initialUrl: post,
            automaticInstagramDownload: true,
            watchClipboard: false,
            webViewBuilder: _testWebViewBuilder,
            onAutomaticMediaDownload: (url) async => captured.add(url),
          ),
        ),
      );
      final state = tester.state<InAppMediaBrowserScreenState>(
        find.byType(InAppMediaBrowserScreen),
      );
      void send(String mediaUrl, String pageUrl, {String mediaType = 'video'}) {
        state.handleIncomingDetectorMessage(jsonEncode({
          'type': 'video_active',
          'mediaUrl': mediaUrl,
          'pageUrl': pageUrl,
          'mediaType': mediaType,
        }));
      }

      send('https://cdninstagram.com.attacker.test/video.mp4', post);
      send('blob:https://instagram.com/id', post);
      await tester.pump();
      expect(
        find.text('Video doğrudan bir bağlantı sunmuyor; '
            'otomatik indirme bu akışta desteklenmeyebilir.'),
        findsOneWidget,
      );
      send('https://scontent.cdninstagram.com/audio.mp4', post, mediaType: 'audio');
      expect(captured, isEmpty);
      send('https://scontent.cdninstagram.com/video.mp4?sig=123', post);
      send('https://scontent.cdninstagram.com/video.mp4?sig=123', post);
      expect(captured, ['https://scontent.cdninstagram.com/video.mp4?sig=123']);
    });

    testWidgets('automatic Instagram capture ignores a different reel', (tester) async {
      final captured = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: InAppMediaBrowserScreen(
            initialUrl: 'https://instagram.com/reel/abc/',
            automaticInstagramDownload: true,
            watchClipboard: false,
            webViewBuilder: _testWebViewBuilder,
            onAutomaticMediaDownload: (url) async => captured.add(url),
          ),
        ),
      );
      final state = tester.state<InAppMediaBrowserScreenState>(
        find.byType(InAppMediaBrowserScreen),
      );
      state.handleIncomingDetectorMessage(jsonEncode({
        'type': 'video_active',
        'mediaUrl': 'https://scontent.cdninstagram.com/other.mp4',
        'pageUrl': 'https://instagram.com/reel/other/',
        'mediaType': 'video',
      }));
      expect(captured, isEmpty);
    });

    testWidgets('Updates active video dynamically when user switches videos', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: InAppMediaBrowserScreen(
            initialUrl: 'https://m.facebook.com',
            webViewBuilder: _testWebViewBuilder,
          ),
        ),
      );

      final state =
          tester.state(find.byType(InAppMediaBrowserScreen)) as dynamic;

      // Initial state: no video active yet
      expect(state.detectedVideoUrl, isNull);
      expect(state.isVideoActive, isFalse);

      // 1. User starts watching Video 1 (e.g. first reel)
      final video1Payload = jsonEncode({
        'type': 'video_active',
        'mediaUrl': 'https://video.cdn.com/reel1.mp4',
        'pageUrl': 'https://www.instagram.com/reel/Reel1/',
        'title': 'Awesome Reel 1',
        'isPlaying': true,
      });

      state.handleIncomingDetectorMessage(video1Payload);
      await tester.pump();

      // State must now reflect Video 1
      expect(state.detectedVideoUrl, equals('https://video.cdn.com/reel1.mp4'));
      expect(state.isVideoActive, isTrue);
      expect(state.pageTitle, equals('Awesome Reel 1'));

      // 2. User scrolls to Video 2 and it starts playing
      final video2Payload = jsonEncode({
        'type': 'video_active',
        'mediaUrl': 'https://video.cdn.com/reel2.mp4',
        'pageUrl': 'https://www.instagram.com/reel/Reel2/',
        'title': 'Awesome Reel 2',
        'isPlaying': true,
      });

      state.handleIncomingDetectorMessage(video2Payload);
      await tester.pump();

      // State MUST switch to Video 2 (NOT stuck on Video 1!)
      expect(state.detectedVideoUrl, equals('https://video.cdn.com/reel2.mp4'));
      expect(state.isVideoActive, isTrue);
      expect(state.pageTitle, equals('Awesome Reel 2'));

      // 3. User scrolls to Video 3 (blob-based video, using post URL fallback)
      final video3Payload = jsonEncode({
        'type': 'video_active',
        'mediaUrl': 'blob:https://www.tiktok.com/12345',
        'pageUrl': 'https://www.tiktok.com/@user/video/7123456789',
        'title': 'Viral TikTok Video 3',
        'isPlaying': true,
      });

      state.handleIncomingDetectorMessage(video3Payload);
      await tester.pump();

      // State MUST switch to Video 3's post URL because media is blob
      expect(
        state.detectedVideoUrl,
        equals('https://www.tiktok.com/@user/video/7123456789'),
      );
      expect(state.isVideoActive, isTrue);
      expect(state.pageTitle, equals('Viral TikTok Video 3'));

      // 4. Raw direct URL fallback message
      state.handleIncomingDetectorMessage('https://cdn.example.com/video4.mp4');
      await tester.pump();

      expect(
        state.detectedVideoUrl,
        equals('https://cdn.example.com/video4.mp4'),
      );
      expect(state.isVideoActive, isTrue);

      // When the selected video leaves the viewport, clear the old target
      // until the next visible video is detected.
      state.handleIncomingDetectorMessage(jsonEncode({'type': 'video_reset'}));
      await tester.pump();

      expect(state.detectedVideoUrl, isNull);
      expect(state.isVideoActive, isFalse);

      state.handleIncomingDetectorMessage(
        jsonEncode({
          'type': 'video_active',
          'mediaUrl': 'https://video.cdn.com/reel5.mp4',
          'pageUrl': 'https://www.instagram.com/reel/Reel5/',
          'title': 'Awesome Reel 5',
          'isPlaying': true,
        }),
      );
      await tester.pump();

      expect(state.detectedVideoUrl, equals('https://video.cdn.com/reel5.mp4'));
      expect(state.isVideoActive, isTrue);
    });
  });
}

Widget _testWebViewBuilder(BuildContext context) => const SizedBox.shrink();
