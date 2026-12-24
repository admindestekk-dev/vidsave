import 'dart:async';
import 'dart:io';

import 'package:docman/docman.dart';
import 'package:flutter/material.dart';

import 'app_localizations.dart';
import 'services/status_saver_service.dart';

class StatusSaverScreen extends StatefulWidget {
  const StatusSaverScreen({super.key, this.repository});

  final StatusSaverRepository? repository;

  @override
  State<StatusSaverScreen> createState() => _StatusSaverScreenState();
}

class _StatusSaverScreenState extends State<StatusSaverScreen> {
  late final StatusSaverRepository _repository =
      widget.repository ?? DocManStatusSaverRepository();
  final Map<String, Future<DocumentThumbnail?>> _thumbnails = {};
  String? _folderUri;
  String? _error;
  List<StatusMedia> _images = const [];
  List<StatusMedia> _videos = const [];
  final Set<String> _busyItems = {};
  bool _isLoading = true;
  bool _isRequestingAccess = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadGrantedFolder());
  }

  Future<void> _loadGrantedFolder() async {
    if (!Platform.isAndroid && widget.repository == null) {
      setState(() {
        _error = AppLocalizations.of(context).text('status_saver_android_only');
        _isLoading = false;
      });
      return;
    }

    try {
      final folderUri = await _repository.loadGrantedFolderUri();
      if (folderUri == null) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }
      final media = await _repository.listMedia(folderUri);
      if (!mounted) return;
      _setMedia(folderUri, media);
    } catch (error, stackTrace) {
      debugPrint('Durum klasörü yüklenemedi: $error\n$stackTrace');
      if (mounted) {
        setState(() {
          _error = AppLocalizations.of(context).text('status_saver_load_error');
          _isLoading = false;
        });
      }
    }
  }

  void _setMedia(String folderUri, List<StatusMedia> media) {
    media.sort(
      (first, second) =>
          second.document.lastModified.compareTo(first.document.lastModified),
    );
    setState(() {
      _folderUri = folderUri;
      _images = media.where((item) => item.isImage).toList(growable: false);
      _videos = media
          .where((item) => item.mimeType.startsWith('video/'))
          .toList(growable: false);
      _thumbnails.clear();
      _error = null;
      _isLoading = false;
    });
  }

  Future<void> _requestFolderAccess() async {
    if (_isRequestingAccess) return;
    setState(() {
      _isRequestingAccess = true;
      _error = null;
    });
    try {
      final folderUri = await _repository.requestFolderAccess();
      if (!mounted || folderUri == null) return;
      setState(() => _isLoading = true);
      final media = await _repository.listMedia(folderUri);
      if (mounted) _setMedia(folderUri, media);
    } catch (error, stackTrace) {
      debugPrint('Durum klasörü izni alınamadı: $error\n$stackTrace');
      if (mounted) {
        setState(() {
          _error = error is FormatException
              ? error.message
              : AppLocalizations.of(context)
                    .text('status_saver_permission_error');
        });
      }
    } finally {
      if (mounted) setState(() => _isRequestingAccess = false);
    }
  }

  Future<void> _refresh() async {
    final folderUri = _folderUri;
    if (folderUri == null || _isLoading) return;
    setState(() => _isLoading = true);
    try {
      final media = await _repository.listMedia(folderUri);
      if (mounted) _setMedia(folderUri, media);
    } catch (error, stackTrace) {
      debugPrint('Durum dosyaları yenilenemedi: $error\n$stackTrace');
      if (mounted) {
        setState(() {
          _error = AppLocalizations.of(context).text('status_saver_load_error');
          _isLoading = false;
        });
      }
    }
  }

  Future<void> _save(StatusMedia media) async {
    if (!_busyItems.add(media.uri)) return;
    setState(() {});
    try {
      await _repository.saveToGallery(media);
      if (mounted) _showMessage('status_saver_saved');
    } catch (error, stackTrace) {
      debugPrint('Durum galeriye kaydedilemedi: $error\n$stackTrace');
      if (mounted) _showMessage('status_saver_save_error');
    } finally {
      _busyItems.remove(media.uri);
      if (mounted) setState(() {});
    }
  }

  Future<void> _share(StatusMedia media) async {
    if (!_busyItems.add(media.uri)) return;
    setState(() {});
    try {
      final shared = await _repository.share(media);
      if (!mounted) return;
      _showMessage(
        shared ? 'status_saver_share_started' : 'status_saver_share_error',
      );
    } catch (error, stackTrace) {
      debugPrint('Durum paylaşımı başlatılamadı: $error\n$stackTrace');
      if (mounted) _showMessage('status_saver_share_error');
    } finally {
      _busyItems.remove(media.uri);
      if (mounted) setState(() {});
    }
  }

  Future<DocumentThumbnail?> _thumbnailFor(StatusMedia media) =>
      _thumbnails.putIfAbsent(media.uri, () => _repository.thumbnail(media));

  void _showMessage(String key) {
    final l10n = AppLocalizations.of(context);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(l10n.text(key)),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final hasAccess = _folderUri != null;

    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: Text(l10n.text('status_saver_title')),
          actions: [
            if (hasAccess)
              IconButton(
                tooltip: l10n.text('status_saver_refresh'),
                onPressed: _isLoading ? null : _refresh,
                icon: const Icon(Icons.refresh_rounded),
              ),
          ],
          bottom: hasAccess
              ? TabBar(
                  tabs: [
                    Tab(text: l10n.text('status_saver_images')),
                    Tab(text: l10n.text('status_saver_videos')),
                  ],
                )
              : null,
        ),
        body: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : !hasAccess
            ? _buildPermissionCard(context)
            : _error != null
            ? _buildError(context)
            : TabBarView(
                children: [
                  _buildMediaGrid(_images, l10n),
                  _buildMediaGrid(_videos, l10n),
                ],
              ),
      ),
    );
  }

  Widget _buildPermissionCard(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = Theme.of(context).colorScheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Card(
          elevation: 2,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.primaryContainer,
                    shape: BoxShape.circle,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(18),
                    child: Icon(
                      Icons.folder_open_rounded,
                      size: 38,
                      color: colors.onPrimaryContainer,
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  l10n.text('status_saver_permission_title'),
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleLarge
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 10),
                Text(
                  l10n.text('status_saver_permission_body'),
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                const SizedBox(height: 14),
                SelectableText(
                  'Android/media/com.whatsapp/WhatsApp/Media/.Statuses',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: colors.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: colors.error),
                  ),
                ],
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: _isRequestingAccess ? null : _requestFolderAccess,
                  icon: _isRequestingAccess
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.folder_open_rounded),
                  label: Text(l10n.text('status_saver_choose_folder')),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildError(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline_rounded, color: colors.error, size: 42),
            const SizedBox(height: 12),
            Text(_error!, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            TextButton.icon(
              onPressed: _refresh,
              icon: const Icon(Icons.refresh_rounded),
              label: Text(
                AppLocalizations.of(context).text('status_saver_refresh'),
              ),
            ),
            FilledButton.icon(
              onPressed: _isRequestingAccess ? null : _requestFolderAccess,
              icon: const Icon(Icons.folder_open_rounded),
              label: Text(
                AppLocalizations.of(context).text('status_saver_choose_folder'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMediaGrid(List<StatusMedia> media, AppLocalizations l10n) {
    if (media.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            l10n.text('status_saver_empty'),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _refresh,
      child: GridView.builder(
        padding: const EdgeInsets.all(12),
        physics: const AlwaysScrollableScrollPhysics(),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 2,
          crossAxisSpacing: 12,
          mainAxisSpacing: 12,
          childAspectRatio: 0.72,
        ),
        itemCount: media.length,
        itemBuilder: (context, index) => _buildMediaCard(media[index], l10n),
      ),
    );
  }

  Widget _buildMediaCard(StatusMedia media, AppLocalizations l10n) {
    final theme = Theme.of(context);
    final isBusy = _busyItems.contains(media.uri);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                FutureBuilder<DocumentThumbnail?>(
                  future: _thumbnailFor(media),
                  builder: (context, snapshot) {
                    final thumbnail = snapshot.data;
                    if (thumbnail == null) {
                      return ColoredBox(
                        color: theme.colorScheme.surfaceContainerHighest,
                        child: Center(
                          child: Icon(
                            media.isImage
                                ? Icons.image_rounded
                                : Icons.play_circle_outline_rounded,
                            size: 42,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      );
                    }
                    return Image.memory(
                      thumbnail.bytes,
                      fit: BoxFit.cover,
                      width: double.infinity,
                      errorBuilder: (_, _, _) => ColoredBox(
                        color: theme.colorScheme.surfaceContainerHighest,
                        child: const Center(
                          child: Icon(Icons.broken_image_outlined, size: 40),
                        ),
                      ),
                    );
                  },
                ),
                if (!media.isImage)
                  const Positioned(
                    top: 8,
                    right: 8,
                    child: CircleAvatar(
                      backgroundColor: Colors.black54,
                      child: Icon(
                        Icons.play_arrow_rounded,
                        color: Colors.white,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
            child: Text(
              media.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall,
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: Row(
              children: [
                Expanded(
                  child: TextButton.icon(
                    onPressed: isBusy ? null : () => _save(media),
                    icon: isBusy
                        ? const SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.save_alt_rounded, size: 18),
                    label: Text(
                      l10n.text('status_saver_save'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                Expanded(
                  child: TextButton.icon(
                    onPressed: isBusy ? null : () => _share(media),
                    icon: const Icon(Icons.share_rounded, size: 17),
                    label: Text(
                      l10n.text('status_saver_share'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
