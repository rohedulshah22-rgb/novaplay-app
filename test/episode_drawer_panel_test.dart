import 'package:flutter_test/flutter_test.dart';
import 'package:novaplay/widgets/episode_drawer_panel.dart';

void main() {
  group('episode drawer natural sorting', () {
    test('orders Episode 2 before Episode 10', () {
      expect(
        compareEpisodeNames('Episode 2.mkv', 'Episode 10.mkv'),
        lessThan(0),
      );
    });

    test('orders S01E02 before S01E10', () {
      expect(
        compareEpisodeNames('Series S01E02.mkv', 'Series S01E10.mkv'),
        lessThan(0),
      );
    });

    test('cleans separator characters and the extension', () {
      expect(cleanEpisodeName('Series.Episode_02.mkv'), 'Series Episode 02');
    });
  });
}
