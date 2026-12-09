import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:plezy/focus/input_mode_tracker.dart';
import 'package:plezy/i18n/strings.g.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/media/play_queue.dart';
import 'package:plezy/models/plex/play_queue_response.dart';
import 'package:plezy/providers/playback_state_provider.dart';
import 'package:plezy/services/companion_remote/play_queue_editor.dart';
import 'package:plezy/services/settings_service.dart';
import 'package:plezy/widgets/focusable_list_tile.dart';
import 'package:plezy/widgets/overlay_sheet.dart';
import 'package:plezy/widgets/video_controls/sheets/queue_edit_menu.dart';
import 'package:plezy/widgets/video_controls/sheets/queue_sheet.dart';
import 'package:provider/provider.dart';

import '../test_helpers/prefs.dart';
import '../test_helpers/theme.dart';

// Fork (#118): the Queue panel's hand edits (⋮ menu per row).

PlexMediaItem _entry(String ratingKey, int? itemId, String title) =>
    PlexMediaItem(id: ratingKey, kind: MediaKind.episode, playQueueItemId: itemId, title: title);

/// History, the playing entry, then three upcoming entries.
final _queue = [
  _entry('h', 101, 'History'),
  _entry('cur', 102, 'Playing'),
  _entry('a', 103, 'Next up'),
  _entry('b', 104, 'Later'),
  _entry('c', 105, 'Last'),
];

Future<PlaybackStateProvider> _plexPlayback({
  List<MediaItem>? items,
  int? selected = 102,
  QueueEditHandler? handler,
}) async {
  final playback = PlaybackStateProvider();
  await _setQueue(playback, items ?? _queue, selected: selected);
  playback.queueEditHandler = handler;
  return playback;
}

Future<void> _setQueue(PlaybackStateProvider playback, List<MediaItem> items, {int? selected = 102}) =>
    playback.setPlaybackFromPlayQueue(
      PlayQueueResponse(
        playQueueID: 7,
        playQueueSelectedItemID: selected,
        playQueueShuffled: false,
        playQueueTotalCount: items.length,
        items: items,
      ),
      'show',
    );

