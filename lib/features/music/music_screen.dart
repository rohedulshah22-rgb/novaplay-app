import 'package:flutter/material.dart';
import 'package:audio_service/audio_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart';
import 'package:on_audio_query/on_audio_query.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/nova_widgets.dart';
import '../ads/admob_banner.dart';
import 'audio_cutter_screen.dart';
import 'audio_cutter_service.dart';
import '../media/data/media_preferences.dart';
import '../media/data/media_repository.dart';
import '../media/presentation/media_providers.dart';
import 'music_audio_service.dart';
import 'music_audio_tools_screen.dart';

String _audioContentUri(SongModel song) =>
    'content://media/external/audio/media/${song.id}';

class MusicScreen extends ConsumerStatefulWidget {
  const MusicScreen({super.key});

  @override
  ConsumerState<MusicScreen> createState() => _MusicScreenState();
}

class _MusicScreenState extends ConsumerState<MusicScreen>
    with SingleTickerProviderStateMixin {
  final _search = TextEditingController();
  late final TabController _tabs;
  List<SongModel> songs = const [];
  final Set<int> selectedSongIds = <int>{};
  bool loading = true;
  bool hideCallRecordings = true;
  int _lastMusicRefreshToken = 0;
  String? error;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 4, vsync: this);
    _refresh();
  }

  @override
  void dispose() {
    _search.dispose();
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final allowed = await musicQuery.checkAndRequest();
      if (!allowed) {
        setState(() {
          loading = false;
          error = 'Allow audio access to build your Music library.';
        });
        return;
      }
      final result = await musicQuery.querySongs();
      final excluded = await mediaPreferences.excludedFolders();
      final hideShort = await mediaPreferences.hideShortClips();
      final hideCalls = await mediaPreferences.hideCallRecordings();
      final filtered = result.where((song) {
        final hiddenFolder = isExcludedFolder(song.data, excluded);
        final short = hideShort && (song.duration ?? 0) < 30000;
        final folder = musicFolder(song).toLowerCase();
        final callRecording = folder.contains('call recording') ||
            folder.contains('recording');
        final hiddenCall = hideCalls &&
            (callRecording || (song.duration ?? 0) < 15000);
        return !hiddenFolder && !short && !hiddenCall;
      }).toList(growable: false);
      if (!mounted) return;
      setState(() {
        songs = filtered;
        hideCallRecordings = hideCalls;
        loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        loading = false;
        error = 'Could not scan local audio files.';
      });
    }
  }

  List<SongModel> get visibleSongs {
    final query = _search.text.trim().toLowerCase();
    return songs
        .where((song) {
          if (query.isEmpty) return true;
          return musicTitle(song).toLowerCase().contains(query) ||
              musicArtist(song).toLowerCase().contains(query) ||
              musicAlbum(song).toLowerCase().contains(query) ||
              musicFolder(song).toLowerCase().contains(query);
        })
        .toList(growable: false);
  }

  Future<void> _play(SongModel song) async {
    final list = visibleSongs;
    final index = list.indexWhere((item) => item.id == song.id);
    await currentAudioHandler.loadSongs(
      list,
      initialIndex: index < 0 ? 0 : index,
    );
    await currentAudioHandler.play();
  }

  Future<void> _openSongActions(SongModel song) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
          children: [
            Text(
              musicTitle(song),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 10),
            ListTile(
              leading: const Icon(Icons.favorite_border_rounded, color: Colors.pinkAccent),
              title: const Text('Add to Favorites'),
              onTap: () async {
                Navigator.pop(sheetContext);
                final favorite = await mediaPreferences.toggleFavorite(song.data);
                if (mounted) {
                  _message(favorite ? 'Added to Favorites' : 'Removed from Favorites');
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.playlist_add_rounded),
              title: const Text('Add to Playlist'),
              onTap: () async {
                Navigator.pop(sheetContext);
                await _addSongToPlaylist(song.data);
              },
            ),
            ListTile(
              leading: const Icon(
                Icons.content_cut_rounded,
                color: NovaColors.cyan,
              ),
              title: const Text('Cut / Trim Audio'),
              onTap: () async {
                Navigator.pop(sheetContext);
                final saved = await Navigator.of(context).push<bool>(
                  MaterialPageRoute(
                    builder: (_) => AudioCutterScreen(song: song),
                  ),
                );
                if (saved == true && mounted) await _refresh();
              },
            ),
            ListTile(
              leading: const Icon(Icons.phone_android_rounded),
              title: const Text('Set as Phone Ringtone'),
              onTap: () async {
                Navigator.pop(sheetContext);
                await _setOriginalTone(song, 'ringtone');
              },
            ),
            ListTile(
              leading: const Icon(Icons.notifications_active_outlined),
              title: const Text('Set as Notification Sound'),
              onTap: () async {
                Navigator.pop(sheetContext);
                await _setOriginalTone(song, 'notification');
              },
            ),
            ListTile(
              leading: const Icon(Icons.alarm_rounded),
              title: const Text('Set as Alarm Tone'),
              onTap: () async {
                Navigator.pop(sheetContext);
                await _setOriginalTone(song, 'alarm');
              },
            ),
            ListTile(
              leading: const Icon(
                Icons.delete_outline_rounded,
                color: Colors.redAccent,
              ),
              title: const Text('Delete File'),
              subtitle: const Text(
                'Permanently remove this file from the device',
              ),
              onTap: () async {
                Navigator.pop(sheetContext);
                final confirmed = await _confirmDeleteSong(song);
                if (!confirmed || !mounted) return;
                try {
                  await const MediaRepository().deleteFile(
                    path: song.data,
                    contentUri: _audioContentUri(song),
                    requestConsent: true,
                  );
                  if (mounted) {
                    setState(() {
                      songs = songs
                          .where((item) => item.id != song.id)
                          .toList(growable: false);
                    });
                  }
                  await _refresh();
                  if (mounted) _message('Audio file deleted');
                } catch (error) {
                  if (mounted) _message('Could not delete file: $error');
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.share_rounded),
              title: const Text('Share Audio File'),
              onTap: () async {
                Navigator.pop(sheetContext);
                try {
                  await audioCutterService.share(
                    AudioCutResult(
                      path: song.data,
                      duration: Duration(milliseconds: song.duration ?? 0),
                    ),
                    title: musicTitle(song),
                  );
                } catch (error) {
                  if (mounted) _message('Could not share audio: $error');
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.info_outline_rounded),
              title: const Text('Song Details'),
              onTap: () {
                Navigator.pop(sheetContext);
                _showSongDetails(song);
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _addSongToPlaylist(String id) async {
    final playlists = await mediaPreferences.playlists();
    if (!mounted) return;
    if (playlists.isEmpty) {
      _message('Create a playlist from the Playlists tab first');
      return;
    }
    final selected = await showDialog<String>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('Add to playlist'),
        children: playlists.keys
            .map(
              (name) => SimpleDialogOption(
                onPressed: () => Navigator.pop(dialogContext, name),
                child: Text(name),
              ),
            )
            .toList(),
      ),
    );
    if (selected != null) {
      await mediaPreferences.addToPlaylist(selected, id);
      if (mounted) _message('Added to $selected');
    }
  }

  Future<void> _toggleSongFavorite(SongModel song) async {
    final favorite = await mediaPreferences.toggleFavorite(song.data);
    if (mounted) {
      _message(favorite ? 'Added to Favorites' : 'Removed from Favorites');
    }
  }

  void _startSongSelection(SongModel song) {
    setState(() => selectedSongIds.add(song.id));
  }

  void _toggleSongSelection(SongModel song) {
    setState(() {
      if (!selectedSongIds.remove(song.id)) selectedSongIds.add(song.id);
    });
  }

  void _selectAllSongs() {
    setState(() {
      if (selectedSongIds.length == visibleSongs.length) {
        selectedSongIds.clear();
      } else {
        selectedSongIds
          ..clear()
          ..addAll(visibleSongs.map((song) => song.id));
      }
    });
  }

  Future<void> _deleteSelectedSongs() async {
    final selected = songs
        .where((song) => selectedSongIds.contains(song.id))
        .toList(growable: false);
    if (selected.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Delete ${selected.length} items?'),
        content: Text(
          'Delete ${selected.length} items permanently from device?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final result = await const MediaRepository().deleteFilesBatch(
      paths: selected.map((song) => song.data).toList(growable: false),
    );
    if (!mounted) return;
    ref.read(mediaLibraryProvider.notifier).removeDeletedPaths(result.deletedPaths);
    final deletedIds = selected
        .where((song) => result.deletedPaths.contains(song.data))
        .map((song) => song.id)
        .toSet();
    setState(() {
      songs = songs
          .where((song) => !deletedIds.contains(song.id))
          .toList(growable: false);
      selectedSongIds.clear();
    });
    await _refresh();
    if (!mounted) return;
    final message = result.cancelled
        ? (result.deletedPaths.isEmpty
              ? 'Deletion cancelled'
              : 'Deleted ${result.deletedPaths.length} items; remaining cancelled')
        : result.deletedPaths.isNotEmpty
        ? 'Deleted ${result.deletedPaths.length} items'
        : 'Could not delete ${result.failedCount} items';
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message, style: const TextStyle(color: Colors.white)),
          backgroundColor: const Color(0xE61E1E1E),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  Future<void> _setOriginalTone(SongModel song, String type) async {
    try {
      final clip = AudioCutResult(
        path: song.data,
        duration: Duration(milliseconds: song.duration ?? 0),
      );
      switch (type) {
        case 'ringtone':
          await audioCutterService.setAsRingtone(clip);
        case 'notification':
          await audioCutterService.setAsNotification(clip);
        case 'alarm':
          await audioCutterService.setAsAlarm(clip);
      }
      if (mounted) _message('System tone updated.');
    } catch (error) {
      if (mounted) _message('Could not set system tone: $error');
    }
  }

  Future<bool> _confirmDeleteSong(SongModel song) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete File?'),
        content: const Text(
          'Are you sure you want to permanently delete this file?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    return result == true;
  }

  void _showSongDetails(SongModel song) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Song Details'),
        content: Text(
          'Title: ${musicTitle(song)}\\nArtist: ${musicArtist(song)}\\nAlbum: ${musicAlbum(song)}\\nDuration: ${formatMusicDuration(song.duration)}\\nPath: ${song.data}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  void _message(String message) =>
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));

  @override
  Widget build(BuildContext context) {
    final musicRefreshToken = ref.watch(musicRefreshProvider);
    if (musicRefreshToken != _lastMusicRefreshToken) {
      _lastMusicRefreshToken = musicRefreshToken;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _refresh();
      });
    }
    final selectionMode = selectedSongIds.isNotEmpty;
    return Scaffold(
      bottomNavigationBar: const NovaBannerAd(),
      appBar: AppBar(
        leading: selectionMode
            ? IconButton(
                onPressed: () => setState(selectedSongIds.clear),
                icon: const Icon(Icons.close_rounded),
              )
            : null,
        title: Text(
          selectionMode ? '${selectedSongIds.length} selected' : 'Music',
          style: const TextStyle(fontWeight: FontWeight.w900),
        ),
        actions: selectionMode
            ? [
                IconButton(
                  tooltip: 'Select all',
                  onPressed: _selectAllSongs,
                  icon: Icon(
                    selectedSongIds.length == visibleSongs.length
                        ? Icons.check_box
                        : Icons.check_box_outline_blank,
                  ),
                ),
                IconButton(
                  tooltip: 'Delete selected',
                  onPressed: _deleteSelectedSongs,
                  color: Colors.redAccent,
                  icon: const Icon(Icons.delete_outline_rounded),
                ),
              ]
            : [
                IconButton(
                  onPressed: _refresh,
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(144),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                child: TextField(
                  controller: _search,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    hintText: 'Search songs, artists, albums',
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            onPressed: () {
                              _search.clear();
                              setState(() {});
                            },
                            icon: const Icon(Icons.clear_rounded),
                          ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: FilterChip(
                    avatar: const Icon(Icons.call_end_outlined, size: 17),
                    label: const Text('Hide Call Recordings'),
                    selected: hideCallRecordings,
                    onSelected: (value) async {
                      setState(() => hideCallRecordings = value);
                      await mediaPreferences.setHideCallRecordings(value);
                      await _refresh();
                    },
                  ),
                ),
              ),
              TabBar(
                controller: _tabs,
                isScrollable: true,
                tabs: const [
                  Tab(text: 'All Songs'),
                  Tab(text: 'Albums'),
                  Tab(text: 'Artists'),
                  Tab(text: 'Folders'),
                ],
              ),
            ],
          ),
        ),
      ),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : error != null
          ? _MusicEmpty(message: error!, onRetry: _refresh)
          : TabBarView(
              controller: _tabs,
              children: [
                _SongList(
                  songs: visibleSongs,
                  onTap: selectionMode
                      ? (song) async => _toggleSongSelection(song)
                      : _play,
                  onMore: _openSongActions,
                  onLongPress: _startSongSelection,
                  onSelectionTap: _toggleSongSelection,
                  onFavorite: _toggleSongFavorite,
                  selectedIds: selectedSongIds,
                ),
                _GroupedSongs(
                  songs: visibleSongs,
                  groupBy: musicAlbum,
                  onTap: selectionMode
                      ? (song) async => _toggleSongSelection(song)
                      : _play,
                  onMore: _openSongActions,
                  onLongPress: _startSongSelection,
                  onSelectionTap: _toggleSongSelection,
                  onFavorite: _toggleSongFavorite,
                  selectedIds: selectedSongIds,
                ),
                _GroupedSongs(
                  songs: visibleSongs,
                  groupBy: musicArtist,
                  onTap: selectionMode
                      ? (song) async => _toggleSongSelection(song)
                      : _play,
                  onMore: _openSongActions,
                  onLongPress: _startSongSelection,
                  onSelectionTap: _toggleSongSelection,
                  onFavorite: _toggleSongFavorite,
                  selectedIds: selectedSongIds,
                ),
                _GroupedSongs(
                  songs: visibleSongs,
                  groupBy: musicFolder,
                  onTap: selectionMode
                      ? (song) async => _toggleSongSelection(song)
                      : _play,
                  onMore: _openSongActions,
                  onLongPress: _startSongSelection,
                  onSelectionTap: _toggleSongSelection,
                  onFavorite: _toggleSongFavorite,
                  selectedIds: selectedSongIds,
                ),
              ],
            ),
    );
  }
}

