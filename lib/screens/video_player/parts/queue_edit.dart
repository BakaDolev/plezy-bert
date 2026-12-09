part of '../../video_player_screen.dart';

// Fork (#118): the companion remote's `queueEdit` (58) on the open player,
// and the Queue panel's row menus on the same path. The edit logic lives in
// PlayQueueEditor; this part checks that the player is settled, applies the
// outcome to the player's queue and next/previous, and answers with one
// `queueState` (59), or to the panel with the result. The playing video is
// never paused, reloaded or seeked by an edit.

/// The queue-edit lock and the counters around it, for one player screen.
///
/// Edits run one at a time. Item navigation (Next, Previous, a queue tap, the
/// Up Next countdown) and the end-of-video decision wait for an edit in
/// flight, then read their target again, so nothing plays an entry an edit
/// just took out. An edit in turn answers `busy` while the player is
/// starting, switching items, setting up its queue or loading next/previous.
class _QueueEditSession {
  final SerialFutureQueue _lock = SerialFutureQueue();
  int _pending = 0;
  Completer<void>? _idle;
  int _navigations = 0;
  int _queueSetups = 0;
  int _adjacencyLoads = 0;

  /// True from the player's creation until its start's queue setup and the
  /// next/previous load after it have finished: until then the player's own
  /// queue setup can still replace a queue an edit built.
  bool _starting = true;
  int _startup = 0;

  int? _staleQueueId;
  int _staleMark = 0;

  /// Bumped by every edit that changed the server queue: an adjacency load
  /// that started before it read the old queue and is dropped.
  int epoch = 0;

  /// Whether an edit is queued or running.
  bool get editing => _pending > 0;

  bool get navigating => _navigations > 0;

  bool get settingUpQueue => _queueSetups > 0;

  bool get starting => _starting;

  /// Whether a next/previous load is running.
  bool get loadingAdjacent => _adjacencyLoads > 0;

  /// A player start (or a retried one) begins; [endStartup] with the
  /// returned token ends it. A newer start's token outlives an older one's.
  int beginStartup() {
    _starting = true;
    return ++_startup;
  }

  void endStartup(int token) {
    if (token == _startup) _starting = false;
  }

  void adjacencyLoadStarted() => _adjacencyLoads++;

  void adjacencyLoadEnded() => _adjacencyLoads--;

  /// The server queue [queueId] took an edit the player could not read back.
  /// Returns a mark that a later stale edit, or a read that succeeded,
  /// retires.
  int markStale(int queueId) {
    _staleQueueId = queueId;
    return ++_staleMark;
  }

  bool isStale(int queueId, int mark) => _staleQueueId == queueId && _staleMark == mark;

  void clearStale() => _staleQueueId = null;

  /// Completes once no edit is queued or running.
  Future<void> waitForIdle() => _idle?.future ?? Future<void>.value();

  Future<T> run<T>(Future<T> Function() edit) {
    _pending++;
    _idle ??= Completer<void>();
    return _lock.run(edit).whenComplete(() {
      if (--_pending > 0) return;
      final idle = _idle;
      _idle = null;
      idle?.complete();
    });
  }

  /// Runs an item navigation that edits must not overlap.
  Future<T> navigate<T>(Future<T> Function() navigation) async {
    _navigations++;
    try {
      return await navigation();
    } finally {
      _navigations--;
    }
  }

  /// Marks the player's own queue setup, until [setup] ends.
  Future<T> trackQueueSetup<T>(Future<T> setup) {
    _queueSetups++;
    return setup.whenComplete(() => _queueSetups--);
  }

  PlaybackStateProvider? _panelState;
  QueueEditHandler? _panelHandler;

  /// Hands [handler] to the Queue panel through [playbackState].
  void offerToPanel(PlaybackStateProvider playbackState, QueueEditHandler handler) {
    _panelState = playbackState;
    _panelHandler = handler;
    playbackState.queueEditHandler = handler;
  }

  /// Takes the panel's handler back, unless a newer player has put in its own.
  void withdrawFromPanel() {
    final playbackState = _panelState;
    if (playbackState != null && identical(playbackState.queueEditHandler, _panelHandler)) {
      playbackState.queueEditHandler = null;
    }
    _panelState = null;
    _panelHandler = null;
  }
}

