import 'package:docman/docman.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

class StatusMedia {
  const StatusMedia(this.document);

  final DocumentFile document;

  String get name => document.name;

  String get uri => document.uri;

  String get mimeType {
    final declaredType = document.type.toLowerCase();
    if (declaredType.startsWith('image/') ||
        declaredType.startsWith('video/')) {
      return declaredType;
    }

    switch (name.split('.').last.toLowerCase()) {
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      case 'bmp':
        return 'image/bmp';
      case 'heic':
        return 'image/heic';
      case 'heif':
        return 'image/heif';
      case 'png':
        return 'image/png';
      case 'webp':
        return 'image/webp';
      case 'gif':
        return 'image/gif';
      case 'mp4':
        return 'video/mp4';
      case 'm4v':
        return 'video/x-m4v';
      case 'avi':
        return 'video/x-msvideo';
      case '3gp':
        return 'video/3gpp';
      case 'mkv':
        return 'video/x-matroska';
      case 'webm':
        return 'video/webm';
      case 'mov':
        return 'video/quicktime';
      case 'mpeg':
      case 'mpg':
        return 'video/mpeg';
      default:
        return '';
    }
  }

  bool get isImage => mimeType.startsWith('image/');
}

abstract interface class StatusSaverRepository {
  Future<String?> loadGrantedFolderUri();

  Future<String?> requestFolderAccess();

  Future<List<StatusMedia>> listMedia(String folderUri);

  Future<DocumentThumbnail?> thumbnail(StatusMedia media);

  Future<void> saveToGallery(StatusMedia media);

  Future<bool> share(StatusMedia media);
}

class DocManStatusSaverRepository implements StatusSaverRepository {
  static const _folderPreferenceKey = 'status_saver_tree_uri';
  static const _mediaStoreChannel = MethodChannel('vidsave/status_saver');
  static const _statusesDocumentId =
      'primary:Android/media/com.whatsapp/WhatsApp/Media/.Statuses';
  static final _initialTreeUri =
      'content://com.android.externalstorage.documents/tree/'
      '${Uri.encodeComponent(_statusesDocumentId)}';

  @override
  Future<String?> loadGrantedFolderUri() async {
    final preferences = await SharedPreferences.getInstance();
    final folderUri = preferences.getString(_folderPreferenceKey);
    if (folderUri == null) return null;

    final permission = await DocMan.perms.status(folderUri);
    if (permission == null || !_isStatusesTree(folderUri)) {
      await preferences.remove(_folderPreferenceKey);
      return null;
    }

    final directory = await DocumentFile.fromUri(folderUri);
    if (directory == null || !directory.isDirectory) {
      await preferences.remove(_folderPreferenceKey);
      return null;
    }
    return folderUri;
  }

  @override
  Future<String?> requestFolderAccess() async {
    final directory = await DocMan.pick.directory(initDir: _initialTreeUri);
    if (directory == null) return null;

    if (!directory.isDirectory || !_isStatusesTree(directory.uri)) {
      await DocMan.perms.release(directory.uri);
      throw const FormatException(
        'Lütfen Android/media/com.whatsapp/WhatsApp/Media/.Statuses klasörünü seçin.',
      );
    }

    if (await DocMan.perms.status(directory.uri) == null) {
      throw PlatformException(
        code: 'persisted_permission_missing',
        message: 'Klasör erişim izni kalıcı olarak kaydedilemedi.',
      );
    }

    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_folderPreferenceKey, directory.uri);
    return directory.uri;
  }

  @override
  Future<List<StatusMedia>> listMedia(String folderUri) async {
    final directory = await DocumentFile.fromUri(folderUri);
    if (directory == null || !directory.isDirectory) {
      throw PlatformException(
        code: 'status_folder_unavailable',
        message: 'Seçilen durum klasörüne erişilemiyor.',
      );
    }

    final documents = await directory.listDocuments();
    return documents
        .where(
          (document) =>
              document.isFile &&
              (document.type.toLowerCase().startsWith('image/') ||
                  document.type.toLowerCase().startsWith('video/') ||
                  _hasSupportedMediaExtension(document.name)),
        )
        .map(StatusMedia.new)
        .toList(growable: false);
  }

  @override
  Future<DocumentThumbnail?> thumbnail(StatusMedia media) =>
      media.document.thumbnail(width: 480, height: 480, quality: 75);

  @override
  Future<void> saveToGallery(StatusMedia media) async {
    if (!media.isImage && !media.mimeType.startsWith('video/')) {
      throw const FormatException('Bu dosya türü galeriye kaydedilemiyor.');
    }

    final location = await _mediaStoreChannel.invokeMethod<String>(
      'saveToGallery',
      {
        'sourceUri': media.uri,
        'fileName': media.name,
        'mimeType': media.mimeType,
      },
    );
    if (location == null || location.isEmpty) {
      throw PlatformException(
        code: 'empty_media_store_result',
        message: 'Galeriye kayıt sonucu alınamadı.',
      );
    }
  }

  @override
  Future<bool> share(StatusMedia media) =>
      media.document.share(title: 'Durum Kaydedici');

  bool _isStatusesTree(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null) return false;
    final segments = uri.pathSegments;
    final treeIndex = segments.indexOf('tree');
    if (treeIndex < 0 || treeIndex + 1 >= segments.length) return false;
    return Uri.decodeComponent(segments[treeIndex + 1]) == _statusesDocumentId;
  }

  bool _hasSupportedMediaExtension(String name) {
    const extensions = {
      'jpg',
      'jpeg',
      'bmp',
      'heic',
      'heif',
      'png',
      'webp',
      'gif',
      'mp4',
      'm4v',
      'avi',
      '3gp',
      'mkv',
      'webm',
      'mov',
      'mpeg',
      'mpg',
    };
    return extensions.contains(name.split('.').last.toLowerCase());
  }
}
