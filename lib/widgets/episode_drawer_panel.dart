import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

// This project intentionally uses the Material exports provided by Flutter.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../features/media/domain/video_file.dart';

String cleanEpisodeName(String fileName) => p
    .basenameWithoutExtension(fileName)
    .replaceAll(RegExp(r'[._]+'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// Compares episode names naturally, so numeric runs sort by value, not text.
int compareEpisodeNames(String first, String second) {
  final a = cleanEpisodeName(first).toLowerCase();
  final b = cleanEpisodeName(second).toLowerCase();
  final aParts = RegExp(r'\d+|\D+').allMatches(a).map((m) => m[0]!).toList();
  final bParts = RegExp(r'\d+|\D+').allMatches(b).map((m) => m[0]!).toList();
  final sharedLength = math.min(aParts.length, bParts.length);

  for (var index = 0; index < sharedLength; index++) {
    final left = aParts[index];
    final right = bParts[index];
    final leftIsNumber = RegExp(r'^\d+$').hasMatch(left);
    final rightIsNumber = RegExp(r'^\d+$').hasMatch(right);
    int comparison;
    if (leftIsNumber && rightIsNumber) {
      final normalizedLeft = left.replaceFirst(RegExp(r'^0+(?=\d)'), '');
      final normalizedRight = right.replaceFirst(RegExp(r'^0+(?=\d)'), '');
      comparison = normalizedLeft.length.compareTo(normalizedRight.length);
      if (comparison == 0) {
        comparison = normalizedLeft.compareTo(normalizedRight);
      }
      if (comparison == 0) {
        comparison = left.length.compareTo(right.length);
      }
    } else {
      comparison = left.compareTo(right);
    }
    if (comparison != 0) {
      return comparison;
    }
  }
  return aParts.length.compareTo(bParts.length);
}

const _episodeVideoExtensions = {
  'mp4',
  'mkv',
  'avi',
  'mov',
  'webm',
  'flv',
  'ts',
  'm4v',
  '3gp',
};

String? _localParentDirectory(String path) {
  if (path.isEmpty || path.contains('://')) return null;
  try {
    return p.normalize(p.absolute(p.dirname(path)));
  } catch (_) {
    return null;
  }
}

Future<List<VideoFile>> loadSameFolderEpisodes(
  VideoFile current,
  Iterable<VideoFile> available,
) async {
  final parent = _localParentDirectory(current.path);
  final siblings = available
      .where(
        (item) => parent != null && _localParentDirectory(item.path) == parent,
      )
      .toList();
  if (siblings.length > 1) {
    siblings.sort((a, b) => compareEpisodeNames(a.name, b.name));
    return siblings;
  }
  if (parent == null) return siblings.isEmpty ? [current] : siblings;

  final entries = <String, VideoFile>{
    for (final item in siblings) item.path: item,
  };
  try {
    await for (final entity in Directory(parent).list(followLinks: false)) {
      if (entity is! File) continue;
      final extension = p
          .extension(entity.path)
          .replaceFirst('.', '')
          .toLowerCase();
      if (!_episodeVideoExtensions.contains(extension)) continue;
      try {
        final stat = await entity.stat();
        entries[entity.path] =
            entries[entity.path] ??
            VideoFile(
              id: entity.path,
              path: entity.path,
              name: p.basename(entity.path),
              sizeBytes: stat.size,
              modifiedAt: stat.modified,
            );
      } catch (_) {
        // A file can disappear or become unreadable while the folder is scanned.
      }
    }
  } catch (_) {
    // Keep any readable queue entries if this folder cannot be scanned.
  }
  entries.putIfAbsent(current.path, () => current);
  final episodes = entries.values.toList()
    ..sort((a, b) => compareEpisodeNames(a.name, b.name));
  return episodes;
}

class EpisodeDrawerPanel extends StatefulWidget {
  const EpisodeDrawerPanel({
    super.key,
    required this.folderName,
    required this.episodes,
    required this.currentPath,
    required this.loading,
    required this.onDismiss,
    required this.onSelect,
  });

  final String folderName;
  final List<VideoFile> episodes;
  final String currentPath;
  final bool loading;
  final VoidCallback onDismiss;
  final Future<void> Function(VideoFile episode) onSelect;

  @override
  State<EpisodeDrawerPanel> createState() => _EpisodeDrawerPanelState();
}

class _EpisodeDrawerPanelState extends State<EpisodeDrawerPanel> {
  static const _animationDuration = Duration(milliseconds: 240);
  static const _rowExtent = 74.0;
  final ScrollController _scrollController = ScrollController();
  bool _visible = false;
  bool _closing = false;

  List<VideoFile> get _sortedEpisodes =>
      widget.episodes.toList()
        ..sort((a, b) => compareEpisodeNames(a.name, b.name));

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _visible = true);
      _scheduleCurrentEpisodeScroll();
    });
  }

  @override
  void didUpdateWidget(covariant EpisodeDrawerPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.episodes != widget.episodes ||
        oldWidget.currentPath != widget.currentPath ||
        oldWidget.loading != widget.loading) {
      _scheduleCurrentEpisodeScroll();
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _scheduleCurrentEpisodeScroll() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.loading || !_scrollController.hasClients) return;
      final episodes = _sortedEpisodes;
      final index = episodes.indexWhere(
        (episode) => episode.path == widget.currentPath,
      );
      if (index < 0) return;
      final position = _scrollController.position;
      final target = (index * _rowExtent)
          .clamp(0.0, position.maxScrollExtent)
          .toDouble();
      if ((position.pixels - target).abs() < 1) return;
      _scrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    });
  }

  Future<void> _dismiss() async {
    if (_closing) return;
    _closing = true;
    setState(() => _visible = false);
    await Future<void>.delayed(_animationDuration);
    if (mounted) widget.onDismiss();
  }

  void _select(VideoFile episode) {
    if (_closing) return;
    if (episode.path == widget.currentPath) {
      _dismiss();
      return;
    }
    _closing = true;
    setState(() => _visible = false);
    unawaited(widget.onSelect(episode));
  }

  @override
  Widget build(BuildContext context) {
    final episodes = _sortedEpisodes;
    final width = math.min(340.0, MediaQuery.sizeOf(context).width * .9);

    return Positioned.fill(
      child: Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _dismiss,
            child: ColoredBox(color: Colors.black.withValues(alpha: .38)),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: AnimatedSlide(
              offset: _visible ? Offset.zero : const Offset(1, 0),
              duration: _animationDuration,
              curve: Curves.easeOutCubic,
              child: SizedBox(
                width: width,
                height: double.infinity,
                child: SafeArea(
                  left: false,
                  child: Material(
                    color: Colors.black.withValues(alpha: .84),
                    elevation: 18,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(18, 14, 10, 12),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      widget.folderName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: Colors.white.withValues(
                                          alpha: .68,
                                        ),
                                        fontSize: 12,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      'Episodes (${widget.loading ? '…' : episodes.length})',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 19,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                tooltip: 'Close episodes',
                                onPressed: _dismiss,
                                icon: const Icon(Icons.close_rounded),
                              ),
                            ],
                          ),
                        ),
                        Divider(
                          height: 1,
                          color: Colors.white.withValues(alpha: .14),
                        ),
                        Expanded(
                          child: widget.loading
                              ? const Center(child: CircularProgressIndicator())
                              : episodes.isEmpty
                              ? Center(
                                  child: Padding(
                                    padding: const EdgeInsets.all(24),
                                    child: Text(
                                      'No episodes found in this folder.',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: Colors.white.withValues(
                                          alpha: .72,
                                        ),
                                      ),
                                    ),
                                  ),
                                )
                              : ListView.builder(
                                  controller: _scrollController,
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 8,
                                  ),
                                  itemExtent: _rowExtent,
                                  itemCount: episodes.length,
                                  itemBuilder: (context, index) {
                                    final episode = episodes[index];
                                    final isCurrent =
                                        episode.path == widget.currentPath;
                                    return _EpisodeRow(
                                      index: index + 1,
                                      episode: episode,
                                      isCurrent: isCurrent,
                                      onTap: () => _select(episode),
                                    );
                                  },
                                ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EpisodeRow extends StatelessWidget {
  const _EpisodeRow({
    required this.index,
    required this.episode,
    required this.isCurrent,
    required this.onTap,
  });

  final int index;
  final VideoFile episode;
  final bool isCurrent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final title = cleanEpisodeName(episode.name);
    final sizeLabel = _formatFileSize(episode.sizeBytes);
    return Material(
      color: isCurrent ? accent.withValues(alpha: .18) : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Row(
            children: [
              SizedBox(
                width: 34,
                child: Text(
                  index.toString().padLeft(2, '0'),
                  style: TextStyle(
                    color: isCurrent ? accent : Colors.white54,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title.isEmpty ? episode.name : title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: isCurrent
                            ? Colors.white
                            : Colors.white.withValues(alpha: .9),
                        fontSize: 13,
                        fontWeight: isCurrent
                            ? FontWeight.w700
                            : FontWeight.w500,
                      ),
                    ),
                    if (sizeLabel.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          sizeLabel,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: .5),
                            fontSize: 10,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (isCurrent) ...[
                const SizedBox(width: 6),
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: .24),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    child: Text(
                      'Now Playing',
                      style: TextStyle(
                        color: accent,
                        fontSize: 9,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

String _formatFileSize(int bytes) {
  if (bytes <= 0) return '';
  if (bytes >= 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }
  if (bytes >= 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / 1024).toStringAsFixed(0)} KB';
}
