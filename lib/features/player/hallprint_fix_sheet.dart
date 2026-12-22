import 'dart:async';

import 'package:flutter/material.dart';

import 'hallprint_fix_controller.dart';

class HallprintFixSheet extends StatelessWidget {
  const HallprintFixSheet({super.key, required this.controller});

  final HallprintFixController controller;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<HallprintFixState>(
      valueListenable: controller.state,
      builder: (context, state, _) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 22),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'CAM / Hallprint Fix',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () => unawaited(controller.reset()),
                      icon: const Icon(Icons.restart_alt_rounded, size: 19),
                      label: const Text('Reset / Turn Off'),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  'Optional live audio and picture adjustments. Playback stays active.',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: .72),
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 10),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: state.enabled,
                  title: const Text(
                    'Hallprint Fix',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: const Text('Master switch · Off by default'),
                  secondary: const Icon(Icons.auto_fix_high_rounded),
                  onChanged: (value) => unawaited(controller.setEnabled(value)),
                ),
                const Divider(height: 12),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: state.hallNoiseCleanerEnabled,
                  title: const Text('Hall Noise & Voice Cleaner'),
                  subtitle: const Text(
                    'Reduce rumble and hiss; clarify dialogue',
                  ),
                  secondary: const Icon(Icons.graphic_eq_rounded),
                  onChanged: state.enabled
                      ? (value) => unawaited(
                          controller.setHallNoiseCleanerEnabled(value),
                        )
                      : null,
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: state.screamLimiterEnabled,
                  title: const Text('Scream & Crowd Limiter'),
                  subtitle: const Text('Compress sudden loud peaks'),
                  secondary: const Icon(Icons.volume_down_rounded),
                  onChanged: state.enabled
                      ? (value) =>
                            unawaited(controller.setScreamLimiterEnabled(value))
                      : null,
                ),
                const Divider(height: 12),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: state.darkSceneClarityEnabled,
                  title: const Text('Dark Scene Clarity'),
                  subtitle: const Text(
                    'GPU picture boost; restores prior picture values when off',
                  ),
                  secondary: const Icon(Icons.brightness_6_rounded),
                  onChanged: state.enabled
                      ? (value) => unawaited(
                          controller.setDarkSceneClarityEnabled(value),
                        )
                      : null,
                ),
                if (state.audioStatus != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    state.audioStatus!,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: .78),
                      fontSize: 12,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
