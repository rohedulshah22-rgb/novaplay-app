import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';

import 'app.dart';
import 'features/ads/admob_service.dart';
import 'features/music/music_audio_service.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ProviderScope(child: NovaPlayApp()));

  // media_kit performs synchronous native setup. Defer it until Flutter has
  // painted the shell so the dashboard is available instead of holding the
  // launch screen during codec/asset initialization.
  WidgetsBinding.instance.addPostFrameCallback((_) {
    try {
      MediaKit.ensureInitialized();
    } catch (error, stackTrace) {
      debugPrint('MediaKit initialization failed: $error\n$stackTrace');
    }
    unawaited(_initializeServicesSafely());
  });
}

Future<void> _initializeServicesSafely() async {
  try {
    await initNovaAudioService();
  } catch (error, stackTrace) {
    debugPrint('Audio service initialization failed: $error\n$stackTrace');
  }

  try {
    await NovaAdMob.instance.initialize();
  } catch (error, stackTrace) {
    debugPrint('Ad service initialization failed: $error\n$stackTrace');
  }
}
