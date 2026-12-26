import 'package:flutter/material.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/nova_widgets.dart';
import '../media/data/media_repository.dart';
import '../media/domain/natural_sort.dart';
import '../media/domain/video_file.dart';
import '../media/presentation/media_providers.dart';
import 'folder_view_preferences.dart';
import '../media/presentation/video_card.dart';
import '../vault/private_vault_actions.dart';
import '../player/player_screen.dart';

class FolderVideosScreen extends ConsumerStatefulWidget {
  const FolderVideosScreen({
    super.key,
    required this.folder,
    required this.videos,
  });

  final FolderSummary folder;
  final List<VideoFile> videos;

  @override
  ConsumerState<FolderVideosScreen> createState() => _FolderVideosScreenState();
}

class _FolderVideosScreenState extends ConsumerState<FolderVideosScreen> {
  bool isGrid = true;
  String sort = 'Name (A–Z)';
  String duration = 'All';
  String resolution = 'All';
  bool isSelectingVideos = false;
  final Set<String> selectedVideoIds = <String>{};

  @override
  void initState() {
    super.initState();
    _restorePreferences();
  }

  Future<void> _restorePreferences() async {
    final preferences = await FolderViewPreferences.load();
    if (!mounted) return;
    setState(() {
      sort = preferences.sort;
      duration = preferences.duration;
      resolution = preferences.resolution;
      isGrid = preferences.isGrid;
    });
  }

  Future<void> _savePreferences() => FolderViewPreferences.save(
    sort: sort,
    duration: duration,
    resolution: resolution,
    isGrid: isGrid,
  );

  List<VideoFile> visibleVideos(MediaLibraryState library) {
    final allowedIds = widget.videos.map((file) => file.id).toSet();
    final source = library.hasPermission
        ? library.files
              .where((file) => allowedIds.contains(file.id))
              .toList(growable: false)
        : widget.videos;
    final filtered = source.where((file) {
      final matchesDuration = switch (duration) {
        '< 10 min' =>
          file.duration == Duration.zero || file.duration.inMinutes < 10,
        '10–30 min' =>
          file.duration == Duration.zero ||
              (file.duration.inMinutes >= 10 && file.duration.inMinutes < 30),
        '30+ min' =>
          file.duration == Duration.zero || file.duration.inMinutes >= 30,
        _ => true,
      };
      final matchesResolution =
          resolution == 'All' || file.resolution == resolution;
      return matchesDuration && matchesResolution;
    }).toList();

    filtered.sort((a, b) {
      return switch (sort) {
        'Name (A–Z)' => NaturalSort.compareVideos(a, b),
        'Largest' => b.sizeBytes.compareTo(a.sizeBytes),
        _ => b.modifiedAt.compareTo(a.modifiedAt),
      };
    });
    return filtered;
  }

