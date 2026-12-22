import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

class HallprintFixState {
  const HallprintFixState({
    this.enabled = false,
    this.hallNoiseCleanerEnabled = false,
    this.screamLimiterEnabled = false,
    this.darkSceneClarityEnabled = false,
    this.audioStatus,
  });

  final bool enabled;
  final bool hallNoiseCleanerEnabled;
  final bool screamLimiterEnabled;
  final bool darkSceneClarityEnabled;
  final String? audioStatus;

  HallprintFixState copyWith({
    bool? enabled,
    bool? hallNoiseCleanerEnabled,
    bool? screamLimiterEnabled,
    bool? darkSceneClarityEnabled,
    String? audioStatus,
    bool clearAudioStatus = false,
  }) => HallprintFixState(
    enabled: enabled ?? this.enabled,
    hallNoiseCleanerEnabled:
        hallNoiseCleanerEnabled ?? this.hallNoiseCleanerEnabled,
    screamLimiterEnabled: screamLimiterEnabled ?? this.screamLimiterEnabled,
    darkSceneClarityEnabled:
        darkSceneClarityEnabled ?? this.darkSceneClarityEnabled,
    audioStatus: clearAudioStatus ? null : audioStatus ?? this.audioStatus,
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

  static const String _cleanerPrimary =
      'highpass=f=120,lowpass=f=7500,equalizer=f=2400:t=o:w=1.4:g=3.5';
  static const String _cleanerFallback = 'highpass=f=120,lowpass=f=7500';
  static const String _limiterPrimary =
      'acompressor=threshold=0.08:ratio=4.5:attack=5:release=140,'
      'alimiter=limit=0.82:attack=2:release=40';
  static const String _limiterFallback = 'dynaudnorm=f=150:g=15:p=0.85';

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
  bool _applyingAudioFilter = false;
  int _filterTier = 0;

  NativePlayer? get _nativePlayer => _player.platform is NativePlayer
      ? _player.platform as NativePlayer
      : null;

  bool get hasAudioFiltersEnabled =>
      _audioPropertyWasSet &&
      (state.value.hallNoiseCleanerEnabled || state.value.screamLimiterEnabled);

  Future<void> setEnabled(bool enabled) async {
    if (!enabled) {
      await reset();
      return;
    }
    _updateState(state.value.copyWith(enabled: true));
  }

  Future<void> setHallNoiseCleanerEnabled(bool enabled) async {
    if (enabled && !state.value.enabled) return;
    _updateState(
      state.value.copyWith(
        hallNoiseCleanerEnabled: enabled,
        clearAudioStatus: true,
      ),
    );
    await _applyAudioFilters();
  }

  Future<void> setScreamLimiterEnabled(bool enabled) async {
    if (enabled && !state.value.enabled) return;
    _updateState(
      state.value.copyWith(
        screamLimiterEnabled: enabled,
        clearAudioStatus: true,
      ),
    );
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

  /// Releases only Hallprint's audio filters before Dialogue Boost writes `af`.
  Future<void> suspendAudioForDialogueBoost() async {
    if (!hasAudioFiltersEnabled) return;
    final native = _nativePlayer;
    if (native != null) {
      try {
        await native.setProperty('af', '');
      } catch (_) {
        // The incoming Dialogue Boost operation will report its own failure.
      }
    }
    _audioPropertyWasSet = false;
    _filterTier = 0;
    _updateState(
      state.value.copyWith(
        hallNoiseCleanerEnabled: false,
        screamLimiterEnabled: false,
        audioStatus:
            'Hallprint audio paused to allow Dialogue Boost to use mpv af.',
      ),
    );
  }

  Future<void> _applyAudioFilters({int tier = 0}) async {
    final current = state.value;
    final cleanerOn = current.enabled && current.hallNoiseCleanerEnabled;
    final limiterOn = current.enabled && current.screamLimiterEnabled;
    if (!cleanerOn && !limiterOn) {
      await _clearAudioFilters();
      return;
    }
    final native = _nativePlayer;
    if (native == null) {
      _disableAudioOnly(
        'Native mpv audio filters are unavailable.',
        notify: false,
      );
      return;
    }

    try {
      // Dialogue Boost uses this same single mpv property. Never overwrite it.
      final existingAf = (await native.getProperty('af')).trim();
      if (!_audioPropertyWasSet &&
          existingAf.isNotEmpty &&
          existingAf != '[]' &&
          existingAf.toLowerCase() != 'no') {
        _disableAudioOnly(
          'mpv af is already in use (likely Dialogue Boost); turn it off first.',
          notify: false,
        );
        return;
      }
    } catch (error) {
      _disableAudioOnly(
        'Could not inspect mpv af: ${_shortCause(error)}',
        notify: false,
      );
      return;
    }

    final filters = <String>[];
    if (cleanerOn) {
      filters.add(tier == 0 ? _cleanerPrimary : _cleanerFallback);
    }
    if (limiterOn) {
      filters.add(tier == 0 ? _limiterPrimary : _limiterFallback);
    }
    final value = 'lavfi=[${filters.join(',')}]';
    _applyingAudioFilter = true;
    try {
      await native.setProperty('af', value);
      _audioPropertyWasSet = true;
      _filterTier = tier;
      _updateState(state.value.copyWith(clearAudioStatus: true));
    } catch (error) {
      if (tier == 0) {
        await _applyAudioFilters(tier: 1);
        if (_audioPropertyWasSet) {
          _updateState(
            state.value.copyWith(
              audioStatus:
                  'Using fallback audio filters after: ${_shortCause(error)}',
            ),
          );
        }
      } else {
        _disableAudioOnly('Audio fallback failed: ${_shortCause(error)}');
      }
    } finally {
      _applyingAudioFilter = false;
    }
  }

  Future<void> _clearAudioFilters() async {
    if (!_audioPropertyWasSet) return;
    final native = _nativePlayer;
    if (native != null) {
      try {
        await native.setProperty('af', '');
      } catch (error) {
        _disableAudioOnly(
          'Could not clear Hallprint audio filters: ${_shortCause(error)}',
          notify: false,
        );
        return;
      }
    }
    _audioPropertyWasSet = false;
    _filterTier = 0;
  }

  void _onPlayerError(String error) {
    if (_disposed ||
        _applyingAudioFilter ||
        _handlingAudioError ||
        !_audioPropertyWasSet) {
      return;
    }
    final normalized = error.toLowerCase();
    if (!normalized.contains('audio') &&
        !normalized.contains('lavfi') &&
        !normalized.contains('filter') &&
        !normalized.contains(' af ')) {
      return;
    }
    _handlingAudioError = true;
    unawaited(_retryAfterPlayerError(error));
  }

  Future<void> _retryAfterPlayerError(String error) async {
    try {
      if (_filterTier == 0) {
        await _applyAudioFilters(tier: 1);
        if (_audioPropertyWasSet) {
          _updateState(
            state.value.copyWith(
              audioStatus:
                  'Using fallback audio filters after: ${_shortCause(error)}',
            ),
          );
        }
      } else {
        _disableAudioOnly('Audio fallback failed: ${_shortCause(error)}');
      }
    } finally {
      _handlingAudioError = false;
    }
  }

  void _disableAudioOnly(String message, {bool notify = true}) {
    final native = _nativePlayer;
    if (_audioPropertyWasSet && native != null) {
      unawaited(() async {
        try {
          await native.setProperty('af', '');
        } catch (_) {}
      }());
    }
    _audioPropertyWasSet = false;
    _filterTier = 0;
    _updateState(
      state.value.copyWith(
        hallNoiseCleanerEnabled: false,
        screamLimiterEnabled: false,
        audioStatus: message,
      ),
    );
    if (notify) _reportError(message);
  }

  String _shortCause(Object error) {
    final text = error.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
    return text.length > 110 ? '${text.substring(0, 107)}…' : text;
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
    await _clearAudioFilters();
    _updateState(const HallprintFixState());
    await _restoreDarkSceneValues();
  }

  void _onPlaylistChanged(Playlist playlist) {
    final previousIndex = _lastPlaylistIndex;
    _lastPlaylistIndex = playlist.index;
    if (previousIndex != null && previousIndex != playlist.index) {
      unawaited(reset());
    }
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
