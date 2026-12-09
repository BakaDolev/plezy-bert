import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/exceptions/media_server_exceptions.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/models/plex/play_queue_response.dart';
import 'package:plezy/providers/playback_state_provider.dart';
import 'package:plezy/services/companion_remote/play_queue_editor.dart';

/// A Plex play queue as measured on PMS (2026-12-08): an add without `next`
/// lands after the server's selected entry and after earlier adds, never at
/// the end; the selected entry never follows the client's playback; an add of
/// a key the server does not know is a silent no-op that leaves
/// `playQueueLastAddedItemID` alone; a move or delete of a missing entry is a
/// 404. Window reads follow the measured shape (probe 6): `includeBefore=0`
/// returns up to `window` entries strictly AFTER the centre, the centre left
/// out; otherwise the centre with up to half the window before it and the
/// rest after (51 entries for a window of 50 in the middle of a queue).
class _FakePlexQueue implements PlayQueueEditServer {
  _FakePlexQueue({
    required this.playQueueId,
    required List<String> keys,
    required this.selected,
    Map<String, MediaKind>? library,
  }) : library = library ?? {} {
    for (final key in keys) {
      entries.add((id: _nextId++, key: key));
      this.library.putIfAbsent(key, () => MediaKind.episode);
    }
  }

  final int playQueueId;
  final List<({int id, String key})> entries = [];
  final Map<String, MediaKind> library;
  int selected;
  int version = 1;
  int? lastAdded;
  int _nextId = 1001;
  int? _lastPlainAdd;

  /// Keys `fetchItem` knows but the queue add silently skips.
  final Set<String> noOpAddKeys = {};

  int addCalls = 0;
  int moveCalls = 0;
  int removeCalls = 0;
  final List<({int center, int window, bool includeBefore})> reads = [];

  Object? addError;

  /// The add lands, then the reply is lost to a timeout.
  bool addTimesOutAfterLanding = false;

  /// The add times out before it lands; the server applies it just before
  /// answering this read (1 = the first read after the add).
  int? addLandsAtRead;
  String? _lateAdd;
  int _readsSinceLateAdd = 0;

  /// A server that, unlike the measured one, keeps the centre in an
  /// `includeBefore=0` reply.
  bool afterOnlyReadsKeepCenter = false;
  Object? moveError;
  Object? removeError;
  bool failReads = false;

  /// fetchItem calls running at once, and the most seen.
  int _fetchesRunning = 0;
  int maxFetchesRunning = 0;
  Duration fetchDelay = Duration.zero;

  /// Keys whose lookup fails at the server.
  final Set<String> fetchFails = {};

  List<String> get order => [for (final e in entries) e.key];

  int idOf(String key) => entries.firstWhere((e) => e.key == key).id;

  int _indexOf(int id) => entries.indexWhere((e) => e.id == id);

  PlexMediaItem _item(({int id, String key}) entry) => PlexMediaItem(
    id: entry.key,
    kind: library[entry.key] ?? MediaKind.episode,
    playQueueItemId: entry.id,
    title: 'Title ${entry.key}',
  );

  PlayQueueResponse _response(List<({int id, String key})> window) => PlayQueueResponse(
    playQueueID: playQueueId,
    playQueueSelectedItemID: selected,
    playQueueShuffled: false,
    playQueueTotalCount: entries.length,
    items: [for (final e in window) _item(e)],
    playQueueVersion: version,
    playQueueLastAddedItemID: lastAdded,
  );

  @override
  Future<MediaItem?> fetchItem(String ratingKey) async {
    _fetchesRunning++;
    maxFetchesRunning = math.max(maxFetchesRunning, _fetchesRunning);
    try {
      await Future<void>.delayed(fetchDelay);
      if (fetchFails.contains(ratingKey)) {
        throw MediaServerHttpException(type: MediaServerHttpErrorType.unknown, statusCode: 500);
      }
      final kind = library[ratingKey];
      return kind == null ? null : PlexMediaItem(id: ratingKey, kind: kind, title: 'Title $ratingKey');
    } finally {
      _fetchesRunning--;
    }
  }

  void _land(String ratingKey) {
    final anchor = _lastPlainAdd != null && _indexOf(_lastPlainAdd!) != -1 ? _lastPlainAdd! : selected;
    final entry = (id: _nextId++, key: ratingKey);
    entries.insert(_indexOf(anchor) + 1, entry);
    _lastPlainAdd = entry.id;
    lastAdded = entry.id;
    version++;
  }