class _SongList extends StatelessWidget {
  const _SongList({
    required this.songs,
    required this.onTap,
    required this.onMore,
    required this.onLongPress,
    required this.onSelectionTap,
    required this.onFavorite,
    required this.selectedIds,
  });
  final List<SongModel> songs;
  final Future<void> Function(SongModel) onTap;
  final Future<void> Function(SongModel) onMore;
  final ValueChanged<SongModel> onLongPress;
  final ValueChanged<SongModel> onSelectionTap;
  final ValueChanged<SongModel> onFavorite;
  final Set<int> selectedIds;

  @override
  Widget build(BuildContext context) {
    if (songs.isEmpty) {
      return const _MusicEmpty(message: 'No local songs found.');
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 120),
      itemCount: songs.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (_, index) =>
          _SongTile(
            song: songs[index],
            onTap: onTap,
            onMore: onMore,
            onLongPress: onLongPress,
            onSelectionTap: onSelectionTap,
            onFavorite: onFavorite,
            selected: selectedIds.contains(songs[index].id),
            selectionMode: selectedIds.isNotEmpty,
          ),
    );
  }
}

class _GroupedSongs extends StatelessWidget {
  const _GroupedSongs({
    required this.songs,
    required this.groupBy,
    required this.onTap,
    required this.onMore,
    required this.onLongPress,
    required this.onSelectionTap,
    required this.onFavorite,
    required this.selectedIds,
  });
  final List<SongModel> songs;
  final String Function(SongModel) groupBy;
  final Future<void> Function(SongModel) onTap;
  final Future<void> Function(SongModel) onMore;
  final ValueChanged<SongModel> onLongPress;
  final ValueChanged<SongModel> onSelectionTap;
  final ValueChanged<SongModel> onFavorite;
  final Set<int> selectedIds;

