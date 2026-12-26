import 'package:flutter/material.dart';

import '../core/theme/app_theme.dart';
import '../core/widgets/nova_widgets.dart';
import '../features/media/domain/natural_sort.dart';
import '../features/media/domain/video_file.dart';

class VideoToMp3PickerSheet extends StatefulWidget {
  const VideoToMp3PickerSheet({
    super.key,
    required this.videosFuture,
    required this.onPickVideoFile,
  });

  final Future<List<VideoFile>> videosFuture;
  final VoidCallback onPickVideoFile;

  @override
  State<VideoToMp3PickerSheet> createState() => _VideoToMp3PickerSheetState();
}

class _VideoToMp3PickerSheetState extends State<VideoToMp3PickerSheet> {
  final TextEditingController _searchController = TextEditingController();
  String? _selectedCategory;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  String _categoryLabel(VideoFile video) => _friendlyFolderLabel(
    video.folderName.trim().isEmpty ? 'Other' : video.folderName.trim(),
  );

  String _friendlyFolderLabel(String folder) {
    return switch (folder.trim().toLowerCase()) {
      'dcim' || 'camera' => 'Camera',
      'pictures' => 'Screen Records',
      'download' || 'downloads' => 'Downloads',
      'movie' || 'movies' => 'Movies',
      _ => folder.trim(),
    };
  }

  List<_VideoCategory> _categoriesFor(List<VideoFile> videos) {
    final categories = <String, _VideoCategory>{};
    for (final video in videos) {
      final label = _categoryLabel(video);
      final key = label.toLowerCase();
      final existing = categories[key];
      categories[key] = _VideoCategory(
        key: key,
        label: label,
        count: (existing?.count ?? 0) + 1,
      );
    }
    final result = categories.values.toList()
      ..sort((a, b) => NaturalSort.compareStrings(a.label, b.label));
    return result;
  }

