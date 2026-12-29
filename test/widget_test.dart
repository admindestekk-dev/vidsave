import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:video_player/video_player.dart';

import 'package:vid_downloader_app/batch_download_screen.dart';
import 'package:vid_downloader_app/admob_banner_widget.dart';
import 'package:vid_downloader_app/download_platforms.dart';
import 'package:vid_downloader_app/media_library.dart';
import 'package:vid_downloader_app/backend_settings.dart';
import 'package:vid_downloader_app/clipboard_auto_download_service.dart';
import 'package:vid_downloader_app/download_format_sheet.dart';
import 'package:vid_downloader_app/downloads_screen.dart';
import 'package:vid_downloader_app/home_screen.dart';
import 'package:vid_downloader_app/main.dart';
import 'package:vid_downloader_app/media_downloader.dart';
import 'package:vid_downloader_app/more_screen.dart';
import 'package:vid_downloader_app/music_player.dart';
import 'package:vid_downloader_app/screens/onboarding_screen.dart';
import 'package:vid_downloader_app/screens/private_vault_screen.dart';
import 'package:vid_downloader_app/services/status_saver_service.dart';
import 'package:vid_downloader_app/video_player_screen.dart';
import 'package:vid_downloader_app/welcome_screen.dart';
import 'package:vid_downloader_app/app_localizations.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'support/fake_browser.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('VidSave opens on the download tab', (WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: VidSaveHomePage(
          library: _TestMediaLibrary(),
          backendSettingsStore: _EmptyBackendSettingsStore(),
        ),
      ),
    );

    expect(find.byType(AppBar), findsOneWidget);
    expect(find.byType(VidSaveBrandTitle), findsOneWidget);
    expect(find.byType(Image), findsWidgets);
    expect(find.byType(BottomNavigationBar), findsOneWidget);
    expect(find.byKey(const ValueKey('watch_pro_reward_button')), findsOneWidget);
    expect(
      tester
          .widget<BottomNavigationBar>(find.byType(BottomNavigationBar))
          .currentIndex,
      1,
    );
    // Platform kareleri ve altlarındaki İNDİR butonları
    final l10n = AppLocalizations.of(
      tester.element(find.byType(QuickDownloadWindow)),
    );
    expect(
      find.text(l10n.text('btn_download')),
      findsNWidgets(kDownloadPlatforms.length),
    );
    final tiktok = kDownloadPlatforms.firstWhere(
      (platform) => platform.id == 'tiktok',
    );
    final instagram = kDownloadPlatforms.firstWhere(
      (platform) => platform.id == 'instagram',
    );

    final tiktokTile = find.ancestor(
      of: find.text(l10n.text(tiktok.labelKey)),
      matching: find.byType(PlatformButton),
    );
    final instagramTile = find.ancestor(
      of: find.text(l10n.text(instagram.labelKey)),
      matching: find.byType(PlatformButton),
    );
    expect(find.descendant(of: tiktokTile, matching: find.byType(PlatformLogo)), findsOneWidget);
    expect(find.descendant(of: instagramTile, matching: find.byType(PlatformLogo)), findsOneWidget);

    // Bu karelerde artık görselin üzerine harf bindirilmiyor.
    for (final (tile, letters) in [(tiktokTile, 'TT'), (instagramTile, 'İG')]) {
      final logo = find.descendant(of: tile, matching: find.byType(PlatformLogo));
      final image = find.descendant(of: logo, matching: find.byType(Image));
      expect(image, findsOneWidget);
      expect(find.descendant(of: logo, matching: find.text(letters)), findsNothing);
    }

  });

  testWidgets('home and status tabs keep the banner above navigation', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: VidSaveHomePage(
          library: const _TestMediaLibrary(),
          backendSettingsStore: const _EmptyBackendSettingsStore(),
          statusSaverRepository: _FakeStatusSaverRepository(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    void expectBannerAboveNavigation() {
      final scaffold = tester.widget<Scaffold>(
        find.descendant(
          of: find.byType(VidSaveHomePage),
          matching: find.byType(Scaffold),
        ).first,
      );
      final footer = scaffold.bottomNavigationBar! as Column;
      expect(footer.children.first, isA<AdBannerWidget>());
      expect(footer.children[1], isA<LayoutBuilder>());
      final banner = footer.children.first as AdBannerWidget;
      expect(banner.margin, EdgeInsets.zero);
    }

    expectBannerAboveNavigation();
    tester.widget<BottomNavigationBar>(find.byType(BottomNavigationBar)).onTap!(3);
    await tester.pumpAndSettle();
    expectBannerAboveNavigation();
  });

  testWidgets('quick download searches in browser tab', (tester) async {
    final platform = FakeBrowserPlatform();
    InAppWebViewPlatform.instance = platform;
    await tester.pumpWidget(
      const MaterialApp(
        home: VidSaveHomePage(
          library: _TestMediaLibrary(),
          backendSettingsStore: _EmptyBackendSettingsStore(),
        ),
      ),
    );
    await tester.enterText(
      find.descendant(
        of: find.byType(QuickDownloadWindow),
        matching: find.byType(TextField),
      ),
      'sanatçı & şarkı',
    );
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(
      tester.widget<BottomNavigationBar>(find.byType(BottomNavigationBar)).currentIndex,
      0,
    );
    expect(platform.controller.url!.queryParameters['q'], 'sanatçı & şarkı');
  });

  testWidgets('long-video card opens browser with the playback hint', (
    tester,
  ) async {
    final platform = FakeBrowserPlatform();
    InAppWebViewPlatform.instance = platform;
    await tester.pumpWidget(
      const MaterialApp(
        home: VidSaveHomePage(
          library: _TestMediaLibrary(),
          backendSettingsStore: _EmptyBackendSettingsStore(),
        ),
      ),
    );

    final card = find.byType(LongVideoDownloadCard);
    await tester.ensureVisible(card);
    await tester.tap(card);
    await tester.pumpAndSettle();

    expect(
      tester.widget<BottomNavigationBar>(find.byType(BottomNavigationBar)).currentIndex,
      0,
    );
    expect(
      find.text(
        'Web sayfasındaki videoyu oynattığınızda indirme butonu otomatik aktifleşir',
      ),
      findsOneWidget,
    );
  });

  testWidgets('standalone platform logos still use their images', (tester) async {
    final instagram = kDownloadPlatforms.firstWhere(
      (platform) => platform.id == 'instagram',
    );
    final tiktok = kDownloadPlatforms.firstWhere(
      (platform) => platform.id == 'tiktok',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Row(
          children: [
            PlatformLogo(platform: instagram),
            PlatformLogo(platform: tiktok),
          ],
        ),
      ),
    );
    final images = tester.widgetList<Image>(find.byType(Image)).toList();
    expect(images.map((image) => (image.image as AssetImage).assetName), [
      instagram.assetPath,
      tiktok.assetPath,
    ]);
  });

  testWidgets('app bar guide returns to the current tab', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: VidSaveHomePage(
          library: _TestMediaLibrary(),
          backendSettingsStore: _EmptyBackendSettingsStore(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Kullanım rehberi'));
    await tester.pumpAndSettle();
    expect(find.byType(OnboardingScreen), findsOneWidget);
    expect(find.text('Linki Kopyala'), findsOneWidget);

    await tester.tap(find.byKey(const Key('onboarding_skip_button')));
    await tester.pumpAndSettle();
    expect(find.byType(OnboardingScreen), findsNothing);
    expect(find.byType(VidSaveHomePage), findsOneWidget);

    await tester.tap(find.text('Ayarlar').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Kullanım rehberi'));
    await tester.pumpAndSettle();
    for (var i = 0; i < 4; i++) {
      await tester.tap(find.byKey(const Key('onboarding_action_button')));
      await tester.pumpAndSettle();
    }

    expect(find.byType(OnboardingScreen), findsNothing);
    expect(find.byType(VidSaveHomePage), findsOneWidget);
    expect(
      tester.widget<BottomNavigationBar>(find.byType(BottomNavigationBar)).currentIndex,
      4,
    );
  });

  testWidgets('navigation order and browser label fit on a narrow phone', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: VidSaveHomePage(
          library: _TestMediaLibrary(),
          backendSettingsStore: _EmptyBackendSettingsStore(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final homeScaffold = tester.widget<Scaffold>(
      find.descendant(
        of: find.byType(VidSaveHomePage),
        matching: find.byType(Scaffold),
      ).first,
    );
    final navigation = homeScaffold.bottomNavigationBar!;
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(bottomNavigationBar: navigation)),
    );
    await tester.pumpAndSettle();

    final bar = tester.widget<BottomNavigationBar>(find.byType(BottomNavigationBar));
    expect(
      bar.items.map((item) => item.label).toList(),
      ['Tarayıcı', 'İndir', 'Toplu İndirme', 'Durum', 'Ayarlar'],
    );
    final browserLabel = find.descendant(
      of: find.byType(BottomNavigationBar),
      matching: find.text('Tarayıcı'),
    );
    final paragraph = tester.renderObject<RenderParagraph>(browserLabel);
    expect(paragraph.getMaxIntrinsicWidth(double.infinity), lessThanOrEqualTo(paragraph.size.width));
  });

  testWidgets('copied external-browser links open download options once', (
    tester,
  ) async {
    var clipboardText = 'https://videos.example/watch?id=first';
    ClipboardAutoDownloadService.resetLastHandled();
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.getData') return {'text': clipboardText};
        return null;
      },
    );
    addTearDown(() {
      ClipboardAutoDownloadService.resetLastHandled();
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });

    Widget home() => const MaterialApp(
      home: VidSaveHomePage(
        library: _TestMediaLibrary(),
        backendSettingsStore: _EmptyBackendSettingsStore(),
        mediaResolver: _ClipboardTestResolver(),
      ),
    );

    await tester.pumpWidget(home());
    await tester.pumpAndSettle();
    expect(find.byType(DownloadFormatBottomSheet), findsOneWidget);
    expect(find.text('Video (MP4)'), findsOneWidget);
    expect(find.text('Ses (MP3)'), findsOneWidget);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.byType(DownloadFormatBottomSheet), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close_rounded).last);
    await tester.pumpAndSettle();
    expect(find.byType(DownloadFormatBottomSheet), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    ClipboardAutoDownloadService.resetLastHandled();
    await tester.pumpWidget(home());
    await tester.pumpAndSettle();
    expect(find.byType(DownloadFormatBottomSheet), findsNothing);

    clipboardText = 'https://www.tiktok.com/@user/video/second';
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.byType(DownloadFormatBottomSheet), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close_rounded).last);
    await tester.pumpAndSettle();
    clipboardText = 'https://videos.example/watch?id=first';
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.byType(DownloadFormatBottomSheet), findsOneWidget);
  });

  testWidgets('downloads screen opens the private vault', (tester) async {
    const secureStorageChannel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      secureStorageChannel,
      (call) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        secureStorageChannel,
        null,
      ),
    );

    await tester.pumpWidget(
      const MaterialApp(home: DownloadsScreen()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Gizli Kasa'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(PrivateVaultScreen), findsOneWidget);
  });

  testWidgets('back button returns to the İndir tab before leaving the app', (
    WidgetTester tester,
  ) async {
    final browserPlatform = FakeBrowserPlatform();
    InAppWebViewPlatform.instance = browserPlatform;
    // Capture Android's "pop the app" request instead of actually closing it.
    final navigatorCalls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        navigatorCalls.add(call);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await tester.pumpWidget(
      const MaterialApp(
        home: VidSaveHomePage(
          library: _TestMediaLibrary(),
          backendSettingsStore: _EmptyBackendSettingsStore(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    BottomNavigationBar navBar() =>
        tester.widget<BottomNavigationBar>(find.byType(BottomNavigationBar));

    final browserTab = find.descendant(
      of: find.byType(BottomNavigationBar),
      matching: find.text('Tarayıcı'),
    );
    await tester.tap(browserTab);
    await tester.pumpAndSettle();
    browserPlatform.controller.canGoBackValue = true;
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(navBar().currentIndex, 0);
    expect(browserPlatform.controller.goBackCalls, 1);
    expect(
      navigatorCalls.where((c) => c.method == 'SystemNavigator.pop'),
      isEmpty,
    );

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(navBar().currentIndex, 1);
    expect(
      navigatorCalls.where((c) => c.method == 'SystemNavigator.pop'),
      isEmpty,
    );

    final bulkTab = find.descendant(
      of: find.byType(BottomNavigationBar),
      matching: find.text('Toplu İndirme'),
    );

    await tester.tap(bulkTab);
    await tester.pumpAndSettle();
    expect(navBar().currentIndex, 2);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(navBar().currentIndex, 1);
    expect(
      navigatorCalls.where((c) => c.method == 'SystemNavigator.pop'),
      isEmpty,
    );

    // Back from the home tab may now leave the app.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      navigatorCalls.where((c) => c.method == 'SystemNavigator.pop'),
      isNotEmpty,
    );
  });

  testWidgets('bottom navigation switches between pages', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: VidSaveHomePage(
          library: _TestMediaLibrary(),
          backendSettingsStore: _EmptyBackendSettingsStore(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final l10n = AppLocalizations.of(
      tester.element(find.byType(QuickDownloadWindow)),
    );

    final browserButton = find.descendant(
      of: find.byType(BottomNavigationBar),
      matching: find.text('Tarayıcı'),
    );
    final bulkTab = find.descendant(
      of: find.byType(BottomNavigationBar),
      matching: find.text('Toplu İndirme'),
    );
    final moreTab = find.descendant(
      of: find.byType(BottomNavigationBar),
      matching: find.text('Ayarlar'),
    );
    final downloadTab = find.descendant(
      of: find.byType(BottomNavigationBar),
      matching: find.text('İndir'),
    );

    expect(browserButton, findsOneWidget);

    await tester.tap(bulkTab);
    await tester.pumpAndSettle();
    expect(find.byType(BatchDownloadScreen), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      find.text(l10n.text('btn_download')),
      findsNWidgets(kDownloadPlatforms.length),
    );

    await tester.tap(moreTab);
    await tester.pumpAndSettle();
    expect(find.text('Uygulama Ayarları'), findsOneWidget);
    expect(find.text('Dil Seçimi / Language'), findsOneWidget);

    await tester.tap(downloadTab);
    await tester.pumpAndSettle();
    expect(
      find.text(l10n.text('btn_download')),
      findsNWidgets(kDownloadPlatforms.length),
    );
    expect(find.widgetWithText(TextButton, 'Tarayıcı'), findsNothing);
    expect(find.widgetWithText(TextButton, 'Toplu İndir'), findsNothing);
  });

  testWidgets('backend settings validate and persist entered credentials', (
    WidgetTester tester,
  ) async {
    // Gizli geliştirici formu uzun; buton ekran dışında kalmasın diye
    // test ekranını daha yüksek bir çözünürlükte çalıştır.
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final store = _TestBackendSettingsStore();
    await tester.pumpWidget(
      MaterialApp(
        home: VidSaveHomePage(
          library: const _TestMediaLibrary(),
          backendSettingsStore: store,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ayarlar').first);
    await tester.pumpAndSettle();

    // Gizli geliştirici bölümünü açmak için başlığa 5 kez dokun.
    // Başlık, MoreScreen içindeki GestureDetector'da; AppBar başlığıyla
    // karışmaması için descendant ile hedeflenir.
    final titleFinder = find.descendant(
      of: find.byType(MoreScreen),
      matching: find.text('VidSave'),
    );
    expect(titleFinder, findsOneWidget);
    final titleCenter = tester.getCenter(titleFinder);
    for (var i = 0; i < 5; i++) {
      await tester.tapAt(titleCenter);
      await tester.pump();
    }
    await tester.pumpAndSettle();

    expect(find.text('Geliştirici Bölümü'), findsOneWidget);

    await tester.enterText(
      find.byType(TextFormField).at(0),
      'http://10.0.2.2:8787',
    );
    await tester.enterText(find.byType(TextFormField).at(1), 'test-secret');
    final saveButton = find.widgetWithText(OutlinedButton, 'Sadece Kaydet');
    await tester.ensureVisible(saveButton);
    await tester.pumpAndSettle();
    await tester.tap(saveButton);
    await tester.pumpAndSettle();

    expect(store.settings.baseUrl, 'http://10.0.2.2:8787');
    expect(store.settings.apiKey, 'test-secret');
    expect(find.text('Ayarlar güvenli biçimde kaydedildi.'), findsOneWidget);
  });

  testWidgets('VideoPlayerScreen opens with video asset and factory', (
    WidgetTester tester,
  ) async {
    final asset = AssetEntity(
      id: 'test-video',
      typeInt: AssetType.video.index,
      width: 1920,
      height: 1080,
      duration: 45,
      title: 'clip.mp4',
      createDateSecond: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    );
    final neverInitialized = Completer<VideoPlayerController>().future;

    await tester.pumpWidget(
      MaterialApp(
        home: VideoPlayerScreen(
          asset: asset,
          title: 'clip.mp4',
          controllerFactory: (_) => neverInitialized,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(VideoPlayerScreen), findsOneWidget);
    expect(find.text('clip.mp4'), findsOneWidget);
    expect(find.byTooltip('Geri'), findsOneWidget);
  });

  testWidgets('MusicPlayerScreen opens with audio file and plays audio', (
    WidgetTester tester,
  ) async {
    final tempDir = Directory.systemTemp.createTempSync('widget_aud_test');
    final audioFile = File('${tempDir.path}/track.mp3')
      ..writeAsStringSync('dummy');
    final player = _FakeMusicPlayer();

    await tester.pumpWidget(
      MaterialApp(
        home: MusicPlayerScreen(
          file: audioFile,
          title: 'track.mp3',
          playerFactory: (_) => player,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(MusicPlayerScreen), findsOneWidget);
    expect(find.text('Şimdi Çalıyor'), findsOneWidget);
    expect(player.source, isA<DeviceFileSource>());
    expect(player.isPlaying, isTrue);

    try {
      tempDir.deleteSync(recursive: true);
    } catch (_) {}
  });

  testWidgets('MusicPlayerScreen seeks and updates the pause state', (
    WidgetTester tester,
  ) async {
    final tempDir = Directory.systemTemp.createTempSync('widget_music_seek');
    final audioFile = File('${tempDir.path}/track.mp3')
      ..writeAsStringSync('dummy');
    final player = _FakeMusicPlayer();
    addTearDown(() => tempDir.deleteSync(recursive: true));

    await tester.pumpWidget(
      MaterialApp(
        home: MusicPlayerScreen(
          file: audioFile,
          title: 'track.mp3',
          playerFactory: (_) => player,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('10 saniye ileri'));
    await tester.pump();
    expect(player.lastSeek, const Duration(seconds: 10));

    await tester.tap(find.byTooltip('Duraklat'));
    await tester.pump();
    expect(player.isPlaying, isFalse);
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);

    await tester.tap(find.byTooltip('Oynat'));
    await tester.pump();
    expect(player.isPlaying, isTrue);
    expect(player.resumeCount, 2);
    expect(player.sourceCount, 1);
    expect(player.lastSeek, const Duration(seconds: 10));
    expect(find.byTooltip('Duraklat'), findsOneWidget);
  });

  testWidgets('MusicPlayerScreen uses live player state when UI is stale', (
    tester,
  ) async {
    final player = _FakeMusicPlayer();
    await player.resume();
    await tester.pumpWidget(
      MaterialApp(home: MusicPlayerScreen(player: player)),
    );
    await tester.pump();
    expect(find.byTooltip('Duraklat'), findsOneWidget);

    player.isPlaying = false;
    await tester.tap(find.byTooltip('Duraklat'));
    await tester.pump();
    expect(player.isPlaying, isTrue);
    expect(player.resumeCount, 2);
    expect(player.pauseCount, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    await player.dispose();
  });

  testWidgets('MiniPlayer button toggles without opening the full player', (
    tester,
  ) async {
    final player = _FakeMusicPlayer();
    await player.resume();
    final asset = AssetEntity(
      id: 'song', typeInt: AssetType.audio.index, width: 0, height: 0,
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: MiniPlayer(
        asset: asset, player: player, onClose: () {},
      )),
    ));
    await tester.tap(find.byTooltip('Duraklat'));
    await tester.pump();
    expect(player.isPlaying, isFalse);
    expect(find.byTooltip('Oynat'), findsOneWidget);
    expect(find.byType(MusicPlayerScreen), findsNothing);

    await tester.tap(find.byTooltip('Oynat'));
    await tester.pump();
    expect(player.isPlaying, isTrue);
    expect(player.resumeCount, 2);
    expect(player.sourceCount, 0);
    expect(find.byTooltip('Duraklat'), findsOneWidget);

    await player.pause();
    await tester.pump();
    expect(find.byTooltip('Oynat'), findsOneWidget);
    await player.resume();
    await tester.pump();
    expect(find.byTooltip('Duraklat'), findsOneWidget);

    player.isPlaying = false;
    await tester.tap(find.byTooltip('Duraklat'));
    await tester.pump();
    expect(player.isPlaying, isTrue);
    expect(player.resumeCount, 4);
    expect(player.pauseCount, 2);
    await tester.pumpWidget(const SizedBox.shrink());
    await player.dispose();
  });

  testWidgets('WelcomeScreen renders guest bypass button and proceeds to app', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('tr'),
        home: WelcomeScreen(
          animate: false,
          homeBuilder: (_) =>
              const Scaffold(body: Center(child: Text('VidSave'))),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Google ile Devam Et'), findsOneWidget);
    final guestButton = find.text('Giriş Yapmadan Ücretsiz Devam Et');
    expect(guestButton, findsOneWidget);

    await tester.tap(guestButton);
    await tester.pumpAndSettle();

    expect(find.text('VidSave'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(WelcomeScreen.prefKeyHasSeenWelcome), isTrue);
  });
}

class _FakeMusicPlayer implements MusicPlayerController {
  final _stateController = StreamController<PlayerState>.broadcast();
  final _positionController = StreamController<Duration>.broadcast();
  final _durationController = StreamController<Duration>.broadcast();
  final _completeController = StreamController<void>.broadcast();

  Source? source;
  bool isPlaying = false;
  int resumeCount = 0;
  int pauseCount = 0;
  int sourceCount = 0;
  Duration? lastSeek;

  @override
  PlayerState get state => isPlaying ? PlayerState.playing : PlayerState.paused;

  @override
  Stream<PlayerState> get onPlayerStateChanged => _stateController.stream;

  @override
  Stream<Duration> get onPositionChanged => _positionController.stream;

  @override
  Stream<Duration> get onDurationChanged => _durationController.stream;

  @override
  Stream<void> get onPlayerComplete => _completeController.stream;

  @override
  Future<void> setReleaseMode(ReleaseMode releaseMode) async {}

  @override
  Future<void> setSource(Source source) async {
    sourceCount++;
    this.source = source;
  }

  @override
  Future<void> resume() async {
    resumeCount++;
    isPlaying = true;
    _stateController.add(PlayerState.playing);
  }

  @override
  Future<void> pause() async {
    pauseCount++;
    isPlaying = false;
    _stateController.add(PlayerState.paused);
  }

  @override
  Future<void> seek(Duration position) async {
    lastSeek = position;
    _positionController.add(position);
  }

  @override
  Future<Duration?> getCurrentPosition() async => Duration.zero;

  @override
  Future<Duration?> getDuration() async => const Duration(seconds: 45);

  @override
  Future<void> stop() async {
    isPlaying = false;
    _stateController.add(PlayerState.stopped);
  }

  @override
  Future<void> dispose() async {
    await _stateController.close();
    await _positionController.close();
    await _durationController.close();
    await _completeController.close();
  }
}

class _FakeStatusSaverRepository extends Fake implements StatusSaverRepository {
  @override
  Future<String?> loadGrantedFolderUri() async => null;
}

class _EmptyBackendSettingsStore implements BackendSettingsStore {
  const _EmptyBackendSettingsStore();

  @override
  Future<BackendSettings> load() async => const BackendSettings();

  @override
  Future<void> save(BackendSettings settings) async {}
}

class _TestBackendSettingsStore implements BackendSettingsStore {
  BackendSettings settings = const BackendSettings();

  @override
  Future<BackendSettings> load() async => settings;

  @override
  Future<void> save(BackendSettings value) async => settings = value;
}

class _TestMediaLibrary implements MediaLibrary {
  const _TestMediaLibrary();

  @override
  Future<PermissionState> requestPermission() async =>
      PermissionState.authorized;

  @override
  Future<List<AssetEntity>> loadPage({
    required RequestType type,
    required int page,
    required int pageSize,
  }) async {
    return [];
  }

  @override
  void invalidateCache() {}
}

class _ClipboardTestResolver implements MediaResolver {
  const _ClipboardTestResolver();

  @override
  Future<MediaPreview> preview(Uri source, DownloadKind kind) async =>
      const MediaPreview(title: 'Test video');

  @override
  Future<ResolvedMedia> resolve(
    Uri source,
    DownloadKind kind, {
    int? height,
    double? startTime,
    double? endTime,
    String? audioEffect,
  }) => throw UnimplementedError();

  @override
  Future<List<SearchResultItem>> search(String query) async => [];
}
