import 'dart:math' as math;

import '../../exceptions/media_server_exceptions.dart';
import '../../media/media_item.dart';
import '../../media/media_kind.dart';
import '../../models/plex/play_queue_response.dart';
import '../../providers/playback_state_provider.dart' show PlayQueueOrigin;
import '../../utils/app_logger.dart';

// Fork (#118): reading and editing the queue that is playing, for the
// companion remote's `queueEdit` (58) and its `queueState` (59) reply
// (COMPANION_PROTOCOL.md §4e). Everything here is independent of the player
// screen: the screen hands in a snapshot of its queue and the server calls,
// and applies the outcome.
//
// What the server does (measured on PMS, 2026-12-08): Plex's selected queue
// entry never follows Plezy's playback, so `next=1` and Plex's own spot for an
// add land relative to where the queue started. Every add is therefore a
// plain add followed by a move after an entry Plezy picks from its own
// playing entry. A move without `after` goes to the very top, so `after` is
// always sent. An add of a key the server does not know is a silent no-op.

/// What a `queueEdit` asks for.
enum QueueEditOp { get, add, remove, move }

/// Where an add puts its items.
enum QueueEditPosition { next, end }

/// `queueState.result`; the wire value is the name.
enum QueueEditResult { ok, partial, noQueue, busy, invalid, notFound, isCurrent, notAllowed, failed }

/// One key's outcome in `queueState.added`; the wire value is the name.
enum QueueAddOutcome { added, notFound, notPlayable, failed }

/// Most keys one add may carry.
const maxQueueEditKeys = 20;

/// Longest `requestId` a reply echoes.
const maxQueueEditRequestIdLength = 64;

/// Most entries a `queueState` lists, the playing one included.
const maxQueueStateItems = 51;

/// A validated `queueEdit` request.
class QueueEditRequest {
  const QueueEditRequest({
    required this.op,
    this.requestId,
    this.serverId,
    this.ratingKeys = const [],
    this.position,
    this.item,
    this.after,
    this.ratingKey,
  });

  final QueueEditOp op;
  final String? requestId;

  /// add: the server the keys belong to; must be the playing item's.
  final String? serverId;

  /// add: 1-[maxQueueEditKeys] keys, in the order they should play.
  final List<String> ratingKeys;

  /// add: where the keys go.
  final QueueEditPosition? position;

  /// remove / move: the queue entry (`playQueueItemID`).
  final int? item;

  /// move: the entry [item] goes after.
  final int? after;

  /// remove / move: the entry's ratingKey, when the controller wants the
  /// entry checked before it is touched.
  final String? ratingKey;
}

/// A parsed `queueEdit`: the request, or null when anything was off, plus
/// what the reply may echo either way.
class QueueEditParseResult {
  const QueueEditParseResult({this.request, this.requestId, this.op});

  final QueueEditRequest? request;
  final String? requestId;
  final String? op;
}

/// Sends the one `queueState` a request gets. Any later call is dropped and
/// logged: a request is answered exactly once.
class QueueEditReply {
  QueueEditReply({this.requestId, this.op, this._send});

  final String? requestId;
  final String? op;
  final void Function(Map<String, dynamic> data)? _send;
  QueueEditResult? _result;

  bool get sent => _result != null;

  /// Whether the answer goes to a remote, which gets the queue's state with
  /// it. The Queue panel's reply has nowhere to send it.
  bool get wantsState => _send != null;

  /// The answer given, once there is one. A reply with nothing to send it to
  /// (the Queue panel's) is read back through this.
  QueueEditResult? get result => _result;

  void call(QueueEditResult result, [Map<String, dynamic> state = const {}]) {
    if (sent) {
      appLogger.w('queueEdit: a second reply for one request was dropped (${result.name})');
      return;
    }
    _result = result;
    _send?.call({'requestId': ?requestId, 'op': ?op, 'result': result.name, ...state});
  }
}

/// Runs one edit on the open player and resolves with its answer: the Queue
/// panel's way into the path a remote's `queueEdit` takes.
typedef QueueEditHandler = Future<QueueEditResult> Function(QueueEditRequest request);

/// The queue as the player has it: the server queue, its window around the
/// playing entry, and what the player knows about how it came to be.
class PlayQueueEditSnapshot {
  const PlayQueueEditSnapshot({
    required this.playQueueId,
    required this.currentItemId,
    required this.items,
    required this.total,
    this.version,
    this.origin = PlayQueueOrigin.automatic,
    this.handAddedItemIds = const [],
  });

