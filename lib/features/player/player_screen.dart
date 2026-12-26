import 'dart:async';
import 'package:file_selector/file_selector.dart';
import 'package:dart_cast/dart_cast.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:volume_controller/volume_controller.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../core/theme/app_theme.dart';
import '../ads/admob_service.dart';
import '../../core/widgets/nova_widgets.dart';
import '../media/data/media_repository.dart';
import '../media/data/audio_extraction_service.dart';
import '../media/domain/playback_history.dart';
import '../media/domain/video_file.dart';
import '../media/presentation/media_providers.dart';
import 'ai_subtitle_preferences.dart';
import 'ai_subtitle_service.dart';
import 'language_names.dart';
import 'capture_service.dart';
import 'cast_service.dart';
import 'precision_scrubber.dart';
import 'pgs_subtitle_service.dart';
import 'pgs_sup_decoder.dart';
import 'hallprint_fix_controller.dart';
import 'hallprint_fix_sheet.dart';
import '../../widgets/episode_drawer_panel.dart';

Future<void> _restoreStereoAudioOutput(Player player) async {
  try {
    await player.setVolume(_audiblePlayerVolume(100.0));
    await (player.platform as dynamic).setProperty('audio-channels', 'stereo');
  } catch (_) {
    // Some desktop/test backends do not expose mpv audio properties.
  }
}

double _audiblePlayerVolume(double volume) {
  if (!volume.isFinite || volume <= 0) return 100.0;
  return volume.clamp(1.0, 100.0).toDouble();
}