  List<VideoFile> _matchingVideos(List<VideoFile> videos) {
    final query = _searchController.text.trim().toLowerCase();
    final matching = videos.where((video) {
      final label = _categoryLabel(video);
      final inCategory =
          _selectedCategory == null || label.toLowerCase() == _selectedCategory;
      final inSearch =
          query.isEmpty ||
          video.name.toLowerCase().contains(query) ||
          video.folderName.toLowerCase().contains(query) ||
          label.toLowerCase().contains(query);
      return inCategory && inSearch;
    }).toList();

    if (_selectedCategory == null) {
      matching.sort((a, b) {
        final newestFirst = b.modifiedAt.compareTo(a.modifiedAt);
        return newestFirst != 0 ? newestFirst : NaturalSort.compareVideos(a, b);
      });
    } else {
      matching.sort(NaturalSort.compareVideos);
    }
    return matching;
  }

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height * .82;
    return FutureBuilder<List<VideoFile>>(
      future: widget.videosFuture,
      builder: (context, snapshot) {
        final videos = snapshot.data ?? const <VideoFile>[];
        final categories = _categoriesFor(videos);
        final matchingVideos = _matchingVideos(videos);
        final loading = snapshot.connectionState != ConnectionState.done;

        return SizedBox(
          height: height,
          child: DecoratedBox(
            decoration: const BoxDecoration(
              color: NovaColors.surface,
              borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 20, 12, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Select Video for MP3',
                              style: TextStyle(
                                fontSize: 19,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(height: 4),
                            DecoratedBox(
                              decoration: BoxDecoration(
                                color: NovaColors.cyan.withValues(alpha: .12),
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 9,
                                  vertical: 4,
                                ),
                                child: Text(
                                  loading
                                      ? 'Loading videos…'
                                      : '${matchingVideos.length} ${matchingVideos.length == 1 ? 'video' : 'videos'}',
                                  style: const TextStyle(
                                    color: NovaColors.cyan,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Close',
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: TextField(
                    controller: _searchController,
                    onChanged: (_) => setState(() {}),
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(
                      hintText: 'Search videos or folders...',
                      hintStyle: const TextStyle(color: NovaColors.muted),
                      prefixIcon: const Icon(Icons.search_rounded),
                      suffixIcon: _searchController.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'Clear search',
                              onPressed: () {
                                _searchController.clear();
                                setState(() {});
                              },
                              icon: const Icon(Icons.close_rounded, size: 19),
                            ),
                      filled: true,
                      fillColor: NovaColors.surfaceElevated,
                      contentPadding: const EdgeInsets.symmetric(vertical: 13),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(15),
                        borderSide: const BorderSide(color: NovaColors.border),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(15),
                        borderSide: const BorderSide(color: NovaColors.border),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(15),
                        borderSide: BorderSide(
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  height: 42,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    children: [
                      _categoryChip(
                        label: 'All',
                        count: videos.length,
                        selected: _selectedCategory == null,
                        onTap: () => setState(() => _selectedCategory = null),
                      ),
                      for (final category in categories)
                        _categoryChip(
                          label: category.label,
                          count: category.count,
                          selected: _selectedCategory == category.key,
                          onTap: () =>
                              setState(() => _selectedCategory = category.key),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: loading
                      ? const Center(
                          child: CircularProgressIndicator(
                            color: NovaColors.cyan,
                          ),
                        )
                      : videos.isEmpty
                      ? _NoVideosState(onPickVideoFile: widget.onPickVideoFile)
                      : matchingVideos.isEmpty
                      ? _NoMatchesState(
                          onClear: () => setState(() {
                            _selectedCategory = null;
                            _searchController.clear();
                          }),
                        )
                      : ListView.separated(
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                          itemCount: matchingVideos.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 7),
                          itemBuilder: (context, index) => _VideoPickerRow(
                            video: matchingVideos[index],
                            folderLabel: _categoryLabel(matchingVideos[index]),
                            onTap: () => Navigator.of(
                              context,
                            ).pop(matchingVideos[index]),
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

  Widget _categoryChip({
    required String label,
    required int count,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final accent = Theme.of(context).colorScheme.primary;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: ChoiceChip(
        selected: selected,
        onSelected: (_) => onTap(),
        showCheckmark: false,
        selectedColor: accent,
        backgroundColor: NovaColors.surfaceElevated,
        side: BorderSide(color: selected ? accent : NovaColors.border),
        label: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 150),
          child: Text(
            '$label ($count)',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: selected ? NovaColors.black : NovaColors.text,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        visualDensity: VisualDensity.compact,
      ),
    );
  }
}

class _VideoCategory {
  const _VideoCategory({
    required this.key,
    required this.label,
    required this.count,
  });

  final String key;
  final String label;
  final int count;
}

class _VideoPickerRow extends StatelessWidget {
  const _VideoPickerRow({
    required this.video,
    required this.folderLabel,
    required this.onTap,
  });

  final VideoFile video;
  final String folderLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: NovaColors.surfaceElevated,
    borderRadius: BorderRadius.circular(15),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(15),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: NovaColors.cyan.withValues(alpha: .12),
                borderRadius: BorderRadius.circular(13),
              ),
              child: const Icon(
                Icons.video_file_rounded,
                color: NovaColors.cyan,
                size: 24,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    video.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      height: 1.2,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '$folderLabel  •  ${video.duration > Duration.zero ? formatDuration(video.duration) : 'Duration unknown'}  •  ${formatBytes(video.sizeBytes)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: NovaColors.muted,
                      fontSize: 10,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            const Icon(Icons.chevron_right_rounded, color: NovaColors.muted),
          ],
        ),
      ),
    ),
  );
}

class _NoVideosState extends StatelessWidget {
  const _NoVideosState({required this.onPickVideoFile});

  final VoidCallback onPickVideoFile;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.video_library_outlined,
            color: NovaColors.cyan,
            size: 42,
          ),
          const SizedBox(height: 12),
          const Text(
            'No videos available',
            style: TextStyle(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          const Text(
            'Browse your device to choose a video file.',
            textAlign: TextAlign.center,
            style: TextStyle(color: NovaColors.muted, fontSize: 12),
          ),
          const SizedBox(height: 14),
          FilledButton.tonalIcon(
            onPressed: onPickVideoFile,
            icon: const Icon(Icons.folder_open_rounded),
            label: const Text('Choose video file'),
          ),
        ],
      ),
    ),
  );
}

class _NoMatchesState extends StatelessWidget {
  const _NoMatchesState({required this.onClear});

  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.search_off_rounded,
            color: NovaColors.muted,
            size: 38,
          ),
          const SizedBox(height: 10),
          const Text(
            'No videos found',
            style: TextStyle(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 10),
          TextButton.icon(
            onPressed: onClear,
            icon: const Icon(Icons.filter_alt_off_rounded),
            label: const Text('Clear filters'),
          ),
        ],
      ),
    ),
  );
}