  final int playQueueId;

  /// Plezy's playing entry. Not the server's selected entry, which never
  /// follows Plezy's playback.
  final int currentItemId;

  /// The loaded window; holds [currentItemId].
  final List<MediaItem> items;
  final int total;
  final int? version;
  final PlayQueueOrigin origin;
  final List<int> handAddedItemIds;

  int indexOf(int itemId) => items.indexWhere((item) => queueItemIdOf(item) == itemId);

  int get currentIndex => indexOf(currentItemId);

  /// Whether [items] is the whole queue.
  bool get coversWholeQueue => items.length >= total;
}

/// The server calls an edit makes, so tests can fake them. Each throws on
/// failure; a missing queue entry is a [MediaServerHttpException] with status
/// 404.
abstract interface class PlayQueueEditServer {
  /// The item behind [ratingKey], or null when the server has none.
  Future<MediaItem?> fetchItem(String ratingKey);

  /// One plain add (no `next`); never replayed on another endpoint.
  Future<PlayQueueResponse> addItem(int playQueueId, String ratingKey);

  /// Move [itemId] to just after [afterItemId].
  Future<void> moveItem(int playQueueId, int itemId, int afterItemId);

  Future<void> removeItem(int playQueueId, int itemId);

  /// A window around [center]; null when the read failed. Nothing read here
  /// is ever published to the player's queue.
  Future<PlayQueueResponse?> readWindow(
    int playQueueId, {
    required int center,
    required int window,
    bool includeBefore = true,
  });
}

/// One key's line in `queueState.added`.
class QueueAddKeyResult {
  const QueueAddKeyResult(this.ratingKey, this.result, {this.item});

  final String ratingKey;
  final QueueAddOutcome result;

  /// The new queue entry, when one exists.
  final int? item;

  Map<String, dynamic> toJson() => {'ratingKey': ratingKey, 'result': result.name, 'item': ?item};
}

/// What an edit did.
class QueueEditOutcome {
  const QueueEditOutcome(
    this.result, {
    this.mutated = false,
    this.added = const [],
    this.addedItemIds = const [],
    this.removedItemIds = const [],
  });

  final QueueEditResult result;

  /// Whether the server queue changed, so the player must re-read it.
  final bool mutated;

  /// add: one line per requested key, in request order.
  final List<QueueAddKeyResult> added;

  /// add: the new entries now in the queue, in play order.
  final List<int> addedItemIds;

  /// remove: the entries taken out.
  final List<int> removedItemIds;
}

/// MainScreen's answer when no player takes a `queueEdit`: nothing is queued,
/// unless a remote launch is about to open a player (then try again).
QueueEditResult queueEditResultWithoutPlayer({required bool remoteLaunchInFlight}) =>
    remoteLaunchInFlight ? QueueEditResult.busy : QueueEditResult.noQueue;

/// What a reply adds beside the queue's state: for an add, one line per
/// requested key; and `stale` when the server took the change but the player
/// could not read the queue back yet (the result is still the real one, so a
/// controller must not send the change again).
Map<String, dynamic> queueEditReplyExtras(QueueEditRequest request, QueueEditOutcome outcome, {bool stale = false}) => {
  if (request.op == QueueEditOp.add) 'added': [for (final line in outcome.added) line.toJson()],
  if (stale) 'stale': true,
};

/// Looks every key up at once. Each key that cannot be added maps to why; a
/// key not named is a movie or an episode the server has.
Future<Map<String, QueueAddOutcome>> checkQueueAddKeys(PlayQueueEditServer server, List<String> ratingKeys) async {
  final keys = ratingKeys.toSet().toList();
  final refusals = await Future.wait([for (final key in keys) _checkPlayable(server, key)]);
  return {for (var i = 0; i < keys.length; i++) keys[i]: ?refusals[i]};
}

/// The answer to an add none of whose keys can be added ([refused] from
/// [checkQueueAddKeys]), or null when one can: `failed` when a lookup failed,
/// else `notFound`. Nothing has changed then.
QueueEditOutcome? addRefusedOutright(List<String> ratingKeys, Map<String, QueueAddOutcome> refused) {
  if (ratingKeys.any((key) => !refused.containsKey(key))) return null;
  final serverFailed = refused.values.contains(QueueAddOutcome.failed);
  return QueueEditOutcome(
    serverFailed ? QueueEditResult.failed : QueueEditResult.notFound,
    added: [for (final key in ratingKeys) QueueAddKeyResult(key, refused[key]!)],
  );
}