class PlayerScreen extends ConsumerStatefulWidget {
  const PlayerScreen({super.key, required this.file, this.queue});
  final VideoFile file;
  final List<VideoFile>? queue;
  @override
  ConsumerState<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends ConsumerState<PlayerScreen>
    with WidgetsBindingObserver {
  static const _pipChannel = MethodChannel('com.novaplay/player');
  late final Player player;
  late final VideoController controller;
  late final HallprintFixController _hallprintFixController;
  Timer? _hideTimer;
  Timer? _statusTimer;
  Timer? _seekIndicatorTimer;
  StreamSubscription<AccelerometerEvent>? _sensorSubscription;
  StreamSubscription<List<String>>? _embeddedSubtitleSubscription;
  StreamSubscription<bool>? _playingSubscription;
  StreamSubscription<bool>? _completionSubscription;
  StreamSubscription<Duration>? _positionSubscription;
  StreamSubscription<String>? _errorSubscription;
  bool controlsVisible = true;
  bool locked = false;
  bool _hudVisible = false;
  String _hudLabel = '';
  IconData _hudIcon = Icons.brightness_6_rounded;
  double _brightness = .55;
  double _volume = .55;
  Offset? _gestureStart;
  Duration? _seekPreview;
  Duration? _scrubTimestamp;
  double _startBrightness = .55;
  double _startVolume = .55;
  bool dialogueEnhancer = false;
  bool captureBusy = false;
  bool orientationLocked = false;
  bool landscapeLocked = false;
  String aspectMode = 'Fit';
  double zoom = 1.0;
  double _baseZoom = 1.0;
  int batteryPercent = 0;
  String systemTime = '';
  final captureService = const CaptureService();
  final aiSubtitleService = AiSubtitleService();
  final pgsSubtitleService = PgsSubtitleService();
  final FlutterTts _dubbingTts = FlutterTts();
  Timer? _subtitleTimer;
  Timer? _subtitleGeneratingTimer;
  bool aiDubbingEnabled = false;
  String? _lastDubbedCaption;
  double? _dubbingRestorationVolume;
  Duration? _dubbingCueEnd;
  bool _dubbingSpeechActive = false;
  Completer<void>? _dubbingSpeechCompleter;
  int _dubbingRequestId = 0;
  Timer? _resumeSaveTimer;
  bool aiSubtitlesEnabled = false;
  String aiSubtitleLanguage = 'Bengali';
  double aiSubtitleFontScale = 1.0;
  AiCaption? _activeCaption;
  final Map<String, AiCaption> _prefetchedAiCaptions = {};
  final Set<String> _aiCaptionPrefetchInFlight = {};
  bool _subtitleRequestInFlight = false;
  bool _subtitleRefreshAfterCurrent = false;
  bool _subtitleGenerating = false;
  String? _embeddedSubtitleText;
  String? _liveEmbeddedSubtitleText;
  List<AiCaption> _embeddedTextCues = const [];
  AiCaption? _activeEmbeddedTextCue;
  String? _lastSubtitleCueText;
  SubtitleTrack _selectedNativeSubtitleTrack = SubtitleTrack.no();
  bool _selectedSubtitleIsPgs = false;
  bool _selectedSubtitleLooksSignsOnly = false;
  int? _selectedSubtitleStreamIndex;
  int? _lastPgsOcrCueStartMs;
  PgsSubtitleCue? _activePgsCue;
  AiCaption? _activeOriginalPgsCaption;
  int? _lastNormalPgsOcrCueStartMs;
  List<PgsSubtitleCue> _pgsCues = const [];
  bool _automaticSubtitleFallbackAttempted = false;
  String? _lastAiSubtitleNotice;
  int _seekIndicatorSeconds = 0;
  int _seekIndicatorDirection = 1;
  int _seekIndicatorNonce = 0;
  bool _seekIndicatorVisible = false;
  Duration? _queuedSeekPosition;
  Future<void> _seekQueue = Future<void>.value();
  final resumeRepository = const MediaRepository();
  bool _resumeRestored = false;
  late final List<VideoFile> _queue;
  late int _queueIndex;
  bool _queueTransitioning = false;
  bool _episodeDrawerOpen = false;
  bool _episodeDrawerLoading = false;
  bool _episodeDrawerQueueActive = false;
  List<VideoFile> _episodeDrawerEpisodes = const [];
  bool _playerDisposed = false;
  bool _audioRecoveryInProgress = false;
  bool _resumeAfterAudioFocus = false;
  bool _wasPlaying = false;
  bool _audioFocusRequested = false;
  Timer? _queueIndicatorTimer;
  Timer? _sleepTimer;
  Duration? _sleepRemaining;
  bool _sleepUntilVideoEnd = false;
  final NovaCastController _castController = NovaCastController();
  bool _castBusy = false;
  bool _castConnected = false;
  final audioExtractionService = const AudioExtractionService();
  String? _queueIndicatorLabel;
  int _queueIndicatorDirection = 1;

  VideoFile get _currentFile => _queue[_queueIndex];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _queue = _resolveQueue();
    _queueIndex = _queue.indexWhere((item) => item.id == widget.file.id);
    if (_queueIndex < 0) _queueIndex = 0;
    player = Player(configuration: const PlayerConfiguration(pitch: true));
    _hallprintFixController = HallprintFixController(
      player,
      onError: _showHallprintFixError,
    );
    controller = VideoController(
      player,
      configuration: const VideoControllerConfiguration(
        vo: 'gpu',
        hwdec: 'mediacodec-copy',
      ),
    );
    _pipChannel.setMethodCallHandler(_handlePipCall);
    _openMediaAndRestoreResume();
    _loadAiSubtitlePreferences();
    WakelockPlus.enable();
    _enableAutoOrientation();
    _loadSystemLevels();
    _loadDeviceStatus();
    _statusTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _loadDeviceStatus(),
    );
    _sensorSubscription = accelerometerEventStream().listen(
      _onAccelerometerEvent,
    );
    _embeddedSubtitleSubscription = player.stream.subtitle.listen((lines) {
      if (!mounted) return;
      final text = normalizeSubtitleText(lines.join('\n'));
      _embeddedSubtitleText = text.isEmpty ? null : text;
      _liveEmbeddedSubtitleText = text.isEmpty ? null : text;
      if (!aiSubtitlesEnabled &&
          !_selectedSubtitleIsPgs &&
          _embeddedTextCues.isEmpty) {
        setState(() {
          _activeEmbeddedTextCue = text.isEmpty
              ? null
              : AiCaption(
                  text: text,
                  start: player.state.position,
                  end: player.state.position + const Duration(seconds: 6),
                );
        });
      }
      if (text.isEmpty) {
        _lastSubtitleCueText = null;
        if (aiSubtitlesEnabled) setState(() => _activeCaption = null);
        return;
      }
      if (text == _lastSubtitleCueText) return;
      _lastSubtitleCueText = text;
      if (aiSubtitlesEnabled || aiDubbingEnabled) {
        // Do not render the source cue here: AI CC must show only the
        // translated result, never a source-language flash.
        if (_subtitleRequestInFlight) {
          _subtitleRefreshAfterCurrent = true;
        } else {
          _requestSubtitle();
        }
      }
    });
    _playingSubscription = player.stream.playing.listen((playing) {
      if (playing) {
        _wasPlaying = true;
        unawaited(_requestAndroidAudioFocus());
      } else {
        if (_wasPlaying) {
          _wasPlaying = false;
          if (!_resumeAfterAudioFocus && !_audioRecoveryInProgress) {
            unawaited(_abandonAndroidAudioFocus());
          }
        }
        _saveResumePosition();
      }
      unawaited(_updatePipState(playing));
    });
    _completionSubscription = player.stream.completed.listen((completed) {
      if (!completed) return;
      _handleVideoCompletedForSleepTimer();
      _playQueueOffset(1, automatic: true);
    });
    _positionSubscription = player.stream.position.listen(_onPlaybackPosition);
    _errorSubscription = player.stream.error.listen((message) {
      unawaited(_recoverAudioOutput(message));
    });
    _resumeSaveTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => _saveResumePosition(),
    );
    _armControlsTimer();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && player.state.playing) {
      unawaited(_restoreAndroidAudioOutput());
    }
  }

  List<VideoFile> _resolveQueue() {
    final supplied = widget.queue;
    final source = supplied == null || supplied.isEmpty
        ? ref
              .read(mediaLibraryProvider)
              .files
              .where((item) => item.folderName == widget.file.folderName)
              .toList()
        : supplied.toList();
    final byId = <String, VideoFile>{for (final item in source) item.id: item};
    byId[widget.file.id] = widget.file;
    return byId.values.toList();
  }

  Future<void> _showEpisodeDrawer() async {
    if (_episodeDrawerOpen) return;
    setState(() {
      _episodeDrawerOpen = true;
      _episodeDrawerLoading = true;
    });
    List<VideoFile> episodes;
    try {
      episodes = await loadSameFolderEpisodes(_currentFile, _queue);
    } catch (_) {
      episodes = [_currentFile];
    }
    if (!mounted) return;
    setState(() {
      _episodeDrawerEpisodes = episodes;
      _episodeDrawerLoading = false;
    });
  }

  void _dismissEpisodeDrawer() {
    if (!mounted || !_episodeDrawerOpen) return;
    setState(() => _episodeDrawerOpen = false);
  }

  Future<void> _selectEpisodeFromDrawer(VideoFile episode) async {
    if (episode.path == _currentFile.path) {
      _dismissEpisodeDrawer();
      return;
    }
    if (_queueTransitioning || _playerDisposed) return;

    final outgoingFile = _currentFile;
    final outgoingPosition = player.state.position;
    final originalQueue = List<VideoFile>.of(_queue);
    final originalIndex = _queueIndex;
    _queueTransitioning = true;
    try {
      await _saveResumePosition();
      if (_hallprintFixController.state.value.enabled) {
        await _hallprintFixController.setEnabled(false);
      }
      _resetCurrentItemSubtitleState();
      _aiCaptionPrefetchInFlight.clear();
      _subtitleGeneratingTimer?.cancel();
      _subtitleGeneratingTimer = null;
      _subtitleGenerating = false;

      _queue
        ..clear()
        ..addAll(_episodeDrawerEpisodes);
      if (!_queue.any((item) => item.path == episode.path)) {
        _queue.add(episode);
      }
      _queue.sort((a, b) => compareEpisodeNames(a.name, b.name));
      _queueIndex = _queue.indexWhere((item) => item.path == episode.path);
      _episodeDrawerQueueActive = true;
      _resumeRestored = false;
      if (mounted) setState(() {});

      final opening = player.open(Media(episode.path), play: true);
      await Future.wait<void>([
        opening,
        Future<void>.delayed(const Duration(milliseconds: 240)),
      ]);
      if (mounted) setState(() => _episodeDrawerOpen = false);
      await Future<void>.delayed(const Duration(milliseconds: 350));
      await _autoSelectSubtitleForCurrentMedia(announce: false);
      await _restoreResumeForCurrent(showFeedback: false, forcePosition: true);
    } catch (_) {
      _queue
        ..clear()
        ..addAll(originalQueue);
      _queueIndex = originalIndex;
      _episodeDrawerQueueActive = true;
      _resumeRestored = false;
      try {
        await player.open(
          Media(
            outgoingFile.path,
            start: outgoingPosition > Duration.zero ? outgoingPosition : null,
          ),
          play: true,
        );
        await Future<void>.delayed(const Duration(milliseconds: 350));
        await _autoSelectSubtitleForCurrentMedia(announce: false);
        await _restoreResumeForCurrent(
          showFeedback: false,
          savedPosition: outgoingPosition,
          forcePosition: true,
        );
      } catch (_) {
        // The current Player remains alive even if a selected file cannot load.
      }
      if (mounted) {
        setState(() => _episodeDrawerOpen = false);
        _showHud('Could not open this episode', Icons.error_outline_rounded);
      }
    } finally {
      _queueTransitioning = false;
    }
  }

  Future<void> _configureAndroidAudioPipeline() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    final platform = player.platform;
    if (platform is! NativePlayer) return;
    const properties = <MapEntry<String, String>>[
      MapEntry('ao', 'audiotrack,opensles'),
      MapEntry('audio-fallback-to-null', 'no'),
      MapEntry('audio-stream-silence', 'no'),
      MapEntry('gapless-audio', 'no'),
    ];
    for (final property in properties) {
      try {
        await platform.setProperty(property.key, property.value);
      } catch (_) {
        // Continue applying the remaining output safeguards independently.
      }
    }
  }

  Future<void> _requestAndroidAudioFocus() async {
    if (defaultTargetPlatform != TargetPlatform.android || _playerDisposed) {
      return;
    }
    try {
      _audioFocusRequested =
          await _pipChannel.invokeMethod<bool>('requestAudioFocus') ?? false;
    } catch (_) {
      _audioFocusRequested = false;
    }
  }

  Future<void> _abandonAndroidAudioFocus() async {
    if (defaultTargetPlatform != TargetPlatform.android ||
        !_audioFocusRequested) {
      return;
    }
    _audioFocusRequested = false;
    try {
      await _pipChannel.invokeMethod<bool>('abandonAudioFocus');
    } catch (_) {
      // Audio focus is best-effort during teardown and platform changes.
    }
  }

  Future<void> _restoreAndroidAudioOutput() async {
    if (defaultTargetPlatform != TargetPlatform.android || _playerDisposed) {
      return;
    }
    await _requestAndroidAudioFocus();
    await _configureAndroidAudioPipeline();
    try {
      await player.setVolume(_audiblePlayerVolume(player.state.volume));
    } catch (_) {
      // A resumed player may still be initializing its native audio sink.
    }
  }

  Future<void> _recoverAudioOutput(String message) async {
    final error = message.toLowerCase();
    if (defaultTargetPlatform != TargetPlatform.android ||
        _playerDisposed ||
        _audioRecoveryInProgress ||
        !player.state.playing ||
        !RegExp(r'audio|audiotrack|ao/|underrun').hasMatch(error)) {
      return;
    }
    _audioRecoveryInProgress = true;
    final wasPlaying = player.state.playing;
    final position = player.state.position;
    final volume = _audiblePlayerVolume(player.state.volume);
    final activeTrack = player.state.track.audio;
    try {
      await player.pause();
      await _configureAndroidAudioPipeline();
      try {
        await player.setAudioTrack(activeTrack);
      } catch (_) {
        // A position restore below still resets the active decoder/output path.
      }
      try {
        await player.seek(position);
      } catch (_) {}
      try {
        await player.setVolume(volume);
      } catch (_) {}
      if (wasPlaying && mounted && !_playerDisposed) {
        await _requestAndroidAudioFocus();
        await player.play();
      }
    } catch (_) {
      // Recovery must not surface an additional playback error to the user.
    } finally {
      _audioRecoveryInProgress = false;
    }
  }

  Future<void> _openMediaAndRestoreResume() async {
    await _configureAndroidAudioPipeline();
    await _requestAndroidAudioFocus();
    final history = await resumeRepository.readPlaybackHistory();
    final savedPosition = _resumePositionFor(_currentFile, history);
    final playlist = Playlist(
      _queue
          .map((item) {
            final start = _resumePositionFor(item, history);
            return Media(
              item.path,
              start: start > Duration.zero ? start : null,
            );
          })
          .toList(growable: false),
      index: _queueIndex,
    );
    await player.open(playlist, play: true);
    await player.setPlaylistMode(PlaylistMode.none);
    if (!mounted) return;
    await _restoreResumeForCurrent(
      showFeedback: true,
      savedPosition: savedPosition,
    );
    await _autoSelectSubtitleForCurrentMedia(announce: true);
  }

  Duration _resumePositionFor(
    VideoFile file,
    Map<String, PlaybackHistoryEntry> history,
  ) {
    final entry = history[file.id];
    if (entry?.finished == true) return Duration.zero;
    final position = entry?.position ?? file.progress;
    final storedDuration = entry?.totalDuration ?? Duration.zero;
    final duration = storedDuration > Duration.zero
        ? storedDuration
        : file.duration;
    if (position <= const Duration(seconds: 5) ||
        (duration > Duration.zero &&
            position.inMilliseconds * 100 >= duration.inMilliseconds * 95)) {
      return Duration.zero;
    }
    return position;
  }

  Future<void> _restoreResumeForCurrent({
    required bool showFeedback,
    Duration? savedPosition,
    bool forcePosition = false,
  }) async {
    _resumeRestored = false;
    final resume =
        savedPosition ??
        _resumePositionFor(
          _currentFile,
          await resumeRepository.readPlaybackHistory(),
        );
    if (resume <= const Duration(seconds: 2)) {
      _resumeRestored = true;
      return;
    }

    await _applyResumeSafetySeek(resume, forcePosition: forcePosition);
    _resumeRestored = true;
    if (!mounted || !showFeedback) return;
    final label = formatResumeTime(resume);
    _showPlayerSnackBar(
      'Resumed from $label',
      duration: const Duration(seconds: 5),
      action: SnackBarAction(
        label: 'Restart',
        textColor: NovaColors.cyan,
        onPressed: _restartFromBeginning,
      ),
    );
  }

  Future<void> _applyResumeSafetySeek(
    Duration savedPosition, {
    bool forcePosition = false,
  }) async {
    if (savedPosition <= const Duration(seconds: 2)) return;
    var sawNonZeroPosition = false;
    final positionSubscription = player.stream.position.listen((position) {
      if (position > Duration.zero) sawNonZeroPosition = true;
    });
    await Future<void>.delayed(const Duration(milliseconds: 400));
    await positionSubscription.cancel();
    final currentPosition = player.state.position;
    final positionDifferenceMs =
        (currentPosition.inMilliseconds - savedPosition.inMilliseconds).abs();
    final shouldSeek = forcePosition
        ? positionDifferenceMs > const Duration(seconds: 2).inMilliseconds
        : !sawNonZeroPosition && currentPosition == Duration.zero;
    if (shouldSeek) {
      try {
        await player.seek(savedPosition);
      } catch (_) {
        // Native Media.start remains the primary resume path.
      }
    }
  }

  Future<void> _autoSelectSubtitleForCurrentMedia({
    required bool announce,
  }) async {
    final sourcePath = _currentFile.path;
    var tracks = player.state.tracks.subtitle
        .where((track) => track.id != 'no' && track.id != 'auto')
        .toList(growable: false);
    if (tracks.isEmpty) {
      try {
        final tracksReady = Completer<void>();
        final tracksSubscription = player.stream.tracks.listen((state) {
          if (state.subtitle.any(
                (track) => track.id != 'no' && track.id != 'auto',
              ) &&
              !tracksReady.isCompleted) {
            tracksReady.complete();
          }
        });
        try {
          await tracksReady.future.timeout(const Duration(milliseconds: 1200));
        } finally {
          await tracksSubscription.cancel();
        }
      } catch (_) {
        // Media with no embedded captions should not block video startup.
      }
      if (!mounted || _currentFile.path != sourcePath) return;
      tracks = player.state.tracks.subtitle
          .where((track) => track.id != 'no' && track.id != 'auto')
          .toList(growable: false);
    }
    if (tracks.isEmpty) {
      _selectedNativeSubtitleTrack = SubtitleTrack.no();
      _selectedSubtitleIsPgs = false;
      _selectedSubtitleLooksSignsOnly = false;
      _selectedSubtitleStreamIndex = null;
      await player.setSubtitleTrack(SubtitleTrack.no());
      await _configureNativeSubtitleOutput(visible: false);
      await _loadAutomaticSubtitleFallback(announce: announce);
      return;
    }

    final chosen = _chooseDialogueSubtitleTrack(tracks);
    await _selectEmbeddedSubtitleTrack(chosen.id, announce: announce);
  }

  SubtitleTrack _chooseDialogueSubtitleTrack(List<SubtitleTrack> tracks) {
    final explicitFull = <SubtitleTrack>[];
    final regular = <SubtitleTrack>[];
    for (var index = 0; index < tracks.length; index++) {
      if (_isFullDialogueSubtitle(tracks[index])) {
        explicitFull.add(tracks[index]);
      } else if (!_isSignsOnlySubtitle(tracks[index])) {
        regular.add(tracks[index]);
      }
    }
    if (explicitFull.isNotEmpty) {
      final englishFull = explicitFull
          .where(_isEnglishSubtitleTrack)
          .toList(growable: false);
      final preferredFull = englishFull.isNotEmpty ? englishFull : explicitFull;
      return preferredFull.firstWhere(
        (track) => track.isDefault == true,
        orElse: () => preferredFull.first,
      );
    }

    final eligible = regular.isEmpty ? tracks : regular;
    final english = eligible.where(_isEnglishSubtitleTrack).toList();
    if (english.length > 1) {
      final fullDialogue = english
          .where((track) => !_isSignsOnlySubtitle(track))
          .toList(growable: false);
      if (fullDialogue.length < english.length && fullDialogue.isNotEmpty) {
        return fullDialogue.first;
      }
      // When metadata only says "English" for both tracks, Blu-ray releases
      // conventionally put signs/songs first and full dialogue second.
      return english[1];
    }
    if (english.isNotEmpty) {
      return english.firstWhere(
        (track) => track.isDefault == true,
        orElse: () => english.first,
      );
    }
    return eligible.firstWhere(
      (track) => track.isDefault == true,
      orElse: () => eligible.first,
    );
  }

  String _subtitleMetadata(SubtitleTrack track) =>
      '${track.title ?? ''} ${track.language ?? ''} ${track.codec ?? ''}'
          .toLowerCase();

  bool _isEnglishSubtitleTrack(SubtitleTrack track) {
    return languageName(track.language) == 'English' ||
        track.title?.trim().toLowerCase() == 'english';
  }

  bool _isFullDialogueSubtitle(SubtitleTrack track) => RegExp(
    r'full|dialog(?:ue)?|complete|normal subtitles|full subs',
  ).hasMatch(_subtitleMetadata(track));

  bool _isSignsOnlySubtitle(SubtitleTrack track) => RegExp(
    r'signs?\s*(?:&|and|/|\+)\s*songs?|songs?\s*(?:&|and|/|\+)\s*signs?|signs? only|songs? only|forced only|forced subs?',
  ).hasMatch(_subtitleMetadata(track));

  Future<void> _selectEmbeddedSubtitleTrack(
    String trackId, {
    required bool announce,
  }) async {
    final liveTracks = player.state.tracks.subtitle
        .where((candidate) => candidate.id != 'no' && candidate.id != 'auto')
        .toList(growable: false);
    final currentStreamIndex = liveTracks.indexWhere(
      (candidate) => candidate.id == trackId,
    );
    if (currentStreamIndex < 0) return;
    final track = liveTracks[currentStreamIndex];
    _selectedNativeSubtitleTrack = track;
    _selectedSubtitleIsPgs = _isPgsSubtitle(track);
    _selectedSubtitleLooksSignsOnly = _isSignsOnlySubtitle(track);
    _selectedSubtitleStreamIndex = currentStreamIndex;
    _automaticSubtitleFallbackAttempted = false;
    _prefetchedAiCaptions.clear();
    _lastPgsOcrCueStartMs = null;
    _lastNormalPgsOcrCueStartMs = null;
    _pgsCues = const [];
    _activePgsCue = null;
    _activeOriginalPgsCaption = null;
    _embeddedTextCues = const [];
    _activeEmbeddedTextCue = null;
    _liveEmbeddedSubtitleText = null;
    _embeddedSubtitleText = null;
    _lastSubtitleCueText = null;
    if (mounted) {
      setState(() => _activeCaption = null);
    } else {
      _activeCaption = null;
    }
    _subtitleRefreshAfterCurrent = false;
    _aiCaptionPrefetchInFlight.clear();
    await player.setSubtitleTrack(track);
    await _configureNativeSubtitleOutput(
      visible: !aiSubtitlesEnabled,
      delay: Duration.zero,
    );
    if (_selectedSubtitleIsPgs) {
      unawaited(_loadPgsSubtitle(currentStreamIndex));
    } else {
      unawaited(_loadEmbeddedTextSubtitle(currentStreamIndex, trackId));
    }
    if (aiSubtitlesEnabled) {
      _startSubtitleGeneratingIndicator();
      unawaited(_requestSubtitle());
    }
    if (announce && mounted) {
      _showHud(
        'Subtitles: ${_subtitleTrackLabel(track, index: currentStreamIndex)}',
        Icons.subtitles_rounded,
      );
    }
  }

  Future<void> _loadEmbeddedTextSubtitle(
    int streamIndex,
    String trackId,
  ) async {
    final sourcePath = _currentFile.path;
    try {
      final cues = await aiSubtitleService.extractEmbeddedTextCues(
        sourcePath: sourcePath,
        subtitleTrackIndex: streamIndex,
      );
      if (!mounted ||
          _currentFile.path != sourcePath ||
          _selectedNativeSubtitleTrack.id != trackId) {
        return;
      }
      setState(() {
        _embeddedTextCues = cues;
        _activeEmbeddedTextCue = _textCueAt(player.state.position);
      });
      if (aiSubtitlesEnabled) {
        _syncBufferedAiCaption(player.state.position);
        _prefetchUpcomingAiCaption(player.state.position);
      }
      if (cues.isEmpty && _liveEmbeddedSubtitleText == null) {
        await _loadAutomaticSubtitleFallback(announce: true);
      }
    } catch (_) {
      if (mounted && _currentFile.path == sourcePath) {
        await _loadAutomaticSubtitleFallback(announce: true);
      }
    }
  }

  AiCaption? _textCueAt(Duration position) {
    final target = position.inMilliseconds;
    var low = 0;
    var high = _embeddedTextCues.length - 1;
    while (low <= high) {
      final middle = (low + high) >> 1;
      final cue = _embeddedTextCues[middle];
      if (target < cue.start.inMilliseconds) {
        high = middle - 1;
      } else if (target >= cue.end.inMilliseconds) {
        low = middle + 1;
      } else {
        return cue;
      }
    }
    return null;
  }

  Future<void> _loadAutomaticSubtitleFallback({required bool announce}) async {
    if (_automaticSubtitleFallbackAttempted) return;
    _automaticSubtitleFallbackAttempted = true;
    final sourcePath = _currentFile.path;
    try {
      final file = await aiSubtitleService.findAutomaticSubtitleFile(
        sourcePath,
      );
      if (!mounted || _currentFile.path != sourcePath || file == null) return;
      final subtitleFileName = file.uri.pathSegments.isEmpty
          ? file.path
          : file.uri.pathSegments.last;
      final languageMatch = RegExp(
        r'(?:^|[._ -])(english|eng|en|hindi|hin|hi|japanese|jpn|ja|bengali|ben|bn|tamil|tam|ta|telugu|tel|te)(?=[._ -]|$)',
        caseSensitive: false,
      ).firstMatch(subtitleFileName);
      final externalTrack = SubtitleTrack.uri(
        file.path,
        title: 'Auto · $subtitleFileName',
        language: languageMatch?.group(1) ?? 'und',
      );
      _prefetchedAiCaptions.clear();
      setState(() {
        _selectedNativeSubtitleTrack = externalTrack;
        _selectedSubtitleIsPgs = false;
        _selectedSubtitleLooksSignsOnly = false;
        _selectedSubtitleStreamIndex = null;
        _pgsCues = const [];
        _activePgsCue = null;
        _activeOriginalPgsCaption = null;
        _lastNormalPgsOcrCueStartMs = null;
        _embeddedTextCues = const [];
        _activeEmbeddedTextCue = null;
        _liveEmbeddedSubtitleText = null;
      });
      await player.setSubtitleTrack(externalTrack);
      await _configureNativeSubtitleOutput(visible: !aiSubtitlesEnabled);
      if (announce && mounted) {
        _showHud('Auto subtitle loaded', Icons.subtitles_rounded);
      }
    } catch (_) {}
  }

  void _resetCurrentItemSubtitleState() {
    _prefetchedAiCaptions.clear();
    _selectedNativeSubtitleTrack = SubtitleTrack.auto();
    _selectedSubtitleIsPgs = false;
    _selectedSubtitleLooksSignsOnly = false;
    _selectedSubtitleStreamIndex = null;
    _lastPgsOcrCueStartMs = null;
    _lastNormalPgsOcrCueStartMs = null;
    _pgsCues = const [];
    _activePgsCue = null;
    _activeOriginalPgsCaption = null;
    _automaticSubtitleFallbackAttempted = false;
    _embeddedTextCues = const [];
    _activeEmbeddedTextCue = null;
    _liveEmbeddedSubtitleText = null;
    _subtitleRefreshAfterCurrent = false;
    _embeddedSubtitleText = null;
    _lastSubtitleCueText = null;
    _activeCaption = null;
    _subtitleRequestInFlight = false;
    _dubbingRequestId++;
    _lastDubbedCaption = null;
    _dubbingSpeechActive = false;
    _dubbingSpeechCompleter = null;
    _dubbingCueEnd = null;
    unawaited(_dubbingTts.stop());
    unawaited(_restoreDubbingVolume());
  }

  Future<void> _playQueueOffset(int offset, {bool automatic = false}) async {
    if (_queueTransitioning) return;
    _armControlsTimer();
    final nextIndex = _queueIndex + offset;
    if (nextIndex < 0 || nextIndex >= _queue.length) {
      if (!automatic) {
        _showHud(
          offset > 0 ? 'End of folder' : 'Beginning of folder',
          Icons.info_outline_rounded,
        );
      }
      return;
    }
    _queueTransitioning = true;
    try {
      await _saveResumePosition();
      final direction = offset > 0 ? 1 : -1;
      _showQueueIndicator(direction);
      _queueIndex = nextIndex;
      _resumeRestored = false;
      _resetCurrentItemSubtitleState();
      if (mounted) setState(() {});
      if (_episodeDrawerQueueActive) {
        await player.open(Media(_currentFile.path), play: true);
      } else {
        await player.jump(nextIndex);
      }
      await Future<void>.delayed(const Duration(milliseconds: 350));
      await _autoSelectSubtitleForCurrentMedia(announce: true);
      await _restoreResumeForCurrent(showFeedback: false, forcePosition: true);
    } finally {
      _queueTransitioning = false;
    }
  }

  void _showQueueIndicator(int direction) {
    final targetIndex = _queueIndex + direction;
    if (targetIndex < 0 || targetIndex >= _queue.length) return;
    final title = _queue[targetIndex].name;
    _queueIndicatorTimer?.cancel();
    setState(() {
      _queueIndicatorDirection = direction;
      _queueIndicatorLabel = '${direction > 0 ? 'Next' : 'Previous'}: $title';
    });
    _queueIndicatorTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _queueIndicatorLabel = null);
    });
  }

  String _formatSleepRemaining(Duration value) {
    final minutes = value.inMinutes;
    final seconds = value.inSeconds.remainder(60);
    return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }

  void _cancelSleepTimer() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    if (mounted) {
      setState(() {
        _sleepRemaining = null;
        _sleepUntilVideoEnd = false;
      });
    }
  }

  void _setSleepTimer(Duration? duration, {bool untilVideoEnd = false}) {
    _sleepTimer?.cancel();
    setState(() {
      _sleepRemaining = duration;
      _sleepUntilVideoEnd = untilVideoEnd;
    });
    if (duration == null || untilVideoEnd) return;
    _sleepTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
      final remaining = _sleepRemaining;
      if (!mounted || remaining == null) return;
      if (remaining <= const Duration(seconds: 1)) {
        _sleepTimer?.cancel();
        _sleepTimer = null;
        await player.pause();
        if (!mounted) return;
        setState(() => _sleepRemaining = null);
        _showHud('Sleep timer paused playback', Icons.bedtime_rounded);
        return;
      }
      setState(() => _sleepRemaining = remaining - const Duration(seconds: 1));
    });
  }

  void _handleVideoCompletedForSleepTimer() {
    if (!_sleepUntilVideoEnd) return;
    _sleepTimer?.cancel();
    _sleepTimer = null;
    setState(() {
      _sleepUntilVideoEnd = false;
      _sleepRemaining = null;
    });
  }

  Future<void> _showSleepTimerSheet(
    BuildContext context, {
    VoidCallback? onChanged,
  }) async {
    final choices = <MapEntry<String, Duration?>>[
      const MapEntry('15 minutes', Duration(minutes: 15)),
      const MapEntry('30 minutes', Duration(minutes: 30)),
      const MapEntry('45 minutes', Duration(minutes: 45)),
      const MapEntry('60 minutes', Duration(minutes: 60)),
    ];
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: NovaColors.surface,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Sleep timer',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 6),
              Text(
                _sleepUntilVideoEnd
                    ? 'Active: End of current video'
                    : _sleepRemaining == null
                    ? 'No timer active'
                    : 'Active: ${_formatSleepRemaining(_sleepRemaining!)} remaining',
                style: const TextStyle(color: NovaColors.muted),
              ),
              const SizedBox(height: 14),
              ...choices.map(
                (choice) => ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(
                    Icons.timer_outlined,
                    color: NovaColors.cyan,
                  ),
                  title: Text(choice.key),
                  onTap: () {
                    _setSleepTimer(choice.value);
                    onChanged?.call();
                    Navigator.pop(sheetContext);
                  },
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(
                  Icons.movie_outlined,
                  color: NovaColors.violet,
                ),
                title: const Text('End of current video'),
                onTap: () {
                  _setSleepTimer(null, untilVideoEnd: true);
                  onChanged?.call();
                  Navigator.pop(sheetContext);
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.edit_calendar_outlined),
                title: const Text('Custom duration'),
                onTap: () async {
                  final minutes = await _customSleepMinutes(sheetContext);
                  if (minutes != null && mounted) {
                    _setSleepTimer(Duration(minutes: minutes));
                    if (sheetContext.mounted) Navigator.pop(sheetContext);
                  }
                },
              ),
              if (_sleepRemaining != null || _sleepUntilVideoEnd)
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: () {
                      _cancelSleepTimer();
                      onChanged?.call();
                      Navigator.pop(sheetContext);
                    },
                    icon: const Icon(Icons.timer_off_outlined),
                    label: const Text('Cancel Timer'),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<int?> _customSleepMinutes(BuildContext context) async {
    final controller = TextEditingController();
    final value = await showDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Custom duration'),
        content: TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Minutes'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(
              dialogContext,
              int.tryParse(controller.text.trim()),
            ),
            child: const Text('Set'),
          ),
        ],
      ),
    );
    controller.dispose();
    return value != null && value > 0 ? value : null;
  }

  Future<void> _stopAndClose() async {
    await _saveResumePosition(updateLibrary: false);
    _resumeRestored = false;
    await _releasePlayerResources();
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _releasePlayerResources() async {
    if (_playerDisposed) return;
    _playerDisposed = true;
    try {
      await _embeddedSubtitleSubscription?.cancel();
    } catch (_) {}
    try {
      await _positionSubscription?.cancel();
    } catch (_) {}
    try {
      await _errorSubscription?.cancel();
    } catch (_) {}
    try {
      await _playingSubscription?.cancel();
    } catch (_) {}
    try {
      await _completionSubscription?.cancel();
    } catch (_) {}
    try {
      await _hallprintFixController.dispose();
    } catch (_) {}
    try {
      await player.stop();
    } catch (_) {}
    try {
      await player.dispose();
    } catch (_) {}
    await _abandonAndroidAudioFocus();
  }

  Future<void> _restartFromBeginning() async {
    await player.seek(Duration.zero);
    await _saveResumePosition();
  }

  Future<void> _saveResumePosition({bool updateLibrary = true}) async {
    if (!_resumeRestored) return;
    final duration = player.state.duration;
    final position = player.state.position;
    if (duration <= Duration.zero && position <= Duration.zero) return;
    final totalDuration = duration > Duration.zero
        ? duration
        : _currentFile.duration;
    if (updateLibrary && mounted) {
      await ref
          .read(mediaLibraryProvider.notifier)
          .saveProgress(_currentFile, position, totalDuration: totalDuration);
    } else {
      await resumeRepository.savePlaybackPosition(
        id: _currentFile.id,
        position: position,
        totalDuration: totalDuration,
      );
    }
  }

  Future<void> _loadSystemLevels() async {
    try {
      _brightness = await ScreenBrightness.instance.application;
      _volume = await VolumeController.instance.getVolume();
      if (mounted) setState(() {});
    } catch (_) {}
  }

  Future<void> _loadDeviceStatus() async {
    try {
      final status = await const MethodChannel(
        'com.novaplay/media',
      ).invokeMethod<Map<dynamic, dynamic>>('getDeviceStatus');
      if (!mounted) return;
      final now = DateTime.now();
      setState(() {
        batteryPercent =
            (status?['batteryPercent'] as num?)?.toInt() ?? batteryPercent;
        systemTime =
            '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
      });
    } on PlatformException {
      if (mounted) {
        final now = DateTime.now();
        setState(
          () => systemTime =
              '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}',
        );
      }
    }
  }

  Future<void> _loadAiSubtitlePreferences() async {
    var values = await AiSubtitlePreferences.load();
    if ((values.enabled || values.aiDubbingEnabled) &&
        !await NovaAdMob.instance.hasPremiumPass()) {
      await AiSubtitlePreferences.save(enabled: false, aiDubbingEnabled: false);
      values = await AiSubtitlePreferences.load();
    }
    if (!mounted) return;
    setState(() {
      aiSubtitlesEnabled = values.enabled;
      aiDubbingEnabled = values.aiDubbingEnabled;
      aiSubtitleLanguage = values.language;
      aiSubtitleFontScale = values.fontScale;
    });
    await _configureNativeSubtitleOutput(
      visible: !values.enabled && _selectedNativeSubtitleTrack.id != 'no',
      delay: Duration.zero,
    );
    if (aiDubbingEnabled) unawaited(_configureDubbingTts());
    if (aiSubtitlesEnabled || aiDubbingEnabled) {
      if (aiSubtitlesEnabled) _startSubtitleGeneratingIndicator();
      _startSubtitleLoop();
    }
  }

  AiSubtitleLanguage get _selectedSubtitleLanguage =>
      AiSubtitlePreferences.languages.firstWhere(
        (language) => language.label == aiSubtitleLanguage,
        orElse: () => AiSubtitlePreferences.languages.first,
      );

  Future<void> _configureNativeSubtitleOutput({
    required bool visible,
    Duration delay = const Duration(milliseconds: 300),
  }) async {
    final isPortrait =
        MediaQuery.maybeOf(context)?.orientation == Orientation.portrait;
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    final nativePlayer = player.platform;
    if (nativePlayer is! NativePlayer) return;
    final subtitleMargin = isPortrait
        ? (controlsVisible ? '180' : '112')
        : (controlsVisible ? '115' : '32');
    final properties = {
      'sub-visibility': visible ? 'yes' : 'no',
      'blend-subtitles': 'yes',
      'osd-level': '1',
      'sub-ass': 'yes',
      'sub-codepage': 'utf8',
      'sub-font-provider': 'auto',
      'sub-font-size': '50',
      'sub-scale': '1.35',
      'sub-border-size': '2.5',
      'sub-back-color': '#99000000',
      'sub-margin-y': subtitleMargin,
    };
    for (final property in properties.entries) {
      try {
        await nativePlayer.setProperty(property.key, property.value);
      } catch (_) {
        // Keep trying other settings if a backend does not support one option.
      }
    }
  }

  bool _isPgsSubtitle(SubtitleTrack track) {
    final metadata = '${track.codec ?? ''} ${track.title ?? ''}'.toLowerCase();
    return metadata.contains('pgs') || metadata.contains('hdmv_pgs');
  }

  PgsSubtitleCue? _pgsCueAt(Duration position) {
    final target = position.inMilliseconds;
    var low = 0;
    var high = _pgsCues.length - 1;
    while (low <= high) {
      final middle = (low + high) >> 1;
      final cue = _pgsCues[middle];
      if (target < cue.startMs) {
        high = middle - 1;
      } else if (target >= cue.endMs) {
        low = middle + 1;
      } else {
        return cue;
      }
    }
    return null;
  }

  Future<void> _loadOriginalPgsCaption(PgsSubtitleCue cue) async {
    if (aiSubtitlesEnabled || !_selectedSubtitleIsPgs) return;
    if (_lastNormalPgsOcrCueStartMs == cue.startMs) return;
    _lastNormalPgsOcrCueStartMs = cue.startMs;
    final sourcePath = _currentFile.path;
    final trackId = _selectedNativeSubtitleTrack.id;
    late final AiSubtitleResult result;
    try {
      result = await aiSubtitleService.recognizeBitmapCue(
        pngBytes: cue.bytes,
        start: Duration(milliseconds: cue.startMs),
        end: Duration(milliseconds: cue.endMs),
        language: const AiSubtitleLanguage(code: 'en', label: 'English'),
        sourceLanguageCode: _selectedNativeSubtitleTrack.language,
      );
    } catch (_) {
      return; // The decoded bitmap remains visible as the normal-mode fallback.
    }
    if (!mounted ||
        aiSubtitlesEnabled ||
        _currentFile.path != sourcePath ||
        _selectedNativeSubtitleTrack.id != trackId ||
        _activePgsCue?.startMs != cue.startMs) {
      return;
    }
    final caption = result.caption;
    if (caption == null || caption.text.trim().isEmpty) return;
    setState(() {
      _activeOriginalPgsCaption = AiCaption(
        text: caption.text.trim(),
        start: Duration(milliseconds: cue.startMs),
        end: Duration(milliseconds: cue.endMs),
      );
    });
  }

  void _onPlaybackPosition(Duration position) {
    if (position > Duration.zero && _subtitleGenerating) {
      _hideSubtitleGeneratingIndicator();
    }
    if (aiSubtitlesEnabled) {
      _syncBufferedAiCaption(position);
      _prefetchUpcomingAiCaption(position);
    }
    final cue = _pgsCueAt(position);
    final textCue = _textCueAt(position);
    final pgsChanged = cue?.startMs != _activePgsCue?.startMs;
    final textChanged =
        _embeddedTextCues.isNotEmpty &&
        (textCue?.start != _activeEmbeddedTextCue?.start ||
            textCue?.text != _activeEmbeddedTextCue?.text);
    if (!pgsChanged && !textChanged) return;
    if (mounted) {
      setState(() {
        _activePgsCue = cue;
        if (cue == null ||
            _activeOriginalPgsCaption?.start.inMilliseconds != cue.startMs) {
          _activeOriginalPgsCaption = null;
        }
        if (_embeddedTextCues.isNotEmpty) _activeEmbeddedTextCue = textCue;
      });
    }
    if (cue != null && aiSubtitlesEnabled) unawaited(_requestSubtitle());
    if (cue != null && !aiSubtitlesEnabled) {
      unawaited(_loadOriginalPgsCaption(cue));
    }
    if (_selectedSubtitleIsPgs &&
        _pgsCues.isNotEmpty &&
        _selectedSubtitleLooksSignsOnly &&
        !_automaticSubtitleFallbackAttempted) {
      unawaited(_loadAutomaticSubtitleFallback(announce: true));
    }
  }

  Future<void> _loadPgsSubtitle(int streamIndex) async {
    final sourcePath = _currentFile.path;
    final trackId = _selectedNativeSubtitleTrack.id;
    if (mounted) {
      setState(() {
        _pgsCues = const [];
        _activePgsCue = null;
        _activeOriginalPgsCaption = null;
        _lastPgsOcrCueStartMs = null;
        _lastNormalPgsOcrCueStartMs = null;
      });
    }
    try {
      final cues = await pgsSubtitleService.load(
        videoPath: sourcePath,
        subtitleStreamIndex: streamIndex,
      );
      if (!mounted ||
          _currentFile.path != sourcePath ||
          _selectedNativeSubtitleTrack.id != trackId ||
          _selectedSubtitleStreamIndex != streamIndex) {
        return;
      }
      setState(() {
        _pgsCues = cues;
        _activePgsCue = _pgsCueAt(player.state.position);
      });
      if (aiSubtitlesEnabled) {
        _syncBufferedAiCaption(player.state.position);
        _prefetchUpcomingAiCaption(player.state.position);
      }
      final active = _activePgsCue;
      if (_selectedSubtitleLooksSignsOnly) {
        unawaited(_loadAutomaticSubtitleFallback(announce: true));
      } else if (active != null && aiSubtitlesEnabled) {
        unawaited(_requestSubtitle());
      } else if (active != null) {
        unawaited(_loadOriginalPgsCaption(active));
      }
    } catch (_) {
      if (!mounted ||
          _currentFile.path != sourcePath ||
          _selectedNativeSubtitleTrack.id != trackId ||
          _selectedSubtitleStreamIndex != streamIndex) {
        return;
      }
      setState(() {
        _pgsCues = const [];
        _activePgsCue = null;
        _activeOriginalPgsCaption = null;
      });
      unawaited(_loadAutomaticSubtitleFallback(announce: true));
    }
  }

  int get _activeAudioStreamIndex {
    final selectedId = player.state.track.audio.id;
    final tracks = player.state.tracks.audio
        .where((track) => track.id != 'no' && track.id != 'auto')
        .toList(growable: false);
    final index = tracks.indexWhere((track) => track.id == selectedId);
    return index < 0 ? 0 : index;
  }

  void _showAiSubtitleNotice(String message) {
    final text = message.trim();
    if (text.isEmpty || text == _lastAiSubtitleNotice || !mounted) return;
    _lastAiSubtitleNotice = text;
    _showPlayerSnackBar(text, duration: const Duration(seconds: 3));
    Timer(const Duration(seconds: 20), () {
      if (_lastAiSubtitleNotice == text) _lastAiSubtitleNotice = null;
    });
  }

  void _showPlayerSnackBar(
    String message, {
    Duration duration = const Duration(seconds: 3),
    SnackBarAction? action,
  }) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message, style: const TextStyle(color: Colors.white)),
          duration: duration,
          behavior: SnackBarBehavior.floating,
          backgroundColor: const Color(0xE6181A20),
          margin: const EdgeInsets.fromLTRB(12, 0, 12, 72),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          action: action,
        ),
      );
  }

  void _startSubtitleGeneratingIndicator() {
    if (!mounted || _subtitleGenerating) return;
    _subtitleGeneratingTimer?.cancel();
    setState(() => _subtitleGenerating = true);
    _subtitleGeneratingTimer = Timer(
      const Duration(seconds: 2),
      _hideSubtitleGeneratingIndicator,
    );
  }

  void _hideSubtitleGeneratingIndicator() {
    _subtitleGeneratingTimer?.cancel();
    _subtitleGeneratingTimer = null;
    if (mounted && _subtitleGenerating) {
      setState(() => _subtitleGenerating = false);
    }
  }

  Future<void> _setAiSubtitlesEnabled(bool enabled) async {
    if (!mounted) return;
    setState(() {
      aiSubtitlesEnabled = enabled;
      _lastNormalPgsOcrCueStartMs = null;
      _activeOriginalPgsCaption = null;
      if (!enabled) {
        _activeCaption = null;
      }
    });
    if (enabled) {
      _startSubtitleGeneratingIndicator();
    } else {
      _hideSubtitleGeneratingIndicator();
    }
    if (enabled) {
      // Keep the selected track active for cue extraction, but hide raw output.
      _lastSubtitleCueText = null;
      _lastPgsOcrCueStartMs = null;
      await _configureNativeSubtitleOutput(
        visible: false,
        delay: Duration.zero,
      );
    } else {
      _subtitleRefreshAfterCurrent = false;
    }
    await AiSubtitlePreferences.save(enabled: enabled);
    if (!mounted) return;
    if (enabled) {
      _startSubtitleLoop();
      _showHud('AI CC on', Icons.closed_caption_rounded);
    } else {
      if (!aiDubbingEnabled) _stopSubtitleLoop();
      await player.setSubtitleTrack(_selectedNativeSubtitleTrack);
      await _configureNativeSubtitleOutput(
        visible: _selectedNativeSubtitleTrack.id != 'no',
      );
      final activePgsCue = _selectedSubtitleIsPgs
          ? _pgsCueAt(player.state.position)
          : null;
      if (activePgsCue != null) {
        _activePgsCue = activePgsCue;
        unawaited(_loadOriginalPgsCaption(activePgsCue));
      }
      if (!mounted) return;
      _showHud('AI CC off', Icons.closed_caption_disabled_rounded);
    }
  }

  Future<void> _setAiSubtitleLanguage(String language) async {
    _lastDubbedCaption = null;
    _prefetchedAiCaptions.clear();
    setState(() {
      aiSubtitleLanguage = language;
      if (aiSubtitlesEnabled) _activeCaption = null;
    });
    if (aiSubtitlesEnabled) {
      _lastPgsOcrCueStartMs = null;
      _startSubtitleGeneratingIndicator();
    }
    await AiSubtitlePreferences.save(language: language);
    if (aiSubtitlesEnabled) {
      _startSubtitleLoop();
      unawaited(_requestSubtitle());
    }
  }

  Future<void> _setAiSubtitleFontScale(double scale) async {
    setState(() => aiSubtitleFontScale = scale);
    await AiSubtitlePreferences.save(fontScale: scale);
  }

  void _startSubtitleLoop() {
    _subtitleTimer?.cancel();
    _subtitleTimer = Timer.periodic(
      const Duration(seconds: 4),
      (_) => _requestSubtitle(),
    );
    _requestSubtitle();
  }

  void _stopSubtitleLoop() {
    _subtitleTimer?.cancel();
    _subtitleTimer = null;
  }

  String _aiCaptionBufferKey(int startMs) =>
      '${_currentFile.path}\u0000${_selectedNativeSubtitleTrack.id}\u0000'
      '${_selectedSubtitleLanguage.code}\u0000$startMs';

  void _prefetchUpcomingAiCaption(Duration position) {
    if (!aiSubtitlesEnabled) return;
    final positionMs = position.inMilliseconds;
    final lookAheadMs = positionMs + const Duration(seconds: 2).inMilliseconds;

    if (_selectedSubtitleIsPgs) {
      for (final cue in _pgsCues) {
        if (cue.startMs > lookAheadMs) break;
        if (cue.endMs <= positionMs) continue;
        final key = _aiCaptionBufferKey(cue.startMs);
        if (_prefetchedAiCaptions.containsKey(key) ||
            !_aiCaptionPrefetchInFlight.add(key)) {
          continue;
        }
        unawaited(_prefetchPgsAiCaption(cue, key));
        return;
      }
      return;
    }

    for (final cue in _embeddedTextCues) {
      final startMs = cue.start.inMilliseconds;
      if (startMs > lookAheadMs) break;
      if (cue.end <= position) continue;
      final key = _aiCaptionBufferKey(startMs);
      if (_prefetchedAiCaptions.containsKey(key) ||
          !_aiCaptionPrefetchInFlight.add(key)) {
        continue;
      }
      unawaited(_prefetchTextAiCaption(cue, key));
      return;
    }
  }

  Future<void> _prefetchPgsAiCaption(PgsSubtitleCue cue, String key) async {
    final sourcePath = _currentFile.path;
    final trackId = _selectedNativeSubtitleTrack.id;
    final language = _selectedSubtitleLanguage;
    try {
      final result = await aiSubtitleService.recognizeBitmapCue(
        pngBytes: cue.bytes,
        start: Duration(milliseconds: cue.startMs),
        end: Duration(milliseconds: cue.endMs),
        language: language,
        sourceLanguageCode: _selectedNativeSubtitleTrack.language,
      );
      if (!_canCacheAiCaption(sourcePath, trackId, language.code)) return;
      final caption = result.caption;
      if (caption == null || caption.text.trim().isEmpty) return;
      _prefetchedAiCaptions[key] = AiCaption(
        text: caption.text.trim(),
        start: Duration(milliseconds: cue.startMs),
        end: Duration(milliseconds: cue.endMs),
      );
      _syncBufferedAiCaption(player.state.position);
    } catch (_) {
      // The next timeline tick may retry before this cue reaches the video.
    } finally {
      _aiCaptionPrefetchInFlight.remove(key);
    }
  }

  Future<void> _prefetchTextAiCaption(AiCaption cue, String key) async {
    final sourcePath = _currentFile.path;
    final trackId = _selectedNativeSubtitleTrack.id;
    final language = _selectedSubtitleLanguage;
    try {
      final result = await aiSubtitleService.translateCaptionCue(
        cue: cue,
        language: language,
        sourceLanguageCode: _selectedNativeSubtitleTrack.language,
      );
      if (!_canCacheAiCaption(sourcePath, trackId, language.code)) return;
      final caption = result.caption;
      if (caption == null || caption.text.trim().isEmpty) return;
      _prefetchedAiCaptions[key] = caption;
      _syncBufferedAiCaption(player.state.position);
    } catch (_) {
      // The next timeline tick may retry before this cue reaches the video.
    } finally {
      _aiCaptionPrefetchInFlight.remove(key);
    }
  }

  bool _canCacheAiCaption(
    String sourcePath,
    String trackId,
    String languageCode,
  ) =>
      mounted &&
      _currentFile.path == sourcePath &&
      _selectedNativeSubtitleTrack.id == trackId &&
      _selectedSubtitleLanguage.code == languageCode;

  void _syncBufferedAiCaption(Duration position) {
    if (!aiSubtitlesEnabled) return;
    AiCaption? sourceCue;
    if (_selectedSubtitleIsPgs) {
      final cue = _pgsCueAt(position);
      if (cue != null) {
        sourceCue = AiCaption(
          text: '',
          start: Duration(milliseconds: cue.startMs),
          end: Duration(milliseconds: cue.endMs),
        );
      }
    } else if (_embeddedTextCues.isNotEmpty) {
      sourceCue = _textCueAt(position);
    } else {
      return;
    }

    final nextCaption = sourceCue == null
        ? null
        : _prefetchedAiCaptions[_aiCaptionBufferKey(
            sourceCue.start.inMilliseconds,
          )];
    final current = _activeCaption;
    if (current?.text == nextCaption?.text &&
        current?.start == nextCaption?.start &&
        current?.end == nextCaption?.end) {
      return;
    }
    if (mounted) setState(() => _activeCaption = nextCaption);
  }

  Future<void> _requestSubtitle() async {
    if (!aiSubtitlesEnabled && !aiDubbingEnabled) return;
    if (aiSubtitlesEnabled &&
        !aiDubbingEnabled &&
        (_selectedSubtitleIsPgs || _embeddedTextCues.isNotEmpty)) {
      _syncBufferedAiCaption(player.state.position);
      _prefetchUpcomingAiCaption(player.state.position);
      return;
    }
    if (_subtitleRequestInFlight) {
      _subtitleRefreshAfterCurrent = true;
      return;
    }
    _subtitleRequestInFlight = true;
    final pgsCue = aiSubtitlesEnabled && _selectedSubtitleIsPgs
        ? _activePgsCue
        : null;
    final requestSourcePath = _currentFile.path;
    final requestTrackId = _selectedNativeSubtitleTrack.id;
    final requestLanguageCode = _selectedSubtitleLanguage.code;
    var requestFailed = false;
    try {
      if (aiSubtitlesEnabled && _selectedSubtitleIsPgs && pgsCue == null) {
        return;
      }
      AiSubtitleResult result;
      final pgsOcrAlreadyAttempted =
          pgsCue != null && _lastPgsOcrCueStartMs == pgsCue.startMs;
      final currentCaption = _activeCaption;
      if (pgsOcrAlreadyAttempted &&
          currentCaption != null &&
          player.state.position >= currentCaption.start &&
          player.state.position <= currentCaption.end) {
        return;
      }
      if (pgsCue != null && !pgsOcrAlreadyAttempted) {
        _lastPgsOcrCueStartMs = pgsCue.startMs;
        result = await aiSubtitleService.recognizeBitmapCue(
          pngBytes: pgsCue.bytes,
          start: Duration(milliseconds: pgsCue.startMs),
          end: Duration(milliseconds: pgsCue.endMs),
          language: _selectedSubtitleLanguage,
          sourceLanguageCode: _selectedNativeSubtitleTrack.language,
        );
        if (result.caption == null) {
          final fallback = await aiSubtitleService.recognizeAndTranslate(
            sourcePath: _currentFile.path,
            position: player.state.position,
            language: _selectedSubtitleLanguage,
            sourceText: _embeddedSubtitleText,
            sourceLanguageCode: _selectedNativeSubtitleTrack.language,
            audioTrackIndex: _activeAudioStreamIndex,
            subtitleTrackIndex: null,
          );
          if (fallback.caption != null) result = fallback;
        }
      } else {
        result = await aiSubtitleService.recognizeAndTranslate(
          sourcePath: _currentFile.path,
          position: player.state.position,
          language: _selectedSubtitleLanguage,
          sourceText: _embeddedSubtitleText,
          sourceLanguageCode: _selectedNativeSubtitleTrack.language,
          audioTrackIndex: _activeAudioStreamIndex,
          subtitleTrackIndex: _selectedSubtitleIsPgs
              ? null
              : _selectedSubtitleStreamIndex,
        );
      }
      if (!mounted ||
          _currentFile.path != requestSourcePath ||
          _selectedNativeSubtitleTrack.id != requestTrackId ||
          _selectedSubtitleLanguage.code != requestLanguageCode ||
          (!aiSubtitlesEnabled && !aiDubbingEnabled)) {
        return;
      }
      if (aiSubtitlesEnabled &&
          !aiDubbingEnabled &&
          (_selectedSubtitleIsPgs || _embeddedTextCues.isNotEmpty)) {
        _syncBufferedAiCaption(player.state.position);
        _prefetchUpcomingAiCaption(player.state.position);
        return;
      }
      if (result.caption != null) {
        final caption = result.caption!;
        if (aiSubtitlesEnabled) {
          setState(() {
            _activeCaption = caption;
            _subtitleGenerating = false;
          });
          _subtitleGeneratingTimer?.cancel();
          _subtitleGeneratingTimer = null;
        }
        if (aiDubbingEnabled) unawaited(_speakDubbingCaption(caption));
      }
    } on AiSubtitleException catch (error) {
      requestFailed = true;
      if (aiSubtitlesEnabled) _showAiSubtitleNotice(error.message);
    } catch (error) {
      requestFailed = true;
      if (aiSubtitlesEnabled) {
        _showAiSubtitleNotice('AI subtitles unavailable: $error');
      }
    } finally {
      _subtitleRequestInFlight = false;
      final refreshAgain =
          _subtitleRefreshAfterCurrent &&
          mounted &&
          (aiSubtitlesEnabled || aiDubbingEnabled);
      _subtitleRefreshAfterCurrent = false;
      if (refreshAgain && !requestFailed) unawaited(_requestSubtitle());
    }
  }

  Future<void> _seekAndRefreshSubtitles(Duration position) async {
    await player.seek(position);
    if (!aiSubtitlesEnabled && !aiDubbingEnabled) return;
    _lastSubtitleCueText = null;
    _embeddedSubtitleText = null;
    _activeCaption = null;
    if (mounted && aiSubtitlesEnabled) _startSubtitleGeneratingIndicator();
    if (_subtitleRequestInFlight) {
      _subtitleRefreshAfterCurrent = true;
    } else {
      unawaited(_requestSubtitle());
    }
  }

  Future<void> _configureDubbingTts() async {
    try {
      await _dubbingTts.awaitSpeakCompletion(true);
      await _dubbingTts.setLanguage(_selectedSubtitleLanguage.code);
      await _dubbingTts.setVolume(1.0);
    } catch (_) {
      // The device TTS engine may not expose every selected language.
    }
  }

  String _sanitizeDubbingText(String input) {
    final withoutAnnotations = input
        .replaceAll(RegExp(r'(\[[^\]]*\]|\([^)]*\)|\{[^}]*\})'), ' ')
        .replaceAll(RegExp(r'[♪♫]+'), ' ');
    return withoutAnnotations.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  Future<void> _finishNearCompleteDubbingSpeech() async {
    if (!_dubbingSpeechActive || _dubbingCueEnd == null) return;
    final remaining = _dubbingCueEnd! - player.state.position;
    if (remaining < Duration.zero ||
        remaining > const Duration(milliseconds: 300)) {
      return;
    }
    final completer = _dubbingSpeechCompleter;
    if (completer == null) return;
    try {
      await completer.future.timeout(const Duration(milliseconds: 300));
    } on TimeoutException {
      // Do not delay the next cue indefinitely if the engine stalls.
    }
  }

  Future<void> _speakDubbingCaption(AiCaption caption) async {
    if (!aiDubbingEnabled) return;
    final text = _sanitizeDubbingText(caption.text);
    if (text.isEmpty) return;
    if (text == _lastDubbedCaption) return;
    final cueDuration = caption.end - caption.start;
    final durationSeconds = cueDuration.inMilliseconds / 1000;
    if (durationSeconds <= 0) return;
    _lastDubbedCaption = text;
    final requestId = ++_dubbingRequestId;
    await _finishNearCompleteDubbingSpeech();
    try {
      await _dubbingTts.stop();
      if (!aiDubbingEnabled || requestId != _dubbingRequestId) return;
      final wordCount = RegExp(r'\S+').allMatches(text).length;
      final estimatedTimeNeeded = (wordCount == 0 ? 1 : wordCount) * .35;
      final targetRate = (estimatedTimeNeeded / durationSeconds)
          .clamp(.9, 1.65)
          .toDouble();
      await _dubbingTts.setSpeechRate(targetRate);
      try {
        await _dubbingTts.setLanguage(_selectedSubtitleLanguage.code);
      } catch (_) {}
      _dubbingRestorationVolume ??= _audiblePlayerVolume(player.state.volume);
      await player.setVolume(
        _audiblePlayerVolume((_dubbingRestorationVolume! * .25).clamp(1, 100)),
      );
      final speechCompleter = Completer<void>();
      _dubbingSpeechCompleter = speechCompleter;
      _dubbingSpeechActive = true;
      _dubbingCueEnd = caption.end;
      try {
        await _dubbingTts.speak(text);
      } finally {
        if (!speechCompleter.isCompleted) speechCompleter.complete();
      }
    } catch (_) {
      // TTS is experimental and must never interrupt video playback.
    } finally {
      if (requestId == _dubbingRequestId) {
        _dubbingSpeechActive = false;
        _dubbingSpeechCompleter = null;
        _dubbingCueEnd = null;
        await _restoreDubbingVolume();
      }
    }
  }

  Future<void> _restoreDubbingVolume() async {
    final volume = _dubbingRestorationVolume;
    _dubbingRestorationVolume = null;
    if (volume == null || _playerDisposed) return;
    try {
      await player.setVolume(_audiblePlayerVolume(volume));
    } catch (_) {}
  }

  Future<void> _setAiDubbingEnabled(bool enabled) async {
    if (!mounted) return;
    if (!enabled) {
      _dubbingRequestId++;
      _lastDubbedCaption = null;
      try {
        await _dubbingTts.stop();
      } catch (_) {}
      await _restoreDubbingVolume();
    }
    setState(() => aiDubbingEnabled = enabled);
    await AiSubtitlePreferences.save(aiDubbingEnabled: enabled);
    if (enabled) {
      await _configureDubbingTts();
      if (!aiSubtitlesEnabled) _startSubtitleLoop();
      _showHud('AI dubbing on', Icons.record_voice_over_rounded);
    } else if (!aiSubtitlesEnabled) {
      _stopSubtitleLoop();
    }
  }

  Future<bool> _confirmAiDubbingEnable(BuildContext dialogContext) async {
    final confirmed = await showDialog<bool>(
      context: dialogContext,
      builder: (context) => AlertDialog(
        title: const Text('Feature Under Creation'),
        content: const Text(
          'এই ফিচারটি বর্তমানে আন্ডার ক্রিয়েশন প্রসেসিং '
          '(Under Creation / Testing) রয়েছে। ডায়লগের স্বাভাবিক গতি বা '
          'ভয়েসের টোন কিছুটা রোবোটিক হতে পারে। আপনি কি এটি চালু করতে চান?\n\n'
          'This feature is currently under creation/processing. Voice timing '
          'and tone may vary. Do you want to proceed?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel / বাতিল'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Enable Anyway / চালু করুন'),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }

  Future<void> _handleAiDubbingToggle({
    required BuildContext dialogContext,
    required bool value,
    required ValueChanged<bool> updateSheet,
  }) async {
    if (!value) {
      updateSheet(false);
      await _setAiDubbingEnabled(false);
      return;
    }
    // Deliberately keep the switch off while the confirmation dialog is open.
    updateSheet(false);
    final allowed = await NovaAdMob.instance.requirePremium(
      dialogContext,
      'AI Voice Dubbing',
    );
    if (!allowed || !mounted || !dialogContext.mounted) return;
    final confirmed = await _confirmAiDubbingEnable(dialogContext);
    if (!confirmed || !mounted) return;
    updateSheet(true);
    await _setAiDubbingEnabled(true);
  }

  void _showAiSubtitleSettings() {
    var enabled = aiSubtitlesEnabled;
    var dubbingEnabled = aiDubbingEnabled;
    var language = aiSubtitleLanguage;
    var fontScale = aiSubtitleFontScale;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: NovaColors.surface,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) {
          final landscape =
              MediaQuery.orientationOf(context) == Orientation.landscape;
          final controls = <Widget>[
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              value: enabled,
              title: const Text('AI CC'),
              subtitle: const Text(
                'Live translate subtitles into your chosen language',
              ),
              secondary: Icon(
                enabled
                    ? Icons.closed_caption_rounded
                    : Icons.closed_caption_disabled_rounded,
                color: enabled ? NovaColors.cyan : Colors.white54,
              ),
              onChanged: (value) async {
                if (!value) {
                  setSheetState(() => enabled = false);
                  await _setAiSubtitlesEnabled(false);
                  return;
                }
                final allowed = await NovaAdMob.instance.requirePremium(
                  context,
                  'AI Subtitle Generator',
                );
                if (!allowed || !mounted) return;
                setSheetState(() => enabled = true);
                await _setAiSubtitlesEnabled(true);
              },
            ),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              value: dubbingEnabled,
              title: const Text('AI Voice Dubbing (Beta)'),
              subtitle: const Text(
                'Offline TTS with subtitle-timed audio ducking',
              ),
              secondary: Icon(
                dubbingEnabled
                    ? Icons.record_voice_over_rounded
                    : Icons.voice_over_off_rounded,
                color: dubbingEnabled ? NovaColors.violet : Colors.white54,
              ),
              onChanged: (value) => _handleAiDubbingToggle(
                dialogContext: context,
                value: value,
                updateSheet: (next) =>
                    setSheetState(() => dubbingEnabled = next),
              ),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.translate_rounded),
              title: const Text('Target language'),
              subtitle: Text(language),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => _showAiLanguagePicker(language, (value) {
                setSheetState(() => language = value);
                _setAiSubtitleLanguage(value);
              }),
            ),
          ];
          return ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * .85,
            ),
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'AI Live Subtitles',
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    'AI CC translates the selected subtitle track into your chosen language. Audio transcription is a fallback when no usable track is available.',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: .68),
                    ),
                  ),
                  const SizedBox(height: 14),
                  if (landscape)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: controls
                          .map(
                            (child) => Expanded(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                ),
                                child: child,
                              ),
                            ),
                          )
                          .toList(),
                    )
                  else
                    ...controls,
                  const SizedBox(height: 13),
                  Row(
                    children: [
                      const Icon(Icons.format_size_rounded, size: 20),
                      const SizedBox(width: 10),
                      const Text('Caption size'),
                      Expanded(
                        child: Slider(
                          min: .8,
                          max: 1.8,
                          divisions: 5,
                          value: fontScale,
                          label: '${(fontScale * 100).round()}%',
                          onChanged: (value) {
                            setSheetState(() => fontScale = value);
                            _setAiSubtitleFontScale(value);
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  void _showAiLanguagePicker(
    String currentLanguage,
    ValueChanged<String> onSelected,
  ) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: NovaColors.surface,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) {
        final landscape =
            MediaQuery.orientationOf(context) == Orientation.landscape;
        final height = MediaQuery.sizeOf(context).height;
        final languages = AiSubtitlePreferences.languages;
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: height * .85),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Target language',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 10),
                Expanded(
                  child: landscape
                      ? GridView.builder(
                          physics: const AlwaysScrollableScrollPhysics(),
                          gridDelegate:
                              const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 2,
                                mainAxisExtent: 54,
                                crossAxisSpacing: 8,
                                mainAxisSpacing: 4,
                              ),
                          itemCount: languages.length,
                          itemBuilder: (_, index) => _languageTile(
                            languages[index],
                            currentLanguage,
                            onSelected,
                          ),
                        )
                      : ListView.builder(
                          physics: const AlwaysScrollableScrollPhysics(),
                          itemCount: languages.length,
                          itemBuilder: (_, index) => _languageTile(
                            languages[index],
                            currentLanguage,
                            onSelected,
                          ),
                        ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _languageTile(
    AiSubtitleLanguage language,
    String currentLanguage,
    ValueChanged<String> onSelected,
  ) {
    final selected = language.label == currentLanguage;
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
      leading: Icon(
        selected ? Icons.radio_button_checked : Icons.radio_button_off,
        color: selected ? NovaColors.cyan : Colors.white54,
      ),
      title: Text(language.label),
      onTap: () {
        onSelected(language.label);
        Navigator.pop(context);
      },
    );
  }

  void _enableAutoOrientation() {
    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  DeviceOrientation? _lastSensorOrientation;
  DateTime _lastOrientationChange = DateTime.fromMillisecondsSinceEpoch(0);

  void _onAccelerometerEvent(AccelerometerEvent event) {
    if (orientationLocked) return;
    final now = DateTime.now();
    if (now.difference(_lastOrientationChange) <
        const Duration(milliseconds: 700)) {
      return;
    }
    DeviceOrientation? next;
    if (event.x.abs() > 7 && event.x.abs() > event.y.abs()) {
      next = event.x > 0
          ? DeviceOrientation.landscapeLeft
          : DeviceOrientation.landscapeRight;
    } else if (event.y.abs() > 7 && event.y.abs() > event.x.abs()) {
      next = DeviceOrientation.portraitUp;
    }
    if (next == null || next == _lastSensorOrientation) return;
    _lastSensorOrientation = next;
    _applyOrientation(next);
  }

  Future<void> _applyOrientation(DeviceOrientation orientation) async {
    _lastOrientationChange = DateTime.now();
    final landscape =
        orientation == DeviceOrientation.landscapeLeft ||
        orientation == DeviceOrientation.landscapeRight;
    await SystemChrome.setPreferredOrientations([orientation]);
    await SystemChrome.setEnabledSystemUIMode(
      landscape ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
    );
    if (mounted) setState(() {});
  }

  Future<void> _toggleManualOrientation() async {
    orientationLocked = true;
    landscapeLocked = !landscapeLocked;
    await _applyOrientation(
      landscapeLocked
          ? DeviceOrientation.landscapeLeft
          : DeviceOrientation.portraitUp,
    );
    _showHud(
      landscapeLocked ? 'Landscape locked' : 'Portrait locked',
      Icons.screen_lock_rotation_rounded,
    );
  }

  void _cycleAspectRatio() {
    const modes = ['Fit', 'Fill', '16:9', 'Stretch', 'Original'];
    final next = (modes.indexOf(aspectMode) + 1) % modes.length;
    setState(() => aspectMode = modes[next]);
    _showHud(aspectMode, Icons.aspect_ratio_rounded);
  }

  BoxFit get _videoFit => switch (aspectMode) {
    'Fill' => BoxFit.cover,
    'Stretch' => BoxFit.fill,
    _ => BoxFit.contain,
  };

  double? get _videoAspectRatio => aspectMode == '16:9' ? 16 / 9 : null;

  void _onScaleStart(ScaleStartDetails details) {
    _baseZoom = zoom;
    _gestureStart = details.localFocalPoint;
    _startBrightness = _brightness;
    _startVolume = _volume;
    _seekPreview = null;
    _swipeDirection = null;
    _hideTimer?.cancel();
  }

  void _onScaleUpdate(ScaleUpdateDetails details, Size size) {
    if (details.pointerCount > 1 || (details.scale - 1).abs() > .02) {
      setState(() => zoom = (_baseZoom * details.scale).clamp(.85, 2.4));
      _hideTimer?.cancel();
      return;
    }
    _onPanUpdate(
      DragUpdateDetails(
        globalPosition: details.focalPoint,
        localPosition: details.localFocalPoint,
        delta: details.focalPointDelta,
      ),
      size,
    );
  }

  void _onScaleEnd(ScaleEndDetails details) {
    _finishGesture();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _statusTimer?.cancel();
    _seekIndicatorTimer?.cancel();
    _subtitleTimer?.cancel();
    _subtitleGeneratingTimer?.cancel();
    _resumeSaveTimer?.cancel();
    _dubbingRequestId++;
    unawaited(_dubbingTts.stop());
    if (_dubbingRestorationVolume != null) {
      unawaited(_restoreDubbingVolume());
    }
    _sensorSubscription?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _pipChannel.setMethodCallHandler(null);
    _queueIndicatorTimer?.cancel();
    _sleepTimer?.cancel();
    unawaited(_castController.disconnect());
    _saveResumePosition(updateLibrary: false);
    aiSubtitleService.dispose();
    unawaited(pgsSubtitleService.dispose());
    WakelockPlus.disable();
    SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    unawaited(_releasePlayerResources());
    super.dispose();
  }

  void _armControlsTimer() {
    _hideTimer?.cancel();
    if (!locked) {
      _hideTimer = Timer(const Duration(seconds: 3), () {
        if (!mounted) return;
        setState(() => controlsVisible = false);
        unawaited(
          _configureNativeSubtitleOutput(
            visible: !aiSubtitlesEnabled,
            delay: Duration.zero,
          ),
        );
      });
    }
  }

  void _toggleControls() {
    if (locked) return;
    _hideTimer?.cancel();
    setState(() => controlsVisible = !controlsVisible);
    unawaited(
      _configureNativeSubtitleOutput(
        visible: !aiSubtitlesEnabled,
        delay: Duration.zero,
      ),
    );
    if (controlsVisible) _armControlsTimer();
  }

  void _showHud(String label, IconData icon) {
    setState(() {
      _hudVisible = true;
      _hudLabel = label;
      _hudIcon = icon;
    });
    Timer(const Duration(milliseconds: 850), () {
      if (mounted) setState(() => _hudVisible = false);
    });
  }

  Future<void> _updateBrightness(double value) async {
    _brightness = value.clamp(.02, 1.0);
    await ScreenBrightness.instance.setApplicationScreenBrightness(_brightness);
    _showHud('${(_brightness * 100).round()}%', Icons.brightness_6_rounded);
  }

  Future<void> _updateVolume(double value) async {
    _volume = value.clamp(0, 1.0);
    VolumeController.instance.showSystemUI = false;
    await VolumeController.instance.setVolume(_volume);
    _showHud(
      '${(_volume * 100).round()}%',
      _volume == 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded,
    );
  }

  void _onPanUpdate(DragUpdateDetails details, Size size) {
    final start = _gestureStart;
    if (start == null) return;
    final dx = details.localPosition.dx - start.dx;
    final dy = details.localPosition.dy - start.dy;
    if (dx.abs() > dy.abs()) {
      final swipeThreshold = size.width * .16;
      if (dx.abs() >= swipeThreshold) {
        _swipeDirection = dx < 0 ? 1 : -1;
        _seekPreview = null;
      } else {
        final current = player.state.position;
        final delta = Duration(milliseconds: (dx / size.width * 90000).round());
        setState(() => _seekPreview = current + delta);
      }
    } else if (start.dx < size.width / 2) {
      _updateBrightness(_startBrightness - dy / size.height);
    } else {
      _updateVolume(_startVolume - dy / size.height);
    }
  }

  Future<void> _finishGesture() async {
    final swipeDirection = _swipeDirection;
    _swipeDirection = null;
    if (swipeDirection != null) {
      await _playQueueOffset(swipeDirection);
      _gestureStart = null;
      _seekPreview = null;
      return;
    }
    if (_seekPreview != null) {
      final duration = player.state.duration;
      final position = _seekPreview!.inMilliseconds.clamp(
        0,
        duration.inMilliseconds,
      );
      await _seekAndRefreshSubtitles(Duration(milliseconds: position));
      _showHud(
        _formatSeek(Duration(milliseconds: position)),
        Icons.swap_horiz_rounded,
      );
    }
    _gestureStart = null;
    _seekPreview = null;
    _armControlsTimer();
  }

  int? _swipeDirection;

  String _formatSeek(Duration position) =>
      '${position.isNegative ? '-' : '+'}${formatDuration(position.abs())}';

  Widget _pgsBitmapOverlay(Size size) => Positioned.fill(
    child: IgnorePointer(
      child: StreamBuilder<Duration>(
        stream: player.stream.position,
        initialData: player.state.position,
        builder: (context, snapshot) {
          final position = snapshot.data ?? Duration.zero;
          final cue = _pgsCueAt(position);
          if (aiSubtitlesEnabled || cue == null) {
            return const SizedBox.expand();
          }
          final originalCaption = _activeOriginalPgsCaption;
          final originalCaptionVisible =
              originalCaption != null &&
              position >= originalCaption.start &&
              position < originalCaption.end;
          if (originalCaptionVisible) return const SizedBox.expand();

          final aspect = aspectMode == '16:9'
              ? 16 / 9
              : (_currentFile.width > 0 && _currentFile.height > 0
                    ? _currentFile.width / _currentFile.height
                    : cue.canvasWidth / cue.canvasHeight);
          var frameWidth = size.width;
          var frameHeight = size.height;
          if (aspectMode == 'Stretch') {
            // The stretched video fills the whole player surface.
          } else if (aspectMode == 'Fill') {
            if (frameWidth / frameHeight < aspect) {
              frameWidth = frameHeight * aspect;
            } else {
              frameHeight = frameWidth / aspect;
            }
          } else if (frameWidth / frameHeight > aspect) {
            frameWidth = frameHeight * aspect;
          } else {
            frameHeight = frameWidth / aspect;
          }
          final frameLeft = (size.width - frameWidth) / 2;
          final frameTop = (size.height - frameHeight) / 2;
          final scaledWidth = frameWidth * zoom;
          final scaledHeight = frameHeight * zoom;
          final scaledLeft =
              size.width / 2 + (frameLeft - size.width / 2) * zoom;
          final scaledTop =
              size.height / 2 + (frameTop - size.height / 2) * zoom;
          return Stack(
            children: [
              Positioned(
                left: scaledLeft + cue.left / cue.canvasWidth * scaledWidth,
                top: scaledTop + cue.top / cue.canvasHeight * scaledHeight,
                width: cue.width / cue.canvasWidth * scaledWidth,
                height: cue.height / cue.canvasHeight * scaledHeight,
                child: Image.memory(
                  cue.bytes,
                  fit: BoxFit.fill,
                  gaplessPlayback: true,
                  filterQuality: FilterQuality.medium,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              ),
            ],
          );
        },
      ),
    ),
  );

  Future<void> _toggleDialogueEnhancer() async {
    dialogueEnhancer = !dialogueEnhancer;
    try {
      await (player.platform as dynamic).setProperty(
        'af',
        dialogueEnhancer
            ? 'lavfi=[equalizer=f=100:t=q:w=1:g=-8,equalizer=f=250:t=q:w=1:g=-5,equalizer=f=1400:t=q:w=1:g=5,equalizer=f=3000:t=q:w=1:g=6,acompressor=threshold=0.18:ratio=4:attack=5:release=100]'
            : '',
      );
    } catch (_) {
      dialogueEnhancer = false;
    }
    _showHud(
      dialogueEnhancer ? 'Dialogue enhancer on' : 'Dialogue enhancer off',
      Icons.record_voice_over_rounded,
    );
    if (mounted) setState(() {});
  }

  Future<void> _captureSnapshot() async {
    if (captureBusy) return;
    setState(() => captureBusy = true);
    final saved = await captureService.saveSnapshot(
      player,
      sourceName: _currentFile.name,
    );
    if (mounted) {
      setState(() => captureBusy = false);
      _showHud(
        saved ? 'Snapshot saved' : 'Snapshot failed',
        saved ? Icons.photo_camera_rounded : Icons.error_outline_rounded,
      );
    }
  }

  Future<void> _captureGif() async {
    if (captureBusy) return;
    setState(() => captureBusy = true);
    final saved = await captureService.exportGif(
      sourcePath: _currentFile.path,
      start: player.state.position,
    );
    if (mounted) {
      setState(() => captureBusy = false);
      _showHud(
        saved ? '5s GIF saved' : 'GIF export failed',
        saved ? Icons.gif_box_rounded : Icons.error_outline_rounded,
      );
    }
  }

  void _doubleTap(TapDownDetails details, Size size) {
    final direction = details.localPosition.dx < size.width / 2 ? -1 : 1;
    final current = _queuedSeekPosition ?? player.state.position;
    final requested = current + Duration(seconds: direction * 10);
    final duration = player.state.duration;
    final target = Duration(
      milliseconds: requested.inMilliseconds.clamp(0, duration.inMilliseconds),
    );
    _queuedSeekPosition = target;
    _seekQueue = _seekQueue.catchError((_) {}).then((_) async {
      await _seekAndRefreshSubtitles(target);
      if (_queuedSeekPosition == target) _queuedSeekPosition = null;
    });
    _showSeekIndicator(direction: direction);
  }

  void _showSeekIndicator({required int direction}) {
    final sameDirection =
        _seekIndicatorVisible && _seekIndicatorDirection == direction;
    setState(() {
      _seekIndicatorDirection = direction;
      _seekIndicatorSeconds = sameDirection ? _seekIndicatorSeconds + 10 : 10;
      _seekIndicatorNonce++;
      _seekIndicatorVisible = true;
    });
    _seekIndicatorTimer?.cancel();
    _seekIndicatorTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => _seekIndicatorVisible = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: OrientationBuilder(
        builder: (context, orientation) {
          final size = MediaQuery.sizeOf(context);
          final subtitleBottom = controlsVisible
              ? (orientation == Orientation.landscape ? 96.0 : 128.0)
              : 22.0;
          return Stack(
            children: [
              Center(
                child: ClipRect(
                  child: Transform.scale(
                    scale: zoom,
                    child: Video(
                      controller: controller,
                      fit: _videoFit,
                      aspectRatio: _videoAspectRatio,
                      controls: NoVideoControls,
                      subtitleViewConfiguration: SubtitleViewConfiguration(
                        // Show original text subtitles in Normal Mode. AI CC
                        // replaces this with its translated caption overlay.
                        visible: !aiSubtitlesEnabled,
                        style: const TextStyle(
                          color: Colors.white,
                          backgroundColor: Color(0xB8000000),
                          fontWeight: FontWeight.w700,
                          fontSize: 30,
                          height: 1.25,
                          shadows: [
                            Shadow(
                              color: Colors.black,
                              blurRadius: 3,
                              offset: Offset(1, 1),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              _pgsBitmapOverlay(size),
              StreamBuilder<Duration>(
                stream: player.stream.position,
                initialData: player.state.position,
                builder: (context, snapshot) {
                  final caption = _activeOriginalPgsCaption;
                  final position = snapshot.data ?? Duration.zero;
                  final visible =
                      !aiSubtitlesEnabled &&
                      _selectedSubtitleIsPgs &&
                      caption != null &&
                      position >= caption.start &&
                      position < caption.end;
                  if (!visible) return const SizedBox.shrink();
                  return AnimatedPositioned(
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOut,
                    left: 12,
                    right: 12,
                    bottom: subtitleBottom,
                    child: SafeArea(
                      child: _AiCaptionPill(
                        text: caption.text,
                        fontScale: aiSubtitleFontScale,
                      ),
                    ),
                  );
                },
              ),
              StreamBuilder<Duration>(
                stream: player.stream.position,
                initialData: player.state.position,
                builder: (context, snapshot) {
                  final caption = _activeEmbeddedTextCue;
                  final position = snapshot.data ?? Duration.zero;
                  final visible =
                      !aiSubtitlesEnabled &&
                      !_selectedSubtitleIsPgs &&
                      _liveEmbeddedSubtitleText == null &&
                      caption != null &&
                      position >= caption.start &&
                      position < caption.end;
                  if (!visible) return const SizedBox.shrink();
                  return AnimatedPositioned(
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOut,
                    left: 12,
                    right: 12,
                    bottom: subtitleBottom,
                    child: SafeArea(
                      child: _AiCaptionPill(
                        text: caption.text,
                        fontScale: aiSubtitleFontScale,
                      ),
                    ),
                  );
                },
              ),
              GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: _toggleControls,
                onDoubleTapDown: (details) => _doubleTap(details, size),
                onScaleStart: _onScaleStart,
                onScaleUpdate: (details) => _onScaleUpdate(details, size),
                onScaleEnd: _onScaleEnd,
                child: const SizedBox.expand(),
              ),
              if (_seekPreview != null)
                Center(child: _SeekPreview(position: _seekPreview!)),
              if (_scrubTimestamp != null)
                Center(
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: .78),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: NovaColors.cyan, width: 1.5),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 24,
                          vertical: 13,
                        ),
                        child: Text(
                          formatDuration(_scrubTimestamp!),
                          style: const TextStyle(
                            fontSize: 30,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              if (_seekIndicatorVisible)
                Positioned(
                  left: _seekIndicatorDirection < 0 ? 28 : null,
                  right: _seekIndicatorDirection > 0 ? 28 : null,
                  top: size.height * .36,
                  child: _SeekIndicator(
                    key: ValueKey(_seekIndicatorNonce),
                    direction: _seekIndicatorDirection,
                    seconds: _seekIndicatorSeconds,
                  ),
                ),
              if (_queueIndicatorLabel != null)
                Positioned(
                  top: size.height * .22,
                  left: _queueIndicatorDirection > 0 ? null : 20,
                  right: _queueIndicatorDirection > 0 ? 20 : null,
                  child: _QueueNavigationIndicator(
                    key: ValueKey(_queueIndicatorLabel),
                    label: _queueIndicatorLabel!,
                    direction: _queueIndicatorDirection,
                  ),
                ),
              StreamBuilder<Duration>(
                stream: player.stream.position,
                initialData: player.state.position,
                builder: (context, snapshot) {
                  final caption = _activeCaption;
                  final position = snapshot.data ?? Duration.zero;
                  final visible =
                      caption != null &&
                      position >= caption.start &&
                      position < caption.end;

                  if (!visible) return const SizedBox.shrink();
                  return AnimatedPositioned(
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOut,
                    left: 12,
                    right: 12,
                    bottom: subtitleBottom,
                    child: SafeArea(
                      child: AnimatedSwitcher(
                        duration: const Duration(milliseconds: 220),
                        reverseDuration: const Duration(milliseconds: 140),
                        switchInCurve: Curves.easeOut,
                        switchOutCurve: Curves.easeIn,
                        child: _AiCaptionPill(
                          key: ValueKey(caption.text),
                          text: caption.text,
                          fontScale: aiSubtitleFontScale,
                        ),
                      ),
                    ),
                  );
                },
              ),
              if (aiSubtitlesEnabled && _subtitleGenerating)
                Positioned(
                  left: 14,
                  top: 14,
                  child: SafeArea(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: .62),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        child: Text(
                          'AI CC (${_selectedSubtitleLanguage.label}): Generating…',
                          style: const TextStyle(fontSize: 11),
                        ),
                      ),
                    ),
                  ),
                ),
              if (_hudVisible)
                Center(
                  child: _Hud(icon: _hudIcon, label: _hudLabel),
                ),
              if (locked)
                Positioned(
                  top: 28,
                  right: 20,
                  child: SafeArea(
                    child: IconButton(
                      onPressed: () {
                        setState(() {
                          locked = false;
                          controlsVisible = true;
                        });
                        unawaited(
                          _configureNativeSubtitleOutput(
                            visible: !aiSubtitlesEnabled,
                            delay: Duration.zero,
                          ),
                        );
                        _armControlsTimer();
                      },
                      icon: const Icon(Icons.lock_rounded, color: Colors.white),
                    ),
                  ),
                )
              else
                Positioned.fill(
                  child: IgnorePointer(
                    ignoring: !controlsVisible,
                    child: AnimatedOpacity(
                      opacity: controlsVisible ? 1 : 0,
                      duration: const Duration(milliseconds: 200),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          _ControlsOverlay(
                            file: _currentFile,
                            player: player,
                            onBack: () => Navigator.pop(context),
                            onPrevious: () => _playQueueOffset(-1),
                            onStop: _stopAndClose,
                            onNext: () => _playQueueOffset(1),
                            onEpisodes: _showEpisodeDrawer,
                            onLock: () {
                              setState(() {
                                locked = true;
                                controlsVisible = false;
                              });
                              unawaited(
                                _configureNativeSubtitleOutput(
                                  visible: !aiSubtitlesEnabled,
                                  delay: Duration.zero,
                                ),
                              );
                            },
                            onMore: _showOptions,
                            onPip: _enterPip,
                            onCast: _showCastSheet,
                            onSnapshot: _captureSnapshot,
                            onGif: _captureGif,
                            onAudioTracks: _showEmbeddedSubtitleTracks,
                            onSeek: _seekAndRefreshSubtitles,
                            onScrubPreviewChanged: (value) {
                              if (mounted) {
                                setState(() => _scrubTimestamp = value);
                              }
                            },
                            aiSubtitlesEnabled: aiSubtitlesEnabled,
                            onAiSubtitles: _showEmbeddedSubtitleTracks,
                            onOrientation: _toggleManualOrientation,
                            onAspectRatio: _cycleAspectRatio,
                            orientationLocked: orientationLocked,
                            landscapeLocked: landscapeLocked,
                            aspectMode: aspectMode,
                            onInteract: _armControlsTimer,
                            batteryPercent: batteryPercent,
                            systemTime: systemTime,
                            showDeviceStatus:
                                orientation == Orientation.landscape &&
                                systemTime.isNotEmpty,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              if (_episodeDrawerOpen)
                EpisodeDrawerPanel(
                  folderName: _currentFile.folderName,
                  episodes: _episodeDrawerEpisodes,
                  currentPath: _currentFile.path,
                  loading: _episodeDrawerLoading,
                  onDismiss: _dismissEpisodeDrawer,
                  onSelect: _selectEpisodeFromDrawer,
                ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _showCastSheet() async {
    var devicesFuture = _castController.discover();
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: NovaColors.surface,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) {
          final connected = _castConnected && _castController.isConnected;
          return ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * .8,
            ),
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    connected ? 'Casting to TV' : 'Cast to TV',
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (connected) ...[
                    Text(
                      _castController.session!.device.name,
                      style: const TextStyle(color: NovaColors.muted),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        IconButton(
                          onPressed: () => _castController.seek(Duration.zero),
                          icon: const Icon(Icons.replay_10_rounded),
                        ),
                        IconButton(
                          onPressed: () async {
                            await _castController.play();
                            setSheetState(() {});
                          },
                          icon: const Icon(
                            Icons.play_arrow_rounded,
                            color: NovaColors.cyan,
                            size: 32,
                          ),
                        ),
                        IconButton(
                          onPressed: () async {
                            await _castController.pause();
                            setSheetState(() {});
                          },
                          icon: const Icon(
                            Icons.pause_rounded,
                            color: NovaColors.cyan,
                            size: 32,
                          ),
                        ),
                        IconButton(
                          onPressed: () =>
                              _castController.seek(player.state.position),
                          icon: const Icon(Icons.forward_10_rounded),
                        ),
                      ],
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.volume_up_outlined),
                      title: const Text('TV volume'),
                      trailing: SizedBox(
                        width: 170,
                        child: Slider(
                          value: .75,
                          onChanged: (value) =>
                              _castController.setVolume(value),
                        ),
                      ),
                    ),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          await _castController.disconnect();
                          if (mounted) setState(() => _castConnected = false);
                          if (sheetContext.mounted) Navigator.pop(sheetContext);
                        },
                        icon: const Icon(Icons.cast_connected_rounded),
                        label: const Text('Disconnect'),
                      ),
                    ),
                  ] else ...[
                    FutureBuilder<List<CastDevice>>(
                      future: devicesFuture,
                      builder: (context, snapshot) {
                        if (snapshot.connectionState ==
                            ConnectionState.waiting) {
                          return const Padding(
                            padding: EdgeInsets.symmetric(vertical: 28),
                            child: Center(
                              child: CircularProgressIndicator(
                                color: NovaColors.cyan,
                              ),
                            ),
                          );
                        }
                        final devices = snapshot.data ?? const <CastDevice>[];
                        if (devices.isEmpty) {
                          return Column(
                            children: [
                              const Padding(
                                padding: EdgeInsets.symmetric(vertical: 20),
                                child: Text(
                                  'No Chromecast or DLNA devices found on this Wi-Fi network.',
                                ),
                              ),
                              FilledButton.icon(
                                onPressed: () => setSheetState(
                                  () => devicesFuture = _castController
                                      .discover(),
                                ),
                                icon: const Icon(Icons.refresh_rounded),
                                label: const Text('Scan again'),
                              ),
                            ],
                          );
                        }
                        return Column(
                          children: devices
                              .map(
                                (device) => ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(
                                    device.protocol == CastProtocol.chromecast
                                        ? Icons.cast
                                        : Icons.tv_rounded,
                                    color: NovaColors.cyan,
                                  ),
                                  title: Text(device.name),
                                  subtitle: Text(
                                    device.protocol == CastProtocol.chromecast
                                        ? 'Chromecast'
                                        : 'DLNA / Smart TV',
                                  ),
                                  onTap: () async {
                                    setSheetState(() => _castBusy = true);
                                    try {
                                      await _castController.connectAndLoad(
                                        device,
                                        _currentFile,
                                      );
                                      await player.pause();
                                      if (mounted) {
                                        setState(() => _castConnected = true);
                                        _showHud(
                                          'Casting to ${device.name}',
                                          Icons.cast_connected_rounded,
                                        );
                                      }
                                      if (sheetContext.mounted) {
                                        Navigator.pop(sheetContext);
                                      }
                                    } catch (_) {
                                      if (mounted) {
                                        _showHud(
                                          'Unable to connect to TV',
                                          Icons.cast_outlined,
                                        );
                                      }
                                    } finally {
                                      if (sheetContext.mounted) {
                                        setSheetState(() => _castBusy = false);
                                      }
                                    }
                                  },
                                ),
                              )
                              .toList(),
                        );
                      },
                    ),
                    if (_castBusy)
                      const LinearProgressIndicator(color: NovaColors.cyan),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _handlePipCall(MethodCall call) async {
    if (call.method == 'audioFocusChanged') {
      final focusChange = call.arguments is int
          ? call.arguments as int
          : null;
      if (focusChange == -2 && player.state.playing) {
        _resumeAfterAudioFocus = true;
        await player.pause();
      } else if (focusChange == -1) {
        _resumeAfterAudioFocus = false;
        if (player.state.playing) await player.pause();
        await _abandonAndroidAudioFocus();
      } else if (focusChange == 1 && mounted && !_playerDisposed) {
        if (_resumeAfterAudioFocus) {
          _resumeAfterAudioFocus = false;
          await _restoreAndroidAudioOutput();
          await player.play();
        } else if (player.state.playing) {
          await _restoreAndroidAudioOutput();
        }
      }
      // Android automatically ducks this media focus request when appropriate.
      return;
    }
    if (call.method != 'pipAction' || call.arguments != 'play_pause') {
      return;
    }
    await player.playOrPause();
    await _updatePipState(player.state.playing);
  }

  Future<void> _updatePipState(bool playing) async {
    final width = player.state.width;
    final height = player.state.height;
    try {
      await _pipChannel.invokeMethod('setPipState', {
        'enabled': true,
        'playing': playing,
        if (width != null && height != null && width > 0 && height > 0)
          'width': width,
        if (width != null && height != null && width > 0 && height > 0)
          'height': height,
      });
    } on PlatformException {
      // PiP is optional; playback must remain unaffected if unavailable.
    }
  }

  Future<void> _enterPip() async {
    try {
      await _updatePipState(player.state.playing);
      await _pipChannel.invokeMethod('enterPip', {
        'width': player.state.width ?? 16,
        'height': player.state.height ?? 9,
      });
    } on PlatformException {
      if (mounted) {
        _showHud('PiP unavailable', Icons.picture_in_picture_alt_outlined);
      }
    }
  }

  void _showOptions() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: NovaColors.surface,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) {
        var dubbingEnabled = aiDubbingEnabled;
        var dialogueEnabled = dialogueEnhancer;
        return StatefulBuilder(
          builder: (context, setSheetState) => _PlayerOptions(
            player: player,
            aiDubbingEnabled: dubbingEnabled,
            dialogueEnhancerEnabled: dialogueEnabled,
            sleepTimerLabel: _sleepUntilVideoEnd
                ? 'End of current video'
                : _sleepRemaining == null
                ? 'Off'
                : '${_formatSleepRemaining(_sleepRemaining!)} remaining',
            onSleepTimer: () => _showSleepTimerSheet(
              context,
              onChanged: () => setSheetState(() {}),
            ),
            onSubtitle: _showEmbeddedSubtitleTracks,
            onDialogueEnhancerChanged: (value) async {
              if (value != dialogueEnhancer) {
                if (value) {
                  await _hallprintFixController.suspendAudioForDialogueBoost();
                }
                await _toggleDialogueEnhancer();
              }
              setSheetState(() => dialogueEnabled = dialogueEnhancer);
            },
            onAiDubbingChanged: (value) => _handleAiDubbingToggle(
              dialogContext: context,
              value: value,
              updateSheet: (next) => setSheetState(() => dubbingEnabled = next),
            ),
            onHallprintFix: () {
              Navigator.of(context).pop();
              Future<void>.delayed(const Duration(milliseconds: 180), () {
                if (mounted) _showHallprintFixSheet();
              });
            },
            onVideoEqualizer: () {
              Navigator.of(context).pop();
              Future<void>.delayed(const Duration(milliseconds: 180), () {
                if (mounted) _showVideoEqualizer();
              });
            },
            onEpisodes: () {
              Navigator.of(context).pop();
              Future<void>.delayed(const Duration(milliseconds: 180), () {
                if (mounted) _showEpisodeDrawer();
              });
            },
          ),
        );
      },
    );
  }

  void _showVideoEqualizer() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: NovaColors.surface,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _VideoEqualizerSheet(player: player),
    );
  }

  void _showHallprintFixSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.black.withValues(alpha: .75),
      barrierColor: Colors.transparent,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => HallprintFixSheet(controller: _hallprintFixController),
    );
  }

  void _showHallprintFixError(String message) {
    _showPlayerSnackBar(message, duration: const Duration(seconds: 3));
  }

  void _showEmbeddedSubtitleTracks() {
    final tracks = player.state.tracks.subtitle
        .where((track) => track.id != 'no' && track.id != 'auto')
        .toList(growable: false);
    final allAudioTracks = player.state.tracks.audio;
    final autoAudioTracks = allAudioTracks.where((track) => track.id == 'auto');
    final audioTracks = allAudioTracks
        .where((track) => track.id != 'no' && track.id != 'auto')
        .toList(growable: false);
    final selectedAudioTrackId = player.state.track.audio.id;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: NovaColors.surface,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) {
        final landscape =
            MediaQuery.orientationOf(sheetContext) == Orientation.landscape;
        final trackTiles = <Widget>[
          const Padding(
            padding: EdgeInsets.fromLTRB(8, 8, 8, 3),
            child: Text(
              'Audio Tracks',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
          if (autoAudioTracks.isNotEmpty)
            ListTile(
              dense: landscape,
              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              selected: selectedAudioTrackId == autoAudioTracks.first.id,
              selectedTileColor: NovaColors.cyan.withValues(alpha: .14),
              leading: const Icon(
                Icons.auto_awesome_rounded,
                color: NovaColors.cyan,
              ),
              title: const Text('Auto'),
              trailing: selectedAudioTrackId == autoAudioTracks.first.id
                  ? const Icon(Icons.check_rounded, color: NovaColors.cyan)
                  : null,
              onTap: () async {
                await player.setAudioTrack(autoAudioTracks.first);
                await _restoreStereoAudioOutput(player);
                if (!sheetContext.mounted) return;
                Navigator.pop(sheetContext);
                _showHud('Audio track: Auto', Icons.audiotrack_rounded);
              },
            ),
          ...audioTracks.asMap().entries.map(
            (entry) => ListTile(
              dense: landscape,
              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              selected: selectedAudioTrackId == entry.value.id,
              selectedTileColor: NovaColors.cyan.withValues(alpha: .14),
              leading: const Icon(
                Icons.audiotrack_rounded,
                color: NovaColors.cyan,
              ),
              title: Text(
                'Track ${entry.key + 1} • ${trackLanguageLabel(title: entry.value.title, language: entry.value.language)}',
              ),
              subtitle: Text(
                entry.value.codec == null
                    ? 'Embedded audio'
                    : 'Embedded audio · ${entry.value.codec}',
              ),
              trailing: selectedAudioTrackId == entry.value.id
                  ? const Icon(Icons.check_rounded, color: NovaColors.cyan)
                  : null,
              onTap: () async {
                await player.setAudioTrack(entry.value);
                await _restoreStereoAudioOutput(player);
                if (!sheetContext.mounted) return;
                Navigator.pop(sheetContext);
                _showHud(
                  '${trackLanguageLabel(title: entry.value.title, language: entry.value.language)} selected',
                  Icons.audiotrack_rounded,
                );
              },
            ),
          ),
          if (autoAudioTracks.isEmpty && audioTracks.isEmpty)
            const ListTile(dense: true, title: Text('No audio tracks found.')),
          const Padding(
            padding: EdgeInsets.fromLTRB(8, 4, 8, 3),
            child: Text(
              'Subtitles',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
          ListTile(
            dense: landscape,
            contentPadding: const EdgeInsets.symmetric(horizontal: 8),
            selected: player.state.track.subtitle.id == 'no',
            selectedTileColor: NovaColors.cyan.withValues(alpha: .14),
            leading: const Icon(
              Icons.subtitles_off_rounded,
              color: NovaColors.cyan,
            ),
            title: const Text('None / Turn Off Subtitles'),
            subtitle: const Text('Hide embedded subtitle output'),
            trailing: player.state.track.subtitle.id == 'no'
                ? const Icon(Icons.check_rounded, color: NovaColors.cyan)
                : null,
            onTap: () async {
              _selectedNativeSubtitleTrack = SubtitleTrack.no();
              _selectedSubtitleIsPgs = false;
              _selectedSubtitleLooksSignsOnly = false;
              _selectedSubtitleStreamIndex = null;
              _pgsCues = const [];
              _activePgsCue = null;
              _activeOriginalPgsCaption = null;
              _lastNormalPgsOcrCueStartMs = null;
              _embeddedTextCues = const [];
              _activeEmbeddedTextCue = null;
              _liveEmbeddedSubtitleText = null;
              _automaticSubtitleFallbackAttempted = true;
              _embeddedSubtitleText = null;
              _lastSubtitleCueText = null;
              _activeCaption = null;
              _prefetchedAiCaptions.clear();
              _aiCaptionPrefetchInFlight.clear();
              if (aiSubtitlesEnabled) {
                await _setAiSubtitlesEnabled(false);
              } else {
                await player.setSubtitleTrack(SubtitleTrack.no());
                await _configureNativeSubtitleOutput(visible: false);
              }
              if (!sheetContext.mounted) return;
              Navigator.pop(sheetContext);
              _showHud('Subtitles off', Icons.subtitles_off_rounded);
            },
          ),
        ];
        trackTiles.addAll(
          tracks.asMap().entries.map(
            (entry) => ListTile(
              dense: landscape,
              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              selected: entry.value.id == player.state.track.subtitle.id,
              selectedTileColor: NovaColors.cyan.withValues(alpha: .14),
              leading: const Icon(
                Icons.subtitles_rounded,
                color: NovaColors.violet,
              ),
              title: Text(_subtitleTrackLabel(entry.value, index: entry.key)),
              subtitle: Text(_subtitleTrackDescription(entry.value)),
              trailing: entry.value.id == player.state.track.subtitle.id
                  ? const Icon(Icons.check_rounded, color: NovaColors.cyan)
                  : null,
              onTap: () async {
                final selectedTrackId = entry.value.id;
                await _selectEmbeddedSubtitleTrack(
                  selectedTrackId,
                  announce: false,
                );
                if (!sheetContext.mounted) return;
                Navigator.pop(sheetContext);
                _showHud(
                  '${_subtitleTrackLabel(entry.value, index: entry.key)} selected',
                  Icons.subtitles_rounded,
                );
              },
            ),
          ),
        );
        if (tracks.isEmpty) {
          trackTiles.add(
            const ListTile(
              dense: true,
              title: Text('No embedded subtitle tracks found.'),
            ),
          );
        }
        trackTiles.add(
          ListTile(
            dense: landscape,
            contentPadding: const EdgeInsets.symmetric(horizontal: 8),
            leading: const Icon(Icons.file_open_rounded),
            title: const Text('Load external subtitle file'),
            onTap: () async {
              Navigator.pop(sheetContext);
              await _pickSubtitle();
            },
          ),
        );
        trackTiles.add(
          ListTile(
            dense: landscape,
            contentPadding: const EdgeInsets.symmetric(horizontal: 8),
            leading: const Icon(
              Icons.auto_awesome_rounded,
              color: NovaColors.cyan,
            ),
            title: const Text('AI Live Subtitles / Voice Dubbing'),
            subtitle: const Text(
              'Optional AI tools below the free embedded tracks',
            ),
            onTap: () {
              Navigator.pop(sheetContext);
              _showAiSubtitleSettings();
            },
          ),
        );
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * .85,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Audio & subtitles',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Choose an audio language and subtitle track. Active tracks are marked with a check.',
                  style: TextStyle(color: NovaColors.muted),
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: landscape
                      ? GridView.builder(
                          physics: const AlwaysScrollableScrollPhysics(),
                          gridDelegate:
                              const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 2,
                                mainAxisExtent: 68,
                                crossAxisSpacing: 8,
                                mainAxisSpacing: 4,
                              ),
                          itemCount: trackTiles.length,
                          itemBuilder: (_, index) => trackTiles[index],
                        )
                      : ListView.builder(
                          physics: const AlwaysScrollableScrollPhysics(),
                          itemCount: trackTiles.length,
                          itemBuilder: (_, index) => trackTiles[index],
                        ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  String _subtitleTrackLabel(SubtitleTrack track, {int? index}) {
    final mappedLanguage = languageName(track.language);
    final title = track.title?.trim();
    final language = mappedLanguage == 'Unknown language'
        ? (title == null || title.isEmpty ? 'Unknown' : title)
        : trackLanguageLabel(title: track.title, language: track.language);
    final position = index == null ? 'Track' : 'Track ${index + 1}';
    final role = _subtitleTrackRole(track);
    return '$position • $language${role == null ? '' : ' ($role)'}';
  }

  String? _subtitleTrackRole(SubtitleTrack track) {
    final metadata = _subtitleMetadata(track);
    if (RegExp(
      r'signs?\s*(?:&|and|/|\+)\s*songs?|songs?\s*(?:&|and|/|\+)\s*signs?|signs? only|songs? only',
    ).hasMatch(metadata)) {
      return 'Signs & Songs';
    }
    if (_isFullDialogueSubtitle(track)) return 'Full Dialogue';

    final tracks = player.state.tracks.subtitle
        .where((item) => item.id != 'no' && item.id != 'auto')
        .toList(growable: false);
    final english = tracks.where(_isEnglishSubtitleTrack).toList();
    if (english.length < 2) return null;
    final englishIndex = english.indexWhere((item) => item.id == track.id);
    if (englishIndex == 0) return 'Signs & Songs';
    if (englishIndex == 1) return 'Full Dialogue';
    return null;
  }

  String _subtitleTrackDescription(SubtitleTrack track) {
    if (_isPgsSubtitle(track)) return 'Embedded Blu-ray Subtitle (PGS)';
    final codec = track.codec?.trim();
    if (codec == null || codec.isEmpty) return 'Embedded Subtitle';
    return 'Embedded Subtitle (${codec.toUpperCase()})';
  }

  Future<void> _pickSubtitle() async {
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(
          label: 'Subtitles',
          extensions: ['srt', 'vtt', 'ass', 'ssa'],
        ),
      ],
    );
    if (file?.path == null) return;
    final externalTrack = SubtitleTrack.uri(
      file!.path,
      title: file.name,
      language: 'und',
    );
    _selectedNativeSubtitleTrack = externalTrack;
    _selectedSubtitleIsPgs = false;
    _selectedSubtitleLooksSignsOnly = false;
    _selectedSubtitleStreamIndex = null;
    _pgsCues = const [];
    _activePgsCue = null;
    _activeOriginalPgsCaption = null;
    _lastNormalPgsOcrCueStartMs = null;
    _embeddedTextCues = const [];
    _activeEmbeddedTextCue = null;
    _liveEmbeddedSubtitleText = null;
    _automaticSubtitleFallbackAttempted = true;
    await player.setSubtitleTrack(externalTrack);
    await _configureNativeSubtitleOutput(visible: !aiSubtitlesEnabled);
    if (mounted) {
      _showHud('External subtitles selected', Icons.subtitles_rounded);
    }
  }
}

class _ControlsOverlay extends StatelessWidget {
  const _ControlsOverlay({
    required this.file,
    required this.player,
    required this.onBack,
    required this.onPrevious,
    required this.onStop,
    required this.onNext,
    required this.onEpisodes,
    required this.onLock,
    required this.onMore,
    required this.onPip,
    required this.onCast,
    required this.onSnapshot,
    required this.onGif,
    required this.onAudioTracks,
    required this.onSeek,
    required this.onScrubPreviewChanged,
    required this.aiSubtitlesEnabled,
    required this.onAiSubtitles,
    required this.onOrientation,
    required this.onAspectRatio,
    required this.orientationLocked,
    required this.landscapeLocked,
    required this.aspectMode,
    required this.onInteract,
    required this.batteryPercent,
    required this.systemTime,
    required this.showDeviceStatus,
  });
  final VideoFile file;
  final Player player;
  final VoidCallback onBack;
  final VoidCallback onPrevious;
  final VoidCallback onStop;
  final VoidCallback onNext;
  final VoidCallback onEpisodes;
  final VoidCallback onLock;
  final VoidCallback onMore;
  final VoidCallback onPip;
  final VoidCallback onCast;
  final VoidCallback onSnapshot;
  final VoidCallback onGif;
  final VoidCallback onAudioTracks;
  final ValueChanged<Duration> onSeek;
  final ValueChanged<Duration?> onScrubPreviewChanged;
  final bool aiSubtitlesEnabled;
  final VoidCallback onAiSubtitles;
  final VoidCallback onOrientation;
  final VoidCallback onAspectRatio;
  final bool orientationLocked;
  final bool landscapeLocked;
  final String aspectMode;
  final VoidCallback onInteract;
  final int batteryPercent;
  final String systemTime;
  final bool showDeviceStatus;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        const IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.black87, Colors.transparent, Colors.black87],
                stops: [0, .42, 1],
              ),
            ),
          ),
        ),
        SafeArea(
          child: Column(
            children: [
              SafeArea(
                left: true,
                right: true,
                top: false,
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    children: [
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        onPressed: onBack,
                        icon: const Icon(
                          Icons.keyboard_arrow_down_rounded,
                          color: Colors.white,
                          size: 30,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          file.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        onPressed: onPip,
                        icon: const Icon(Icons.picture_in_picture_alt_outlined),
                      ),
                      const SizedBox(width: 8),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: 'Cast to TV',
                        onPressed: onCast,
                        icon: const Icon(Icons.cast_rounded),
                      ),
                      const SizedBox(width: 8),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        onPressed: onMore,
                        icon: const Icon(Icons.more_vert_rounded),
                      ),
                      if (showDeviceStatus) ...[
                        const SizedBox(width: 8),
                        _DeviceStatusPill(
                          batteryPercent: batteryPercent,
                          systemTime: systemTime,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const Spacer(),
              StreamBuilder<bool>(
                stream: player.stream.playing,
                initialData: player.state.playing,
                builder: (context, snapshot) {
                  final playing = snapshot.data == true;
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Previous video',
                        onPressed: () {
                          onPrevious();
                          onInteract();
                        },
                        iconSize: 38,
                        icon: const Icon(
                          Icons.skip_previous_rounded,
                          color: Colors.white,
                        ),
                      ),
                      IconButton(
                        tooltip: 'Stop and close player',
                        onPressed: () {
                          onStop();
                          onInteract();
                        },
                        iconSize: 38,
                        icon: const Icon(
                          Icons.stop_rounded,
                          color: Colors.white,
                        ),
                      ),
                      IconButton(
                        tooltip: playing ? 'Pause' : 'Play',
                        onPressed: () {
                          player.playOrPause();
                          onInteract();
                        },
                        iconSize: 64,
                        icon: Icon(
                          playing
                              ? Icons.pause_circle_filled_rounded
                              : Icons.play_circle_fill_rounded,
                          color: Colors.white,
                        ),
                      ),
                      IconButton(
                        tooltip: 'Next video',
                        onPressed: () {
                          onNext();
                          onInteract();
                        },
                        iconSize: 38,
                        icon: const Icon(
                          Icons.skip_next_rounded,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(width: 4),
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          foregroundColor: Colors.white,
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          backgroundColor: Colors.white.withValues(alpha: .08),
                        ),
                        onPressed: () {
                          onEpisodes();
                          onInteract();
                        },
                        icon: const Icon(Icons.playlist_play_rounded, size: 20),
                        label: const Text('Episodes'),
                      ),
                    ],
                  );
                },
              ),
              const Spacer(),
              StreamBuilder<Duration>(
                stream: player.stream.position,
                initialData: player.state.position,
                builder: (context, positionSnapshot) => StreamBuilder<Duration>(
                  stream: player.stream.duration,
                  initialData: player.state.duration,
                  builder: (context, durationSnapshot) {
                    final position = positionSnapshot.data ?? Duration.zero;
                    final duration = durationSnapshot.data ?? Duration.zero;
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(17, 0, 17, 8),
                      child: PrecisionScrubber(
                        sourcePath: file.path,
                        position: position,
                        duration: duration,
                        onSeek: onSeek,
                        onPreviewChanged: onScrubPreviewChanged,
                        onInteraction: onInteract,
                      ),
                    );
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 13),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: 'Audio Track / Dub',
                      onPressed: onAudioTracks,
                      icon: const Icon(Icons.audiotrack_rounded),
                    ),
                    IconButton(
                      tooltip: 'Choose embedded subtitles or AI subtitles',
                      onPressed: onAiSubtitles,
                      icon: Icon(
                        aiSubtitlesEnabled
                            ? Icons.closed_caption_rounded
                            : Icons.closed_caption_disabled_rounded,
                        color: aiSubtitlesEnabled
                            ? NovaColors.cyan
                            : Colors.white,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Save high-resolution snapshot',
                      onPressed: onSnapshot,
                      icon: const Icon(Icons.photo_camera_outlined),
                    ),
                    IconButton(
                      tooltip: 'Export 5-second GIF',
                      onPressed: onGif,
                      icon: const Icon(Icons.gif_box_outlined),
                    ),
                    IconButton(
                      tooltip: 'Cycle aspect ratio',
                      onPressed: onAspectRatio,
                      icon: const Icon(Icons.aspect_ratio_rounded),
                    ),
                    const Spacer(),
                    Text(
                      'Audio / CC',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: .7),
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              Row(
                children: [
                  IconButton(
                    tooltip: orientationLocked
                        ? (landscapeLocked
                              ? 'Switch to portrait'
                              : 'Switch to landscape')
                        : 'Lock orientation',
                    onPressed: onOrientation,
                    icon: Icon(
                      landscapeLocked
                          ? Icons.screen_lock_landscape_rounded
                          : Icons.screen_lock_portrait_rounded,
                      color: orientationLocked ? NovaColors.cyan : Colors.white,
                    ),
                  ),
                  Text(
                    aspectMode,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: .72),
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(width: 6),
                  IconButton(
                    onPressed: onLock,
                    icon: const Icon(Icons.lock_outline_rounded),
                  ),
                  const Spacer(),
                  Text(
                    'Swipe for controls',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: .7),
                      fontSize: 11,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    onPressed: onMore,
                    icon: const Icon(Icons.settings_outlined),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _QueueNavigationIndicator extends StatelessWidget {
  const _QueueNavigationIndicator({
    super.key,
    required this.label,
    required this.direction,
  });

  final String label;
  final int direction;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.86, end: 1),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutBack,
      builder: (context, scale, child) => Transform.scale(
        scale: scale,
        alignment: direction > 0 ? Alignment.centerRight : Alignment.centerLeft,
        child: child,
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: .82),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: NovaColors.cyan.withValues(alpha: .6)),
          boxShadow: const [
            BoxShadow(color: Colors.black54, blurRadius: 12, spreadRadius: 2),
          ],
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                direction > 0
                    ? Icons.skip_next_rounded
                    : Icons.skip_previous_rounded,
                color: NovaColors.cyan,
                size: 20,
              ),
              const SizedBox(width: 7),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 260),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                    fontSize: 12,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AiCaptionPill extends StatelessWidget {
  const _AiCaptionPill({
    super.key,
    required this.text,
    required this.fontScale,
  });

  final String text;
  final double fontScale;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: .45),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Text(
              normalizeSubtitleText(text),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white,
                fontSize: 18 * fontScale,
                height: 1.18,
                fontWeight: FontWeight.w600,
                shadows: const [
                  Shadow(offset: Offset(-1.4, 0), color: Colors.black),
                  Shadow(offset: Offset(1.4, 0), color: Colors.black),
                  Shadow(offset: Offset(0, -1.4), color: Colors.black),
                  Shadow(offset: Offset(0, 1.4), color: Colors.black),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DeviceStatusPill extends StatelessWidget {
  const _DeviceStatusPill({
    required this.batteryPercent,
    required this.systemTime,
  });
  final int batteryPercent;
  final String systemTime;

  @override
  Widget build(BuildContext context) {
    final batteryIcon = batteryPercent <= 20
        ? Icons.battery_alert_rounded
        : batteryPercent >= 80
        ? Icons.battery_full_rounded
        : Icons.battery_5_bar_rounded;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: .62),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white24),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(batteryIcon, color: NovaColors.cyan, size: 15),
            const SizedBox(width: 4),
            Text(
              '$batteryPercent%',
              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
            ),
            const SizedBox(width: 9),
            Text(
              systemTime,
              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
            ),
          ],
        ),
      ),
    );
  }
}

class _Hud extends StatelessWidget {
  const _Hud({required this.icon, required this.label});
  final IconData icon;
  final String label;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 17),
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: .76),
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: Colors.white24),
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, color: NovaColors.cyan, size: 28),
        const SizedBox(height: 7),
        Text(label, style: const TextStyle(fontWeight: FontWeight.w800)),
      ],
    ),
  );
}

