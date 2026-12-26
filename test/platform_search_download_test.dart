import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:vid_downloader_app/app_localizations.dart';
import 'package:vid_downloader_app/admob_service.dart';
import 'package:vid_downloader_app/backend_settings.dart';
import 'package:vid_downloader_app/download_platforms.dart';
import 'package:vid_downloader_app/main.dart';
import 'package:vid_downloader_app/media_downloader.dart';
import 'package:vid_downloader_app/media_library.dart';
import 'package:vid_downloader_app/services/download_manager.dart';

class _MockMediaLibrary implements MediaLibrary {
  const _MockMediaLibrary();

  @override
  Future<PermissionState> requestPermission() async =>
      PermissionState.authorized;

  @override
  Future<List<AssetEntity>> loadPage({
    required RequestType type,
    required int page,
    required int pageSize,
  }) async =>
      const [];

  @override
  void invalidateCache() {}
}

class _MockSettingsStore implements BackendSettingsStore {
  BackendSettings settings = BackendSettings.fromInput(
    baseUrl: 'http://10.0.2.2:8787',
    apiKey: '',
  );

  @override
  Future<BackendSettings> load() async => settings;

  @override
  Future<void> save(BackendSettings value) async {
    settings = value;
  }
}

class _MockResolver implements MediaResolver {
  final resolvedCalls = <String>[];

  @override
  Future<MediaPreview> preview(Uri source, DownloadKind kind) async {
    return const MediaPreview(
      title: 'Örnek FB Eğlenceli Video',
      qualities: [
        VideoQuality(height: 1080, label: '1080p Full HD', sizeInBytes: 52428800),
        VideoQuality(height: 720, label: '720p HD', sizeInBytes: 26214400),
        VideoQuality(height: 480, label: '480p Standart', sizeInBytes: 13107200),
      ],
    );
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
    resolvedCalls.add('${source.path}|height=$height');
    return ResolvedMedia(
      url: Uri.parse('http://10.0.2.2:8787/media.mp4'),
      fileName: 'fb_video_${height ?? 0}.mp4',
    );
  }

  @override
  Future<List<SearchResultItem>> search(String query) async {
    return [
      SearchResultItem(
        id: '1',
        baslik: '$query Şarkısı 1',
        kanal: 'Sanatçı Kanalı',
        sure: '3:45',
        url: 'https://youtube.com/watch?v=mock1',
      ),
      SearchResultItem(
        id: '2',
        baslik: '$query Şarkısı 2',
        kanal: 'Müzik Prodüksiyon',
        sure: '4:12',
        url: 'https://youtube.com/watch?v=mock2',
      ),
    ];
  }
}

class _MockDownloader extends MediaDownloader {
  _MockDownloader() : super(directoryProvider: () async => _dir);
  static final _dir = Directory.systemTemp.createTempSync('platform_test');