  @override
  Widget build(BuildContext context) {
    final groups = <String, List<SongModel>>{};
    for (final song in songs) {
      groups.putIfAbsent(groupBy(song), () => []).add(song);
    }
    if (groups.isEmpty) {
      return const _MusicEmpty(message: 'Nothing to show yet.');
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 120),
      children: groups.entries
          .map(
            (entry) => Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: GlassCard(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.key,
                      style: const TextStyle(fontWeight: FontWeight.w900),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      '${entry.value.length} song${entry.value.length == 1 ? '' : 's'}',
                      style: const TextStyle(
                        color: NovaColors.muted,
                        fontSize: 12,
                      ),
                    ),
                    ...entry.value
                        .take(8)
                        .map(
                          (song) => _SongTile(
                            song: song,
                            onTap: onTap,
                            onMore: onMore,
                            onLongPress: onLongPress,
                            onSelectionTap: onSelectionTap,
                            onFavorite: onFavorite,
                            selected: selectedIds.contains(song.id),
                            selectionMode: selectedIds.isNotEmpty,
                            compact: true,
                          ),
                        ),
                  ],
                ),
              ),
            ),
          )
          .toList(growable: false),
    );
  }
}

class _SongTile extends StatelessWidget {
  const _SongTile({
    required this.song,
    required this.onTap,
    required this.onMore,
    required this.onLongPress,
    required this.onSelectionTap,
    required this.onFavorite,
    required this.selected,
    required this.selectionMode,
    this.compact = false,
  });
  final SongModel song;
  final Future<void> Function(SongModel) onTap;
  final Future<void> Function(SongModel) onMore;
  final ValueChanged<SongModel> onLongPress;
  final ValueChanged<SongModel> onSelectionTap;
  final ValueChanged<SongModel> onFavorite;
  final bool selected;
  final bool selectionMode;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: EdgeInsets.symmetric(
        horizontal: compact ? 0 : 8,
        vertical: compact ? 0 : 2,
      ),
      leading: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (selectionMode)
            Checkbox(
              value: selected,
              onChanged: (_) => onSelectionTap(song),
            ),
          QueryArtworkWidget(
            id: song.id,
            type: ArtworkType.AUDIO,
            artworkWidth: compact ? 42 : 52,
            artworkHeight: compact ? 42 : 52,
            artworkFit: BoxFit.cover,
            nullArtworkWidget: _Artwork(size: compact ? 42 : 52),
          ),
        ],
      ),
      title: Text(
        musicTitle(song),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
      subtitle: Text(
        '${musicArtist(song)}  •  ${musicAlbum(song)}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            formatMusicDuration(song.duration),
            style: const TextStyle(color: NovaColors.muted, fontSize: 11),
          ),
          if (!compact)
            IconButton(
              onPressed: () => onFavorite(song),
              icon: const Icon(Icons.favorite_border_rounded, color: Colors.pinkAccent),
            ),
          IconButton(
            onPressed: () => onMore(song),
            icon: const Icon(Icons.more_vert_rounded),
          ),
        ],
      ),
      onTap: () => onTap(song),
      onLongPress: () => onLongPress(song),
    );
  }
}

