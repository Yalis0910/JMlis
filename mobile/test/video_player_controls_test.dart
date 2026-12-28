import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/plugins/models/plugin_models.dart';
import 'package:jmlis/presentation/plugins/video_player_screen.dart';

void main() {
  group('VideoPlayerScreen playback speed config', () {
    test('supports speeds up to 3.0x', () {
      expect(
        VideoPlayerScreen.supportedSpeeds,
        const [0.75, 1.0, 1.25, 1.5, 2.0, 2.5, 3.0],
      );
      expect(VideoPlayerScreen.supportedSpeeds.last, 3.0);
      expect(VideoPlayerScreen.longPressBoostRate, 2.0);
    });
  });

  group('VideoLongPressBoostHelper', () {
    test('allows boost when playing below 2.0x and restores base rate', () {
      for (final rate in [0.75, 1.0, 1.25, 1.5]) {
        expect(
          VideoLongPressBoostHelper.canStartBoost(
            loading: false,
            hasError: false,
            hasSource: true,
            playing: true,
            alreadyBoosting: false,
            baseRate: rate,
          ),
          isTrue,
          reason: 'Expected boost to be allowed at ${rate}x',
        );
        expect(
          VideoLongPressBoostHelper.targetRate(baseRate: rate, boosting: true),
          2.0,
        );
        expect(
          VideoLongPressBoostHelper.targetRate(baseRate: rate, boosting: false),
          rate,
        );
      }
    });

    test('disallows boost when base rate is already >= 2.0x', () {
      for (final rate in [2.0, 2.5, 3.0]) {
        expect(
          VideoLongPressBoostHelper.canStartBoost(
            loading: false,
            hasError: false,
            hasSource: true,
            playing: true,
            alreadyBoosting: false,
            baseRate: rate,
          ),
          isFalse,
          reason: 'Expected boost to be disallowed at ${rate}x',
        );
      }
    });

    test('disallows boost when paused, loading, errored, missing source, or boosting', () {
      expect(
        VideoLongPressBoostHelper.canStartBoost(
          loading: false,
          hasError: false,
          hasSource: true,
          playing: false,
          alreadyBoosting: false,
          baseRate: 1.0,
        ),
        isFalse,
      );
      expect(
        VideoLongPressBoostHelper.canStartBoost(
          loading: true,
          hasError: false,
          hasSource: true,
          playing: true,
          alreadyBoosting: false,
          baseRate: 1.0,
        ),
        isFalse,
      );
      expect(
        VideoLongPressBoostHelper.canStartBoost(
          loading: false,
          hasError: true,
          hasSource: true,
          playing: true,
          alreadyBoosting: false,
          baseRate: 1.0,
        ),
        isFalse,
      );
      expect(
        VideoLongPressBoostHelper.canStartBoost(
          loading: false,
          hasError: false,
          hasSource: false,
          playing: true,
          alreadyBoosting: false,
          baseRate: 1.0,
        ),
        isFalse,
      );
      expect(
        VideoLongPressBoostHelper.canStartBoost(
          loading: false,
          hasError: false,
          hasSource: true,
          playing: true,
          alreadyBoosting: true,
          baseRate: 1.0,
        ),
        isFalse,
      );
    });
  });

  group('VideoGestureOverlay', () {
    Widget buildOverlay({
      required VoidCallback onTap,
      required VoidCallback onDoubleTap,
      required VoidCallback onLongPressStart,
      required VoidCallback onLongPressEnd,
      required VoidCallback onLongPressCancel,
    }) {
      return CupertinoApp(
        home: SizedBox.expand(
          child: VideoGestureOverlay(
            onTap: onTap,
            onDoubleTap: onDoubleTap,
            onLongPressStart: onLongPressStart,
            onLongPressEnd: onLongPressEnd,
            onLongPressCancel: onLongPressCancel,
          ),
        ),
      );
    }

    testWidgets('single tap invokes onTap only after double-tap timeout', (tester) async {
      final events = <String>[];
      await tester.pumpWidget(
        buildOverlay(
          onTap: () => events.add('tap'),
          onDoubleTap: () => events.add('doubleTap'),
          onLongPressStart: () => events.add('longStart'),
          onLongPressEnd: () => events.add('longEnd'),
          onLongPressCancel: () => events.add('longCancel'),
        ),
      );

      await tester.tapAt(const Offset(200, 200));
      await tester.pump(kDoubleTapTimeout);

      // LongPressGestureRecognizer fires onLongPressCancel when a tap ends
      // before the long-press timeout; handler is a no-op when not boosting.
      expect(events.where((e) => e != 'longCancel'), ['tap']);
    });

    testWidgets('double tap invokes onDoubleTap and does not invoke onTap', (tester) async {
      final events = <String>[];
      await tester.pumpWidget(
        buildOverlay(
          onTap: () => events.add('tap'),
          onDoubleTap: () => events.add('doubleTap'),
          onLongPressStart: () => events.add('longStart'),
          onLongPressEnd: () => events.add('longEnd'),
          onLongPressCancel: () => events.add('longCancel'),
        ),
      );

      await tester.tapAt(const Offset(200, 200));
      await tester.pump(kDoubleTapMinTime + const Duration(milliseconds: 20));
      await tester.tapAt(const Offset(200, 200));
      await tester.pump(kDoubleTapTimeout);

      expect(events.where((e) => e != 'longCancel'), ['doubleTap']);
    });

    testWidgets('long press start and release invoke start then end', (tester) async {
      final events = <String>[];
      await tester.pumpWidget(
        buildOverlay(
          onTap: () => events.add('tap'),
          onDoubleTap: () => events.add('doubleTap'),
          onLongPressStart: () => events.add('longStart'),
          onLongPressEnd: () => events.add('longEnd'),
          onLongPressCancel: () => events.add('longCancel'),
        ),
      );

      final gesture = await tester.startGesture(const Offset(200, 200));
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      expect(events, ['longStart']);

      await gesture.up();
      await tester.pump();
      expect(events, ['longStart', 'longEnd']);
    });

    testWidgets('cancelled long press invokes onLongPressCancel', (tester) async {
      final events = <String>[];
      await tester.pumpWidget(
        buildOverlay(
          onTap: () => events.add('tap'),
          onDoubleTap: () => events.add('doubleTap'),
          onLongPressStart: () => events.add('longStart'),
          onLongPressEnd: () => events.add('longEnd'),
          onLongPressCancel: () => events.add('longCancel'),
        ),
      );

      final gesture = await tester.startGesture(const Offset(200, 200));
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      expect(events, ['longStart']);

      await gesture.cancel();
      await tester.pump();
      expect(events, ['longStart', 'longCancel']);
    });
  });

  group('PluginVideoSource preferred selection', () {
    test('parses preferred flag and picks preferred quality over first source', () {
      final s1080 = PluginVideoSource.fromJson({
        'quality': '1080',
        'label': '1080P',
        'url': 'https://cdn.example.com/1080.mp4',
        'format': 'mp4',
      });
      final s720 = PluginVideoSource.fromJson({
        'quality': '720',
        'label': '720P',
        'url': 'https://cdn.example.com/720.mp4',
        'format': 'mp4',
        'preferred': true,
      });
      expect(s1080.preferred, isFalse);
      expect(s720.preferred, isTrue);

      final picked = VideoPlayerScreen.selectInitialSource([s1080, s720]);
      expect(picked.quality, '720');
    });

    test('falls back to first source when none marked preferred', () {
      final first = PluginVideoSource.fromJson({
        'quality': '1080',
        'label': '1080P',
        'url': 'https://cdn.example.com/1080.mp4',
        'format': 'mp4',
      });
      final second = PluginVideoSource.fromJson({
        'quality': '480',
        'label': '480P',
        'url': 'https://cdn.example.com/480.mp4',
        'format': 'mp4',
      });
      expect(VideoPlayerScreen.selectInitialSource([first, second]).quality, '1080');
    });
  });
}
