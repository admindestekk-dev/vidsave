import 'package:docman/docman.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vid_downloader_app/services/status_saver_service.dart';
import 'package:vid_downloader_app/status_saver_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'status saver asks for folder access then saves and shares media',
    (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repository = _FakeStatusSaverRepository();
      await tester.pumpWidget(
        MaterialApp(home: StatusSaverScreen(repository: repository)),
      );
      await tester.pumpAndSettle();

      expect(find.text('Durum Kaydedici'), findsOneWidget);
      expect(find.text('Klasöre İzin Ver'), findsOneWidget);
      expect(find.text('Resimler'), findsNothing);

      await tester.tap(find.text('Klasöre İzin Ver'));
      await tester.pumpAndSettle();

      expect(find.text('Resimler'), findsOneWidget);
      expect(find.text('Videolar'), findsOneWidget);
      expect(find.text('photo.jpg'), findsOneWidget);
      expect(find.text('clip.mp4'), findsNothing);

      await tester.tap(find.text('Kaydet'));
      await tester.pumpAndSettle();
      expect(repository.savedUris, ['content://status/photo']);
      expect(find.text('Galeriye kaydedildi'), findsOneWidget);

      await tester.tap(find.text('Videolar'));
      await tester.pumpAndSettle();
      expect(find.text('clip.mp4'), findsOneWidget);
      await tester.tap(find.text('Paylaş'));
      await tester.pumpAndSettle();
      expect(repository.sharedUris, ['content://status/video']);
      expect(find.text('Paylaşım açıldı.'), findsOneWidget);
    },
  );
}

class _FakeStatusSaverRepository implements StatusSaverRepository {
  final savedUris = <String>[];
  final sharedUris = <String>[];

  @override
  Future<String?> loadGrantedFolderUri() async => null;

  @override
  Future<String?> requestFolderAccess() async => 'content://status/tree';

  @override
  Future<List<StatusMedia>> listMedia(String folderUri) async => [
    StatusMedia(
      const DocumentFile(
        uri: 'content://status/photo',
        name: 'photo.jpg',
        type: 'image/jpeg',
        lastModified: 2,
      ),
    ),
    StatusMedia(
      const DocumentFile(
        uri: 'content://status/video',
        name: 'clip.mp4',
        type: 'video/mp4',
        lastModified: 1,
      ),
    ),
  ];

  @override
  Future<DocumentThumbnail?> thumbnail(StatusMedia media) async => null;

  @override
  Future<void> saveToGallery(StatusMedia media) async {
    savedUris.add(media.uri);
  }

  @override
  Future<bool> share(StatusMedia media) async {
    sharedUris.add(media.uri);
    return true;
  }
}
