import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

class HallprintFixState {
  const HallprintFixState({
    this.enabled = false,
    this.hallNoiseCleanerEnabled = false,
    this.screamLimiterEnabled = false,
    this.darkSceneClarityEnabled = false,
  });

  final bool enabled;
  final bool hallNoiseCleanerEnabled;
  final bool screamLimiterEnabled;
  final bool darkSceneClarityEnabled;

  HallprintFixState copyWith({
    bool? enabled,
    bool? hallNoiseCleanerEnabled,
    bool? screamLimiterEnabled,
    bool? darkSceneClarityEnabled,
  }) => HallprintFixState(
    enabled: enabled ?? this.enabled,
    hallNoiseCleanerEnabled:
        hallNoiseCleanerEnabled ?? this.hallNoiseCleanerEnabled,
    screamLimiterEnabled: screamLimiterEnabled ?? this.screamLimiterEnabled,
    darkSceneClarityEnabled:
        darkSceneClarityEnabled ?? this.darkSceneClarityEnabled,
  );
}

/// Per-player, opt-in CAM/Hallprint processing.
///
/// No mpv property is changed until the user explicitly enables an option.
class HallprintFixController {
  HallprintFixController(this._player, {required this.onError}) {
    _lastPlaylistIndex = _player.state.playlist.index;
    _playlistSubscription = _player.stream.playlist.listen(_onPlaylistChanged);
    _errorSubscription = _player.stream.error.listen(_onPlayerError);
  }

  static const Map<String, String> _darkSceneValues = {
    'brightness': '6',
    'contrast': '10',
    'saturation': '8',
    'gamma': '14',
  };

  final Player _player;
  final ValueChanged<String> onError;
  final ValueNotifier<HallprintFixState> state = ValueNotifier(
    const HallprintFixState(),
  );

  StreamSubscription<Playlist>? _playlistSubscription;
  StreamSubscription<String>? _errorSubscription;
  Map<String, String>? _savedPictureProperties;
  int? _lastPlaylistIndex;
  bool _audioPropertyWasSet = false;
  bool _disposed = false;
  bool _handlingAudioError = false;

  NativePlayer? get _nativePlayer => _player.platform is NativePlayer
      ? _player.platform as NativePlayer
      : null;

  Future<void> setEnabled(bool enabled) async {
    if (!enabled) {
      await reset();
      return;
    }
    _updateState(state.value.copyWith(enabled: true));
  }

  Future<void> setHallNoiseCleanerEnabled(bool enabled) async {
    if (enabled && !state.value.enabled) return;
    _updateState(state.value.copyWith(hallNoiseCleanerEnabled: enabled));
    await _applyAudioFilters();
  }

  Future<void> setScreamLimiterEnabled(bool enabled) async {
    if (enabled && !state.value.enabled) return;
    _updateState(state.value.copyWith(screamLimiterEnabled: enabled));
    await _applyAudioFilters();
  }

  Future<void> setDarkSceneClarityEnabled(bool enabled) async {
    if (enabled && !state.value.enabled) return;
    if (enabled) {
      await _applyDarkSceneBoost();
    } else {
      await _restoreDarkSceneValues();
      _updateState(state.value.copyWith(darkSceneClarityEnabled: false));
    }
  }

  Future<void> _applyAudioFilters() async {
    final current = state.value;
    final filters = <String>[];
    if (current.enabled && current.hallNoiseCleanerEnabled) {
      filters.add(
        'highpass=f=120,lowpass=f=7500,'
        'equalizer=f=2400:width_type=o:width=1.4:g=3.5',
      );
    }
    if (current.enabled && current.screamLimiterEnabled) {
      filters.add(
        'acompressor=threshold=-22dB:ratio=4.5:attack=5:release=140,'
        'alimiter=limit=0.82:attack=2:release=40',
      );
    }

    if (filters.isEmpty && !_audioPropertyWasSet) return;
    final native = _nativePlayer;
    if (native == null) {
      await _failAudioApplication('Native mpv audio filters are unavailable.');
      return;
    }

    try {
      final filterString = filters.isEmpty
          ? ''
          : 'lavfi=[${filters.join(',')}]';
      await native.setProperty('af', filterString);
      _audioPropertyWasSet = filters.isNotEmpty;
    } catch (error) {
      await _failAudioApplication(
        'Hallprint audio filters could not be applied: $error',
      );
    }
  }