class _SeekIndicator extends StatelessWidget {
  const _SeekIndicator({
    super.key,
    required this.direction,
    required this.seconds,
  });

  final int direction;
  final int seconds;

  @override
  Widget build(BuildContext context) {
    final forward = direction > 0;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: .72, end: 1),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutBack,
      builder: (context, scale, child) =>
          Transform.scale(scale: scale, child: child),
      child: Container(
        width: 118,
        height: 118,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.black.withValues(alpha: .74),
          border: Border.all(
            color: NovaColors.cyan.withValues(alpha: .72),
            width: 2,
          ),
          boxShadow: const [
            BoxShadow(color: Colors.black54, blurRadius: 14, spreadRadius: 2),
          ],
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              forward ? Icons.fast_forward_rounded : Icons.fast_rewind_rounded,
              color: NovaColors.cyan,
              size: 31,
            ),
            const SizedBox(height: 3),
            Text(
              '${forward ? '+' : '−'}${seconds}s',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.w900,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SeekPreview extends StatelessWidget {
  const _SeekPreview({required this.position});
  final Duration position;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 17, vertical: 11),
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: .8),
      borderRadius: BorderRadius.circular(16),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.swap_horiz_rounded, color: NovaColors.cyan),
        const SizedBox(width: 8),
        Text(
          formatDuration(position),
          style: const TextStyle(fontWeight: FontWeight.w800),
        ),
      ],
    ),
  );
}

