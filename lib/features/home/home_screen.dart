import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../core/theme/app_theme.dart';
import '../ads/admob_banner.dart';
import '../../core/widgets/nova_widgets.dart';
import '../media/data/media_preferences.dart';
import '../media/data/media_repository.dart';
import '../media/domain/video_file.dart';
import '../media/presentation/media_providers.dart';
import '../media/presentation/video_card.dart';
import '../media/presentation/audio_extraction_dialog.dart';
import '../vault/private_vault_actions.dart';
import '../folders/folder_videos_screen.dart';
import '../player/player_screen.dart';
import '../music/audio_cutter_screen.dart';
import '../music/music_audio_service.dart';
import 'package:on_audio_query/on_audio_query.dart';
import '../../widgets/video_to_mp3_picker_sheet.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});
  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  final searchController = TextEditingController();
  bool isGrid = true;
  bool isSelectingVideos = false;
  final Set<String> selectedVideoIds = <String>{};

  @override
  void dispose() {
    searchController.dispose();
    super.dispose();
  }

  void openPlayer(VideoFile file) {
    Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => PlayerScreen(file: file)));
  }

  Future<void> _openVideoToMp3() async {
    final repository = ref.read(mediaRepositoryProvider);
    final loadedVideos = ref.read(mediaLibraryProvider).files;
    final videosFuture = loadedVideos.isNotEmpty
        ? Future<List<VideoFile>>.value(loadedVideos)
        : () async {
            final permission = await repository.permissionState();
            if (!permission.granted) await repository.requestVideoAccess();
            return repository
                .scan(force: true, includeHidden: true)
                .timeout(const Duration(seconds: 5), onTimeout: () => const []);
          }();
    final selected = await showModalBottomSheet<VideoFile>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: NovaColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (sheetContext) => VideoToMp3PickerSheet(
        videosFuture: videosFuture,
        onPickVideoFile: () => _pickVideoFallback(sheetContext),
      ),
    );
    if (!mounted || selected == null) return;
    await showAudioExtractionDialog(context, selected);
    if (mounted) {
      ref.read(musicRefreshProvider.notifier).notifyChanged();
      await ref.read(mediaLibraryProvider.notifier).load(force: true);
    }
  }

  Future<void> _pickVideoFallback(BuildContext sheetContext) async {
    final picked = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(
          label: 'Video files',
          extensions: ['mp4', 'mkv', 'webm', 'mov', 'avi', 'm4v'],
        ),
      ],
    );
    if (picked == null || !sheetContext.mounted) return;
    final file = File(picked.path);
    final stat = await file.stat();
    if (!sheetContext.mounted) return;
    Navigator.pop(
      sheetContext,
      VideoFile(
        id: picked.path,
        path: picked.path,
        name: p.basename(picked.path),
        sizeBytes: stat.size,
        modifiedAt: stat.modified,
      ),
    );
  }

  Future<void> _openAudioCutter() async {
    final allowed = await musicQuery.checkAndRequest();
    if (!mounted || !allowed) return;
    final songs = await musicQuery.querySongs().timeout(
      const Duration(seconds: 5),
      onTimeout: () => <SongModel>[],
    );
    if (!mounted) return;
    final selected = await showModalBottomSheet<SongModel>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => SizedBox(
        height: MediaQuery.sizeOf(sheetContext).height * .72,
        child: songs.isEmpty
            ? const Center(child: Text('No audio files available.'))
            : ListView.separated(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                itemCount: songs.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (_, index) {
                  final song = songs[index];
                  return ListTile(
                    leading: const Icon(Icons.music_note_rounded),
                    title: Text(
                      musicTitle(song),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(musicArtist(song)),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () => Navigator.pop(sheetContext, song),
                  );
                },
              ),
      ),
    );
    if (!mounted || selected == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => AudioCutterScreen(song: selected)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final library = ref.watch(mediaLibraryProvider);
    final media = ref.read(mediaLibraryProvider.notifier);
    final resume = library.recentlyPlayed;
    final folders = library
        .folders(ref.read(mediaRepositoryProvider))
        .take(4)
        .toList();
    final files = library.filteredFiles;

    final selectionMode = isSelectingVideos;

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
        bottomNavigationBar: const NovaBannerAd(),
        body: SafeArea(
          child: RefreshIndicator(
            color: NovaColors.cyan,
            backgroundColor: NovaColors.surfaceElevated,
            onRefresh: () => media.load(force: true),
            child: CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 120),
                  sliver: SliverList(
                    delegate: SliverChildListDelegate([
                      if (selectionMode)
                        _VideoSelectionBar(
                          count: selectedVideoIds.length,
                          totalBytes: files
                              .where(
                                (file) => selectedVideoIds.contains(file.id),
                              )
                              .fold<int>(
                                0,
                                (total, file) => total + file.sizeBytes,
                              ),
                          allSelected:
                              files.isNotEmpty &&
                              selectedVideoIds.length == files.length,
                          onSelectAll: () => _selectAllVideos(files),
                          onDelete: () => _deleteSelectedVideos(files),
                          onClose: () => setState(() {
                            isSelectingVideos = false;
                            selectedVideoIds.clear();
                          }),
                        ),
                      if (!selectionMode)
                        _Header(
                          onResume: resume.isEmpty
                              ? null
                              : () => openPlayer(resume.first),
                          onSettings: () =>
                              ref.read(appTabProvider.notifier).select(4),
                        ),
                      const SizedBox(height: 25),
                      Text(
                        'Your offline cinema',
                        style: Theme.of(context).textTheme.headlineMedium
                            ?.copyWith(
                              fontWeight: FontWeight.w800,
                              letterSpacing: -1.2,
                            ),
                      ),
                      const SizedBox(height: 7),
                      const Text(
                        'Everything you downloaded. One calm place to watch.',
                        style: TextStyle(color: NovaColors.muted, fontSize: 14),
                      ),
                      const SizedBox(height: 16),
                      GlassCard(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Row(
                              children: [
                                Icon(
                                  Icons.flash_on_rounded,
                                  color: NovaColors.cyan,
                                ),
                                SizedBox(width: 8),
                                Text(
                                  'Quick Tools',
                                  style: TextStyle(fontWeight: FontWeight.w900),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            const Text(
                              'Convert, cut, and make the most of your offline media.',
                              style: TextStyle(
                                color: NovaColors.muted,
                                fontSize: 12,
                              ),
                            ),
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                ActionChip(
                                  avatar: Icon(
                                    Icons.audiotrack_rounded,
                                    size: 18,
                                    color: NovaColors.cyan,
                                  ),
                                  label: Text('Video to MP3'),
                                  onPressed: () {
                                    _openVideoToMp3();
                                  },
                                ),
                                ActionChip(
                                  avatar: Icon(
                                    Icons.content_cut_rounded,
                                    size: 18,
                                    color: NovaColors.violet,
                                  ),
                                  label: Text('Audio Cutter / Ringtone'),
                                  onPressed: _openAudioCutter,
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 20),
                      TextField(
                        controller: searchController,
                        onChanged: media.setQuery,
                        decoration: InputDecoration(
                          hintText: 'Search videos, folders…',
                          prefixIcon: const Icon(Icons.search_rounded),
                          suffixIcon: IconButton(
                            onPressed: _showFilters,
                            icon: const Icon(Icons.tune_rounded),
                          ),
                        ),
                      ),
                      const SizedBox(height: 26),
                      if (resume.isNotEmpty) ...[
                        SectionTitle(
                          title: 'Resume watching',
                          action: 'See all',
                          onAction: () => _scrollToLibrary(),
                        ),
                        const SizedBox(height: 14),
                        SizedBox(
                          height: 206,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            itemCount: resume.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(width: 14),
                            itemBuilder: (_, index) => _ResumeCard(
                              file: resume[index],
                              onTap: () => openPlayer(resume[index]),
                            ),
                          ),
                        ),
                        const SizedBox(height: 30),
                      ],
                      SectionTitle(
                        title: 'Smart folders',
                        action: 'Manage',
                        onAction: () =>
                            ref.read(appTabProvider.notifier).select(1),
                      ),
                      const SizedBox(height: 14),
                      if (folders.isEmpty)
                        const _EmptyFolders()
                      else
                        SizedBox(
                          height: 112,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            itemCount: folders.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(width: 11),
                            itemBuilder: (_, index) => _FolderCard(
                              folder: folders[index],
                              onTap: () =>
                                  _openFolder(folders[index], library.files),
                            ),
                          ),
                        ),
                      const SizedBox(height: 30),
                      Row(
                        children: [
                          const Expanded(
                            child: SectionTitle(title: 'All videos'),
                          ),
                          if (!selectionMode)
                            IconButton(
                              tooltip: 'Select videos',
                              onPressed: files.isEmpty
                                  ? null
                                  : () => setState(
                                      () => isSelectingVideos = true,
                                    ),
                              icon: const Icon(Icons.checklist_rounded),
                            ),
                          IconButton(
                            onPressed: () => setState(() => isGrid = !isGrid),
                            icon: Icon(
                              isGrid
                                  ? Icons.view_agenda_outlined
                                  : Icons.grid_view_rounded,
                              color: NovaColors.muted,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (!library.hasPermission)
                        _PermissionCard(
                          description: library.permissionDescription,
                          onRequest: media.requestPermissionFromBanner,
                          onSettings: library.needsPermissionSettings
                              ? media.openPermissionSettings
                              : null,
                        )
                      else if (library.isScanning && library.files.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 42),
                          child: Center(
                            child: CircularProgressIndicator(
                              color: NovaColors.cyan,
                            ),
                          ),
                        )
                      else if (library.errorMessage != null)
                        _ErrorCard(
                          message: library.errorMessage!,
                          onRetry: () => media.load(force: true),
                        )
                      else if (files.isEmpty)
                        _EmptyLibrary(onRefresh: () => media.load(force: true))
                      else if (isGrid)
                        GridView.builder(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          itemCount: files.length,
                          gridDelegate:
                              const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 2,
                                crossAxisSpacing: 14,
                                mainAxisSpacing: 20,
                                childAspectRatio: .79,
                              ),
                          itemBuilder: (_, index) => VideoCard(
                            file: files[index],
                            compact: true,
                            onTap: () => selectionMode
                                ? _toggleVideoSelection(files[index])
                                : openPlayer(files[index]),
                            onLongPress: () =>
                                _startVideoSelection(files[index]),
                            selected: selectedVideoIds.contains(
                              files[index].id,
                            ),
                            selectionMode: selectionMode,
                            onFavorite: () =>
                                _toggleVideoFavorite(files[index].id),
                            onMore: () => showVideoActions(
                              context,
                              files[index],
                              onChanged: () => media.load(force: true),
                            ),
                          ),
                        )
                      else
                        ...files.map(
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
                              onFavorite: () => _toggleVideoFavorite(file.id),
                              onMore: () => showVideoActions(
                                context,
                                file,
                                onChanged: () => media.load(force: true),
                              ),
                            ),
                          ),
                        ),
                    ]),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _scrollToLibrary() {}

  Future<void> _toggleVideoFavorite(String id) async {
    final favorite = await mediaPreferences.toggleFavorite(id);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            favorite ? 'Added to Favorites' : 'Removed from Favorites',
          ),
        ),
      );
    }
  }

  void _startVideoSelection(VideoFile file) {
    setState(() {
      isSelectingVideos = true;
      selectedVideoIds.add(file.id);
    });
  }

  void _toggleVideoSelection(VideoFile file) {
    setState(() {
      if (!selectedVideoIds.remove(file.id)) selectedVideoIds.add(file.id);
      if (selectedVideoIds.isEmpty) isSelectingVideos = false;
    });
  }

  void _selectAllVideos(List<VideoFile> files) {
    setState(() {
      if (selectedVideoIds.length == files.length) {
        selectedVideoIds.clear();
        isSelectingVideos = false;
      } else {
        isSelectingVideos = true;
        selectedVideoIds
          ..clear()
          ..addAll(files.map((file) => file.id));
      }
    });
  }

  Future<void> _deleteSelectedVideos(List<VideoFile> files) async {
    final selected = files
        .where((file) => selectedVideoIds.contains(file.id))
        .toList(growable: false);
    if (selected.isEmpty) return;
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
      _showVideoDeleteMessage('Deletion cancelled');
      return;
    }
    final result = await const MediaRepository().deleteFilesBatch(
      paths: selected.map((file) => file.path).toList(growable: false),
    );
    if (!mounted) return;
    final deletedPaths = result.deletedPaths.toSet();
    ref.read(mediaLibraryProvider.notifier).removeDeletedPaths(deletedPaths);
    final deletedIds = selected
        .where((file) => deletedPaths.contains(file.path))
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
        ? (result.deletedPaths.isEmpty
              ? 'Deletion cancelled'
              : 'Deleted ${result.deletedPaths.length} videos; remaining cancelled')
        : result.deletedPaths.isNotEmpty
        ? 'Deleted ${result.deletedPaths.length} videos'
        : 'Could not delete ${result.failedCount} videos';
    _showVideoDeleteMessage(message);
  }

  void _showVideoDeleteMessage(String message) {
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

  void _showFilters() {
    final library = ref.read(mediaLibraryProvider);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: NovaColors.surface,
      showDragHandle: true,
      builder: (_) => StatefulBuilder(
        builder: (context, setModalState) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 2, 20, 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Filter your library',
                style: Theme.of(
                  context,
                ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 20),
              const Text(
                'Duration',
                style: TextStyle(
                  color: NovaColors.muted,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                children: ['All', '< 10 min', '10–30 min', '30+ min']
                    .map(
                      (value) => ChoiceChip(
                        label: Text(value),
                        selected: library.durationFilter == value,
                        onSelected: (_) {
                          ref
                              .read(mediaLibraryProvider.notifier)
                              .setDurationFilter(value);
                          setModalState(() {});
                        },
                      ),
                    )
                    .toList(),
              ),
              const SizedBox(height: 18),
              const Text(
                'Resolution',
                style: TextStyle(
                  color: NovaColors.muted,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                children: ['All', '4K', '1080p', '720p']
                    .map(
                      (value) => ChoiceChip(
                        label: Text(value),
                        selected: library.resolutionFilter == value,
                        onSelected: (_) {
                          ref
                              .read(mediaLibraryProvider.notifier)
                              .setResolutionFilter(value);
                          setModalState(() {});
                        },
                      ),
                    )
                    .toList(),
              ),
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Apply filters'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openFolder(FolderSummary folder, List<VideoFile> files) {
    final folderVideos = files
        .where((file) => file.folderName == folder.name)
        .toList();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            FolderVideosScreen(folder: folder, videos: folderVideos),
      ),
    );
  }
}

class _VideoSelectionBar extends StatelessWidget {
  const _VideoSelectionBar({
    required this.count,
    required this.totalBytes,
    required this.allSelected,
    required this.onSelectAll,
    required this.onDelete,
    required this.onClose,
  });

  final int count;
  final int totalBytes;
  final bool allSelected;
  final VoidCallback onSelectAll;
  final VoidCallback onDelete;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => GlassCard(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    child: Row(
      children: [
        IconButton(onPressed: onClose, icon: const Icon(Icons.close_rounded)),
        Expanded(
          child: Text(
            '$count selected • ${formatBytes(totalBytes)}',
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
        ),
        IconButton(
          tooltip: 'Select all',
          onPressed: onSelectAll,
          icon: Icon(
            allSelected ? Icons.check_box : Icons.check_box_outline_blank,
          ),
        ),
        IconButton(
          tooltip: 'Delete selected',
          onPressed: onDelete,
          color: Colors.redAccent,
          icon: const Icon(Icons.delete_outline_rounded),
        ),
      ],
    ),
  );
}

class _Header extends StatelessWidget {
  const _Header({required this.onResume, required this.onSettings});
  final VoidCallback? onResume;
  final VoidCallback onSettings;
  @override
  Widget build(BuildContext context) => Row(
    children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: Image.asset(
          'assets/icons/app_icon.png',
          width: 42,
          height: 42,
          fit: BoxFit.cover,
        ),
      ),

      const SizedBox(width: 11),
      const Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Text(
            'NovaPlay',
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 20,
              letterSpacing: -.8,
            ),
          ),
          SizedBox(width: 6),
          Text(
            'v1.1.18',
            style: TextStyle(
              color: NovaColors.muted,
              fontSize: 10,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
      const Spacer(),
      IconButton(
        onPressed: onResume,
        tooltip: onResume == null ? 'No resume history' : 'Resume last video',
        icon: Icon(
          Icons.history_rounded,
          color: onResume == null ? NovaColors.border : NovaColors.cyan,
        ),
      ),
      IconButton(
        onPressed: onSettings,
        icon: const Icon(Icons.tune_rounded, color: NovaColors.muted),
      ),
    ],
  );
}

class _ResumeCard extends StatelessWidget {
  const _ResumeCard({required this.file, required this.onTap});
  final VideoFile file;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 232,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(19),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Stack(
              children: [
                VideoArtwork(file: file, aspectRatio: 16 / 10),
                Positioned(
                  left: 10,
                  bottom: 10,
                  child: ResolutionBadge(label: file.resolution),
                ),
                Positioned(
                  right: 10,
                  bottom: 10,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: .74),
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 3,
                      ),
                      child: Text(
                        file.extension,
                        style: const TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 9),
            Text(
              file.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
            ),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(5),
              child: LinearProgressIndicator(
                value: file.completion,
                minHeight: 4,
                backgroundColor: NovaColors.border,
                color: NovaColors.cyan,
              ),
            ),
            const SizedBox(height: 5),
            Text(
              '${(file.completion * 100).round()}% watched',
              style: const TextStyle(color: NovaColors.muted, fontSize: 11),
            ),
          ],
        ),
      ),
    );
  }
}