/// The lines of an add that changed nothing because it failed before the
/// queue was touched: each key's refusal, else `failed`.
List<QueueAddKeyResult> addLinesUnchanged(List<String> ratingKeys, Map<String, QueueAddOutcome> refused) => [
  for (final key in ratingKeys) QueueAddKeyResult(key, refused[key] ?? QueueAddOutcome.failed),
];

/// Null when [key] names a movie or an episode, else why not.
Future<QueueAddOutcome?> _checkPlayable(PlayQueueEditServer server, String key) async {
  try {
    final item = await server.fetchItem(key);
    if (item == null) return QueueAddOutcome.notFound;
    if (item.kind != MediaKind.episode && item.kind != MediaKind.movie) return QueueAddOutcome.notPlayable;
    return null;
  } catch (e) {
    appLogger.w('queueEdit: could not look up an item to add', error: e);
    return QueueAddOutcome.failed;
  }
}

/// The id Plex gave [item] in its queue, if it came from one.
int? queueItemIdOf(MediaItem item) => item is PlexMediaItem ? item.playQueueItemId : null;

/// Applies one `queueEdit` to the server queue described by [snapshot].
/// Never touches the player: the caller re-reads the queue and re-resolves
/// next/previous when [QueueEditOutcome.mutated] is set.
class PlayQueueEditor {
  PlayQueueEditor(this.server, this.snapshot, {this.readBackDelay = const Duration(milliseconds: 1500)});

  final PlayQueueEditServer server;
  final PlayQueueEditSnapshot snapshot;

  /// How long a timed-out add waits before its second read-back: the server
  /// can apply an add a moment after the request timed out.
  final Duration readBackDelay;

  /// Plex answers up to ~300 entries per window read (measured).
  static const _maxWindow = 300;

  /// Bounds a paged read of a very long queue.
  static const _maxTailPages = 20;

  /// An automatic queue (a shuffled library) can run on for thousands of
  /// entries; its "end" never needs more than this many tail pages.
  static const _maxAutomaticTailPages = 2;

  int get _queueId => snapshot.playQueueId;

  /// Add [ratingKeys] after the playing entry ([QueueEditPosition.next]) or at
  /// the end ([QueueEditPosition.end]), keeping their order. Every key is
  /// checked before the queue changes (all at once; [checked] when the caller
  /// already ran [checkQueueAddKeys]); one key per server add, each moved in
  /// right after the one before it.
  Future<QueueEditOutcome> add({
    required List<String> ratingKeys,
    required QueueEditPosition position,
    Map<String, QueueAddOutcome>? checked,
  }) async {
    if (snapshot.currentIndex == -1) return const QueueEditOutcome(QueueEditResult.failed);

    final refused = checked ?? await checkQueueAddKeys(server, ratingKeys);
    final refusedOutright = addRefusedOutright(ratingKeys, refused);
    if (refusedOutright != null) return refusedOutright;

    final firstAnchor = await _anchorFor(position);
    if (firstAnchor == null) {
      return QueueEditOutcome(QueueEditResult.failed, added: addLinesUnchanged(ratingKeys, refused));
    }

    final knownIds = <int>{for (final item in snapshot.items) ?queueItemIdOf(item), ...snapshot.handAddedItemIds};
    var knownVersion = snapshot.version;
    var anchor = firstAnchor;
    var mutated = false;
    var stopped = false;
    final results = <QueueAddKeyResult>[];
    final addedIds = <int>[];

    for (final key in ratingKeys) {
      final refusal = refused[key];
      if (refusal != null) {
        results.add(QueueAddKeyResult(key, refusal));
        continue;
      }
      if (stopped) {
        results.add(QueueAddKeyResult(key, QueueAddOutcome.failed));
        continue;
      }

      final step = await _addOne(key, knownIds: knownIds, knownVersion: knownVersion);
      final newId = step.itemId;
      if (newId == null) {
        // A key the server took as a no-op: it is not in the queue.
        results.add(QueueAddKeyResult(key, step.serverFailed ? QueueAddOutcome.failed : QueueAddOutcome.notFound));
        if (step.serverFailed) stopped = true;
        continue;
      }
      mutated = true;
      knownIds.add(newId);
      knownVersion = step.version ?? knownVersion;

      try {
        await server.moveItem(_queueId, newId, anchor);
      } catch (e) {
        appLogger.w('queueEdit: could not move the new entry into place; taking it out again', error: e);
        var removed = false;
        try {
          await server.removeItem(_queueId, newId);
          removed = true;
        } catch (e) {
          appLogger.w('queueEdit: could not take the misplaced entry out', error: e);
        }
        results.add(QueueAddKeyResult(key, QueueAddOutcome.failed, item: removed ? null : newId));
        stopped = true;
        continue;
      }
      anchor = newId;
      addedIds.add(newId);
      results.add(QueueAddKeyResult(key, QueueAddOutcome.added, item: newId));
    }

    final addedCount = addedIds.length;
    final QueueEditResult result;
    if (addedCount == ratingKeys.length) {
      result = QueueEditResult.ok;
    } else if (addedCount > 0) {
      result = QueueEditResult.partial;
    } else if (results.any((r) => r.result == QueueAddOutcome.failed)) {
      result = QueueEditResult.failed;
    } else {
      result = QueueEditResult.notFound;
    }
    return QueueEditOutcome(result, mutated: mutated, added: results, addedItemIds: addedIds);
  }

