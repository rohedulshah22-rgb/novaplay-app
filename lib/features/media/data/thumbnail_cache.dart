import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:video_thumbnail/video_thumbnail.dart';

import '../domain/video_file.dart';

class ThumbnailCache {
  const ThumbnailCache();

  static const _channel = MethodChannel('com.novaplay/media');

  Future<String?> get(VideoFile file) async {
    final directory = await getTemporaryDirectory();
    final cacheDirectory = Directory(
      p.join(directory.path, 'novaplay-thumbnails'),
    );
    await cacheDirectory.create(recursive: true);
    final key = '${file.id.hashCode.toUnsigned(32).toRadixString(16)}-frame-v2';
    final cachedPath = p.join(cacheDirectory.path, '$key.jpg');
    final cached = File(cachedPath);
    if (await cached.exists() && await cached.length() > 0) return cachedPath;

    final durationMs = file.duration.inMilliseconds;
    final preferredTimeMs = durationMs > 0
        ? (durationMs ~/ 10).clamp(3000, 12000)
        : 12000;
    try {
      final preferred = await VideoThumbnail.thumbnailFile(
        video: file.path,
        thumbnailPath: cacheDirectory.path,
        imageFormat: ImageFormat.JPEG,
        maxWidth: 640,
        quality: 72,
        timeMs: preferredTimeMs,
      );
      if (preferred != null && preferred.isNotEmpty) return preferred;
    } catch (_) {
      // Retry at a short timestamp for clips with sparse keyframes.
    }
    try {
      final fallback = await VideoThumbnail.thumbnailFile(
        video: file.path,
        thumbnailPath: cacheDirectory.path,
        imageFormat: ImageFormat.JPEG,
        maxWidth: 640,
        quality: 72,
        timeMs: 3000,
      );
      if (fallback != null && fallback.isNotEmpty) return fallback;
    } catch (_) {
      // Protected content URIs may not be readable as file paths.
    }

    if (file.contentUri != null && file.contentUri!.startsWith('content://')) {
      try {
        final nativePath = await _channel.invokeMethod<String>(
          'cacheThumbnail',
          {'uri': file.contentUri, 'key': key, 'width': 640, 'height': 360},
        );
        if (nativePath != null && nativePath.isNotEmpty) return nativePath;
      } on PlatformException {
        // The video card will render its styled placeholder.
      }
    }
    return null;
  }
}
