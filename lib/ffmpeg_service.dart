import 'dart:async';
import 'dart:io';

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:flutter/foundation.dart';

/// Service that executes FFmpeg commands directly on the user's phone CPU
/// using FFmpeg Kit.
///
/// Features:
/// 1. Mux separate high-resolution video and audio streams into single MP4.
/// 2. Convert MP4 to MP3 directly on device CPU (-i input.mp4 -vn -ar 44100 -ac 2 -b:a 192k output.mp3).
/// 3. Audio Trimming (RangeSlider: startTime & endTime).
/// 4. Audio Effects:
///    - Nightcore: asetrate=44100*1.25,aresample=44100,atempo=1.06
///    - Bass Boost: bass=g=10:f=110:w=0.6
class LocalFFmpegService {
  LocalFFmpegService._();
  static final LocalFFmpegService instance = LocalFFmpegService._();

  /// True inside `flutter test`, where native FFmpeg cannot be executed.
  bool get isTestEnvironment =>
      !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST');

  /// Whether current platform supports ffmpeg_kit native bindings
  bool get isSupported =>
      !kIsWeb &&
      (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) &&
      !isTestEnvironment;

  /// Downloads a segmented manifest and muxes its streams directly into MP4.
  Future<File> downloadManifest({
    required Uri manifestUrl,
    required File outputFile,
    Map<String, String> headers = const {},
    Duration timeout = const Duration(minutes: 30),
    void Function(int receivedBytes, int? totalBytes)? onProgress,
  }) async {
    if (!isSupported) {
      throw UnsupportedError(
        'Bu cihazda FFmpeg ile HLS indirme desteklenmiyor.',
      );
    }

    await outputFile.parent.create(recursive: true);
    if (await outputFile.exists()) await outputFile.delete();

    final requestHeaders = headers.entries
        .where((entry) => entry.key.trim().isNotEmpty)
        .map((entry) => '${entry.key}: ${entry.value}\r\n')
        .join();
    final args = <String>[
      '-y',
      '-rw_timeout',
      timeout.inMicroseconds.toString(),
      if (requestHeaders.isNotEmpty) ...['-headers', requestHeaders],
      '-i',
      manifestUrl.toString(),
      '-c',
      'copy',
      '-movflags',
      '+faststart',
      outputFile.path,
    ];

    final completer = Completer<File>();
    await FFmpegKit.executeWithArgumentsAsync(
      args,
      (session) async {
        final returnCode = await session.getReturnCode();
        if (ReturnCode.isSuccess(returnCode) && await outputFile.exists()) {
          completer.complete(outputFile);
          return;
        }

        final failTrace = await session.getFailStackTrace();
        final output = await session.getOutput();
        if (await outputFile.exists()) await outputFile.delete();
        completer.completeError(
          Exception(
            'HLS akışı cihaza indirilemedi (rc: $returnCode). '
            '$failTrace $output',
          ),
        );
      },
      null,
      (statistics) => onProgress?.call(statistics.getSize(), null),
    );

    return completer.future;
  }

  /// Merges separate video and audio files into a unified MP4 file.
  Future<File> mergeVideoAndAudio({
    required File videoFile,
    required File audioFile,
    required File outputFile,
  }) async {
    if (!isSupported) {
      if (isTestEnvironment) {
        // Test double: native FFmpeg cannot run under `flutter test`.
        if (await outputFile.exists()) await outputFile.delete();
        await videoFile.copy(outputFile.path);
        return outputFile;
      }
      // Copying the video-only stream would ship a muted video, so fail
      // loudly instead of pretending the merge succeeded.
      throw UnsupportedError(
        'Bu cihazda FFmpeg birleştirme desteklenmiyor; video ve ses akışı '
        'tek dosyada birleştirilemedi.',
      );
    }

    if (await outputFile.exists()) {
      await outputFile.delete();
    }

    final args = <String>[
      '-y',
      '-i',
      videoFile.path,
      '-i',
      audioFile.path,
      '-c:v',
      'copy',
      '-c:a',
      'aac',
      '-map',
      '0:v:0',
      '-map',
      '1:a:0',
      '-shortest',
      outputFile.path,
    ];

    debugPrint('LocalFFmpegService: Executing merge with arguments: $args');
    final completer = Completer<File>();

    await FFmpegKit.executeWithArgumentsAsync(args, (session) async {
      final returnCode = await session.getReturnCode();
      if (ReturnCode.isSuccess(returnCode) && await outputFile.exists()) {
        completer.complete(outputFile);
      } else {
        final failTrace = await session.getFailStackTrace();
        final output = await session.getOutput();
        completer.completeError(
          Exception(
            'FFmpeg birleştirme başarısız oldu (rc: $returnCode). $failTrace $output',
          ),
        );
      }
    });

    return completer.future;
  }