  /// Take [item] out of the queue. The playing entry stays: skipping it is
  /// `nextTrack`'s job.
  Future<QueueEditOutcome> remove({required int item, String? ratingKey}) async {
    if (item == snapshot.currentItemId) return const QueueEditOutcome(QueueEditResult.isCurrent);
    final index = snapshot.indexOf(item);
    if (index == -1 || (ratingKey != null && snapshot.items[index].id != ratingKey)) {
      return const QueueEditOutcome(QueueEditResult.notFound);
    }
    try {
      await server.removeItem(_queueId, item);
    } on MediaServerHttpException catch (e) {
      if (e.statusCode == 404) return const QueueEditOutcome(QueueEditResult.notFound);
      appLogger.w('queueEdit: remove failed', error: e);
      return const QueueEditOutcome(QueueEditResult.failed);
    } catch (e) {
      appLogger.w('queueEdit: remove failed', error: e);
      return const QueueEditOutcome(QueueEditResult.failed);
    }
    return QueueEditOutcome(QueueEditResult.ok, mutated: true, removedItemIds: [item]);
  }

  /// Put [item] right after [after]. Only entries after the playing one move,
  /// and never ahead of it: [after] is the playing entry or one after it.
  Future<QueueEditOutcome> move({required int item, required int after, String? ratingKey}) async {
    if (item == after || item == snapshot.currentItemId) return const QueueEditOutcome(QueueEditResult.notAllowed);
    final itemIndex = snapshot.indexOf(item);
    final afterIndex = snapshot.indexOf(after);
    if (itemIndex == -1 || afterIndex == -1 || (ratingKey != null && snapshot.items[itemIndex].id != ratingKey)) {
      return const QueueEditOutcome(QueueEditResult.notFound);
    }
    final currentIndex = snapshot.currentIndex;
    if (currentIndex == -1 || itemIndex <= currentIndex || afterIndex < currentIndex) {
      return const QueueEditOutcome(QueueEditResult.notAllowed);
    }
    // Already there: nothing to change.
    if (itemIndex == afterIndex + 1) return const QueueEditOutcome(QueueEditResult.ok);
    try {
      await server.moveItem(_queueId, item, after);
    } on MediaServerHttpException catch (e) {
      if (e.statusCode == 404) return const QueueEditOutcome(QueueEditResult.notFound);
      appLogger.w('queueEdit: move failed', error: e);
      return const QueueEditOutcome(QueueEditResult.failed);
    } catch (e) {
      appLogger.w('queueEdit: move failed', error: e);
      return const QueueEditOutcome(QueueEditResult.failed);
    }
    return const QueueEditOutcome(QueueEditResult.ok, mutated: true);
  }

