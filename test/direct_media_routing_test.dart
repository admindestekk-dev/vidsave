import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vid_downloader_app/client_media_resolver.dart';
import 'package:vid_downloader_app/download_exception_handler.dart';
import 'package:vid_downloader_app/media_downloader.dart';
import 'package:vid_downloader_app/services/api_service.dart';
import 'package:vid_downloader_app/services/unified_download_engine.dart';

class _RecordingApiService extends ApiService {
  int analyzeCalls = 0;

  @override
  Future<AnalyzeResult> analyze({
    required String url,
    String type = 'video',
  }) async {
    analyzeCalls++;
    return const AnalyzeResult(
      downloadUrl: 'https://cdn.example/resolved.mp4',
      title: 'Backend result',
      filename: 'resolved.mp4',
      type: 'video',
      ext: 'mp4',
    );
  }
}

class _PreviewClientResolver extends ClientMediaResolver {
  @override
  Future<MediaPreview> preview(Uri source, DownloadKind kind) async =>
      MediaPreview(title: source.path, qualities: const []);
}

void main() {
  test('direct file routing respects media kind', () {
    expect(
      isDirectMediaUrlForKind(
        Uri.parse('https://cdn.example/video.mp4?token=sample'),
        DownloadKind.video,
      ),
      isTrue,
    );
    expect(
      isDirectMediaUrlForKind(
        Uri.parse('https://cdn.example/audio.mp3'),
        DownloadKind.audio,
      ),
      isTrue,
    );
    expect(
      isDirectMediaUrlForKind(
        Uri.parse('https://cdn.example/video.mp4'),
        DownloadKind.audio,
      ),
      isFalse,
    );
  });

  test('direct media preview does not call backend analyze', () async {
    final previousApi = ApiService.instance;
    final api = _RecordingApiService();
    ApiService.setInstance(api);
    addTearDown(() => ApiService.setInstance(previousApi));

    final preview = await UnifiedDownloadEngine.instance.preview(
      'https://cdn.example/public/video.mp4?token=sample',
      DownloadKind.video,
      fallbackResolver: _PreviewClientResolver(),
    );

    expect(api.analyzeCalls, 0);
    expect(preview.title, '/public/video.mp4');
  });

  test(
    'known access restriction codes are classified for browser fallback',
    () {
      expect(
        const ApiException(
          'Private',
          code: 'error.api.link.private',
        ).isAccessRestricted,
        isTrue,
      );
      expect(
        const ApiException(
          'Invalid backend token',
          code: 'error.api.auth.jwt.missing',
        ).isAccessRestricted,
        isFalse,
      );
    },
  );

  test('MP3 conversion of a video link still uses backend analyze', () async {
    final previousApi = ApiService.instance;
    final api = _RecordingApiService();
    ApiService.setInstance(api);
    addTearDown(() => ApiService.setInstance(previousApi));

    final preview = await UnifiedDownloadEngine.instance.preview(
      'https://cdn.example/public/video.mp4',
      DownloadKind.audio,
      fallbackResolver: _PreviewClientResolver(),
    );

    expect(api.analyzeCalls, 1);
    expect(preview.title, 'Backend result');
  });

  testWidgets('access restriction dialog offers an optional browser action', (
    tester,
  ) async {
    var openedBrowser = false;
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (buildContext) {
            context = buildContext;
            return const Scaffold(body: SizedBox.shrink());
          },
        ),
      ),
    );

    final dialogFuture = DownloadExceptionHandler.showAccessRestrictedDialog(
      context,
      error: const ApiException('Forbidden', statusCode: 403),
      onOpenBrowser: () => openedBrowser = true,
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('HTTP 403'), findsOneWidget);
    expect(find.text('Tarayıcıda Aç'), findsOneWidget);
    expect(openedBrowser, isFalse);

    await tester.tap(find.text('Tarayıcıda Aç'));
    await tester.pumpAndSettle();
    await dialogFuture;
    expect(openedBrowser, isTrue);
  });
}
