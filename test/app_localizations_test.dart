import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vid_downloader_app/app_localizations.dart';

void main() {
  group('AppLocalizations & Global Language Support', () {
    test('Turkish locale returns Turkish strings', () {
      final l10n = AppLocalizations(const Locale('tr'));
      expect(l10n.text('nav_videos'), 'Videolar');
      expect(l10n.text('nav_music'), 'Müzik');
      expect(l10n.text('downloads_screen_title'), 'İndirilenler');
      expect(
        l10n.text('browser_media_protected_unsupported'),
        'Bu medya kaynağı korumalı veya desteklenmiyor',
      );
      expect(l10n.isRtl, isFalse);
    });

    test('English locale returns English strings', () {
      final l10n = AppLocalizations(const Locale('en'));
      expect(l10n.text('nav_videos'), 'Videos');
      expect(l10n.text('nav_music'), 'Music');
      expect(l10n.text('downloads_screen_title'), 'Downloads');
      expect(l10n.isRtl, isFalse);
    });

    test('German locale returns German strings', () {
      final l10n = AppLocalizations(const Locale('de'));
      expect(l10n.text('nav_videos'), 'Videos');
      expect(l10n.text('nav_music'), 'Musik');
      expect(l10n.text('downloads_screen_title'), 'Downloads');
    });

    test('Spanish locale returns Spanish strings', () {
      final l10n = AppLocalizations(const Locale('es'));
      expect(l10n.text('nav_videos'), 'Videos');
      expect(l10n.text('nav_music'), 'Música');
      expect(l10n.text('downloads_screen_title'), 'Descargas');
    });

    test('Arabic (RTL) locale returns Arabic strings and isRtl is true', () {
      final l10n = AppLocalizations(const Locale('ar'));
      expect(l10n.text('nav_videos'), 'فيديوهات');
      expect(l10n.text('nav_music'), 'موسيقى');
      expect(l10n.text('downloads_screen_title'), 'التنزيلات');
      expect(l10n.isRtl, isTrue);
    });

    test('Persian (RTL) locale returns Persian strings and isRtl is true', () {
      final l10n = AppLocalizations(const Locale('fa'));
      expect(l10n.text('nav_videos'), 'ویدیوها');
      expect(l10n.text('nav_music'), 'موسیقی');
      expect(l10n.isRtl, isTrue);
    });

    test('Italian locale returns Italian strings', () {
      final l10n = AppLocalizations(const Locale('it'));
      expect(l10n.text('nav_videos'), 'Video');
      expect(l10n.text('nav_music'), 'Musica');
      expect(l10n.text('downloads_screen_title'), 'Download');
      expect(l10n.text('download_video_btn'), 'Scarica Video');
    });

    test('Portuguese locale returns Portuguese strings', () {
      final l10n = AppLocalizations(const Locale('pt'));
      expect(l10n.text('nav_videos'), 'Vídeos');
      expect(l10n.text('nav_music'), 'Música');
      expect(l10n.text('downloads_screen_title'), 'Downloads');
      expect(l10n.text('download_video_btn'), 'Baixar Vídeo');
    });

    test('Critical media strings exist for all 8 primary languages', () {
      const primaryLocales = ['tr', 'en', 'de', 'fr', 'es', 'it', 'ar', 'pt'];
      for (final code in primaryLocales) {
        final l10n = AppLocalizations(Locale(code));
        expect(l10n.text('download_video_btn').isNotEmpty, isTrue);
        expect(l10n.text('download_audio_btn').isNotEmpty, isTrue);
        expect(l10n.text('quick_download_title').isNotEmpty, isTrue);
        expect(l10n.text('quick_download_empty_url').isNotEmpty, isTrue);
        expect(l10n.text('type_video').isNotEmpty, isTrue);
        expect(l10n.text('type_audio').isNotEmpty, isTrue);
        expect(l10n.text('pro_active').isNotEmpty, isTrue);
      }
    });

    test('Settings labels are localized for all selectable languages', () {
      const expectedLanguageLabels = {
        'tr': 'Dil Seçimi / Language',
        'en': 'Language',
        'de': 'Sprache',
        'fr': 'Langue',
        'es': 'Idioma',
        'it': 'Lingua',
        'pt': 'Idioma',
        'ar': 'اللغة',
        'ru': 'Язык',
        'zh': '语言',
      };

      for (final entry in expectedLanguageLabels.entries) {
        final l10n = AppLocalizations(Locale(entry.key));
        expect(l10n.text('language_selection'), entry.value);
        expect(l10n.text('settings_preferences'), isNotEmpty);
        expect(l10n.text('private_vault'), isNotEmpty);
        expect(l10n.text('disclaimer_body'), isNotEmpty);
      }
    });

    test(
      'Platform shortcut labels are localized in every selectable language',
      () {
        const expectedInstagramLabels = {
          'tr': 'Instagram Video İndir',
          'en': 'Download Instagram Video',
          'es': 'Descargar video de Instagram',
          'de': 'Instagram-Video herunterladen',
          'fr': 'Télécharger la vidéo Instagram',
          'ru': 'Скачать видео Instagram',
          'ar': 'تنزيل فيديو Instagram',
          'zh': '下载 Instagram 视频',
        };

        for (final entry in expectedInstagramLabels.entries) {
          expect(
            AppLocalizations(Locale(entry.key)).text(
              'platform_instagram_label',
            ),
            entry.value,
          );
        }
      },
    );

    test('Unknown world language (e.g. Swahili sw) falls back gracefully to English', () {
      final l10n = AppLocalizations(const Locale('sw'));
      expect(l10n.text('nav_videos'), 'Videos');
      expect(l10n.text('nav_music'), 'Music');
      expect(l10n.text('downloads_screen_title'), 'Downloads');
      expect(l10n.isRtl, isFalse);
    });
  });
}
