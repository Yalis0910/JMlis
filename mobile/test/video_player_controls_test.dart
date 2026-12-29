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

  group('VideoProgressBar', () {
    testWidgets('tap directly seeks to tapped position without dragging', (tester) async {
      Duration? seeked;
      await tester.pumpWidget(
        CupertinoApp(
          home: Center(
            child: SizedBox(
              width: 200,
              child: VideoProgressBar(
                position: const Duration(seconds: 10),
                duration: const Duration(seconds: 100),
                buffered: const Duration(seconds: 50),
                onSeek: (target) => seeked = target,
              ),
            ),
          ),
        ),
      );

      final barTopLeft = tester.getTopLeft(find.byType(VideoProgressBar));
      await tester.tapAt(barTopLeft + const Offset(150, 15));
      await tester.pump();

      expect(seeked, isNotNull);
      expect(seeked!.inSeconds, closeTo(75, 2));
    });

    testWidgets('horizontal drag emits scrub start, update, and final seek', (tester) async {
      var started = false;
      final updates = <Duration>[];
      Duration? seeked;
      await tester.pumpWidget(
        CupertinoApp(
          home: Center(
            child: SizedBox(
              width: 200,
              child: VideoProgressBar(
                position: const Duration(seconds: 10),
                duration: const Duration(seconds: 100),
                onScrubStart: () => started = true,
                onScrubUpdate: updates.add,
                onSeek: (target) => seeked = target,
              ),
            ),
          ),
        ),
      );

      final barTopLeft = tester.getTopLeft(find.byType(VideoProgressBar));
      await tester.dragFrom(barTopLeft + const Offset(40, 15), const Offset(120, 0));
      await tester.pump();

      expect(started, isTrue);
      expect(updates, isNotEmpty);
      expect(seeked, isNotNull);
      expect(seeked!.inSeconds, closeTo(80, 3));
    });
  });

  group('VideoGestureOverlay extended gestures', () {
    testWidgets('dispatches horizontal drag, left/right vertical drag, and double-tap zones', (tester) async {
      tester.view.physicalSize = const Size(400, 300);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var leftSkip = 0;
      var rightSkip = 0;
      var centerToggle = 0;
      var hStarted = 0;
      var hDx = 0.0;
      var hEnded = 0;
      var leftVertDelta = 0.0;
      var rightVertDelta = 0.0;

      await tester.pumpWidget(
        CupertinoApp(
          home: SizedBox.expand(
            child: VideoGestureOverlay(
              onTap: () {},
              onDoubleTap: () => centerToggle++,
              onDoubleTapLeft: () => leftSkip++,
              onDoubleTapRight: () => rightSkip++,
              onLongPressStart: () {},
              onLongPressEnd: () {},
              onLongPressCancel: () {},
              onHorizontalDragStart: () => hStarted++,
              onHorizontalDragUpdate: (dx, _) => hDx += dx,
              onHorizontalDragEnd: () => hEnded++,
              onLeftVerticalDragUpdate: (d) => leftVertDelta += d,
              onRightVerticalDragUpdate: (d) => rightVertDelta += d,
            ),
          ),
        ),
      );

      // Left double tap
      await tester.tapAt(const Offset(40, 150));
      await tester.pump(kDoubleTapMinTime + const Duration(milliseconds: 20));
      await tester.tapAt(const Offset(40, 150));
      await tester.pump(kDoubleTapTimeout);
      expect(leftSkip, 1);

      // Right double tap
      await tester.tapAt(const Offset(360, 150));
      await tester.pump(kDoubleTapMinTime + const Duration(milliseconds: 20));
      await tester.tapAt(const Offset(360, 150));
      await tester.pump(kDoubleTapTimeout);
      expect(rightSkip, 1);

      // Center double tap
      await tester.tapAt(const Offset(200, 150));
      await tester.pump(kDoubleTapMinTime + const Duration(milliseconds: 20));
      await tester.tapAt(const Offset(200, 150));
      await tester.pump(kDoubleTapTimeout);
      expect(centerToggle, 1);

      // Horizontal drag
      await tester.dragFrom(const Offset(150, 150), const Offset(100, 0));
      await tester.pump();
      expect(hStarted, 1);
      expect(hDx, greaterThan(50));
      expect(hEnded, 1);

      // Left vertical drag UP -> positive brightness delta
      await tester.dragFrom(const Offset(80, 200), const Offset(0, -100));
      await tester.pump();
      expect(leftVertDelta, greaterThan(0));

      // Right vertical drag DOWN -> negative volume delta
      await tester.dragFrom(const Offset(320, 100), const Offset(0, 100));
      await tester.pump(kDoubleTapTimeout);
      expect(rightVertDelta, lessThan(0));
    });

    testWidgets('locked mode suppresses drags and double tap while allowing single tap', (tester) async {
      tester.view.physicalSize = const Size(400, 300);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var tapped = 0;
      var doubleTapped = 0;
      var hDragged = 0;
      var vDragged = 0;

      await tester.pumpWidget(
        CupertinoApp(
          home: SizedBox.expand(
            child: VideoGestureOverlay(
              locked: true,
              onTap: () => tapped++,
              onDoubleTap: () => doubleTapped++,
              onLongPressStart: () {},
              onLongPressEnd: () {},
              onLongPressCancel: () {},
              onHorizontalDragStart: () => hDragged++,
              onLeftVerticalDragUpdate: (_) => vDragged++,
              onRightVerticalDragUpdate: (_) => vDragged++,
            ),
          ),
        ),
      );

      await tester.tapAt(const Offset(200, 150));
      await tester.pump(kDoubleTapTimeout);
      expect(tapped, 1);

      await tester.dragFrom(const Offset(150, 150), const Offset(100, 0));
      await tester.dragFrom(const Offset(80, 200), const Offset(0, -100));
      await tester.pump();
      expect(doubleTapped, 0);
      expect(hDragged, 0);
      expect(vDragged, 0);
    });
  });

  group('VideoPlayerErrorHelper', () {
    test('classifies non-fatal audio device messages as nonFatalAudioDevice', () {
      const nonFatalSamples = [
        'Could not open/initialize audio device -> no sound.',
        '  COULD NOT OPEN/INITIALIZE AUDIO DEVICE -> NO SOUND.  ',
        "Failed to initialize audio driver 'wasapi'",
        'Failed to open audio device',
        'Cannot open audio device',
        'Error opening audio device',
        'No audio output driver found',
      ];
      for (final sample in nonFatalSamples) {
        expect(
          VideoPlayerErrorHelper.classify(sample),
          VideoPlayerErrorKind.nonFatalAudioDevice,
          reason: 'Expected nonFatalAudioDevice for: $sample',
        );
      }
    });

    test('classifies real playback failures as fatal', () {
      const fatalSamples = [
        'Failed to open http://127.0.0.1:8080/s/tok/index.m3u8',
        'Failed to recognize file format.',
        'HTTP error 403 Forbidden',
        'Connection refused',
      ];
      for (final sample in fatalSamples) {
        expect(
          VideoPlayerErrorHelper.classify(sample),
          VideoPlayerErrorKind.fatal,
          reason: 'Expected fatal for: $sample',
        );
      }
    });

    test('clears player-stream error only when playback actively advances > 500ms', () {
      expect(
        VideoPlayerErrorHelper.shouldClearErrorOnPlaybackProgress(
          hasError: true,
          errorFromPlayerStream: true,
          playing: true,
          loading: false,
          hasSource: true,
          duration: const Duration(seconds: 120),
          errorAtPosition: const Duration(seconds: 1),
          currentPosition: const Duration(milliseconds: 1501),
        ),
        isTrue,
      );

      // Exactly 500ms is not strictly greater than threshold.
      expect(
        VideoPlayerErrorHelper.shouldClearErrorOnPlaybackProgress(
          hasError: true,
          errorFromPlayerStream: true,
          playing: true,
          loading: false,
          hasSource: true,
          duration: const Duration(seconds: 120),
          errorAtPosition: const Duration(seconds: 1),
          currentPosition: const Duration(milliseconds: 1500),
        ),
        isFalse,
      );

      // Position reset backwards to zero must not clear error.
      expect(
        VideoPlayerErrorHelper.shouldClearErrorOnPlaybackProgress(
          hasError: true,
          errorFromPlayerStream: true,
          playing: true,
          loading: false,
          hasSource: true,
          duration: const Duration(seconds: 120),
          errorAtPosition: const Duration(seconds: 5),
          currentPosition: Duration.zero,
        ),
        isFalse,
      );

      // Dart-side errors must not be auto-cleared.
      expect(
        VideoPlayerErrorHelper.shouldClearErrorOnPlaybackProgress(
          hasError: true,
          errorFromPlayerStream: false,
          playing: true,
          loading: false,
          hasSource: true,
          duration: const Duration(seconds: 120),
          errorAtPosition: Duration.zero,
          currentPosition: const Duration(seconds: 5),
        ),
        isFalse,
      );

      // Paused, loading, missing source, or zero duration must not clear error.
      expect(
        VideoPlayerErrorHelper.shouldClearErrorOnPlaybackProgress(
          hasError: true,
          errorFromPlayerStream: true,
          playing: false,
          loading: false,
          hasSource: true,
          duration: const Duration(seconds: 120),
          errorAtPosition: Duration.zero,
          currentPosition: const Duration(seconds: 5),
        ),
        isFalse,
      );
      expect(
        VideoPlayerErrorHelper.shouldClearErrorOnPlaybackProgress(
          hasError: true,
          errorFromPlayerStream: true,
          playing: true,
          loading: true,
          hasSource: true,
          duration: const Duration(seconds: 120),
          errorAtPosition: Duration.zero,
          currentPosition: const Duration(seconds: 5),
        ),
        isFalse,
      );
      expect(
        VideoPlayerErrorHelper.shouldClearErrorOnPlaybackProgress(
          hasError: true,
          errorFromPlayerStream: true,
          playing: true,
          loading: false,
          hasSource: false,
          duration: const Duration(seconds: 120),
          errorAtPosition: Duration.zero,
          currentPosition: const Duration(seconds: 5),
        ),
        isFalse,
      );
      expect(
        VideoPlayerErrorHelper.shouldClearErrorOnPlaybackProgress(
          hasError: true,
          errorFromPlayerStream: true,
          playing: true,
          loading: false,
          hasSource: true,
          duration: Duration.zero,
          errorAtPosition: Duration.zero,
          currentPosition: const Duration(seconds: 5),
        ),
        isFalse,
      );
      expect(
        VideoPlayerErrorHelper.shouldClearErrorOnPlaybackProgress(
          hasError: false,
          errorFromPlayerStream: true,
          playing: true,
          loading: false,
          hasSource: true,
          duration: const Duration(seconds: 120),
          errorAtPosition: Duration.zero,
          currentPosition: const Duration(seconds: 5),
        ),
        isFalse,
      );
    });

    test('does not clear mid-playback error while buffered cache drains', () {
      // Buffer had 10s ahead when error happened; playback advanced 2s from buffer only.
      expect(
        VideoPlayerErrorHelper.shouldClearErrorOnPlaybackProgress(
          hasError: true,
          errorFromPlayerStream: true,
          playing: true,
          loading: false,
          hasSource: true,
          duration: const Duration(seconds: 120),
          errorAtPosition: const Duration(seconds: 10),
          currentPosition: const Duration(seconds: 12),
          errorAtBuffered: const Duration(seconds: 20),
          currentBuffered: const Duration(seconds: 20),
        ),
        isFalse,
      );

      // Once buffer itself grows > 500ms past errorAtBuffered, recovery is real.
      expect(
        VideoPlayerErrorHelper.shouldClearErrorOnPlaybackProgress(
          hasError: true,
          errorFromPlayerStream: true,
          playing: true,
          loading: false,
          hasSource: true,
          duration: const Duration(seconds: 120),
          errorAtPosition: const Duration(seconds: 10),
          currentPosition: const Duration(seconds: 12),
          errorAtBuffered: const Duration(seconds: 20),
          currentBuffered: const Duration(seconds: 21),
        ),
        isTrue,
      );
    });
  });

  testWidgets('VideoProgressBar invokes onScrubCancel when disabled mid-drag', (tester) async {
    var cancelled = 0;
    final enabledNotifier = ValueNotifier<bool>(true);
    addTearDown(enabledNotifier.dispose);

    await tester.pumpWidget(
      CupertinoApp(
        home: Center(
          child: SizedBox(
            width: 300,
            child: ValueListenableBuilder<bool>(
              valueListenable: enabledNotifier,
              builder: (_, enabled, __) => VideoProgressBar(
                position: const Duration(seconds: 10),
                duration: const Duration(seconds: 100),
                enabled: enabled,
                onScrubCancel: () => cancelled++,
                onSeek: (_) {},
              ),
            ),
          ),
        ),
      ),
    );

    final gesture = await tester.startGesture(tester.getCenter(find.byType(VideoProgressBar)));
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump();

    enabledNotifier.value = false;
    await tester.pump();
    await tester.pump();
    await gesture.up();

    expect(cancelled, 1);
  });

  testWidgets('VideoGestureOverlay finishes active horizontal drag when locked mid-gesture', (tester) async {
    tester.view.physicalSize = const Size(400, 300);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    var hEnded = 0;
    final lockedNotifier = ValueNotifier<bool>(false);
    addTearDown(lockedNotifier.dispose);

    await tester.pumpWidget(
      CupertinoApp(
        home: SizedBox.expand(
          child: ValueListenableBuilder<bool>(
            valueListenable: lockedNotifier,
            builder: (_, locked, __) => VideoGestureOverlay(
              locked: locked,
              onTap: () {},
              onDoubleTap: () {},
              onLongPressStart: () {},
              onLongPressEnd: () {},
              onLongPressCancel: () {},
              onHorizontalDragStart: () {},
              onHorizontalDragUpdate: (_, __) {},
              onHorizontalDragEnd: () => hEnded++,
            ),
          ),
        ),
      ),
    );

    final gesture = await tester.startGesture(const Offset(150, 150));
    await gesture.moveBy(const Offset(40, 0));
    await tester.pump();

    lockedNotifier.value = true;
    await tester.pump();
    await gesture.up();
    await tester.pump(kDoubleTapTimeout);

    expect(hEnded, 1);
  });

  test('VideoBrightnessController ignores loadInitial after user adjustment and reset is safe', () async {
    final ctrl = VideoBrightnessController();
    await ctrl.setBrightness(0.42);
    await ctrl.loadInitial();
    expect(ctrl.value, closeTo(0.42, 0.001));
    await ctrl.reset();
    await ctrl.setBrightness(0.9);
    // Once disposed via reset(), further writes are ignored.
    expect(ctrl.value, closeTo(0.42, 0.001));
  });
}