/// Opens the Queue panel the way the player does: in an overlay sheet. With
/// [dpad], the session is a D-pad one before the panel opens.
Future<void> _openPanel(
  WidgetTester tester,
  PlaybackStateProvider playback, {
  ValueChanged<MediaItem>? onSelected,
  bool dpad = false,
}) async {
  late BuildContext hostContext;
  await tester.pumpWidget(
    ChangeNotifierProvider<PlaybackStateProvider>.value(
      value: playback,
      child: InputModeTracker(
        child: MaterialApp(
          theme: ThemeData(extensions: const [testMonoTokens]),
          home: OverlaySheetHost(
            child: Scaffold(
              body: Builder(
                builder: (context) {
                  hostContext = context;
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      ),
    ),
  );
  if (dpad) {
    InputModeTracker.reportNonPointerInput();
    await tester.pump();
  }
  unawaited(
    OverlaySheetController.of(hostContext).show<void>(builder: (_) => QueueSheet(onItemSelected: onSelected ?? (_) {})),
  );
  await tester.pumpAndSettle();
}

Finder _rowOf(String title) => find.ancestor(of: find.text(title), matching: find.byType(QueueEditRow));

Finder _menuButtonOf(String title) => find.descendant(of: _rowOf(title), matching: find.byTooltip('Show menu'));

FocusNode _nodeOf(WidgetTester tester, String title) => tester
    .widget<FocusableListTile>(find.ancestor(of: find.text(title), matching: find.byType(FocusableListTile)))
    .focusNode!;

/// The menu's dialog takes 120ms each way.
Future<void> _settleMenu(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
}

Future<void> _openMenuOf(WidgetTester tester, String title) async {
  await tester.tap(_menuButtonOf(title));
  await _settleMenu(tester);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    LocaleSettings.setLocaleSync(AppLocale.en);
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    await SettingsService.getInstance();
  });

  group('row menu rules', () {
    Map<QueueRowAction, QueueEditRequest> editsAt(int index, {int currentIndex = 1}) =>
        queueRowEdits(_queue, index: index, currentIndex: currentIndex);

    test('history and the playing row offer nothing', () {
      expect(editsAt(0), isEmpty);
      expect(editsAt(1), isEmpty);
    });

    test('the row right after the playing one is already next and cannot move up', () {
      final edits = editsAt(2);
      expect(edits.keys, [QueueRowAction.moveDown, QueueRowAction.remove]);
      expect(edits[QueueRowAction.moveDown]!.after, 104);
    });

    test('a middle row offers all four, each naming the right neighbour', () {
      final edits = queueRowEdits([..._queue, _entry('d', 106, 'Very last')], index: 4, currentIndex: 1);
      expect(edits.keys, QueueRowAction.values);
      for (final request in edits.values) {
        expect(request.item, 105);
        expect(request.ratingKey, 'c');
      }
      expect(edits[QueueRowAction.playNext]!.op, QueueEditOp.move);
      expect(edits[QueueRowAction.playNext]!.after, 102);
      // Move up = after the entry two above.
      expect(edits[QueueRowAction.moveUp]!.after, 103);
      expect(edits[QueueRowAction.moveDown]!.after, 106);
      expect(edits[QueueRowAction.remove]!.op, QueueEditOp.remove);
      expect(edits[QueueRowAction.remove]!.after, isNull);
    });

    test('two rows after the playing one, moving up is playing next: only Play next is offered', () {
      final edits = editsAt(3);
      expect(edits.keys, [QueueRowAction.playNext, QueueRowAction.moveDown, QueueRowAction.remove]);
      expect(edits[QueueRowAction.playNext]!.after, 102);
      expect(edits[QueueRowAction.moveDown]!.after, 105);
    });

    test('the last loaded row cannot move down', () {
      final edits = editsAt(4);
      expect(edits.keys, [QueueRowAction.playNext, QueueRowAction.moveUp, QueueRowAction.remove]);
      expect(edits[QueueRowAction.moveUp]!.after, 103);
    });

    test('no playing row, or a row with no queue entry, offers nothing', () {
      expect(editsAt(3, currentIndex: -1), isEmpty);
      final local = [_entry('cur', 1, 'Playing'), _entry('x', null, 'No entry')];
      expect(queueRowEdits(local, index: 1, currentIndex: 0), isEmpty);
    });

    test('only a refusal or a failure gets a message', () {
      expect(queueEditFailureMessage(QueueEditResult.ok), isNull);
      expect(queueEditFailureMessage(QueueEditResult.busy), t.videoControls.queueEditBusy);
      for (final result in [QueueEditResult.failed, QueueEditResult.notFound, QueueEditResult.notAllowed]) {
        expect(queueEditFailureMessage(result), t.videoControls.queueEditFailed);
      }
    });
  });

  group('Queue panel', () {
    testWidgets('only rows after the playing one get a menu', (tester) async {
      final playback = await _plexPlayback(handler: (_) async => QueueEditResult.ok);
      addTearDown(playback.dispose);
      await _openPanel(tester, playback);

      expect(_menuButtonOf('History'), findsNothing);
      expect(_menuButtonOf('Playing'), findsNothing);
      expect(_menuButtonOf('Next up'), findsOneWidget);
      expect(_menuButtonOf('Later'), findsOneWidget);
      expect(_menuButtonOf('Last'), findsOneWidget);
    });

    testWidgets('the menu shows each row its own edits', (tester) async {
      final playback = await _plexPlayback(handler: (_) async => QueueEditResult.ok);
      addTearDown(playback.dispose);
      await _openPanel(tester, playback);

      await _openMenuOf(tester, 'Next up');
      expect(find.text(t.music.playNext), findsNothing);
      expect(find.text(t.videoControls.moveUp), findsNothing);
      expect(find.text(t.videoControls.moveDown), findsOneWidget);
      expect(find.text(t.videoControls.removeFromQueue), findsOneWidget);
      await tester.tapAt(Offset.zero);
      await _settleMenu(tester);

      await _openMenuOf(tester, 'Last');
      expect(find.text(t.music.playNext), findsOneWidget);
      expect(find.text(t.videoControls.moveUp), findsOneWidget);
      expect(find.text(t.videoControls.moveDown), findsNothing);
      expect(find.text(t.videoControls.removeFromQueue), findsOneWidget);
    });

    testWidgets('long-press and right-click on a row open the same menu', (tester) async {
      final playback = await _plexPlayback(handler: (_) async => QueueEditResult.ok);
      addTearDown(playback.dispose);
      await _openPanel(tester, playback);

      await tester.longPress(find.text('Later'));
      await _settleMenu(tester);
      expect(find.text(t.music.playNext), findsOneWidget);
      await tester.tapAt(Offset.zero);
      await _settleMenu(tester);
      expect(find.text(t.music.playNext), findsNothing);

      await tester.tap(find.text('Later'), buttons: kSecondaryMouseButton);
      await _settleMenu(tester);
      expect(find.text(t.music.playNext), findsOneWidget);
    });

    testWidgets('each menu item sends its edit to the player', (tester) async {
      final requests = <QueueEditRequest>[];
      final playback = await _plexPlayback(
        handler: (request) async {
          requests.add(request);
          return QueueEditResult.ok;
        },
      );
      addTearDown(playback.dispose);
      await _openPanel(tester, playback);

      for (final (row, label) in [
        ('Later', t.music.playNext),
        ('Last', t.videoControls.moveUp),
        ('Later', t.videoControls.moveDown),
        ('Later', t.videoControls.removeFromQueue),
      ]) {
        await _openMenuOf(tester, row);
        await tester.tap(find.text(label));
        await _settleMenu(tester);
      }

      expect(
        [for (final r in requests) (r.op, r.item, r.after, r.ratingKey)],
        [
          (QueueEditOp.move, 104, 102, 'b'),
          (QueueEditOp.move, 105, 103, 'c'),
          (QueueEditOp.move, 104, 105, 'b'),
          (QueueEditOp.remove, 104, null, 'b'),
        ],
      );
    });

    testWidgets('the menus stay shut while an edit runs', (tester) async {
      final pending = Completer<QueueEditResult>();
      var calls = 0;
      MediaItem? selected;
      final playback = await _plexPlayback(
        handler: (_) {
          calls++;
          return pending.future;
        },
      );
      addTearDown(playback.dispose);
      await _openPanel(tester, playback, onSelected: (item) => selected = item);

      await _openMenuOf(tester, 'Later');
      await tester.tap(find.text(t.videoControls.removeFromQueue));
      await _settleMenu(tester);

      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      // A tap on a shut ⋮ opens nothing, and does not fall through to the
      // row (which would jump to it).
      await tester.tap(_menuButtonOf('Last'));
      await _settleMenu(tester);
      expect(find.text(t.videoControls.moveUp), findsNothing);
      expect(selected, isNull);
      await tester.longPress(find.text('Last'));
      await _settleMenu(tester);
      expect(find.text(t.videoControls.moveUp), findsNothing);

      pending.complete(QueueEditResult.ok);
      await _settleMenu(tester);
      expect(calls, 1);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      await _openMenuOf(tester, 'Last');
      expect(find.text(t.videoControls.moveUp), findsOneWidget);
    });

    testWidgets('a failed edit says so; a busy player asks for a moment', (tester) async {
      var answer = QueueEditResult.failed;
      final playback = await _plexPlayback(handler: (_) async => answer);
      addTearDown(playback.dispose);
      await _openPanel(tester, playback);

      await _openMenuOf(tester, 'Later');
      await tester.tap(find.text(t.videoControls.removeFromQueue));
      await _settleMenu(tester);
      expect(find.text(t.videoControls.queueEditFailed), findsOneWidget);

      tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger)).removeCurrentSnackBar();
      await tester.pump();
      answer = QueueEditResult.busy;
      await _openMenuOf(tester, 'Later');
      await tester.tap(find.text(t.videoControls.removeFromQueue));
      await _settleMenu(tester);
      expect(find.text(t.videoControls.queueEditBusy), findsOneWidget);
    });

    testWidgets('a remote taking the top row out leaves the playing row its own tile', (tester) async {
      // The initial scroll's key used to follow index 0, so the playing row
      // took it over (and the removed row's tile) when it moved up.
      Finder tileOf(String title) => find.ancestor(of: find.text(title), matching: find.byType(FocusableListTile));
      final playback = await _plexPlayback(handler: (_) async => QueueEditResult.ok);
      addTearDown(playback.dispose);
      await _openPanel(tester, playback, dpad: true);
      expect(_nodeOf(tester, 'Playing').hasPrimaryFocus, isTrue);
      final playingTile = tester.state(tileOf('Playing'));

      await _setQueue(playback, _queue.sublist(1));
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('History'), findsNothing);
      expect(identical(tester.state(tileOf('Playing')), playingTile), isTrue);
      expect(_nodeOf(tester, 'Playing').hasPrimaryFocus, isTrue);
    });

    testWidgets('no menus while no player takes edits', (tester) async {
      final playback = await _plexPlayback();
      addTearDown(playback.dispose);
      await _openPanel(tester, playback);

      expect(find.text('Later'), findsOneWidget);
      expect(find.byTooltip('Show menu'), findsNothing);
    });

    testWidgets('no menus on a client-side queue', (tester) async {
      final playback = PlaybackStateProvider()
        ..setPlaybackFromLocalQueue(
          LocalPlayQueue(currentIndex: 0, items: [_entry('x', null, 'One'), _entry('y', null, 'Two')]),
        )
        ..queueEditHandler = (_) async => QueueEditResult.ok;
      addTearDown(playback.dispose);
      await _openPanel(tester, playback);

      expect(find.text('Two'), findsOneWidget);
      expect(find.byTooltip('Show menu'), findsNothing);
    });

    testWidgets('with no playing entry, no row is current and none can be edited', (tester) async {
      final playback = await _plexPlayback(selected: null, handler: (_) async => QueueEditResult.ok);
      addTearDown(playback.dispose);
      await _openPanel(tester, playback);

      expect(find.text('Later'), findsOneWidget);
      expect(find.byIcon(Symbols.play_circle_rounded), findsNothing);
      expect(find.byTooltip('Show menu'), findsNothing);
    });

    testWidgets('rows without a queue entry are not all marked playing when none is', (tester) async {
      // They used to match the missing playing entry (null == null).
      final playback = await _plexPlayback(
        items: [_entry('x', null, 'One'), _entry('y', null, 'Two')],
        selected: null,
        handler: (_) async => QueueEditResult.ok,
      );
      addTearDown(playback.dispose);
      await _openPanel(tester, playback);

      expect(find.text('Two'), findsOneWidget);
      expect(find.byIcon(Symbols.play_circle_rounded), findsNothing);
    });
  });

  group('Queue panel on a D-pad', () {
    testWidgets('the panel opens with focus on the playing row', (tester) async {
      final playback = await _plexPlayback(handler: (_) async => QueueEditResult.ok);
      addTearDown(playback.dispose);
      await _openPanel(tester, playback, dpad: true);

      expect(_nodeOf(tester, 'Playing').hasPrimaryFocus, isTrue);
    });

    testWidgets('RIGHT reaches the menu, LEFT comes back, SELECT on the row still jumps', (tester) async {
      MediaItem? selected;
      final playback = await _plexPlayback(handler: (_) async => QueueEditResult.ok);
      addTearDown(playback.dispose);
      await _openPanel(tester, playback, onSelected: (item) => selected = item, dpad: true);

      _nodeOf(tester, 'Later').requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settleMenu(tester);
      expect(find.text(t.music.playNext), findsOneWidget);
      expect(selected, isNull);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settleMenu(tester);
      expect(find.text(t.music.playNext), findsNothing);
      expect(_nodeOf(tester, 'Later').hasPrimaryFocus, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text(t.music.playNext), findsNothing);
      expect(selected?.id, 'b');
    });

    testWidgets('SPACE on the menu button opens the menu; it never reaches the row', (tester) async {
      MediaItem? selected;
      final playback = await _plexPlayback(handler: (_) async => QueueEditResult.ok);
      addTearDown(playback.dispose);
      await _openPanel(tester, playback, onSelected: (item) => selected = item, dpad: true);

      _nodeOf(tester, 'Later').requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await _settleMenu(tester);

      expect(selected, isNull, reason: 'the row would have jumped to the item');
      expect(find.text(t.music.playNext), findsOneWidget);
    });

    testWidgets('a held SELECT that picked a menu item does not go on to jump to the row', (tester) async {
      MediaItem? selected;
      final requests = <QueueEditRequest>[];
      final playback = await _plexPlayback(
        handler: (request) async {
          requests.add(request);
          return QueueEditResult.ok;
        },
      );
      addTearDown(playback.dispose);
      await _openPanel(tester, playback, onSelected: (item) => selected = item, dpad: true);

      _nodeOf(tester, 'Later').requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await _settleMenu(tester);
      expect(find.text(t.music.playNext), findsOneWidget, reason: 'the menu opens on its first item');

      // Picks Play next on key-down, then the key is held past the repeat
      // threshold over the row the menu hands focus back to.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
      await _settleMenu(tester);
      expect([for (final r in requests) (r.op, r.item, r.after)], [(QueueEditOp.move, 104, 102)]);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.select);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(selected, isNull, reason: 'the rest of the press must not jump to the row');

      // The next press is a new one: SELECT on the row jumps again.
      expect(_nodeOf(tester, 'Later').hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(selected?.id, 'b');
    });

    testWidgets('after a remove, focus goes to the row that took its place', (tester) async {
      final pending = <Completer<QueueEditResult>>[];
      final playback = await _plexPlayback(
        handler: (_) {
          final answer = Completer<QueueEditResult>();
          pending.add(answer);
          return answer.future;
        },
      );
      addTearDown(playback.dispose);
      await _openPanel(tester, playback, dpad: true);

      Future<void> remove(String title, List<MediaItem> after) async {
        _nodeOf(tester, title).requestFocus();
        await tester.pump();
        await _openMenuOf(tester, title);
        await tester.tap(find.text(t.videoControls.removeFromQueue));
        await _settleMenu(tester);
        // The player refreshes its queue before it answers.
        await _setQueue(playback, after);
        await tester.pump();
        InputModeTracker.reportNonPointerInput();
        await tester.pump();
        pending.last.complete(QueueEditResult.ok);
        await _settleMenu(tester);
      }

      await remove('Later', [_queue[0], _queue[1], _queue[2], _queue[4]]);
      expect(find.text('Later'), findsNothing);
      expect(_nodeOf(tester, 'Last').hasPrimaryFocus, isTrue);

      // At the end, the row above takes the focus.
      await remove('Last', [_queue[0], _queue[1], _queue[2]]);
      expect(find.text('Last'), findsNothing);
      expect(_nodeOf(tester, 'Next up').hasPrimaryFocus, isTrue);
    });

    testWidgets('a moved row keeps its row and its focus', (tester) async {
      final pending = Completer<QueueEditResult>();
      final playback = await _plexPlayback(handler: (_) => pending.future);
      addTearDown(playback.dispose);
      await _openPanel(tester, playback, dpad: true);

      _nodeOf(tester, 'Next up').requestFocus();
      await tester.pump();
      final rowBefore = tester.state(_rowOf('Next up'));
      await _openMenuOf(tester, 'Next up');
      await tester.tap(find.text(t.videoControls.moveDown));
      await _settleMenu(tester);
      await _setQueue(playback, [_queue[0], _queue[1], _queue[3], _queue[2], _queue[4]]);
      await tester.pump();
      InputModeTracker.reportNonPointerInput();
      await tester.pump();
      pending.complete(QueueEditResult.ok);
      await _settleMenu(tester);

      expect(identical(tester.state(_rowOf('Next up')), rowBefore), isTrue);
      expect(_nodeOf(tester, 'Next up').hasPrimaryFocus, isTrue);
      expect(tester.getTopLeft(find.text('Next up')).dy, greaterThan(tester.getTopLeft(find.text('Later')).dy));
    });
  });
}
