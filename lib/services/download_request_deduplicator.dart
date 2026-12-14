import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class DuplicateDownloadRequestException implements Exception {
  const DuplicateDownloadRequestException();

  @override
  String toString() =>
      'Aynı bağlantı ve format için bir indirme zaten sürüyor veya yeni başlatıldı.';
}

class DownloadRequestDeduplicator {
  DownloadRequestDeduplicator({
    DateTime Function()? clock,
    bool? useNativeRegistry,
    MethodChannel? methodChannel,
  }) : _clock = clock ?? DateTime.now,
       _useNativeRegistry =
           useNativeRegistry ?? (!kIsWeb && Platform.isAndroid),
       _methodChannel =
           methodChannel ??
           const MethodChannel('vidsave/download_deduplication');

  static final instance = DownloadRequestDeduplicator();
  static const cooldown = Duration(seconds: 10);

  final DateTime Function() _clock;
  final bool _useNativeRegistry;
  final MethodChannel _methodChannel;
  final Set<String> _activeKeys = {};
  final Map<String, DateTime> _lastStartedAt = {};

  Future<DownloadRequestLease?> tryStart(
    String url,
    String type, {
    String? nativeKey,
    String? queueToken,
  }) async {
    if (queueToken != null && nativeKey == null) {
      throw ArgumentError('Queued download token requires its native key.');
    }
    final key = nativeKey ?? _requestKey(url, type);
    final now = _clock();
    final lastStartedAt = _lastStartedAt[key];
    if (_activeKeys.contains(key) ||
        (lastStartedAt != null && now.difference(lastStartedAt) < cooldown)) {
      return null;
    }

    if (_useNativeRegistry) {
      final acquired = await _methodChannel.invokeMethod<bool>('tryAcquire', {
        'key': key,
        'queueToken': ?queueToken,
      });
      if (acquired == null) {
        throw StateError('Android indirme kilidi yanıt vermedi.');
      }
      if (!acquired) return null;
    }

    _activeKeys.add(key);
    _lastStartedAt[key] = now;
    return DownloadRequestLease._(this, key);
  }

  Future<void> _release(String key) async {
    try {
      if (_useNativeRegistry) {
        await _methodChannel.invokeMethod<void>('release', {'key': key});
      }
    } finally {
      _activeKeys.remove(key);
    }
  }

  String _requestKey(String url, String type) {
    final trimmedUrl = url.trim();
    final uri = Uri.tryParse(trimmedUrl);
    final canonicalUrl = uri != null && uri.host.isNotEmpty
        ? uri
              .replace(
                scheme: uri.scheme.toLowerCase(),
                host: uri.host.toLowerCase(),
                fragment: '',
              )
              .toString()
        : trimmedUrl;
    final normalizedType = switch (type.toLowerCase()) {
      'mp3' || 'audio' => 'audio',
      'photo' || 'image' || 'picture' => 'photo',
      _ => 'video',
    };
    return sha256
        .convert(utf8.encode('$canonicalUrl\u0000$normalizedType'))
        .toString();
  }
}

class DownloadRequestLease {
  DownloadRequestLease._(this._owner, this._key);

  final DownloadRequestDeduplicator _owner;
  final String _key;
  Future<void>? _releaseFuture;

  Future<void> release() => _releaseFuture ??= _owner._release(_key);
}