class _VideoEqualizerSheet extends StatefulWidget {
  const _VideoEqualizerSheet({required this.player});

  final Player player;

  @override
  State<_VideoEqualizerSheet> createState() => _VideoEqualizerSheetState();
}

class _VideoEqualizerSheetState extends State<_VideoEqualizerSheet> {
  final Map<String, double> _values = {
    'brightness': 0,
    'contrast': 0,
    'saturation': 0,
    'hue': 0,
  };

  Future<void> _setProperty(String property, double value) async {
    final native = widget.player.platform;
    if (native is! NativePlayer) return;
    try {
      await native.setProperty(property, value.round().toString());
    } catch (_) {
      // Leave playback untouched on backends without video color properties.
    }
  }

  Future<void> _reset() async {
    for (final property in _values.keys) {
      await _setProperty(property, 0);
    }
    if (mounted) setState(() => _values.updateAll((_, _) => 0));
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                'Video Equalizer',
                style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
              ),
            ),
            TextButton(onPressed: _reset, child: const Text('Reset')),
          ],
        ),
        for (final entry in _values.entries)
          Row(
            children: [
              SizedBox(
                width: 92,
                child: Text(
                  entry.key[0].toUpperCase() + entry.key.substring(1),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              Expanded(
                child: Slider(
                  value: entry.value,
                  min: -100,
                  max: 100,
                  divisions: 100,
                  label: entry.value.round().toString(),
                  onChanged: (value) {
                    setState(() => _values[entry.key] = value);
                    unawaited(_setProperty(entry.key, value));
                  },
                ),
              ),
            ],
          ),
      ],
    ),
  );
}