class MusicMiniPlayer extends StatelessWidget {
  const MusicMiniPlayer({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: audioServiceReady,
      builder: (context, ready, _) {
        if (!ready) return const SizedBox.shrink();
        return StreamBuilder<MediaItem?>(
          stream: currentAudioHandler.mediaItem,
      builder: (context, snapshot) {
        final item = snapshot.data;
        if (item == null) return const SizedBox.shrink();
        return Material(
          color: NovaColors.surface,
          child: InkWell(
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const MusicPlayerScreen()),
            ),
            child: SizedBox(
              height: 68,
              child: Row(
                children: [
                  const SizedBox(width: 14),
                  _Artwork(size: 44, mediaItem: item),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w800),
                        ),
                        Text(
                          item.artist ?? 'Unknown artist',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: NovaColors.muted,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  StreamBuilder<bool>(
                    stream: currentAudioHandler.player.playingStream,
                    initialData: currentAudioHandler.player.playing,
                    builder: (_, playing) => IconButton(
                      onPressed: () => playing.data == true
                          ? currentAudioHandler.pause()
                          : currentAudioHandler.play(),
                      icon: Icon(
                        playing.data == true
                            ? Icons.pause_circle_filled_rounded
                            : Icons.play_circle_fill_rounded,
                        color: NovaColors.cyan,
                        size: 34,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: currentAudioHandler.skipToNext,
                    icon: const Icon(Icons.skip_next_rounded),
                  ),
                ],
              ),
            ),
          ),
        );
          },
        );
      },
    );
  }
}