  @override
  Future<PlayQueueResponse> addItem(int playQueueId, String ratingKey) async {
    addCalls++;
    if (addError != null) throw addError!;
    if (addLandsAtRead != null) {
      _lateAdd = ratingKey;
      _readsSinceLateAdd = 0;
      throw MediaServerHttpException(type: MediaServerHttpErrorType.receiveTimeout, message: 'timed out');
    }
    if (library.containsKey(ratingKey) && !noOpAddKeys.contains(ratingKey)) _land(ratingKey);
    if (addTimesOutAfterLanding) {
      throw MediaServerHttpException(type: MediaServerHttpErrorType.receiveTimeout, message: 'timed out');
    }
    final at = _indexOf(selected);
    return _response(entries.sublist(math.max(0, at - 10), math.min(entries.length, at + 11)));
  }

  @override
  Future<void> moveItem(int playQueueId, int itemId, int afterItemId) async {
    moveCalls++;
    if (moveError != null) throw moveError!;
    final from = _indexOf(itemId);
    if (from == -1 || _indexOf(afterItemId) == -1) {
      throw MediaServerHttpException(type: MediaServerHttpErrorType.unknown, statusCode: 404);
    }
    final entry = entries.removeAt(from);
    entries.insert(_indexOf(afterItemId) + 1, entry);
    version++;
  }

  @override
  Future<void> removeItem(int playQueueId, int itemId) async {
    removeCalls++;
    if (removeError != null) throw removeError!;
    final at = _indexOf(itemId);
    if (at == -1) throw MediaServerHttpException(type: MediaServerHttpErrorType.unknown, statusCode: 404);
    entries.removeAt(at);
    version++;
  }

  @override
  Future<PlayQueueResponse?> readWindow(
    int playQueueId, {
    required int center,
    required int window,
    bool includeBefore = true,
  }) async {
    reads.add((center: center, window: window, includeBefore: includeBefore));
    if (_lateAdd != null && ++_readsSinceLateAdd == addLandsAtRead) {
      _land(_lateAdd!);
      _lateAdd = null;
    }
    if (failReads) return null;
    final at = _indexOf(center);
    if (at == -1) return _response(const []);
    final size = math.min(window, 300);
    if (!includeBefore) {
      final from = afterOnlyReadsKeepCenter ? at : at + 1;
      return _response(entries.sublist(from, math.min(entries.length, at + 1 + size)));
    }
    final before = math.min(at, size ~/ 2);
    final after = math.min(entries.length - 1 - at, size - before);
    return _response(entries.sublist(at - before, at + after + 1));
  }

  /// What the player would hold: the window around [currentKey].
  PlayQueueEditSnapshot snapshot(
    String currentKey, {
    PlayQueueOrigin origin = PlayQueueOrigin.explicit,
    List<int> handAdded = const [],
    int? windowFrom,
    int? windowTo,
  }) {
    final from = windowFrom ?? 0;
    final to = windowTo ?? entries.length;
    return PlayQueueEditSnapshot(
      playQueueId: playQueueId,
      currentItemId: idOf(currentKey),
      items: [for (final e in entries.sublist(from, to)) _item(e)],
      total: entries.length,
      version: version,
      origin: origin,
      handAddedItemIds: handAdded,
    );
  }
}

_FakePlexQueue _queue(List<String> keys, {String? selectedKey}) {
  final queue = _FakePlexQueue(playQueueId: 77, keys: keys, selected: 0);
  queue.selected = queue.idOf(selectedKey ?? keys.first);
  return queue;
}