/// [PlayQueueEditServer] on a Plex server.
class _PlexQueueEditServer implements PlayQueueEditServer {
  _PlexQueueEditServer(this._client, {this.libraryId, this.libraryTitle});

  final PlexClient _client;
  final String? libraryId;
  final String? libraryTitle;

  @override
  Future<MediaItem?> fetchItem(String ratingKey) => _client.fetchItem(ratingKey);

  @override
  Future<PlayQueueResponse> addItem(int playQueueId, String ratingKey) async =>
      _client.addToPlayQueue(playQueueId, await _client.buildMetadataUri(ratingKey));

  @override
  Future<void> moveItem(int playQueueId, int itemId, int afterItemId) =>
      _client.movePlayQueueItem(playQueueId, itemId, afterItemId);

  @override
  Future<void> removeItem(int playQueueId, int itemId) => _client.removePlayQueueItem(playQueueId, itemId);

  @override
  Future<PlayQueueResponse?> readWindow(
    int playQueueId, {
    required int center,
    required int window,
    bool includeBefore = true,
  }) => _client.getPlayQueue(
    playQueueId,
    center: '$center',
    window: window,
    includeBefore: includeBefore ? 1 : 0,
    librarySectionID: libraryId,
    librarySectionTitle: libraryTitle,
  );
}

extension _VideoPlayerQueueEditMethods on VideoPlayerScreenState {
  /// The receiver's `onQueueEdit` slot.
  void _onRemoteQueueEdit(QueueEditRequest request, QueueEditReply reply) {
    unawaited(_queueEdit.run(() => _runQueueEdit(request, reply)));
  }

  /// Offers the Queue panel's row menus the remote's edit path. Installed
  /// beside the receiver's `onQueueEdit`.
  void _offerQueueEditsToPanel() {
    try {
      _queueEdit.offerToPanel(context.read<PlaybackStateProvider>(), _onPanelQueueEdit);
    } catch (e) {
      appLogger.d('Queue panel edits unavailable (no playback state)', error: e);
    }
  }

  /// An edit from the Queue panel: the remote's path, with the answer handed
  /// back instead of sent as a `queueState`. The now-playing frame sent after
  /// it keeps remotes in step.
  Future<QueueEditResult> _onPanelQueueEdit(QueueEditRequest request) async {
    final reply = QueueEditReply();
    await _queueEdit.run(() => _runQueueEdit(request, reply));
    return reply.result ?? QueueEditResult.failed;
  }

  Future<void> _runQueueEdit(QueueEditRequest request, QueueEditReply reply) async {
    try {
      await _applyQueueEdit(request, reply);
    } catch (e, st) {
      appLogger.e('queueEdit: failed', error: e, stackTrace: st);
    } finally {
      // Every request gets its one answer.
      if (!reply.sent) reply(QueueEditResult.failed);
    }
  }

  /// Whether the player is gone or on its way out: an edit stops its network
  /// work then and only answers.
  bool get _queueEditPlayerGone => !mounted || _shuttingDown;