class MusicPlayerScreen extends StatelessWidget {
  const MusicPlayerScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Now Playing',
          style: TextStyle(fontWeight: FontWeight.w900),
        ),
      ),
      body: StreamBuilder<MediaItem?>(
        stream: currentAudioHandler.mediaItem,
        builder: (context, snapshot) {
          final item = snapshot.data;
          if (item == null) {
            return const _MusicEmpty(
              message: 'Choose a song to start listening.',
            );
          }
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 28, 24, 32),
              child: Column(
                children: [
                  Expanded(
                    child: Center(child: _Artwork(size: 280, mediaItem: item)),
                  ),
                  Text(
                    item.title,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(height: 7),
                  Text(
                    '${item.artist ?? 'Unknown artist'}  •  ${item.album ?? 'Unknown album'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: NovaColors.muted),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconButton(
                        tooltip: 'Equalizer and bass boost',
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => MusicAudioToolsScreen(mediaItem: item),
                          ),
                        ),
                        icon: const Icon(Icons.equalizer_rounded),
                      ),
                      IconButton(
                        tooltip: 'Sleep timer',
                        onPressed: () => showSleepTimerSheet(context),
                        icon: const Icon(Icons.bedtime_outlined),
                      ),
                      IconButton(
                        tooltip: 'Lyrics',
                        onPressed: () => showModalBottomSheet<void>(
                          context: context,
                          showDragHandle: true,
                          builder: (_) => Padding(
                            padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                            child: SyncedLyricsPanel(mediaItem: item),
                          ),
                        ),
                        icon: const Icon(Icons.lyrics_outlined),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  StreamBuilder<Duration>(
                    stream: currentAudioHandler.player.positionStream,
                    builder: (_, position) => StreamBuilder<Duration?>(
                      stream: currentAudioHandler.player.durationStream,
                      builder: (_, duration) {
                        final max =
                            duration.data?.inMilliseconds.toDouble() ?? 1;
                        final value =
                            (position.data?.inMilliseconds.toDouble() ?? 0)
                                .clamp(0, max)
                                .toDouble();
                        return Column(
                          children: [
                            Slider(
                              value: value,
                              max: max == 0 ? 1 : max,
                              onChanged: (value) => currentAudioHandler.seek(
                                Duration(milliseconds: value.round()),
                              ),
                            ),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  formatMusicDuration(
                                    position.data?.inMilliseconds,
                                  ),
                                  style: const TextStyle(
                                    color: NovaColors.muted,
                                    fontSize: 12,
                                  ),
                                ),
                                Text(
                                  formatMusicDuration(
                                    duration.data?.inMilliseconds,
                                  ),
                                  style: const TextStyle(
                                    color: NovaColors.muted,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 18),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      StreamBuilder<bool>(
                        stream:
                            currentAudioHandler.player.shuffleModeEnabledStream,
                        initialData: false,
                        builder: (_, value) => IconButton(
                          onPressed: () => currentAudioHandler.setShuffleMode(
                            value.data == true
                                ? AudioServiceShuffleMode.all
                                : AudioServiceShuffleMode.none,
                          ),
                          icon: Icon(
                            Icons.shuffle_rounded,
                            color: value.data == true
                                ? NovaColors.cyan
                                : NovaColors.muted,
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: currentAudioHandler.skipToPrevious,
                        icon: const Icon(Icons.skip_previous_rounded, size: 38),
                      ),
                      StreamBuilder<bool>(
                        stream: currentAudioHandler.player.playingStream,
                        initialData: currentAudioHandler.player.playing,
                        builder: (_, playing) => IconButton(
                          onPressed: () => playing.data == true
                              ? currentAudioHandler.pause()
                              : currentAudioHandler.play(),
                          icon: Icon(
                            playing.data == true
                                ? Icons.pause_circle_filled_rounded
                                : Icons.play_circle_fill_rounded,
                            color: NovaColors.cyan,
                            size: 68,
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: currentAudioHandler.skipToNext,
                        icon: const Icon(Icons.skip_next_rounded, size: 38),
                      ),
                      StreamBuilder<LoopMode>(
                        stream: currentAudioHandler.player.loopModeStream,
                        initialData: LoopMode.off,
                        builder: (_, mode) => IconButton(
                          onPressed: () => currentAudioHandler.setLoopMode(
                            mode.data == LoopMode.off
                                ? LoopMode.all
                                : mode.data == LoopMode.all
                                ? LoopMode.one
                                : LoopMode.off,
                          ),
                          icon: Icon(
                            Icons.repeat_rounded,
                            color: mode.data == LoopMode.off
                                ? NovaColors.muted
                                : NovaColors.cyan,
                          ),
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
}

class _Artwork extends StatelessWidget {
  const _Artwork({this.size = 48, this.mediaItem});
  final double size;
  final MediaItem? mediaItem;

  @override
  Widget build(BuildContext context) {
    final id = mediaItem?.extras?['songId'];
    if (id is int) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(size > 100 ? 24 : 12),
        child: QueryArtworkWidget(
          id: id,
          type: ArtworkType.AUDIO,
          artworkWidth: size,
          artworkHeight: size,
          artworkFit: BoxFit.cover,
          nullArtworkWidget: _ArtworkPlaceholder(size: size),
        ),
      );
    }
    return _ArtworkPlaceholder(size: size);
  }
}

class _ArtworkPlaceholder extends StatelessWidget {
  const _ArtworkPlaceholder({required this.size});
  final double size;
  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(size > 100 ? 24 : 12),
      gradient: const LinearGradient(
        colors: [NovaColors.cyan, NovaColors.violet],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      ),
    ),
    child: Icon(
      Icons.music_note_rounded,
      size: size * .42,
      color: NovaColors.black,
    ),
  );
}

class _MusicEmpty extends StatelessWidget {
  const _MusicEmpty({required this.message, this.onRetry});
  final String message;
  final VoidCallback? onRetry;
  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.library_music_outlined,
            size: 56,
            color: NovaColors.cyan,
          ),
          const SizedBox(height: 14),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(color: NovaColors.muted),
          ),
          if (onRetry != null) ...[
            const SizedBox(height: 14),
            FilledButton(onPressed: onRetry, child: const Text('Try again')),
          ],
        ],
      ),
    ),
  );
}