  void openPlayer(VideoFile file) {
    final queue = visibleVideos(ref.read(mediaLibraryProvider));
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PlayerScreen(file: file, queue: queue),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final videos = visibleVideos(ref.watch(mediaLibraryProvider));
    final selectionMode = isSelectingVideos;
    final selectedVideos = videos
        .where((file) => selectedVideoIds.contains(file.id))
        .toList(growable: false);
    final selectedBytes = selectedVideos.fold<int>(
      0,
      (total, file) => total + file.sizeBytes,
    );
    return PopScope(
      canPop: !selectionMode,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && isSelectingVideos) {
          setState(() {
            isSelectingVideos = false;
            selectedVideoIds.clear();
          });
        }
      },
      child: Scaffold(
        appBar: AppBar(
          leading: selectionMode
              ? IconButton(
                  tooltip: 'Exit selection',
                  onPressed: () => setState(() {
                    isSelectingVideos = false;
                    selectedVideoIds.clear();
                  }),
                  icon: const Icon(Icons.close_rounded),
                )
              : IconButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  icon: const Icon(Icons.arrow_back_rounded),
                ),
          title: selectionMode
              ? Text(
                  '${selectedVideos.length} selected • ${formatBytes(selectedBytes)}',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.folder_rounded,
                          size: 15,
                          color: NovaColors.cyan,
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            widget.folder.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w800),
                          ),
                        ),
                      ],
                    ),
                    Text(
                      'Folders  /  ${widget.folder.name}',
                      style: const TextStyle(
                        color: NovaColors.muted,
                        fontSize: 10,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
          actions: selectionMode
              ? [
                  IconButton(
                    tooltip: selectedVideos.length == videos.length
                        ? 'Deselect all'
                        : 'Select all',
                    onPressed: () => setState(() {
                      if (videos.isNotEmpty &&
                          selectedVideoIds.length == videos.length) {
                        selectedVideoIds.clear();
                        isSelectingVideos = false;
                      } else {
                        isSelectingVideos = true;
                        selectedVideoIds
                          ..clear()
                          ..addAll(videos.map((file) => file.id));
                      }
                    }),
                    icon: const Icon(Icons.select_all_rounded),
                  ),
                  IconButton(
                    tooltip: 'Delete selected',
                    onPressed: selectedVideos.isEmpty
                        ? null
                        : () => _deleteSelectedVideos(selectedVideos),
                    color: Colors.redAccent,
                    icon: const Icon(Icons.delete_outline_rounded),
                  ),
                ]
              : [
                  IconButton(
                    tooltip: 'Select videos',
                    onPressed: videos.isEmpty
                        ? null
                        : () => setState(() => isSelectingVideos = true),
                    icon: const Icon(Icons.checklist_rounded),
                  ),
                  IconButton(
                    onPressed: _showOptions,
                    icon: const Icon(Icons.tune_rounded),
                  ),
                  IconButton(
                    onPressed: () {
                      setState(() => isGrid = !isGrid);
                      _savePreferences();
                    },
                    icon: Icon(
                      isGrid
                          ? Icons.view_agenda_outlined
                          : Icons.grid_view_rounded,
                    ),
                  ),
                ],
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 110),
          children: [
            GlassCard(
              child: Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: NovaColors.violet.withValues(alpha: .14),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Icon(widget.folder.icon, color: NovaColors.violet),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${videos.length} videos',
                          style: const TextStyle(fontWeight: FontWeight.w800),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '${formatBytes(videos.fold<int>(0, (total, file) => total + file.sizeBytes))}  •  ${sort == 'Name (A–Z)' ? 'Natural episode order' : sort}',
                          style: const TextStyle(
                            color: NovaColors.muted,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            if (videos.isEmpty)
              GlassCard(
                child: Column(
                  children: [
                    const Icon(
                      Icons.video_library_outlined,
                      color: NovaColors.cyan,
                      size: 40,
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'No videos match these filters',
                      style: TextStyle(fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Try clearing the duration or resolution filter.',
                      style: TextStyle(color: NovaColors.muted, fontSize: 12),
                    ),
                  ],
                ),
              )
            else if (isGrid)
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: videos.length,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  crossAxisSpacing: 14,
                  mainAxisSpacing: 20,
                  childAspectRatio: .79,
                ),
                itemBuilder: (_, index) => VideoCard(
                  file: videos[index],
                  compact: true,
                  onTap: () => selectionMode
                      ? _toggleVideoSelection(videos[index])
                      : openPlayer(videos[index]),
                  onLongPress: () => _startVideoSelection(videos[index]),
                  selected: selectedVideoIds.contains(videos[index].id),
                  selectionMode: selectionMode,
                  onMore: () => showVideoActions(
                    context,
                    videos[index],
                    onChanged: () => ref
                        .read(mediaLibraryProvider.notifier)
                        .load(force: true),
                  ),
                ),
              )
            else
              ...videos.map(
                (file) => Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: VideoCard(
                    file: file,
                    onTap: () => selectionMode
                        ? _toggleVideoSelection(file)
                        : openPlayer(file),
                    onLongPress: () => _startVideoSelection(file),
                    selected: selectedVideoIds.contains(file.id),
                    selectionMode: selectionMode,
                    onMore: () => showVideoActions(
                      context,
                      file,
                      onChanged: () => ref
                          .read(mediaLibraryProvider.notifier)
                          .load(force: true),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  void _startVideoSelection(VideoFile file) => setState(() {
    isSelectingVideos = true;
    selectedVideoIds.add(file.id);
  });

  void _toggleVideoSelection(VideoFile file) => setState(() {
    if (!selectedVideoIds.remove(file.id)) selectedVideoIds.add(file.id);
    if (selectedVideoIds.isEmpty) isSelectingVideos = false;
  });

  Future<void> _deleteSelectedVideos(List<VideoFile> selected) async {
    final totalBytes = selected.fold<int>(
      0,
      (total, file) => total + file.sizeBytes,
    );
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: NovaColors.surfaceElevated,
        title: Text('Delete ${selected.length} videos?'),
        content: Text(
          'This will permanently remove ${selected.length} selected videos (~${formatBytes(totalBytes)}) from your device.',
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
    if (!mounted) return;
    if (confirmed != true) {
      _showDeleteMessage('Deletion cancelled');
      return;
    }
    final result = await const MediaRepository().deleteFilesBatch(
      paths: selected.map((file) => file.path).toList(growable: false),
    );
    if (!mounted) return;
    final deleted = result.deletedPaths;
    ref.read(mediaLibraryProvider.notifier).removeDeletedPaths(deleted);
    final deletedIds = selected
        .where((file) => deleted.contains(file.path))
        .map((file) => file.id)
        .toSet();
    await const MediaRepository().removePlaybackHistoryEntries(deletedIds);
    setState(() {
      isSelectingVideos = false;
      selectedVideoIds.clear();
    });
    await ref.read(mediaLibraryProvider.notifier).load(force: true);
    if (!mounted) return;
    final message = result.cancelled
        ? (deleted.isEmpty
              ? 'Deletion cancelled'
              : 'Deleted ${deleted.length} videos; remaining cancelled')
        : deleted.isNotEmpty
        ? 'Deleted ${deleted.length} videos'
        : 'Could not delete ${result.failedCount} videos';
    _showDeleteMessage(message);
  }

  void _showDeleteMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message, style: const TextStyle(color: Colors.white)),
          backgroundColor: const Color(0xE6181A20),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  void _showOptions() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: NovaColors.surface,
      showDragHandle: true,
      builder: (_) => StatefulBuilder(
        builder: (context, setModalState) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 30),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Folder view',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 18),
                const Text(
                  'Sort by',
                  style: TextStyle(
                    color: NovaColors.muted,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                _choiceRow(['Name (A–Z)', 'Recent', 'Largest'], sort, (value) {
                  setState(() => sort = value);
                  _savePreferences();
                  setModalState(() {});
                }),
                const SizedBox(height: 16),
                const Text(
                  'Duration',
                  style: TextStyle(
                    color: NovaColors.muted,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                _choiceRow(
                  ['All', '< 10 min', '10–30 min', '30+ min'],
                  duration,
                  (value) {
                    setState(() => duration = value);
                    _savePreferences();
                    setModalState(() {});
                  },
                ),
                const SizedBox(height: 16),
                const Text(
                  'Resolution',
                  style: TextStyle(
                    color: NovaColors.muted,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                _choiceRow(['All', '4K', '1080p', '720p'], resolution, (value) {
                  setState(() => resolution = value);
                  _savePreferences();
                  setModalState(() {});
                }),
                const SizedBox(height: 20),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Done'),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _choiceRow(
    List<String> values,
    String selected,
    ValueChanged<String> onSelected,
  ) {
    return Wrap(
      spacing: 8,
      children: values
          .map(
            (value) => ChoiceChip(
              label: Text(value),
              selected: selected == value,
              onSelected: (_) => onSelected(value),
            ),
          )
          .toList(),
    );
  }
}