  Future<void> _applyQueueEdit(QueueEditRequest request, QueueEditReply reply) async {
    final refusal = _queueEditRefusal();
    if (refusal != null) {
      reply(refusal);
      return;
    }
    final metadata = _currentMetadata;
    final serverId = metadata.serverId;
    if (serverId == null) {
      reply(QueueEditResult.noQueue);
      return;
    }
    if (request.op == QueueEditOp.add && request.serverId != serverId) {
      reply(QueueEditResult.invalid);
      return;
    }

    final playbackState = context.read<PlaybackStateProvider>();
    final client = context.getPlexClientForServer(ServerId(serverId));
    final server = _PlexQueueEditServer(client, libraryId: metadata.libraryId, libraryTitle: metadata.libraryTitle);

    Map<String, QueueAddOutcome>? checked;
    if (playbackState.currentQueueItem?.globalKey == metadata.globalKey) {
      final heldId = playbackState.playQueueId;
      if (heldId == null || heldId <= 0) {
        // A client-side queue (Plex's series fallback): nothing on the server.
        reply(QueueEditResult.noQueue);
        return;
      }
    } else {
      if (playbackState.isItemInActiveQueue(metadata)) {
        // The queue holds the item; its cursor has not caught up yet.
        reply(QueueEditResult.busy);
        return;
      }
      // No queue, or one left over from an earlier item: only an add builds
      // one, around the playing item, and only for keys that can be added.
      if (request.op != QueueEditOp.add) {
        reply(QueueEditResult.noQueue);
        return;
      }
      final refused = await checkQueueAddKeys(server, request.ratingKeys);
      if (_queueEditPlayerGone) {
        reply(QueueEditResult.busy);
        return;
      }
      final refusedOutright = addRefusedOutright(request.ratingKeys, refused);
      if (refusedOutright != null) {
        reply(refusedOutright.result, queueEditReplyExtras(request, refusedOutright));
        return;
      }
      final adoption = await _adoptQueueForPlayingItem(client, playbackState);
      if (adoption != null) {
        reply(adoption, {
          'added': [for (final line in addLinesUnchanged(request.ratingKeys, refused)) line.toJson()],
        });
        return;
      }
      checked = refused;
    }
    final queueId = playbackState.playQueueId;
    final snapshot = _queueEditSnapshot(playbackState);
    if (queueId == null || snapshot == null) {
      reply(QueueEditResult.busy);
      return;
    }

    final editor = PlayQueueEditor(server, snapshot);
    final outcome = switch (request.op) {
      QueueEditOp.get => const QueueEditOutcome(QueueEditResult.ok),
      QueueEditOp.add => await editor.add(
        ratingKeys: request.ratingKeys,
        position: request.position!,
        checked: checked,
      ),
      QueueEditOp.remove => await editor.remove(item: request.item!, ratingKey: request.ratingKey),
      QueueEditOp.move => await editor.move(item: request.item!, after: request.after!, ratingKey: request.ratingKey),
    };
    playbackState.recordHandAddedItems(queueId, outcome.addedItemIds);
    playbackState.forgetPlayQueueItems(queueId, outcome.removedItemIds);
    if (_queueEditPlayerGone || playbackState.playQueueId != queueId) {
      reply(outcome.result, queueEditReplyExtras(request, outcome));
      return;
    }

    var stale = false;
    if (outcome.mutated || request.op == QueueEditOp.get) {
      final refreshed = await _refreshQueueAfterEdit(playbackState, mutated: outcome.mutated);
      if (!refreshed && outcome.mutated && !_queueEditPlayerGone && playbackState.playQueueId == queueId) {
        // The server took the change but the player could not read it back.
        // The answer stays the real one, marked stale, so the controller does
        // not send it again; the player applies what it knows and reads the
        // queue again in the background.
        stale = true;
        playbackState.applyUnconfirmedQueueEdit(
          queueId,
          removed: outcome.removedItemIds,
          added: outcome.addedItemIds.length,
          moved: request.op == QueueEditOp.move ? (item: request.item!, after: request.after!) : null,
        );
        await _resolveNextAfterQueueEdit();
        _scheduleQueueRepair(playbackState, queueId);
      }
    }
    final extras = queueEditReplyExtras(request, outcome, stale: stale);
    if (_queueEditPlayerGone || !reply.wantsState) {
      // A closing player reads nothing more; the Queue panel reads the queue
      // it shows, so its own edit needs no state (nor the reads behind it).
      reply(outcome.result, extras);
    } else {
      final state = await _queueStateFor(playbackState, server);
      reply(outcome.result, {...state, ...extras});
    }
    if (!_queueEditPlayerGone) _sendNowPlaying(active: true);
  }