  /// Whether the queue has entries before the first and after the last item
  /// of the snapshot's window; null for a side whose read failed.
  Future<({bool? before, bool? after})> windowEdges() async {
    final items = snapshot.items;
    if (items.isEmpty) return (before: null, after: null);
    if (snapshot.coversWholeQueue) return (before: false, after: false);
    final firstId = queueItemIdOf(items.first);
    final lastId = queueItemIdOf(items.last);

    Future<bool?> hasBeyond(int? center, {required bool before}) async {
      if (center == null) return null;
      try {
        final response = await server.readWindow(_queueId, center: center, window: 4);
        final ids = [for (final item in response?.items ?? const <MediaItem>[]) queueItemIdOf(item)];
        final index = ids.indexOf(center);
        if (index == -1) return null;
        return before ? index > 0 : index < ids.length - 1;
      } catch (_) {
        return null;
      }
    }

    final edges = await Future.wait([hasBeyond(firstId, before: true), hasBeyond(lastId, before: false)]);
    return (before: edges[0], after: edges[1]);
  }

  /// The entry the first new item goes after. Null when it could not be
  /// worked out; nothing has changed then.
  Future<int?> _anchorFor(QueueEditPosition position) async {
    final current = snapshot.currentItemId;
    if (position == QueueEditPosition.next) return current;

    if (snapshot.origin == PlayQueueOrigin.explicit) {
      if (snapshot.coversWholeQueue) return queueItemIdOf(snapshot.items.last);
      final tail = await readTail();
      return tail?.last;
    }

    // An automatic queue (a show's episodes, a shuffle) runs on for hundreds
    // of entries: "the end" is after the last entry added by hand that is
    // still ahead of the playing one, else right after the playing one.
    final handAdded = snapshot.handAddedItemIds.toSet();
    if (handAdded.isEmpty) return current;
    var ahead = [for (final item in snapshot.items.skip(snapshot.currentIndex + 1)) ?queueItemIdOf(item)];
    final windowIds = {for (final item in snapshot.items) ?queueItemIdOf(item)};
    if (!snapshot.coversWholeQueue && handAdded.any((id) => !windowIds.contains(id))) {
      final tail = await _readTail(maxPages: _maxAutomaticTailPages);
      if (tail.ids case final ids?) {
        ahead = ids.skip(1).toList();
      } else if (!tail.tooLong) {
        return null;
      }
      // Too long to read to its end: the hand-added entries within the
      // loaded window stand in.
    }
    for (var i = ahead.length - 1; i >= 0; i--) {
      if (handAdded.contains(ahead[i])) return ahead[i];
    }
    return current;
  }

  /// Every entry from the playing one to the end of the queue, in order,
  /// read into a scratch list that is never published to the player's queue.
  /// Long queues are read in pages, up to [maxPages]. Null when a read failed
  /// or the queue runs on past that.
  Future<List<int>?> readTail({int maxPages = _maxTailPages}) async => (await _readTail(maxPages: maxPages)).ids;

  /// [readTail], telling a queue too long to read apart from a failed read.
  ///
  /// Plex answers `includeBefore=0` with the `window` entries strictly AFTER
  /// the centre, the centre itself left out (measured 2026-12-08); a reply
  /// that holds the centre anyway is read from just past it. A page short of
  /// a full window, or with nothing new, reached the end.
  Future<({List<int>? ids, bool tooLong})> _readTail({required int maxPages}) async {
    final ids = <int>[snapshot.currentItemId];
    final seen = <int>{snapshot.currentItemId};
    final pageSize = math.min(math.max(snapshot.total, 2), _maxWindow);
    for (var page = 0; page < maxPages; page++) {
      final center = ids.last;
      final PlayQueueResponse? response;
      try {
        response = await server.readWindow(_queueId, center: center, window: pageSize, includeBefore: false);
      } catch (_) {
        return (ids: null, tooLong: false);
      }
      final items = response?.items;
      if (items == null) return (ids: null, tooLong: false);
      var pageIds = [for (final item in items) ?queueItemIdOf(item)];
      final centerAt = pageIds.indexOf(center);
      if (centerAt != -1) pageIds = pageIds.sublist(centerAt + 1);
      final fresh = [
        for (final id in pageIds)
          if (seen.add(id)) id,
      ];
      ids.addAll(fresh);
      if (fresh.isEmpty || pageIds.length < pageSize) return (ids: ids, tooLong: false);
    }
    appLogger.w('queueEdit: the queue is longer than a bounded read; giving up on its end');
    return (ids: null, tooLong: true);
  }