  /// Converts video/audio input to high-quality MP3 with optional trimming and audio effects.
  ///
  /// Command structure requested by user:
  /// `-i input.mp4 -vn -ar 44100 -ac 2 -b:a 192k output.mp3`
  Future<File> convertToMp3({
    required File inputFile,
    required File outputFile,
    double? startTime,
    double? endTime,
    String? audioEffect,
  }) async {
    if (!isSupported) {
      if (isTestEnvironment) {
        // Test double: native FFmpeg cannot run under `flutter test`.
        if (await outputFile.exists()) await outputFile.delete();
        await inputFile.copy(outputFile.path);
        if (!await _hasMp3Signature(outputFile)) {
          await outputFile.delete();
          throw const FormatException(
            'Test FFmpeg MP3 çıktısı geçerli bir MP3 değil.',
          );
        }
        return outputFile;
      }
      // Copying MP4/M4A bytes into a .mp3 file is exactly the "downloaded MP3
      // does not play" report, so refuse instead of mislabelling the file.
      throw UnsupportedError(
        'Bu cihazda FFmpeg MP3 dönüştürme desteklenmiyor.',
      );
    }

    final isSamePath = outputFile.path == inputFile.path;
    final actualOutput = isSamePath
        ? File(
            '${outputFile.parent.path}${Platform.pathSeparator}temp_conv_${DateTime.now().millisecondsSinceEpoch}.mp3',
          )
        : outputFile;

    if (!isSamePath && await actualOutput.exists()) {
      await actualOutput.delete();
    }

    // Build FFmpeg command arguments (using direct argument list to avoid quote/space bugs)
    final args = <String>['-y'];

    // Start time trim (-ss) before input for fast seek
    if (startTime != null && startTime > 0) {
      args.addAll(['-ss', startTime.toStringAsFixed(2)]);
    }

    args.addAll(['-i', inputFile.path]);

    // End time trim (-to) or duration (-t)
    if (endTime != null && endTime > 0) {
      if (startTime != null && startTime > 0) {
        final duration = endTime - startTime;
        if (duration > 0) {
          args.addAll(['-t', duration.toStringAsFixed(2)]);
        }
      } else {
        args.addAll(['-t', endTime.toStringAsFixed(2)]);
      }
    }

    // Audio filters (Nightcore, Bass Boost)
    final filter = _buildAudioFilter(audioEffect);
    if (filter != null && filter.isNotEmpty) {
      args.addAll(['-af', filter]);
    }

    // Standard high-quality MP3 encoding.
    args.addAll([
      '-vn',
      '-c:a',
      'libmp3lame',
      '-ar',
      '44100',
      '-ac',
      '2',
      '-b:a',
      '192k',
      actualOutput.path,
    ]);

    debugPrint('LocalFFmpegService: Executing convertToMp3 args: $args');

    final completer = Completer<File>();

    await FFmpegKit.executeWithArgumentsAsync(args, (session) async {
      final returnCode = await session.getReturnCode();
      if (ReturnCode.isSuccess(returnCode) && await actualOutput.exists()) {
        if (!await _hasMp3Signature(actualOutput)) {
          completer.completeError(
            Exception(
              'FFmpeg çıktısı geçerli bir MP3 değil; dosya dönüştürülmedi.',
            ),
          );
          return;
        }
        if (isSamePath) {
          try {
            if (await inputFile.exists()) {
              await inputFile.delete();
            }
            final renamed = await actualOutput.rename(outputFile.path);
            completer.complete(renamed);
          } catch (_) {
            completer.complete(actualOutput);
          }
        } else {
          completer.complete(outputFile);
        }
      } else {
        final failTrace = await session.getFailStackTrace();
        final output = await session.getOutput();
        completer.completeError(
          Exception(
            'FFmpeg MP3 dönüştürme başarısız oldu (rc: $returnCode). $failTrace $output',
          ),
        );
      }
    });

    return completer.future;
  }

  /// True when [file] starts with an ID3 tag or an MPEG audio frame sync.
  ///
  /// Guards against handing a container (AAC/MP4/WebM) over as `.mp3`, which
  /// is what makes downloaded tracks refuse to play.
  Future<bool> _hasMp3Signature(File file) async {
    try {
      final handle = await file.open();
      try {
        final header = await handle.read(3);
        if (header.length < 3) return false;
        if (header[0] == 0x49 && header[1] == 0x44 && header[2] == 0x33) {
          return true; // "ID3"
        }
        return header[0] == 0xFF && (header[1] & 0xE0) == 0xE0;
      } finally {
        await handle.close();
      }
    } catch (_) {
      return false;
    }
  }

  /// Builds FFmpeg audio filter string for selected effect
  String? _buildAudioFilter(String? effect) {
    if (effect == null || effect == 'normal') return null;

    switch (effect.toLowerCase()) {
      case 'nightcore':
        // Nightcore increases pitch & tempo
        return 'asetrate=44100*1.25,aresample=44100,atempo=1.06';
      case 'bassboost':
        // Bass boost enhances low frequencies around 110Hz
        return 'bass=g=10:f=110:w=0.6';
      default:
        return null;
    }
  }
}