  /// Why the player cannot take an edit right now, or null when it can.
  QueueEditResult? _queueEditRefusal() {
    // A player whose route is popping is on its way out. A menu or dialog
    // above an open player is fine: an edit does not touch the screen.
    if (!mounted || _shuttingDown || ModalRoute.of(context)?.isActive != true) return QueueEditResult.busy;
    // A Watch Together guest does not choose what plays next.
    if (!_canNavigateMediaItems()) return QueueEditResult.notAllowed;
    if (widget.isLive || _offlineLibraryMode || _currentMetadata.backend != MediaBackend.plex) {
      return QueueEditResult.noQueue;
    }
    // A player showing a failure has nothing playing to queue around.
    if (_hasFatalPlaybackError || _playerInitializationError != null || _playbackFailureMessage != null) {
      return QueueEditResult.noQueue;
    }
    final settled =
        !_queueEdit.starting &&
        _isPlayerInitialized &&
        _transitionGate.transition == PlaybackTransition.idle &&
        !_episode.isLoadingNext &&
        !_episode.isLoadingPrevious &&
        !_episode.isResolvingCompletionAdjacency &&
        !_queueEdit.navigating &&
        !_queueEdit.settingUpQueue &&
        !_queueEdit.loadingAdjacent;
    // No guard on a latched end-of-video decision with no prompt: its only
    // await reads the cached settings (a microtask), so no remote message can
    // land inside it, and the latch stays set while a viewer sits on the last
    // frame after closing Up Next, where an edit is wanted.
    return settled ? null : QueueEditResult.busy;
  }

  /// The player's queue as the editor sees it; null unless it is a server
  /// queue whose playing entry is the item on screen.
  PlayQueueEditSnapshot? _queueEditSnapshot(PlaybackStateProvider playbackState) {
    final queueId = playbackState.playQueueId;
    final currentId = playbackState.currentPlayQueueItemID;
    final current = playbackState.currentQueueItem;
    if (queueId == null || queueId <= 0 || currentId == null || current == null) return null;
    if (current.globalKey != _currentMetadata.globalKey) return null;
    return PlayQueueEditSnapshot(
      playQueueId: queueId,
      currentItemId: currentId,
      items: playbackState.loadedItems,
      total: playbackState.playQueueTotalCount,
      version: playbackState.playQueueVersion,
      origin: playbackState.playQueueOrigin,
      handAddedItemIds: playbackState.handAddedPlayQueueItemIds,
    );
  }

  /// A Plex item playing with no server queue of its own (a movie, or one
  /// started while a queue from an earlier item was still held) gets one
  /// built around it on its first add, replacing the leftover. Published
  /// like any queue, without touching the player. Null when adopted, else
  /// the answer to send.
  Future<QueueEditResult?> _adoptQueueForPlayingItem(PlexClient client, PlaybackStateProvider playbackState) async {
    final metadata = _currentMetadata;
    final heldBefore = playbackState.playQueueId;
    final PlayQueueResponse queue;
    try {
      queue = await client.createPlayQueue(
        uri: await client.buildMetadataUri(metadata.id),
        type: 'video',
        librarySectionID: metadata.libraryId,
        librarySectionTitle: metadata.libraryTitle,
      );
    } catch (e) {
      appLogger.w('queueEdit: could not build a queue around the playing item', error: e);
      return QueueEditResult.failed;
    }
    // Something else set a queue up meanwhile, another item plays now, or
    // the player is closing.
    if (_queueEditPlayerGone ||
        _currentMetadata.globalKey != metadata.globalKey ||
        playbackState.playQueueId != heldBefore) {
      return QueueEditResult.busy;
    }
    if (queue.items?.isNotEmpty != true) return QueueEditResult.failed;
    playbackState.setPlayQueueWindowFetcher(
      (id, {center, window = 50}) => client.getPlayQueue(
        id,
        center: center,
        window: window,
        librarySectionID: metadata.libraryId,
        librarySectionTitle: metadata.libraryTitle,
      ),
    );
    // A key no show or playlist shares, like the remote's own lists.
    await playbackState.setPlaybackFromPlayQueue(
      queue,
      'remote-queue-${queue.playQueueID}',
      origin: PlayQueueOrigin.explicit,
    );
    return null;
  }