class _FolderCard extends StatelessWidget {
  const _FolderCard({required this.folder, required this.onTap});
  final FolderSummary folder;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(18),
    child: Container(
      width: 150,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: NovaColors.surfaceElevated,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: NovaColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(folder.icon, color: NovaColors.violet, size: 23),
          const Spacer(),
          Text(
            folder.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
          ),
          const SizedBox(height: 3),
          Text(
            '${folder.count} videos  •  ${formatBytes(folder.sizeBytes)}',
            style: const TextStyle(color: NovaColors.muted, fontSize: 10),
          ),
        ],
      ),
    ),
  );
}

class _EmptyFolders extends StatelessWidget {
  const _EmptyFolders();
  @override
  Widget build(BuildContext context) => Container(
    height: 112,
    alignment: Alignment.centerLeft,
    padding: const EdgeInsets.symmetric(horizontal: 18),
    decoration: BoxDecoration(
      color: NovaColors.surfaceElevated,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: NovaColors.border),
    ),
    child: const Text(
      'Folders will appear after your first scan.',
      style: TextStyle(color: NovaColors.muted, fontSize: 12),
    ),
  );
}

class _EmptyLibrary extends StatelessWidget {
  const _EmptyLibrary({required this.onRefresh});
  final VoidCallback onRefresh;
  @override
  Widget build(BuildContext context) => GlassCard(
    child: Column(
      children: [
        const Icon(
          Icons.video_library_outlined,
          color: NovaColors.cyan,
          size: 42,
        ),
        const SizedBox(height: 12),
        const Text(
          'Your library is ready when you are',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 6),
        const Text(
          'Drop videos into Downloads or Movies, then rescan.',
          textAlign: TextAlign.center,
          style: TextStyle(color: NovaColors.muted, fontSize: 12),
        ),
        const SizedBox(height: 14),
        OutlinedButton.icon(
          onPressed: onRefresh,
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('Scan again'),
        ),
      ],
    ),
  );
}

class _PermissionCard extends StatelessWidget {
  const _PermissionCard({
    required this.description,
    required this.onRequest,
    this.onSettings,
  });
  final String description;
  final VoidCallback onRequest;
  final VoidCallback? onSettings;

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      child: Row(
        children: [
          const Icon(Icons.lock_outline_rounded, color: NovaColors.yellow),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Video access is off',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 4),
                Text(
                  description,
                  style: const TextStyle(
                    fontSize: 12,
                    height: 1.35,
                    color: NovaColors.muted,
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  children: [
                    TextButton(
                      onPressed: onRequest,
                      child: const Text('Allow access'),
                    ),
                    if (onSettings != null)
                      TextButton(
                        onPressed: onSettings,
                        child: const Text('Open Settings'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorCard extends StatelessWidget {
  const _ErrorCard({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;
  @override
  Widget build(BuildContext context) => GlassCard(
    child: Row(
      children: [
        const Icon(Icons.error_outline, color: NovaColors.yellow),
        const SizedBox(width: 12),
        Expanded(child: Text(message)),
        TextButton(onPressed: onRetry, child: const Text('Retry')),
      ],
    ),
  );
}