class _PlayerOptions extends StatelessWidget {
  const _PlayerOptions({
    required this.player,
    required this.onSubtitle,
    required this.aiDubbingEnabled,
    required this.dialogueEnhancerEnabled,
    required this.onDialogueEnhancerChanged,
    required this.onAiDubbingChanged,
    required this.sleepTimerLabel,
    required this.onSleepTimer,
    required this.onHallprintFix,
    required this.onVideoEqualizer,
    required this.onEpisodes,
  });
  final Player player;
  final VoidCallback onSubtitle;
  final bool aiDubbingEnabled;
  final bool dialogueEnhancerEnabled;
  final ValueChanged<bool> onDialogueEnhancerChanged;
  final ValueChanged<bool> onAiDubbingChanged;
  final String sleepTimerLabel;
  final VoidCallback onSleepTimer;
  final VoidCallback onHallprintFix;
  final VoidCallback onVideoEqualizer;
  final VoidCallback onEpisodes;
  @override
  Widget build(BuildContext context) {
    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final actions = <Widget>[
      ListTile(
        dense: landscape,
        contentPadding: EdgeInsets.zero,
        leading: const Icon(
          Icons.auto_fix_high_rounded,
          color: NovaColors.cyan,
        ),
        title: const Text('CAM / Hallprint Fix'),
        subtitle: const Text('Optional live audio and dark-scene controls'),
        onTap: onHallprintFix,
      ),
      ListTile(
        dense: landscape,
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.tune_rounded, color: NovaColors.cyan),
        title: const Text('Video Equalizer'),
        subtitle: const Text('Adjust brightness, contrast, and color'),
        onTap: onVideoEqualizer,
      ),
      ListTile(
        dense: landscape,
        contentPadding: EdgeInsets.zero,
        leading: const Icon(
          Icons.playlist_play_rounded,
          color: NovaColors.violet,
        ),
        title: const Text('Episodes / Playlist'),
        subtitle: const Text('Browse videos in the current queue'),
        onTap: onEpisodes,
      ),
      SwitchListTile.adaptive(
        dense: landscape,
        contentPadding: EdgeInsets.zero,
        value: dialogueEnhancerEnabled,
        title: const Text('Dialogue Boost'),
        subtitle: const Text('Enhance speech clarity'),
        secondary: const Icon(Icons.record_voice_over_rounded),
        onChanged: onDialogueEnhancerChanged,
      ),
      ListTile(
        dense: landscape,
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.audiotrack_rounded, color: NovaColors.cyan),
        title: const Text('Audio track'),
        subtitle: Text(
          '${player.state.tracks.audio.length} embedded tracks found',
        ),
        onTap: () => _showAudioTracks(context),
      ),
      ListTile(
        dense: landscape,
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.subtitles_outlined, color: NovaColors.violet),
        title: const Text('Subtitles'),
        subtitle: Text(
          '${player.state.tracks.subtitle.length} embedded tracks found',
        ),
        onTap: onSubtitle,
      ),
      SwitchListTile.adaptive(
        dense: landscape,
        contentPadding: EdgeInsets.zero,
        value: aiDubbingEnabled,
        title: const Text('AI Voice Dubbing (Beta)'),
        subtitle: const Text('Offline TTS with subtitle-timed ducking'),
        secondary: Icon(
          aiDubbingEnabled
              ? Icons.record_voice_over_rounded
              : Icons.voice_over_off_rounded,
          color: aiDubbingEnabled ? NovaColors.violet : Colors.white54,
        ),
        onChanged: onAiDubbingChanged,
      ),
      ListTile(
        dense: landscape,
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.bedtime_outlined, color: NovaColors.cyan),
        title: const Text('Sleep timer'),
        subtitle: Text(sleepTimerLabel),
        onTap: onSleepTimer,
      ),
      ListTile(
        dense: landscape,
        contentPadding: EdgeInsets.zero,
        leading: const Icon(
          Icons.aspect_ratio_rounded,
          color: NovaColors.green,
        ),
        title: const Text('Aspect ratio'),
        subtitle: const Text('Fit  •  Fill  •  Stretch'),
        onTap: () => Navigator.pop(context),
      ),
    ];
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .85,
      ),
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Playback controls',
              style: Theme.of(
                context,
              ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 14),
            const Text(
              'Speed',
              style: TextStyle(
                color: NovaColors.muted,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 7),
            Wrap(
              spacing: 7,
              runSpacing: 2,
              children: [.25, .5, .75, 1.0, 1.25, 1.5, 2.0, 3.0]
                  .map(
                    (speed) => ActionChip(
                      label: Text('${speed}x'),
                      onPressed: () {
                        player.setRate(speed);
                        Navigator.pop(context);
                      },
                    ),
                  )
                  .toList(),
            ),
            const SizedBox(height: 10),
            if (landscape)
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  mainAxisExtent: 64,
                  crossAxisSpacing: 8,
                  mainAxisSpacing: 4,
                ),
                itemCount: actions.length,
                itemBuilder: (_, index) => actions[index],
              )
            else
              ...actions,
          ],
        ),
      ),
    );
  }

  void _showAudioTracks(BuildContext context) {
    final allTracks = player.state.tracks.audio;
    final selectedTrackId = player.state.track.audio.id;
    final autoTracks = allTracks.where((track) => track.id == 'auto');
    final tracks = allTracks
        .where((track) => track.id != 'no' && track.id != 'auto')
        .toList(growable: false);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: NovaColors.surface,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .85,
        ),
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(20),
          children: [
            const Text(
              'Audio tracks',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 12),
            if (autoTracks.isNotEmpty)
              ListTile(
                selected: selectedTrackId == autoTracks.first.id,
                selectedTileColor: NovaColors.cyan.withValues(alpha: .14),
                title: const Text('Auto'),
                leading: const Icon(Icons.auto_awesome),
                trailing: selectedTrackId == autoTracks.first.id
                    ? const Icon(Icons.check_rounded, color: NovaColors.cyan)
                    : null,
                onTap: () async {
                  await player.setAudioTrack(autoTracks.first);
                  await _restoreStereoAudioOutput(player);
                  if (context.mounted) Navigator.pop(context);
                },
              ),
            ...tracks.asMap().entries.map(
              (entry) => ListTile(
                selected: selectedTrackId == entry.value.id,
                selectedTileColor: NovaColors.cyan.withValues(alpha: .14),
                title: Text(
                  trackLanguageLabel(
                    title: entry.value.title,
                    language: entry.value.language,
                  ),
                ),
                subtitle: Text(
                  entry.value.codec == null
                      ? 'Embedded audio track ${entry.key + 1}'
                      : 'Embedded · ${entry.value.codec}',
                ),
                leading: const Icon(Icons.audiotrack),
                trailing: selectedTrackId == entry.value.id
                    ? const Icon(Icons.check_rounded, color: NovaColors.cyan)
                    : null,
                onTap: () async {
                  await player.setAudioTrack(entry.value);
                  await _restoreStereoAudioOutput(player);
                  if (context.mounted) Navigator.pop(context);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