  /// Re-read the queue window around the playing entry (three tries) and,
  /// when the queue changed, resolve next/previous again. Returns whether
  /// the window was read; on failure the old next/previous stay.
  Future<bool> _refreshQueueAfterEdit(PlaybackStateProvider playbackState, {required bool mutated}) async {
    final versionBefore = playbackState.playQueueVersion;
    if (mutated) _queueEdit.epoch++;
    var refreshed = false;
    for (var attempt = 0; attempt < 3 && !refreshed; attempt++) {
      if (attempt > 0) await Future<void>.delayed(const Duration(milliseconds: 300));
      if (_queueEditPlayerGone) return false;
      refreshed = await playbackState.refreshPlayQueueWindow();
    }
    if (!refreshed || _queueEditPlayerGone) return false;
    // The queue was read back: an earlier edit's background repair is done.
    _queueEdit.clearStale();
    if (!mutated && playbackState.playQueueVersion == versionBefore) return true;
    if (!mutated) _queueEdit.epoch++;
    await _resolveNextAfterQueueEdit();
    return true;
  }

  /// The server took an edit the player could not read back: read the queue
  /// again after about 3 s, and once more about 10 s after the edit if that
  /// failed too, while the same queue plays. Each try runs under the edit
  /// lock, as an edit would.
  void _scheduleQueueRepair(PlaybackStateProvider playbackState, int queueId) {
    final mark = _queueEdit.markStale(queueId);
    bool wanted() => _queueEdit.isStale(queueId, mark) && !_queueEditPlayerGone && playbackState.playQueueId == queueId;

    Future<void> attempt(Duration wait, {Duration? retryAfter}) async {
      await Future<void>.delayed(wait);
      if (!wanted()) return;
      final repaired = await _queueEdit.run(() async {
        // Edits answer busy while the player is not settled; so does this.
        if (!wanted()) return true;
        if (_queueEditRefusal() != null) return false;
        if (!await playbackState.refreshPlayQueueWindow()) return false;
        if (!wanted()) return true;
        _queueEdit.clearStale();
        _queueEdit.epoch++;
        await _resolveNextAfterQueueEdit();
        return true;
      });
      if (!repaired && retryAfter != null) await attempt(retryAfter);
    }

    unawaited(attempt(const Duration(seconds: 3), retryAfter: const Duration(seconds: 7)));
  }

  /// Resolve next/previous from the edited queue. When the Up Next prompt is
  /// up and its target changed or is gone, the end-of-video decision runs
  /// again (it re-presents, retries or exits); otherwise the hidden prompt's
  /// countdown and the completion latch would stay stuck.
  Future<void> _resolveNextAfterQueueEdit() async {
    final promptWasUp = _episode.showPlayNextDialog;
    final nextBefore = _queueEntryKey(_episode.next);
    await _loadAdjacentEpisodes(attempt: _playbackAttempt);
    if (_queueEditPlayerGone || !promptWasUp || !_episode.showPlayNextDialog) return;
    if (_queueEntryKey(_episode.next) == nextBefore) return;
    _episode.autoPlayTimer?.cancel();
    _unfocusPlayNextPrompt();
    _setPlayerState(() => _episode.showPlayNextDialog = false);
    _episode.completionLatch.reset();
    // Runs once this edit has finished (it waits for the edit lock).
    _onVideoCompleted(true);
  }

  String? _queueEntryKey(MediaItem? item) => item == null ? null : '${queueItemIdOf(item)}:${item.globalKey}';

  /// The `queueState` body for the player's queue as it stands.
  Future<Map<String, dynamic>> _queueStateFor(PlaybackStateProvider playbackState, PlayQueueEditServer server) async {
    final snapshot = _queueEditSnapshot(playbackState);
    if (snapshot == null) return const {};
    final edges = await PlayQueueEditor(server, snapshot).windowEdges();
    if (_queueEditPlayerGone) return const {};
    return queueStatePayload(
      snapshot,
      next: _episodeSummary(_episode.next),
      edgeBefore: edges.before,
      edgeAfter: edges.after,
    );
  }

  /// [entry] as the queue has it once any edit in flight has landed; null
  /// when the edit took it out.
  Future<MediaItem?> _queueEntryAfterEdit(MediaItem entry) async {
    if (!_queueEdit.editing) return entry;
    await _queueEdit.waitForIdle();
    if (!mounted) return null;
    final entryId = queueItemIdOf(entry);
    if (entryId == null) return entry;
    for (final item in context.read<PlaybackStateProvider>().loadedItems) {
      if (queueItemIdOf(item) == entryId && item.globalKey == entry.globalKey) return item;
    }
    return null;
  }
}