  Future<void> _failAudioApplication(String message) async {
    final native = _nativePlayer;
    if (native != null) {
      try {
        await native.setProperty('af', '');
      } catch (_) {
        // Clearing the optional filter must never change the audio sink/volume.
      }
    }
    _audioPropertyWasSet = false;
    await _restoreDarkSceneValues();
    _updateState(const HallprintFixState());
    _reportError(message);
  }

  Future<void> _applyDarkSceneBoost() async {
    final native = _nativePlayer;
    if (native == null) {
      _reportError('Native mpv picture controls are unavailable.');
      return;
    }

    try {
      final originalValues = <String, String>{};
      for (final property in _darkSceneValues.keys) {
        final value = await native.getProperty(property);
        if (value.trim().isEmpty) {
          throw StateError('Could not read the current $property value.');
        }
        originalValues[property] = value;
      }
      _savedPictureProperties = originalValues;
      for (final entry in _darkSceneValues.entries) {
        await native.setProperty(entry.key, entry.value);
      }
      _updateState(state.value.copyWith(darkSceneClarityEnabled: true));
    } catch (error) {
      await _restoreDarkSceneValues();
      _updateState(state.value.copyWith(darkSceneClarityEnabled: false));
      _reportError('Dark Scene Clarity could not be applied: $error');
    }
  }

  Future<void> _restoreDarkSceneValues() async {
    final savedValues = _savedPictureProperties;
    _savedPictureProperties = null;
    final native = _nativePlayer;
    if (savedValues == null || native == null) return;

    for (final entry in savedValues.entries) {
      try {
        await native.setProperty(entry.key, entry.value);
      } catch (_) {
        // Continue restoring the remaining GPU picture properties.
      }
    }
  }

  Future<void> reset() async {
    if (_disposed) return;
    final shouldClearAudio = _audioPropertyWasSet;
    _updateState(const HallprintFixState());
    if (shouldClearAudio) {
      final native = _nativePlayer;
      if (native != null) {
        try {
          await native.setProperty('af', '');
        } catch (error) {
          _reportError('Hallprint audio filter could not be cleared: $error');
        }
      }
      _audioPropertyWasSet = false;
    }
    await _restoreDarkSceneValues();
  }

  void _onPlaylistChanged(Playlist playlist) {
    final previousIndex = _lastPlaylistIndex;
    _lastPlaylistIndex = playlist.index;
    if (previousIndex != null && previousIndex != playlist.index) {
      unawaited(reset());
    }
  }

  void _onPlayerError(String error) {
    if (_disposed || _handlingAudioError || !_audioPropertyWasSet) return;
    final normalized = error.toLowerCase();
    if (!normalized.contains('audio') &&
        !normalized.contains('lavfi') &&
        !normalized.contains('filter') &&
        !normalized.contains(' af ')) {
      return;
    }
    _handlingAudioError = true;
    unawaited(
      _failAudioApplication(
        'Hallprint audio processing was disabled after a player error.',
      ).whenComplete(() => _handlingAudioError = false),
    );
  }

  void _updateState(HallprintFixState value) {
    if (!_disposed) state.value = value;
  }

  void _reportError(String message) {
    if (_disposed) return;
    try {
      onError(message);
    } catch (_) {
      // UI feedback is optional; processing failures remain contained.
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    await reset();
    _disposed = true;
    await _playlistSubscription?.cancel();
    await _errorSubscription?.cancel();
    state.dispose();
  }
}