  @override
  Future<File> download(
    ResolvedMedia media, {
    DownloadProgressCallback? onProgress,
    Duration timeout = const Duration(minutes: 30),
    bool publishToMediaStore = true,
  }) async {
    final file = File('${_dir.path}/${media.fileName}');
    await file.writeAsBytes(const [1, 2, 3]);
    onProgress?.call(3, 3);
    return file;
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AdmobService.instance.disableAdsForTesting = true;
    DownloadManager.instance.clearAllTasks();
  });

  tearDown(() {
    DownloadManager.instance.clearAllTasks();
  });

  var nextRequest = 0;
  Future<void> openQualityOptions(
    WidgetTester tester, {
    required String platformId,
    required _MockResolver resolver,
    _MockResolver? qualityResolver,
    required Future<void> Function(FutureOr<void> Function()) showRewardedAd,
  }) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PlatformSearchDownloadModal(
            platform: kDownloadPlatforms.firstWhere((p) => p.id == platformId),
            resolver: resolver,
            qualityResolver: qualityResolver,
            downloader: _MockDownloader(),
            showRewardedAd: showRewardedAd,
          ),
        ),
      ),
    );
    await tester.enterText(
      find.byType(TextField).first,
      'https://facebook.com/reel/quality-test-${nextRequest++}',
    );
    await tester.tap(find.text('ARA'));
    await tester.pumpAndSettle();
  }

  testWidgets('only the lowest listed video quality bypasses the reward gate', (
    tester,
  ) async {
    final resolver = _MockResolver();
    var adRequests = 0;
    await openQualityOptions(
      tester,
      platformId: 'facebook',
      resolver: resolver,
      showRewardedAd: (download) async {
        adRequests++;
      },
    );

    expect(find.text('Reklam İzle'), findsNWidgets(3));
    await tester.ensureVisible(find.byKey(const ValueKey('quality_480')));
    await tester.tap(find.byKey(const ValueKey('quality_480')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(adRequests, 0);
    expect(resolver.resolvedCalls.any((call) => call.contains('height=480')), isTrue);
  });

  testWidgets('selected quality uses the configured quality resolver', (
    tester,
  ) async {
    final previewResolver = _MockResolver();
    final qualityResolver = _MockResolver();
    await openQualityOptions(
      tester,
      platformId: 'facebook',
      resolver: previewResolver,
      qualityResolver: qualityResolver,
      showRewardedAd: (download) async {},
    );
    await tester.ensureVisible(find.byKey(const ValueKey('quality_480')));
    await tester.tap(find.byKey(const ValueKey('quality_480')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(previewResolver.resolvedCalls, isEmpty);
    expect(
      qualityResolver.resolvedCalls.any((call) => call.contains('height=480')),
      isTrue,
    );
  });

  testWidgets('higher video quality starts only after the reward callback', (
    tester,
  ) async {
    final resolver = _MockResolver();
    final adClosed = Completer<void>();
    FutureOr<void> Function()? reward;
    var adRequests = 0;
    await openQualityOptions(
      tester,
      platformId: 'facebook',
      resolver: resolver,
      showRewardedAd: (download) {
        adRequests++;
        reward = download;
        return adClosed.future;
      },
    );

    await tester.ensureVisible(find.byKey(const ValueKey('quality_720')));
    await tester.tap(find.byKey(const ValueKey('quality_720')));
    await tester.pump();
    expect(adRequests, 1);
    expect(resolver.resolvedCalls, isEmpty);
    expect(
      tester.widget<FilledButton>(find.byKey(const ValueKey('quality_480'))).onPressed,
      isNull,
    );

    unawaited(Future<void>.sync(reward!));
    adClosed.complete();
    await tester.pump(const Duration(milliseconds: 200));
    expect(resolver.resolvedCalls.any((call) => call.contains('height=720')), isTrue);
  });

  testWidgets('audio marks higher bitrates and leaves 128 kbps free', (
    tester,
  ) async {
    final resolver = _MockResolver();
    var adRequests = 0;
    await openQualityOptions(
      tester,
      platformId: 'mp3',
      resolver: resolver,
      showRewardedAd: (download) async {
        adRequests++;
      },
    );

    expect(find.text('Reklam İzle'), findsNWidgets(2));
    await tester.ensureVisible(find.byKey(const ValueKey('quality_128')));
    await tester.tap(find.byKey(const ValueKey('quality_128')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(adRequests, 0);
    expect(resolver.resolvedCalls.any((call) => call.contains('height=128')), isTrue);
  });

  testWidgets('higher audio quality uses the reward gate', (tester) async {
    final resolver = _MockResolver();
    var adRequests = 0;
    await openQualityOptions(
      tester,
      platformId: 'mp3',
      resolver: resolver,
      showRewardedAd: (download) async {
        adRequests++;
        await download();
      },
    );
    await tester.ensureVisible(find.byKey(const ValueKey('quality_192')));
    await tester.tap(find.byKey(const ValueKey('quality_192')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(adRequests, 1);
    expect(resolver.resolvedCalls.any((call) => call.contains('height=192')), isTrue);
  });

  testWidgets('best audio quality requests 320 kbps', (tester) async {
    final resolver = _MockResolver();
    await openQualityOptions(
      tester,
      platformId: 'mp3',
      resolver: resolver,
      showRewardedAd: (download) async => download(),
    );
    await tester.ensureVisible(find.byKey(const ValueKey('quality_0')));
    await tester.tap(find.byKey(const ValueKey('quality_0')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(resolver.resolvedCalls.any((call) => call.contains('height=320')), isTrue);
  });

  testWidgets('closing a rewarded ad without a reward leaves download stopped', (
    tester,
  ) async {
    final resolver = _MockResolver();
    await openQualityOptions(
      tester,
      platformId: 'facebook',
      resolver: resolver,
      showRewardedAd: (download) async {},
    );
    await tester.ensureVisible(find.byKey(const ValueKey('quality_720')));
    await tester.tap(find.byKey(const ValueKey('quality_720')));
    await tester.pump();
    expect(resolver.resolvedCalls, isEmpty);
    expect(
      tester.widget<FilledButton>(find.byKey(const ValueKey('quality_720'))).onPressed,
      isNotNull,
    );
  });

  testWidgets('tapping platform tile opens search modal and allows downloading specific quality directly', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final resolver = _MockResolver();
    final downloader = _MockDownloader();

    await tester.pumpWidget(
      MaterialApp(
        home: VidSaveHomePage(
          library: const _MockMediaLibrary(),
          backendSettingsStore: _MockSettingsStore(),
          mediaResolver: resolver,
          mediaDownloader: downloader,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final l10n = AppLocalizations.of(
      tester.element(find.byType(VidSaveHomePage)),
    );
    final facebook = kDownloadPlatforms.firstWhere(
      (platform) => platform.id == 'facebook',
    );

    // Tap on the Facebook shortcut.
    final fbTile = find.text(l10n.text(facebook.labelKey));
    expect(fbTile, findsOneWidget);
    await tester.tap(fbTile);
    await tester.pumpAndSettle();

    // Verify platform search modal opened
    expect(find.text(l10n.text('input_search_or_paste')), findsWidgets);
    expect(find.text('ARA'), findsOneWidget);

    // Enter search query
    final searchInput = find.descendant(
      of: find.byType(PlatformSearchDownloadModal),
      matching: find.byType(TextField),
    );
    await tester.enterText(searchInput, 'https://facebook.com/reel/12345');
    await tester.pump();

    // Click ARA button
    await tester.tap(find.text('ARA'));
    await tester.pumpAndSettle();

    // Verify video title and qualities with their own INDIR buttons
    expect(find.text('Örnek FB Eğlenceli Video'), findsOneWidget);
    expect(find.text('1080p Full HD'), findsOneWidget);
    expect(find.text('720p HD'), findsOneWidget);
    expect(find.text('480p Standart'), findsOneWidget);

    for (final height in [1080, 720, 480]) {
      final qualityButton = find.byKey(ValueKey('quality_$height'));
      expect(qualityButton, findsOneWidget);
      expect(
        find.descendant(
          of: qualityButton,
          matching: find.text(l10n.text('btn_download')),
        ),
        findsOneWidget,
      );
    }
    expect(find.byKey(const ValueKey('watermark_free_download')), findsNothing);
    expect(find.textContaining('Filigran'), findsNothing);

    // Each quality has its own INDIR button beside it
    final indirButtons = find.text(l10n.text('btn_download'));
    expect(indirButtons, findsWidgets);

    // Click download on 720p HD quality
    final hd720QualityContainer = find.ancestor(
      of: find.text('720p HD'),
      matching: find.byType(Container),
    );
    final hd720DownloadBtn = find.descendant(
      of: hd720QualityContainer,
      matching: find.byKey(const ValueKey('quality_720')),
    );
    expect(hd720DownloadBtn, findsOneWidget);
    await tester.tap(hd720DownloadBtn);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // Confirm that 720 was resolved
    expect(resolver.resolvedCalls.any((call) => call.contains('height=720')), isTrue);
  });

  testWidgets('tapping Pinterest platform tile opens search modal with correct styling and allowed domains', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final resolver = _MockResolver();
    final downloader = _MockDownloader();

    await tester.pumpWidget(
      MaterialApp(
        home: VidSaveHomePage(
          library: const _MockMediaLibrary(),
          backendSettingsStore: _MockSettingsStore(),
          mediaResolver: resolver,
          mediaDownloader: downloader,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final l10n = AppLocalizations.of(
      tester.element(find.byType(VidSaveHomePage)),
    );
    final pinterest = kDownloadPlatforms.firstWhere(
      (platform) => platform.id == 'pinterest',
    );

    // Verify Pinterest card is present on grid
    final pinterestTile = find.text(l10n.text(pinterest.labelKey));
    expect(pinterestTile, findsOneWidget);
    await tester.ensureVisible(pinterestTile);
    await tester.tap(pinterestTile);
    await tester.pumpAndSettle();

    // Verify Pinterest search modal opened with appropriate hints
    expect(find.text(l10n.text(pinterest.labelKey)), findsWidgets);
    expect(find.text(pinterest.hint), findsOneWidget);

    final searchInput = find.descendant(
      of: find.byType(BottomSheet),
      matching: find.byType(TextField),
    );
    await tester.enterText(searchInput, 'https://www.pinterest.com/pin/123456789/');
    await tester.pump();

    await tester.tap(find.text('ARA'));
    await tester.pumpAndSettle();

    expect(find.text('Örnek FB Eğlenceli Video'), findsOneWidget);
  });
}
