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

    test('clears mid-playback error when video is fully buffered and playback advances', () {
      expect(
        VideoPlayerErrorHelper.shouldClearErrorOnPlaybackProgress(
          hasError: true,
          errorFromPlayerStream: true,
          playing: true,
          loading: false,
          hasSource: true,
          duration: const Duration(seconds: 120),
          errorAtPosition: const Duration(seconds: 10),
          currentPosition: const Duration(seconds: 11),
          errorAtBuffered: const Duration(seconds: 119),
          currentBuffered: const Duration(seconds: 119),
        ),
        isTrue,
      );
      expect(
        VideoPlayerErrorHelper.isFullyBuffered(
          duration: const Duration(seconds: 120),
          buffered: const Duration(seconds: 118),
        ),
        isTrue,
      );
      expect(
        VideoPlayerErrorHelper.isFullyBuffered(
          duration: const Duration(seconds: 120),
          buffered: const Duration(seconds: 117),
        ),
        isFalse,
      );
    });

    test('defers stream errors only after media metadata is loaded', () {
      expect(
        VideoPlayerErrorHelper.shouldDeferStreamError(
          duration: const Duration(seconds: 60),
          loading: false,
          hasSource: true,
        ),
        isTrue,
      );
      expect(
        VideoPlayerErrorHelper.shouldDeferStreamError(
          duration: Duration.zero,
          loading: false,
          hasSource: true,
        ),
        isFalse,
      );
      expect(
        VideoPlayerErrorHelper.shouldDeferStreamError(
          duration: const Duration(seconds: 60),
          loading: true,
          hasSource: true,
        ),
        isFalse,
      );
      expect(
        VideoPlayerErrorHelper.shouldDeferStreamError(
          duration: const Duration(seconds: 60),
          loading: false,
          hasSource: false,
        ),
        isFalse,
      );
    });

    test('discards pending error on buffer growth, catching up past buffer, or fully buffered advance', () {
      // Fresh buffer fetched after error -> discard even if position hasn't moved yet.
      expect(
        VideoPlayerErrorHelper.shouldDiscardPendingError(
          duration: const Duration(seconds: 120),
          errorAtPosition: const Duration(seconds: 10),
          currentPosition: const Duration(seconds: 10),
          errorAtBuffered: const Duration(seconds: 20),
          currentBuffered: const Duration(seconds: 21),
        ),
        isTrue,
      );
      // Draining partial buffer without new buffer data -> keep pending.
      expect(
        VideoPlayerErrorHelper.shouldDiscardPendingError(
          duration: const Duration(seconds: 120),
          errorAtPosition: const Duration(seconds: 10),
          currentPosition: const Duration(seconds: 12),
          errorAtBuffered: const Duration(seconds: 20),
          currentBuffered: const Duration(seconds: 20),
        ),
        isFalse,
      );
      // Playback passed the buffered mark -> discard.
      expect(
        VideoPlayerErrorHelper.shouldDiscardPendingError(
          duration: const Duration(seconds: 120),
          errorAtPosition: const Duration(seconds: 10),
          currentPosition: const Duration(seconds: 21),
          errorAtBuffered: const Duration(seconds: 20),
          currentBuffered: const Duration(seconds: 20),
        ),
        isTrue,
      );
      // Fully buffered and playback advanced > 500ms -> discard.
      expect(
        VideoPlayerErrorHelper.shouldDiscardPendingError(
          duration: const Duration(seconds: 120),
          errorAtPosition: const Duration(seconds: 10),
          currentPosition: const Duration(seconds: 11),
          errorAtBuffered: const Duration(seconds: 119),
          currentBuffered: const Duration(seconds: 119),
        ),
        isTrue,
      );
      // Zero duration -> do not discard.
      expect(
        VideoPlayerErrorHelper.shouldDiscardPendingError(
          duration: Duration.zero,
          errorAtPosition: Duration.zero,
          currentPosition: const Duration(seconds: 5),
          errorAtBuffered: Duration.zero,
          currentBuffered: const Duration(seconds: 10),
        ),
        isFalse,
      );
    });

    test('promotes pending error only after stall threshold while actively playing', () {
      expect(
        VideoPlayerErrorHelper.shouldPromotePendingError(
          hasPendingError: true,
          playing: true,
          loading: false,
          hasSource: true,
          scrubbing: false,
          horizontalSeeking: false,
          elapsedSinceProgress: const Duration(seconds: 3),
        ),
        isTrue,
      );
      expect(
        VideoPlayerErrorHelper.shouldPromotePendingError(
          hasPendingError: true,
          playing: true,
          loading: false,
          hasSource: true,
          scrubbing: false,
          horizontalSeeking: false,
          elapsedSinceProgress: const Duration(milliseconds: 2999),
        ),
        isFalse,
      );
      expect(
        VideoPlayerErrorHelper.shouldPromotePendingError(
          hasPendingError: true,
          playing: false,
          loading: false,
          hasSource: true,
          scrubbing: false,
          horizontalSeeking: false,
          elapsedSinceProgress: const Duration(seconds: 10),
        ),
        isFalse,
      );
      expect(
        VideoPlayerErrorHelper.shouldPromotePendingError(
          hasPendingError: true,
          playing: true,
          loading: false,
          hasSource: true,
          scrubbing: true,
          horizontalSeeking: false,
          elapsedSinceProgress: const Duration(seconds: 10),
        ),
        isFalse,
      );
      expect(
        VideoPlayerErrorHelper.shouldPromotePendingError(
          hasPendingError: true,
          playing: true,
          loading: false,
          hasSource: true,
          scrubbing: false,
          horizontalSeeking: true,
          elapsedSinceProgress: const Duration(seconds: 10),
        ),
        isFalse,
      );
    });

    test('isPrematureCompletion distinguishes early EOF from normal completion', () {
      expect(
        VideoPlayerErrorHelper.isPrematureCompletion(
          duration: const Duration(seconds: 120),
          position: const Duration(seconds: 45),
        ),
        isTrue,
      );
      expect(
        VideoPlayerErrorHelper.isPrematureCompletion(
          duration: const Duration(seconds: 120),
          position: const Duration(seconds: 118),
        ),
        isFalse,
      );
      expect(
        VideoPlayerErrorHelper.isPrematureCompletion(
          duration: const Duration(seconds: 4),
          position: const Duration(seconds: 1),
        ),
        isFalse,
      );
    });

    test('computeRetrySeekPosition chooses best resume position and clamps near EOF', () {
      expect(
        VideoPlayerErrorHelper.computeRetrySeekPosition(
          currentPosition: const Duration(seconds: 30),
          errorAtPosition: const Duration(seconds: 25),
          lastResumePosition: const Duration(seconds: 20),
          duration: const Duration(seconds: 120),
        ),
        const Duration(seconds: 30),
      );
      expect(
        VideoPlayerErrorHelper.computeRetrySeekPosition(
          currentPosition: Duration.zero,
          errorAtPosition: const Duration(seconds: 25),
          lastResumePosition: const Duration(seconds: 20),
          duration: const Duration(seconds: 120),
        ),
        const Duration(seconds: 25),
      );
      expect(
        VideoPlayerErrorHelper.computeRetrySeekPosition(
          currentPosition: Duration.zero,
          errorAtPosition: Duration.zero,
          lastResumePosition: const Duration(seconds: 20),
          duration: const Duration(seconds: 120),
        ),
        const Duration(seconds: 20),
      );
      expect(
        VideoPlayerErrorHelper.computeRetrySeekPosition(
          currentPosition: Duration.zero,
          errorAtPosition: Duration.zero,
          lastResumePosition: Duration.zero,
          duration: const Duration(seconds: 120),
        ),
        isNull,
      );
      expect(
        VideoPlayerErrorHelper.computeRetrySeekPosition(
          currentPosition: const Duration(seconds: 119),
          errorAtPosition: Duration.zero,
          lastResumePosition: Duration.zero,
          duration: const Duration(seconds: 120),
        ),
        const Duration(seconds: 118),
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

  test('VideoBrightnessController prefers software overlay on desktop without hardware calls', () async {
    final ctrl = VideoBrightnessController(preferSoftwareOverlay: true);
    expect(ctrl.usesSoftwareOverlay, isTrue);
    await ctrl.loadInitial();
    expect(ctrl.usesSoftwareOverlay, isTrue);
    expect(ctrl.value, closeTo(1.0, 0.001));
    await ctrl.setBrightness(0.5);
    expect(ctrl.value, closeTo(0.5, 0.001));
    expect(ctrl.softwareOverlayOpacity, greaterThan(0.0));
    await ctrl.reset();
  });

  test('VideoBrightnessController falls back cleanly to software overlay when hardware channel fails', () async {
    final ctrl = VideoBrightnessController(preferSoftwareOverlay: false);
    expect(ctrl.usesSoftwareOverlay, isFalse);
    await ctrl.setBrightness(0.5);
    expect(ctrl.usesSoftwareOverlay, isTrue);
    expect(ctrl.value, closeTo(0.5, 0.001));
    expect(ctrl.softwareOverlayOpacity, greaterThan(0.0));
    await ctrl.reset();
  });

  group('VideoPlayerScreen.rewriteUrlWithHost', () {
    test('replaces host while preserving scheme, path, query, fragment, and standard port', () {
      expect(
        VideoPlayerScreen.rewriteUrlWithHost(
          'https://cdn1.example.com:443/live/stream.m3u8?token=abc&q=1080#seg1',
          '  CDN2.Example.Com ',
        ),
        'https://cdn2.example.com/live/stream.m3u8?token=abc&q=1080#seg1',
      );
      expect(
        VideoPlayerScreen.rewriteUrlWithHost(
          'https://origin.example.org/video/1.mp4',
          'backup.example.org',
        ),
        'https://backup.example.org/video/1.mp4',
      );
    });

    test('rejects non-HTTPS URLs, userinfo, and invalid/private hosts', () {
      expect(
        VideoPlayerScreen.rewriteUrlWithHost(
          'http://cdn1.example.com/video.mp4',
          'cdn2.example.com',
        ),
        isNull,
      );
      expect(
        VideoPlayerScreen.rewriteUrlWithHost(
          'https://user:pass@cdn1.example.com/video.mp4',
          'cdn2.example.com',
        ),
        isNull,
      );
      expect(
        VideoPlayerScreen.rewriteUrlWithHost('not-a-url', 'cdn2.example.com'),
        isNull,
      );
      expect(
        VideoPlayerScreen.rewriteUrlWithHost(
          'https://cdn1.example.com:8443/live/stream.m3u8',
          'cdn2.example.com',
        ),
        isNull,
      );
      for (final badHost in [
        '',
        '   ',
        'localhost',
        'app.local',
        'svc.internal',
        '127.0.0.1',
        '192.168.1.10',
        '10.0.0.5',
        '[::1]',
        'cdn2.example.com/path',
        'cdn2.example.com:8443',
        'cdn2.example.com?x=1',
        'user@cdn2.example.com',
        'intranet',
        'bad host.example.com',
      ]) {
        expect(
          VideoPlayerScreen.rewriteUrlWithHost(
            'https://cdn1.example.com/a.m3u8',
            badHost,
          ),
          isNull,
          reason: 'Expected rejection for host: "$badHost"',
        );
      }
    });
  });

  group('VideoPlayerScreen live mode and audio mode helpers', () {
    test('isLive defaults to false and honors explicit override', () {
      const defaultScreen = VideoPlayerScreen(
        pluginKey: 'demo',
        workId: 'w1',
        episodeId: 'e1',
        title: 'Test',
      );
      const liveScreen = VideoPlayerScreen(
        pluginKey: 'demo',
        workId: 'w1',
        episodeId: 'e1',
        title: 'Live',
        isLive: true,
      );
      expect(defaultScreen.isLive, isFalse);
      expect(liveScreen.isLive, isTrue);
    });

    test('isLiveMode combines explicit flag with live plugin category', () {
      expect(VideoPlayerScreen.isLiveMode(isLive: false, category: null), isFalse);
      expect(VideoPlayerScreen.isLiveMode(isLive: false, category: 'anime'), isFalse);
      expect(VideoPlayerScreen.isLiveMode(isLive: false, category: 'live'), isTrue);
      expect(VideoPlayerScreen.isLiveMode(isLive: false, category: ' LIVE '), isTrue);
      expect(VideoPlayerScreen.isLiveMode(isLive: true, category: 'anime'), isTrue);
    });

    test('PluginVideoSource.isAudioOnly recognizes audio formats only', () {
      for (final fmt in ['mp3', 'm4a', 'wav', 'flac', 'ogg', 'aac', 'MP3', 'FLAC']) {
        final src = PluginVideoSource.fromJson({
          'quality': 'HQ',
          'label': 'HQ',
          'url': 'https://cdn.example.com/track.$fmt',
          'format': fmt,
        });
        expect(src.isAudioOnly, isTrue, reason: 'Expected audio-only for $fmt');
      }
      for (final fmt in ['mp4', 'hls', 'm3u8', 'webm', 'mkv', '']) {
        final src = PluginVideoSource(
          quality: '1080',
          label: '1080P',
          url: 'https://cdn.example.com/video.mp4',
          format: fmt,
        );
        expect(src.isAudioOnly, isFalse, reason: 'Expected non-audio for "$fmt"');
      }
    });
  });

  group('VideoSeekDragState', () {
    test('first horizontal drag starts from current playback position instead of zero', () {
      final state = VideoSeekDragState();
      final t0 = DateTime(2026, 12, 31, 12, 0, 0);
      const duration = Duration(seconds: 20);
      const livePos = Duration(seconds: 10);

      final start = state.beginHorizontalDrag(livePos, now: t0);
      expect(start, livePos);
      expect(state.horizontalSeeking, isTrue);
      expect(state.displayPosition(livePos, now: t0), livePos);

      final update = state.updateHorizontalDrag(dx: 100, width: 400, duration: duration);
      expect(update, isNotNull);
      expect(update!.position, const Duration(seconds: 15));
      expect(update.deltaSeconds, 5);
      expect(update.progress, closeTo(0.75, 0.001));
      expect(state.endHorizontalDrag(), const Duration(seconds: 15));
      expect(state.horizontalSeeking, isFalse);
    });

    test('subsequent horizontal drag starts from live position after natural playback', () {
      final state = VideoSeekDragState();
      final t0 = DateTime(2026, 12, 31, 12, 0, 0);
      const duration = Duration(seconds: 20);

      // First drag from 0s to 5s and commit seek.
      expect(state.beginHorizontalDrag(Duration.zero, now: t0), Duration.zero);
      final firstUpdate = state.updateHorizontalDrag(dx: 100, width: 400, duration: duration);
      expect(firstUpdate!.position, const Duration(seconds: 5));
      final firstTarget = state.endHorizontalDrag();
      expect(firstTarget, const Duration(seconds: 5));
      state.setPendingSeek(firstTarget!, now: t0);

      // Player converges to 5s, then naturally plays to 10s.
      state.onPlayerPosition(const Duration(seconds: 5), now: t0.add(const Duration(milliseconds: 100)));
      expect(state.pendingSeekTarget, isNull);
      final tLater = t0.add(const Duration(seconds: 5));
      const playedPos = Duration(seconds: 10);

      // Second drag must start from 10s, not stale 5s.
      expect(state.beginHorizontalDrag(playedPos, now: tLater), playedPos);
      final secondUpdate = state.updateHorizontalDrag(dx: 100, width: 400, duration: duration);
      expect(secondUpdate, isNotNull);
      expect(secondUpdate!.position, const Duration(seconds: 15));
      expect(secondUpdate.deltaSeconds, 5);
      expect(state.endHorizontalDrag(), const Duration(seconds: 15));
    });

    test('consecutive drag inside pending seek window starts from pending seek target', () {
      final state = VideoSeekDragState();
      final t0 = DateTime(2026, 12, 31, 12, 0, 0);

      state.setPendingSeek(const Duration(seconds: 12), now: t0);
      final tSoon = t0.add(const Duration(milliseconds: 200));

      // Player position stream has not caught up yet (still at 5s).
      expect(
        state.beginHorizontalDrag(const Duration(seconds: 5), now: tSoon),
        const Duration(seconds: 12),
      );
      final update = state.updateHorizontalDrag(
        dx: 60,
        width: 400,
        duration: const Duration(seconds: 20),
      );
      expect(update, isNotNull);
      expect(update!.position, const Duration(seconds: 15));
      expect(update.deltaSeconds, 3);
      expect(state.endHorizontalDrag(), const Duration(seconds: 15));
    });

    test('beginScrub starts from live playback position rather than stale scrub position', () {
      final state = VideoSeekDragState();
      final t0 = DateTime(2026, 12, 31, 12, 0, 0);

      expect(state.beginScrub(Duration.zero, now: t0), Duration.zero);
      state.updateScrub(const Duration(seconds: 5));
      state.endScrub();
      state.setPendingSeek(const Duration(seconds: 5), now: t0);
      state.onPlayerPosition(const Duration(seconds: 5), now: t0.add(const Duration(milliseconds: 100)));

      final tLater = t0.add(const Duration(seconds: 5));
      expect(state.beginScrub(const Duration(seconds: 10), now: tLater), const Duration(seconds: 10));
      expect(state.displayPosition(const Duration(seconds: 10), now: tLater), const Duration(seconds: 10));
      state.endScrub();
      expect(state.scrubbing, isFalse);
    });

    test('tiny drag below 300ms returns null and clears horizontalSeeking', () {
      final state = VideoSeekDragState();
      final t0 = DateTime(2026, 12, 31, 12, 0, 0);

      state.beginHorizontalDrag(const Duration(seconds: 10), now: t0);
      final update = state.updateHorizontalDrag(
        dx: 4,
        width: 400,
        duration: const Duration(seconds: 20),
      );
      expect(update, isNotNull);
      expect((update!.position - const Duration(seconds: 10)).inMilliseconds.abs(), lessThan(300));
      expect(state.endHorizontalDrag(), isNull);
      expect(state.horizontalSeeking, isFalse);
    });
  });
}