  /// One plain add of [key]. The new entry is the reply's last-added id, once
  /// it is shown to be new: an unknown key leaves that id where it was. A
  /// timed-out add is never sent again; the queue is read back instead.
  Future<_AddStep> _addOne(String key, {required Set<int> knownIds, required int? knownVersion}) async {
    final PlayQueueResponse reply;
    try {
      reply = await server.addItem(_queueId, key);
    } on MediaServerHttpException catch (e) {
      if (!e.isTransient) {
        appLogger.w('queueEdit: add failed', error: e);
        return const _AddStep.failed();
      }
      appLogger.w('queueEdit: add timed out; reading the queue back instead of adding again', error: e);
      return _readBackAfterTimeout(knownIds: knownIds, knownVersion: knownVersion);
    } catch (e) {
      appLogger.w('queueEdit: add failed', error: e);
      return const _AddStep.failed();
    }
    final newId = _newEntry(reply, knownIds: knownIds, knownVersion: knownVersion);
    return newId == null ? const _AddStep.notAdded() : _AddStep(newId, reply.playQueueVersion);
  }

  /// After an add that timed out: the add counts only when the queue read
  /// back names a new last-added entry. The server can apply the add a moment
  /// after the timeout, so a first read that finds nothing new is followed by
  /// one more after [readBackDelay]. Unknown counts as failed.
  Future<_AddStep> _readBackAfterTimeout({required Set<int> knownIds, required int? knownVersion}) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      if (attempt > 0) await Future<void>.delayed(readBackDelay);
      final PlayQueueResponse? queue;
      try {
        queue = await server.readWindow(_queueId, center: snapshot.currentItemId, window: 1);
      } catch (_) {
        continue;
      }
      if (queue == null) continue;
      final landed = _newEntry(queue, knownIds: knownIds, knownVersion: knownVersion);
      if (landed != null) return _AddStep(landed, queue.playQueueVersion);
    }
    return const _AddStep.failed();
  }

  int? _newEntry(PlayQueueResponse reply, {required Set<int> knownIds, required int? knownVersion}) {
    final id = reply.playQueueLastAddedItemID;
    if (id == null || knownIds.contains(id)) return null;
    final version = reply.playQueueVersion;
    if (version != null && knownVersion != null && version <= knownVersion) return null;
    return id;
  }
}

class _AddStep {
  const _AddStep(this.itemId, this.version) : serverFailed = false;

  const _AddStep.notAdded() : itemId = null, version = null, serverFailed = false;

  const _AddStep.failed() : itemId = null, version = null, serverFailed = true;

  final int? itemId;
  final int? version;
  final bool serverFailed;
}

/// The `queueState` body for [snapshot]: the window around the playing entry
/// (at most [maxQueueStateItems]), each entry's offset from it, and [next],
/// the player's own next item.
Map<String, dynamic> queueStatePayload(
  PlayQueueEditSnapshot snapshot, {
  Map<String, dynamic>? next,
  bool? edgeBefore,
  bool? edgeAfter,
}) {
  final items = snapshot.items;
  final currentIndex = snapshot.currentIndex;
  final before = currentIndex < 0 ? 0 : currentIndex;
  final after = currentIndex < 0 ? 0 : items.length - 1 - currentIndex;
  const room = maxQueueStateItems - 1;
  final shownBefore = math.min(before, math.max(room ~/ 2, room - after));
  final shownAfter = math.min(after, room - shownBefore);
  final from = before - shownBefore;
  final to = currentIndex < 0 ? 0 : currentIndex + shownAfter + 1;

  bool? hasMore(int shown, int loaded, bool? edge) {
    if (shown < loaded) return true;
    return edge;
  }

  return {
    'playQueueId': snapshot.playQueueId,
    'version': ?snapshot.version,
    'total': snapshot.total,
    'currentItem': snapshot.currentItemId,
    'next': ?next,
    'items': [
      if (currentIndex >= 0)
        for (var i = from; i < to; i++) _itemPayload(items[i], offset: i - currentIndex),
    ],
    'hasMoreBefore': ?hasMore(shownBefore, before, edgeBefore),
    'hasMoreAfter': ?hasMore(shownAfter, after, edgeAfter),
  };
}

Map<String, dynamic> _itemPayload(MediaItem item, {required int offset}) => {
  'item': queueItemIdOf(item),
  'ratingKey': item.id,
  'offset': offset,
  'title': item.title,
  'showTitle': ?item.grandparentTitle,
  'seasonNumber': ?item.parentIndex,
  'episodeNumber': ?item.index,
  'year': ?item.year,
  'type': item.kind.id,
  'current': offset == 0,
};