void main() {
  group('add', () {
    test("play next lands after Plezy's playing entry, not the server's selected one", () async {
      // The server still selects A (where the queue started); Plezy plays C.
      final queue = _queue(['A', 'B', 'C', 'D'])..library['X'] = MediaKind.movie;
      final editor = PlayQueueEditor(queue, queue.snapshot('C'));

      final outcome = await editor.add(ratingKeys: ['X'], position: QueueEditPosition.next);

      expect(queue.order, ['A', 'B', 'C', 'X', 'D']);
      expect(outcome.result, QueueEditResult.ok);
      expect(outcome.mutated, isTrue);
      expect(outcome.addedItemIds, [queue.idOf('X')]);
      expect(outcome.added.map((line) => line.toJson()), [
        {'ratingKey': 'X', 'result': 'added', 'item': queue.idOf('X')},
      ]);
      expect(queue.addCalls, 1, reason: 'one key per add, never next=1');
    });

    test('several keys keep their order, each after the one before', () async {
      final queue = _queue(['A', 'B', 'C', 'D']);
      for (final key in ['X', 'Y', 'Z']) {
        queue.library[key] = MediaKind.episode;
      }
      final editor = PlayQueueEditor(queue, queue.snapshot('B'));

      final outcome = await editor.add(ratingKeys: ['X', 'Y', 'Z'], position: QueueEditPosition.next);

      expect(queue.order, ['A', 'B', 'X', 'Y', 'Z', 'C', 'D']);
      expect(outcome.result, QueueEditResult.ok);
      expect(outcome.addedItemIds, [queue.idOf('X'), queue.idOf('Y'), queue.idOf('Z')]);
      expect(queue.addCalls, 3);
    });

    test('the same title twice is added twice', () async {
      final queue = _queue(['A', 'B'])..library['X'] = MediaKind.episode;
      final editor = PlayQueueEditor(queue, queue.snapshot('A'));

      final outcome = await editor.add(ratingKeys: ['X', 'X'], position: QueueEditPosition.next);

      expect(queue.order, ['A', 'X', 'X', 'B']);
      expect(outcome.result, QueueEditResult.ok);
      expect(outcome.addedItemIds.toSet(), hasLength(2));
    });

    test('end of an explicit list is its true last entry', () async {
      final queue = _queue(['A', 'B', 'C', 'D'])..library['X'] = MediaKind.episode;
      final editor = PlayQueueEditor(queue, queue.snapshot('B'));

      final outcome = await editor.add(ratingKeys: ['X'], position: QueueEditPosition.end);

      expect(queue.order, ['A', 'B', 'C', 'D', 'X']);
      expect(outcome.result, QueueEditResult.ok);
      expect(queue.reads, isEmpty, reason: 'the loaded window already is the whole queue');
    });

    test('end of an explicit list past the loaded window reads the tail first', () async {
      final keys = [for (var i = 1; i <= 120; i++) 'k$i'];
      final queue = _queue(keys)..library['X'] = MediaKind.episode;
      // The player holds 51 entries around k1; the list runs to k120.
      final editor = PlayQueueEditor(queue, queue.snapshot('k1', windowTo: 51));

      final outcome = await editor.add(ratingKeys: ['X'], position: QueueEditPosition.end);

      expect(outcome.result, QueueEditResult.ok);
      expect(queue.order.last, 'X');
      expect(queue.order[queue.order.length - 2], 'k120');
      expect(queue.reads.first.includeBefore, isFalse);
      expect(queue.reads.first.center, queue.idOf('k1'));
    });

    test('a tail longer than one read is read in pages', () async {
      final keys = [for (var i = 1; i <= 650; i++) 'k$i'];
      final queue = _queue(keys)..library['X'] = MediaKind.episode;
      final editor = PlayQueueEditor(queue, queue.snapshot('k1', windowTo: 51));

      final tail = await editor.readTail();

      expect(tail, [for (final key in keys) queue.idOf(key)]);
      expect(queue.reads.length, greaterThan(1));

      final outcome = await editor.add(ratingKeys: ['X'], position: QueueEditPosition.end);
      expect(outcome.result, QueueEditResult.ok);
      expect(queue.order.last, 'X');
    });

    test('a tail read takes each page as the entries after its centre (probe 6)', () async {
      // 301 entries from the playing one: the first page of 300 ends on the
      // last entry, and the next page, after it, is empty.
      final keys = [for (var i = 1; i <= 301; i++) 'k$i'];
      final queue = _queue(keys);
      final editor = PlayQueueEditor(queue, queue.snapshot('k1', windowTo: 51));

      expect(await editor.readTail(), [for (final key in keys) queue.idOf(key)]);
      expect(
        [for (final read in queue.reads) (read.center, read.includeBefore)],
        [(queue.idOf('k1'), false), (queue.idOf('k301'), false)],
      );
    });

    test('a tail read starts at the playing entry, wherever the window starts', () async {
      final keys = [for (var i = 1; i <= 120; i++) 'k$i'];
      final queue = _queue(keys);
      final editor = PlayQueueEditor(queue, queue.snapshot('k30', windowFrom: 4, windowTo: 55));

      expect(await editor.readTail(), [for (final key in keys.skip(29)) queue.idOf(key)]);
      expect(queue.reads, hasLength(1), reason: 'a short page is the end');
    });

    test('a server that keeps the centre in an after-only read is read from just past it', () async {
      final keys = [for (var i = 1; i <= 650; i++) 'k$i'];
      final queue = _queue(keys)..afterOnlyReadsKeepCenter = true;
      final editor = PlayQueueEditor(queue, queue.snapshot('k1', windowTo: 51));

      expect(await editor.readTail(), [for (final key in keys) queue.idOf(key)]);
    });

    test('the end of a huge automatic queue stops reading after two pages and uses the loaded window', () async {
      // A shuffled library of 10,000 entries (red team probe E1): a title
      // added by hand far ahead, past the loaded window, and one still ahead
      // inside it.
      final keys = [for (var i = 1; i <= 10000; i++) 'e$i'];
      final queue = _queue(keys)..library['X'] = MediaKind.episode;
      final handAdded = [queue.idOf('e1010'), queue.idOf('e9000')];
      final editor = PlayQueueEditor(
        queue,
        queue.snapshot(
          'e1000',
          origin: PlayQueueOrigin.automatic,
          handAdded: handAdded,
          windowFrom: 974,
          windowTo: 1025,
        ),
      );

      final outcome = await editor.add(ratingKeys: ['X'], position: QueueEditPosition.end);

      expect(outcome.result, QueueEditResult.ok);
      expect(queue.reads.where((read) => !read.includeBefore), hasLength(2));
      expect(queue.order.indexOf('X'), queue.order.indexOf('e1010') + 1);
    });

    test('with nothing added by hand ahead in the window, a too-long automatic queue gets the item next', () async {
      final keys = [for (var i = 1; i <= 10000; i++) 'e$i'];
      final queue = _queue(keys)..library['X'] = MediaKind.episode;
      final editor = PlayQueueEditor(
        queue,
        queue.snapshot(
          'e1000',
          origin: PlayQueueOrigin.automatic,
          handAdded: [queue.idOf('e9000')],
          windowFrom: 974,
          windowTo: 1025,
        ),
      );

      final outcome = await editor.add(ratingKeys: ['X'], position: QueueEditPosition.end);

      expect(outcome.result, QueueEditResult.ok);
      expect(queue.order.indexOf('X'), queue.order.indexOf('e1000') + 1);
    });

    test('every key is looked up at once', () async {
      // Red team probe E2: 20 keys used to take 20 lookups in a row while
      // the edit held the player's lock.
      final keys = [for (var i = 1; i <= maxQueueEditKeys; i++) 'n$i'];
      final queue = _queue(['A', 'B'])..fetchDelay = const Duration(milliseconds: 5);
      for (final key in keys) {
        queue.library[key] = MediaKind.episode;
      }

      final outcome = await PlayQueueEditor(
        queue,
        queue.snapshot('A'),
      ).add(ratingKeys: keys, position: QueueEditPosition.next);

      expect(outcome.result, QueueEditResult.ok);
      expect(queue.maxFetchesRunning, maxQueueEditKeys);
      expect(queue.order, ['A', ...keys, 'B']);
    });

    test('an end it cannot find changes nothing', () async {
      final keys = [for (var i = 1; i <= 120; i++) 'k$i'];
      final queue = _queue(keys)
        ..library['X'] = MediaKind.episode
        ..failReads = true;
      final editor = PlayQueueEditor(queue, queue.snapshot('k1', windowTo: 51));

      final outcome = await editor.add(ratingKeys: ['X'], position: QueueEditPosition.end);

      expect(outcome.result, QueueEditResult.failed);
      expect(outcome.mutated, isFalse);
      expect(queue.addCalls, 0);
    });

    test('end of an automatic queue goes right after the playing entry when nothing was added', () async {
      final queue = _queue(['e1', 'e2', 'e3', 'e4', 'e5'])..library['X'] = MediaKind.movie;
      final editor = PlayQueueEditor(queue, queue.snapshot('e2', origin: PlayQueueOrigin.automatic));

      await editor.add(ratingKeys: ['X'], position: QueueEditPosition.end);

      expect(queue.order, ['e1', 'e2', 'X', 'e3', 'e4', 'e5']);
    });

    test('end of an automatic queue goes after the last entry added by hand that is still ahead', () async {
      final queue = _queue(['e1', 'e2', 'H1', 'H2', 'e3', 'e4'])
        ..library['X'] = MediaKind.episode
        ..library['P'] = MediaKind.episode;
      // P was added by hand and has played; H1 and H2 are still ahead.
      queue.entries.insert(0, (id: 999, key: 'P'));
      final handAdded = [999, queue.idOf('H1'), queue.idOf('H2')];
      final editor = PlayQueueEditor(
        queue,
        queue.snapshot('e2', origin: PlayQueueOrigin.automatic, handAdded: handAdded),
      );

      await editor.add(ratingKeys: ['X'], position: QueueEditPosition.end);

      expect(queue.order, ['P', 'e1', 'e2', 'H1', 'H2', 'X', 'e3', 'e4']);
    });

    test('end of an automatic queue finds a hand-added entry beyond the loaded window', () async {
      final keys = [for (var i = 1; i <= 80; i++) 'e$i'];
      final queue = _queue(keys)..library['X'] = MediaKind.episode;
      // An entry added by hand earlier and moved far down the show.
      final far = queue.idOf('e70');
      final editor = PlayQueueEditor(
        queue,
        queue.snapshot('e1', origin: PlayQueueOrigin.automatic, handAdded: [far], windowTo: 51),
      );

      await editor.add(ratingKeys: ['X'], position: QueueEditPosition.end);

      expect(queue.order.indexOf('X'), queue.order.indexOf('e70') + 1);
    });

    test('a list with unknown or unplayable keys adds the rest and says which', () async {
      final queue = _queue(['A', 'B'])
        ..library['X'] = MediaKind.episode
        ..library['SHOW'] = MediaKind.show;
      final editor = PlayQueueEditor(queue, queue.snapshot('A'));

      final outcome = await editor.add(ratingKeys: ['X', '404', 'SHOW'], position: QueueEditPosition.next);

      expect(outcome.result, QueueEditResult.partial);
      expect(outcome.added.map((line) => line.toJson()), [
        {'ratingKey': 'X', 'result': 'added', 'item': queue.idOf('X')},
        {'ratingKey': '404', 'result': 'notFound'},
        {'ratingKey': 'SHOW', 'result': 'notPlayable'},
      ]);
      expect(queue.addCalls, 1, reason: 'keys are checked before the queue changes');
    });

    test('nothing valid leaves the queue alone', () async {
      final queue = _queue(['A', 'B']);
      final editor = PlayQueueEditor(queue, queue.snapshot('A'));

      final outcome = await editor.add(ratingKeys: ['404'], position: QueueEditPosition.end);

      expect(outcome.result, QueueEditResult.notFound);
      expect(outcome.mutated, isFalse);
      expect(queue.addCalls, 0);
      expect(queue.order, ['A', 'B']);
    });

    test('a key the queue silently skips is reported, never moved into place', () async {
      final queue = _queue(['A', 'B'])
        ..library['X'] = MediaKind.episode
        ..library['GHOST'] = MediaKind.episode
        ..noOpAddKeys.add('GHOST');
      final editor = PlayQueueEditor(queue, queue.snapshot('A'));

      final outcome = await editor.add(ratingKeys: ['X', 'GHOST'], position: QueueEditPosition.next);

      expect(outcome.result, QueueEditResult.partial);
      expect(outcome.added.last.toJson(), {'ratingKey': 'GHOST', 'result': 'notFound'});
      expect(queue.order, ['A', 'X', 'B']);
      expect(queue.moveCalls, 1);
    });

    test('a timed-out add that landed is read back, not sent again', () async {
      final queue = _queue(['A', 'B'])
        ..library['X'] = MediaKind.episode
        ..addTimesOutAfterLanding = true;
      final editor = PlayQueueEditor(queue, queue.snapshot('A'));

      final outcome = await editor.add(ratingKeys: ['X'], position: QueueEditPosition.next);

      expect(queue.addCalls, 1);
      expect(queue.order, ['A', 'X', 'B']);
      expect(outcome.result, QueueEditResult.ok);
    });

    test('a timed-out add that did not land fails without a second add', () async {
      final queue = _queue(['A', 'B'])
        ..library['X'] = MediaKind.episode
        ..library['Y'] = MediaKind.episode
        ..addError = MediaServerHttpException(type: MediaServerHttpErrorType.connectionTimeout);
      final editor = PlayQueueEditor(queue, queue.snapshot('A'), readBackDelay: Duration.zero);

      final outcome = await editor.add(ratingKeys: ['X', 'Y'], position: QueueEditPosition.next);

      expect(queue.addCalls, 1, reason: 'the server is in doubt: stop, never re-add blindly');
      expect(queue.reads, hasLength(2), reason: 'read back, then once more after a pause');
      expect(outcome.result, QueueEditResult.failed);
      expect(outcome.added.map((line) => line.result), [QueueAddOutcome.failed, QueueAddOutcome.failed]);
      expect(queue.order, ['A', 'B']);
    });

    test('a timed-out add the server applies a moment later is found on the second read-back', () async {
      // Red team probe E3: it used to answer failed while the entry landed
      // right after the server's selected one, playing next though the end
      // was asked for.
      final queue = _queue(['A', 'B', 'C'])
        ..library['X'] = MediaKind.episode
        ..addLandsAtRead = 2;
      final editor = PlayQueueEditor(queue, queue.snapshot('A'), readBackDelay: Duration.zero);

      final outcome = await editor.add(ratingKeys: ['X'], position: QueueEditPosition.end);

      expect(outcome.result, QueueEditResult.ok);
      expect(queue.addCalls, 1);
      expect(queue.order, ['A', 'B', 'C', 'X']);
    });

    test('an entry that cannot be moved into place is taken out again', () async {
      final queue = _queue(['A', 'B', 'C'])
        ..library['X'] = MediaKind.episode
        ..moveError = MediaServerHttpException(type: MediaServerHttpErrorType.unknown, statusCode: 500);
      final editor = PlayQueueEditor(queue, queue.snapshot('C'));

      final outcome = await editor.add(ratingKeys: ['X'], position: QueueEditPosition.next);

      expect(outcome.result, QueueEditResult.failed);
      expect(outcome.mutated, isTrue, reason: 'the server queue changed twice; the player must re-read it');
      expect(queue.order, ['A', 'B', 'C']);
      expect(outcome.added.single.toJson(), {'ratingKey': 'X', 'result': 'failed'});
    });
  });

  group('remove', () {
    test('takes an entry out', () async {
      final queue = _queue(['A', 'B', 'C']);
      final outcome = await PlayQueueEditor(queue, queue.snapshot('A')).remove(item: queue.idOf('B'));

      expect(outcome.result, QueueEditResult.ok);
      expect(outcome.removedItemIds, [1002]);
      expect(queue.order, ['A', 'C']);
    });

    test('refuses the playing entry', () async {
      final queue = _queue(['A', 'B']);
      final outcome = await PlayQueueEditor(queue, queue.snapshot('B')).remove(item: queue.idOf('B'));

      expect(outcome.result, QueueEditResult.isCurrent);
      expect(queue.removeCalls, 0);
    });

    test('an entry the server no longer has is notFound', () async {
      final queue = _queue(['A', 'B', 'C']);
      final snapshot = queue.snapshot('A');
      queue.entries.removeAt(1);

      final outcome = await PlayQueueEditor(queue, snapshot).remove(item: 1002);

      expect(outcome.result, QueueEditResult.notFound);
      expect(outcome.mutated, isFalse);
    });

    test('an entry outside the window, or with another ratingKey, is notFound', () async {
      final queue = _queue(['A', 'B', 'C']);
      final editor = PlayQueueEditor(queue, queue.snapshot('A'));

      expect((await editor.remove(item: 4242)).result, QueueEditResult.notFound);
      expect((await editor.remove(item: queue.idOf('B'), ratingKey: 'C')).result, QueueEditResult.notFound);
      expect(queue.removeCalls, 0);
    });

    test('a server error is failed', () async {
      final queue = _queue(['A', 'B'])
        ..removeError = MediaServerHttpException(type: MediaServerHttpErrorType.unknown, statusCode: 500);
      final outcome = await PlayQueueEditor(queue, queue.snapshot('A')).remove(item: queue.idOf('B'));

      expect(outcome.result, QueueEditResult.failed);
    });
  });

  group('move', () {
    test('puts an entry after another one ahead of the playing entry', () async {
      final queue = _queue(['A', 'B', 'C', 'D', 'E']);
      final editor = PlayQueueEditor(queue, queue.snapshot('B'));

      final outcome = await editor.move(item: queue.idOf('E'), after: queue.idOf('B'));

      expect(outcome.result, QueueEditResult.ok);
      expect(outcome.mutated, isTrue);
      expect(queue.order, ['A', 'B', 'E', 'C', 'D']);
    });

    test('never touches the playing entry or anything before it', () async {
      final queue = _queue(['A', 'B', 'C', 'D']);
      final editor = PlayQueueEditor(queue, queue.snapshot('B'));
      final a = queue.idOf('A');
      final b = queue.idOf('B');
      final c = queue.idOf('C');
      final d = queue.idOf('D');

      expect(
        (await editor.move(item: d, after: a)).result,
        QueueEditResult.notAllowed,
        reason: 'above the playing',
      );
      expect(
        (await editor.move(item: a, after: d)).result,
        QueueEditResult.notAllowed,
        reason: 'a played entry',
      );
      expect(
        (await editor.move(item: b, after: d)).result,
        QueueEditResult.notAllowed,
        reason: 'the playing entry',
      );
      expect(
        (await editor.move(item: c, after: c)).result,
        QueueEditResult.notAllowed,
        reason: 'after itself',
      );
      expect(queue.moveCalls, 0);
    });

    test('an unknown entry, a ratingKey mismatch or a server 404 is notFound', () async {
      final queue = _queue(['A', 'B', 'C', 'D']);
      final snapshot = queue.snapshot('A');
      final editor = PlayQueueEditor(queue, snapshot);

      expect((await editor.move(item: 4242, after: queue.idOf('A'))).result, QueueEditResult.notFound);
      expect(
        (await editor.move(item: queue.idOf('D'), after: queue.idOf('A'), ratingKey: 'C')).result,
        QueueEditResult.notFound,
      );
      queue.entries.removeWhere((e) => e.key == 'D');
      expect((await editor.move(item: 1004, after: queue.idOf('A'))).result, QueueEditResult.notFound);
    });

    test('an entry already in place is left alone', () async {
      final queue = _queue(['A', 'B', 'C']);
      final outcome = await PlayQueueEditor(
        queue,
        queue.snapshot('A'),
      ).move(item: queue.idOf('B'), after: queue.idOf('A'));

      expect(outcome.result, QueueEditResult.ok);
      expect(outcome.mutated, isFalse);
      expect(queue.moveCalls, 0);
    });
  });

  group('queueState', () {
    test('lists the window with offsets from the playing entry', () {
      final queue = _queue(['A', 'B', 'C']);
      final snapshot = queue.snapshot('B');

      final state = queueStatePayload(
        snapshot,
        next: {'ratingKey': 'C', 'title': 'Title C'},
        edgeBefore: false,
        edgeAfter: false,
      );

      expect(state['playQueueId'], 77);
      expect(state['version'], 1);
      expect(state['total'], 3);
      expect(state['currentItem'], queue.idOf('B'));
      expect(state['next'], {'ratingKey': 'C', 'title': 'Title C'});
      expect(state['hasMoreBefore'], isFalse);
      expect(state['hasMoreAfter'], isFalse);
      final items = state['items'] as List;
      expect(items.map((i) => (i as Map)['offset']), [-1, 0, 1]);
      expect(items.map((i) => (i as Map)['current']), [false, true, false]);
      expect(items.first, {
        'item': queue.idOf('A'),
        'ratingKey': 'A',
        'offset': -1,
        'title': 'Title A',
        'type': 'episode',
        'current': false,
      });
    });

    test('caps the list and says there is more', () {
      final keys = [for (var i = 1; i <= 120; i++) 'k$i'];
      final queue = _queue(keys);
      final state = queueStatePayload(queue.snapshot('k60'));

      final items = state['items'] as List;
      expect(items, hasLength(maxQueueStateItems));
      expect(items.where((i) => (i as Map)['current'] == true), hasLength(1));
      expect(state['hasMoreBefore'], isTrue);
      expect(state['hasMoreAfter'], isTrue);
    });

    test('omits what it cannot know', () {
      final queue = _queue(['A', 'B']);
      final state = queueStatePayload(queue.snapshot('A'));

      expect(state.containsKey('hasMoreBefore'), isFalse);
      expect(state.containsKey('hasMoreAfter'), isFalse);
      expect(state.containsKey('next'), isFalse);
    });

    test('window edges are read from the server only when the window is not the whole queue', () async {
      final whole = _queue(['A', 'B', 'C']);
      expect(await PlayQueueEditor(whole, whole.snapshot('B')).windowEdges(), (before: false, after: false));
      expect(whole.reads, isEmpty);

      final keys = [for (var i = 1; i <= 120; i++) 'k$i'];
      final big = _queue(keys);
      final middle = await PlayQueueEditor(big, big.snapshot('k60', windowFrom: 35, windowTo: 86)).windowEdges();
      expect(middle, (before: true, after: true));
      final start = await PlayQueueEditor(big, big.snapshot('k1', windowTo: 51)).windowEdges();
      expect(start, (before: false, after: true));
    });
  });

  group('keys checked before any queue exists (a movie playing alone)', () {
    test('each key is checked once; the refusals are named', () async {
      final queue = _queue(['A'])
        ..library['M'] = MediaKind.movie
        ..library['SHOW'] = MediaKind.show;

      final refused = await checkQueueAddKeys(queue, ['M', '404', 'SHOW', 'M']);

      expect(refused, {'404': QueueAddOutcome.notFound, 'SHOW': QueueAddOutcome.notPlayable});
      expect(addRefusedOutright(['M', '404'], refused), isNull, reason: 'one key can be added');
      final outright = addRefusedOutright(['404', 'SHOW'], refused)!;
      expect(outright.result, QueueEditResult.notFound);
      expect(outright.mutated, isFalse);
      expect(outright.added.map((line) => line.toJson()), [
        {'ratingKey': '404', 'result': 'notFound'},
        {'ratingKey': 'SHOW', 'result': 'notPlayable'},
      ]);
      expect(queue.addCalls, 0);
    });

    test('a lookup the server failed makes the refusal failed', () async {
      final queue = _queue(['A'])..fetchFails.add('77');

      final refused = await checkQueueAddKeys(queue, ['77', '404']);

      expect(addRefusedOutright(['77', '404'], refused)!.result, QueueEditResult.failed);
    });

    test('an add that failed before the queue changed lists every key', () {
      expect(addLinesUnchanged(['M', '404'], {'404': QueueAddOutcome.notFound}).map((line) => line.toJson()), [
        {'ratingKey': 'M', 'result': 'failed'},
        {'ratingKey': '404', 'result': 'notFound'},
      ]);
    });
  });

  test('a reply adds the add lines, and stale when the change could not be read back', () {
    const add = QueueEditRequest(
      op: QueueEditOp.add,
      serverId: 's',
      ratingKeys: ['1'],
      position: QueueEditPosition.end,
    );
    const remove = QueueEditRequest(op: QueueEditOp.remove, item: 5);
    const added = QueueEditOutcome(
      QueueEditResult.ok,
      mutated: true,
      added: [QueueAddKeyResult('1', QueueAddOutcome.added, item: 9)],
    );
    const line = {'ratingKey': '1', 'result': 'added', 'item': 9};

    expect(queueEditReplyExtras(add, added), {
      'added': [line],
    });
    expect(queueEditReplyExtras(add, added, stale: true), {
      'added': [line],
      'stale': true,
    });
    expect(queueEditReplyExtras(remove, const QueueEditOutcome(QueueEditResult.ok, mutated: true), stale: true), {
      'stale': true,
    });
    expect(queueEditReplyExtras(remove, const QueueEditOutcome(QueueEditResult.ok)), isEmpty);
  });

  test('only a reply that goes to a remote wants the queue state', () {
    expect(QueueEditReply(send: (_) {}).wantsState, isTrue);
    expect(QueueEditReply().wantsState, isFalse);
  });

  test('with no player, the answer is noQueue, or busy while a remote launch runs', () {
    expect(queueEditResultWithoutPlayer(remoteLaunchInFlight: false), QueueEditResult.noQueue);
    expect(queueEditResultWithoutPlayer(remoteLaunchInFlight: true), QueueEditResult.busy);
  });

  test('a request is answered exactly once, echoing its id and op', () {
    final sent = <Map<String, dynamic>>[];
    final reply = QueueEditReply(requestId: 'r1', op: 'get', send: sent.add);

    reply(QueueEditResult.ok, {'total': 3});
    reply(QueueEditResult.failed);

    expect(sent, [
      {'requestId': 'r1', 'op': 'get', 'result': 'ok', 'total': 3},
    ]);
    expect(reply.sent, isTrue);
  });

  test('a reply with nowhere to send (the Queue panel) keeps its one answer to read back', () {
    final reply = QueueEditReply();
    expect(reply.result, isNull);

    reply(QueueEditResult.busy, {'total': 3});
    reply(QueueEditResult.ok);

    expect(reply.result, QueueEditResult.busy);
    expect(reply.sent, isTrue);
  });
}
