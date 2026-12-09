import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../focus/input_mode_tracker.dart';
import '../../models/companion_remote/remote_command.dart';
import '../../utils/app_logger.dart';
import '../../utils/key_event_simulator.dart';
import 'play_queue_editor.dart';

class CompanionRemoteReceiver {
  CompanionRemoteReceiver._();

  static CompanionRemoteReceiver? _instance;

  static CompanionRemoteReceiver get instance {
    _instance ??= CompanionRemoteReceiver._();
    return _instance!;
  }

  /// Owners prevent a disposed screen from clearing callbacks installed by a
  /// replacement screen later in the same frame.
  Object? navigationOwner;
  Object? playerOwner;
  VoidCallback? playerHomeFallback;

  VoidCallback? onTabNext;
  VoidCallback? onTabPrevious;
  VoidCallback? onTabDiscover;
  VoidCallback? onTabLibraries;
  VoidCallback? onTabSearch;
  VoidCallback? onTabDownloads;
  VoidCallback? onTabSettings;
  VoidCallback? onHome;
  void Function(String? query)? onSearchAction;
  void Function(String serverId, String ratingKey, int? offset)? onPlayMediaAction;
  void Function(String serverId, String ratingKey)? onShuffleMediaAction;
  void Function(String serverId, List<String> ratingKeys)? onPlayQueueAction;
  void Function(String serverId, String ratingKey, bool watched)? onSetWatchedAction;
  VoidCallback? onPlay;
  VoidCallback? onPause;
  VoidCallback? onPlayPause;
  VoidCallback? onNextTrack;
  VoidCallback? onPreviousTrack;
  VoidCallback? onStop;
  VoidCallback? onSkipIntro;
  VoidCallback? onSkipCredits;
  VoidCallback? onSeekForward;
  VoidCallback? onSeekBackward;
  void Function(int positionMs)? onSeekTo;
  VoidCallback? onVolumeUp;
  VoidCallback? onVolumeDown;
  VoidCallback? onVolumeMute;
  void Function(double volume)? onVolumeSet;
  VoidCallback? onSubtitles;
  VoidCallback? onAudioTracks;
  void Function(Map<String, dynamic> criteria)? onSetSubtitleTrack;
  void Function(Map<String, dynamic> criteria)? onSetAudioTrack;
  void Function(Map<String, dynamic> criteria)? onSetQuality;
  void Function(Map<String, dynamic> criteria)? onSetAudioDevice;
  void Function(Map<String, dynamic> criteria)? onSetSubtitleSync;
  void Function(Map<String, dynamic> criteria)? onSetAudioSync;
  void Function(Map<String, dynamic> criteria)? onSetSpeed;
  void Function(Map<String, dynamic> criteria)? onSetSecondarySubtitleTrack;
  void Function(Map<String, dynamic> criteria)? onSetZoom;
  VoidCallback? onFullscreen;
  void Function(bool enabled)? onSetFullscreen;

  /// Fork: `switchProfile` (55), handled at the app root by
  /// RemoteProfileSwitcher; the payload carries the PIN, so never log it.
  void Function(Map<String, dynamic> data)? onSwitchProfile;

  /// Fork (#118): `queueEdit` (58). The open player handles it; with none,
  /// [queueEditFallback] (installed by MainScreen) answers. Every request gets
  /// exactly one `queueState` (59), sent through [sendQueueState].
  void Function(QueueEditRequest request, QueueEditReply reply)? onQueueEdit;
  void Function(QueueEditRequest request, QueueEditReply reply)? queueEditFallback;
  void Function(Map<String, dynamic> data)? sendQueueState;

  /// Fork (#118): true while a remote launch is replacing the open player
  /// (installed by MainScreen). Its queue is about to go, so a `queueEdit` is
  /// answered `busy` before it reaches that player.
  bool Function()? queueEditBusy;

  /// Called after any command that could have changed playback state, so the
  /// active player can push a fresh state frame instead of leaving the
  /// controller to wait out the 5s heartbeat. Set only while a player owns the
  /// receiver. Purely informational commands do not reach it.
  VoidCallback? onCommandHandled;

  /// The live music session's transport, installed by the session for its
  /// lifetime; returns whether it acted on the command. Transport commands go
  /// here while no video player owns the slots above: the space key that
  /// play/pause otherwise simulates only toggles the video player, and
  /// seek/next/previous/stop have no other handler.
  bool Function(RemoteCommandType type)? musicTransport;

  void handleCommand(RemoteCommand command, BuildContext? _) {
    appLogger.d('CompanionRemoteReceiver: Handling command: ${command.type}');

    // A paired phone cannot point, so any viewer command is evidence of a
    // pointerless device. Protocol frames are not viewer input: promoting on the
    // periodic ping would flip an idle desktop host into keyboard mode — and hide
    // its cursor — on every heartbeat.
    if (_isViewerInput(command.type)) {
      InputModeTracker.reportNonPointerInput();
      scheduleFrameIfIdle();
    }

    if (playerOwner == null && _isTransport(command.type) && (musicTransport?.call(command.type) ?? false)) return;

    switch (command.type) {
      case RemoteCommandType.dpadUp:
        simulateKeyPress(LogicalKeyboardKey.arrowUp);
      case RemoteCommandType.dpadDown:
        simulateKeyPress(LogicalKeyboardKey.arrowDown);
      case RemoteCommandType.dpadLeft:
        simulateKeyPress(LogicalKeyboardKey.arrowLeft);
      case RemoteCommandType.dpadRight:
        simulateKeyPress(LogicalKeyboardKey.arrowRight);
      case RemoteCommandType.select:
        simulateKeyPress(LogicalKeyboardKey.enter);
      case RemoteCommandType.back:
        simulateKeyPress(LogicalKeyboardKey.gameButtonB);
      case RemoteCommandType.contextMenu:
        simulateKeyPress(LogicalKeyboardKey.contextMenu);

      case RemoteCommandType.play:
        _playbackOrSpace(onPlay);
      case RemoteCommandType.pause:
        _playbackOrSpace(onPause);
      case RemoteCommandType.playPause:
        _playbackOrSpace(onPlayPause);
      case RemoteCommandType.seekForward:
        onSeekForward?.call();
      case RemoteCommandType.seekBackward:
        onSeekBackward?.call();
      case RemoteCommandType.seekTo:
        final ms = (command.data?['positionMs'] as num?)?.toInt();
        if (ms != null && ms >= 0) onSeekTo?.call(ms);

      case RemoteCommandType.volumeUp:
        onVolumeUp?.call();
      case RemoteCommandType.volumeDown:
        onVolumeDown?.call();
      case RemoteCommandType.volumeMute:
        onVolumeMute?.call();
      case RemoteCommandType.volumeSet:
        final v = (command.data?['volume'] as num?)?.toDouble();
        if (v != null) onVolumeSet?.call(v);

      case RemoteCommandType.tabNext:
        onTabNext?.call();
      case RemoteCommandType.tabPrevious:
        onTabPrevious?.call();
      case RemoteCommandType.tabDiscover:
        onTabDiscover?.call();
      case RemoteCommandType.tabLibraries:
        onTabLibraries?.call();
      case RemoteCommandType.tabSearch:
        onTabSearch?.call();
      case RemoteCommandType.tabDownloads:
        onTabDownloads?.call();
      case RemoteCommandType.tabSettings:
        onTabSettings?.call();

      case RemoteCommandType.home:
        onHome?.call();
      case RemoteCommandType.search:
        final query = command.data?['query'] as String?;
        onSearchAction?.call(query);
      case RemoteCommandType.playMedia:
        final serverId = command.data?['serverId'] as String?;
        final ratingKey = command.data?['ratingKey'] as String?;
        final offset = (command.data?['offset'] as num?)?.toInt();
        if (serverId != null && ratingKey != null) {
          onPlayMediaAction?.call(serverId, ratingKey, offset);
        }
      case RemoteCommandType.shuffleMedia:
        {
          final shuffleServerId = command.data?['serverId'] as String?;
          final shuffleRatingKey = command.data?['ratingKey'] as String?;
          if (shuffleServerId != null && shuffleRatingKey != null) {
            onShuffleMediaAction?.call(shuffleServerId, shuffleRatingKey);
          }
        }
      case RemoteCommandType.playQueue:
        {
          // Checked, not cast: a wrong type must not throw out of the handler.
          final queueServerId = parseRemoteServerId(command.data?['serverId']);
          final ratingKeys = parsePlayQueueRatingKeys(command.data?['ratingKeys']);
          if (queueServerId != null && ratingKeys != null) {
            onPlayQueueAction?.call(queueServerId, ratingKeys);
          } else {
            appLogger.w(
              'CompanionRemoteReceiver: playQueue needs a serverId and 1-$maxPlayQueueItems numeric ratingKeys',
            );
          }
        }
      case RemoteCommandType.markWatched:
      case RemoteCommandType.markUnwatched:
        {
          final watchServerId = command.data?['serverId'] as String?;
          final watchRatingKey = command.data?['ratingKey'] as String?;
          if (watchServerId != null && watchRatingKey != null) {
            onSetWatchedAction?.call(watchServerId, watchRatingKey, command.type == RemoteCommandType.markWatched);
          }
        }

      case RemoteCommandType.stop:
        onStop?.call();
      case RemoteCommandType.skipIntro:
        onSkipIntro?.call();
      case RemoteCommandType.skipCredits:
        onSkipCredits?.call();
      case RemoteCommandType.nextTrack:
        onNextTrack?.call();
      case RemoteCommandType.previousTrack:
        onPreviousTrack?.call();

      case RemoteCommandType.subtitles:
        onSubtitles?.call();
      case RemoteCommandType.audioTracks:
        onAudioTracks?.call();
      case RemoteCommandType.setSubtitleTrack:
        onSetSubtitleTrack?.call(command.data ?? const {});
      case RemoteCommandType.setAudioTrack:
        onSetAudioTrack?.call(command.data ?? const {});
      case RemoteCommandType.setQuality:
        onSetQuality?.call(command.data ?? const {});
      case RemoteCommandType.setAudioDevice:
        onSetAudioDevice?.call(command.data ?? const {});
      case RemoteCommandType.setSubtitleSync:
        onSetSubtitleSync?.call(command.data ?? const {});
      case RemoteCommandType.setAudioSync:
        onSetAudioSync?.call(command.data ?? const {});
      case RemoteCommandType.setSpeed:
        onSetSpeed?.call(command.data ?? const {});
      case RemoteCommandType.setSecondarySubtitleTrack:
        onSetSecondarySubtitleTrack?.call(command.data ?? const {});
      case RemoteCommandType.setZoom:
        onSetZoom?.call(command.data ?? const {});
      case RemoteCommandType.setFullscreen:
        // Absolute, idempotent counterpart to the stock `fullscreen` toggle:
        // {"enabled": true|false} drives the window to that exact state via the
        // app's own FullscreenStateManager — no focus grab, no accidental flip.
        final enabled = command.data?['enabled'] as bool?;
        if (enabled != null) onSetFullscreen?.call(enabled);
      case RemoteCommandType.switchProfile:
        onSwitchProfile?.call(command.data ?? const {});
      case RemoteCommandType.queueEdit:
        // The handler sends state itself once the edit has landed; a frame
        // from here would still show the queue as it was.
        _dispatchQueueEdit(command.data);
        return;

      case RemoteCommandType.fullscreen:
        if (onFullscreen != null) {
          onFullscreen!.call();
        } else {
          simulateKeyPress(LogicalKeyboardKey.keyF);
        }

      // Informational both ways — nothing changed, and answering an inbound
      // ack with a frame the controller may ack again would loop.
      case RemoteCommandType.ping:
      case RemoteCommandType.pong:
      case RemoteCommandType.ack:
      case RemoteCommandType.deviceInfo:
      case RemoteCommandType.disconnect:
      case RemoteCommandType.syncState:
      case RemoteCommandType.switchProfileResult:
      case RemoteCommandType.queueState:
        return;

      default:
        appLogger.w('CompanionRemoteReceiver: Unhandled command type: ${command.type}');
        return;
    }

    onCommandHandled?.call();
  }

  /// Fork (#118): answer a bad request with `invalid` rather than dropping
  /// it, and one with nobody to handle it with `noQueue`.
  void _dispatchQueueEdit(Map<String, dynamic>? data) {
    final parsed = parseQueueEditRequest(data);
    final reply = QueueEditReply(requestId: parsed.requestId, op: parsed.op, send: sendQueueState);
    final request = parsed.request;
    if (request == null) {
      appLogger.w('CompanionRemoteReceiver: queueEdit request is malformed');
      reply(QueueEditResult.invalid);
      return;
    }
    if (queueEditBusy?.call() ?? false) {
      reply(QueueEditResult.busy);
      return;
    }
    final handler = onQueueEdit ?? queueEditFallback;
    if (handler == null) {
      reply(QueueEditResult.noQueue);
      return;
    }
    try {
      handler(request, reply);
    } catch (e, st) {
      appLogger.e('CompanionRemoteReceiver: queueEdit handler threw', error: e, stackTrace: st);
      if (!reply.sent) reply(QueueEditResult.failed);
    }
  }

  /// Drive playback directly when a player is attached, so a controller that
  /// cannot see the screen gets a deterministic result. Falls back to the space
  /// hotkey elsewhere, keeping the focus-tree behaviour every other screen relies on.
  void _playbackOrSpace(VoidCallback? callback) {
    if (callback != null) {
      callback();
      return;
    }
    simulateKeyPress(LogicalKeyboardKey.space);
  }
}

bool _isTransport(RemoteCommandType type) => switch (type) {
  RemoteCommandType.play ||
  RemoteCommandType.pause ||
  RemoteCommandType.playPause ||
  RemoteCommandType.stop ||
  RemoteCommandType.seekForward ||
  RemoteCommandType.seekBackward ||
  RemoteCommandType.nextTrack ||
  RemoteCommandType.previousTrack => true,
  _ => false,
};

/// Exhaustive by design: no default clause, so adding a [RemoteCommandType]
/// is a compile error until someone decides whether it counts as viewer input.
bool _isViewerInput(RemoteCommandType type) => switch (type) {
  RemoteCommandType.ping ||
  RemoteCommandType.pong ||
  RemoteCommandType.ack ||
  RemoteCommandType.deviceInfo ||
  RemoteCommandType.disconnect ||
  RemoteCommandType.syncState ||
  RemoteCommandType.switchProfile ||
  RemoteCommandType.switchProfileResult ||
  // Fork (#118): reading back or editing the queue is not someone at the
  // screen; promoting it would hide the desktop cursor on every read.
  RemoteCommandType.queueEdit ||
  RemoteCommandType.queueState => false,
  RemoteCommandType.dpadUp ||
  RemoteCommandType.dpadDown ||
  RemoteCommandType.dpadLeft ||
  RemoteCommandType.dpadRight ||
  RemoteCommandType.select ||
  RemoteCommandType.back ||
  RemoteCommandType.contextMenu ||
  RemoteCommandType.play ||
  RemoteCommandType.pause ||
  RemoteCommandType.playPause ||
  RemoteCommandType.stop ||
  RemoteCommandType.seekForward ||
  RemoteCommandType.seekBackward ||
  RemoteCommandType.nextTrack ||
  RemoteCommandType.previousTrack ||
  RemoteCommandType.skipIntro ||
  RemoteCommandType.skipCredits ||
  RemoteCommandType.volumeUp ||
  RemoteCommandType.volumeDown ||
  RemoteCommandType.volumeMute ||
  RemoteCommandType.volumeSet ||
  RemoteCommandType.tabNext ||
  RemoteCommandType.tabPrevious ||
  RemoteCommandType.tabDiscover ||
  RemoteCommandType.tabLibraries ||
  RemoteCommandType.tabSearch ||
  RemoteCommandType.tabDownloads ||
  RemoteCommandType.tabSettings ||
  RemoteCommandType.home ||
  RemoteCommandType.search ||
  RemoteCommandType.subtitles ||
  RemoteCommandType.audioTracks ||
  RemoteCommandType.qualitySettings ||
  RemoteCommandType.fullscreen ||
  RemoteCommandType.playMedia ||
  RemoteCommandType.shuffleMedia ||
  RemoteCommandType.markWatched ||
  RemoteCommandType.markUnwatched ||
  RemoteCommandType.seekTo ||
  RemoteCommandType.setSubtitleTrack ||
  RemoteCommandType.setAudioTrack ||
  RemoteCommandType.setQuality ||
  RemoteCommandType.setAudioDevice ||
  RemoteCommandType.setSubtitleSync ||
  RemoteCommandType.setAudioSync ||
  RemoteCommandType.setSpeed ||
  RemoteCommandType.setSecondarySubtitleTrack ||
  RemoteCommandType.setZoom ||
  RemoteCommandType.setFullscreen ||
  RemoteCommandType.playQueue => true,
};

/// Most items one `playQueue` may carry: the keys travel in one request URI.
const maxPlayQueueItems = 500;

/// The `playQueue` keys, or null when the list is missing, empty, too long or
/// holds anything but a Plex ratingKey. Keys become part of a metadata URI, so
/// only a positive whole number of up to 10 digits passes: a comma or slash
/// would change which items are queued.
List<String>? parsePlayQueueRatingKeys(Object? raw, {int maxItems = maxPlayQueueItems}) {
  if (raw is! List || raw.isEmpty || raw.length > maxItems) return null;
  final keys = <String>[];
  for (final entry in raw) {
    final key = switch (entry) {
      final int value when value > 0 && value <= _maxRatingKey => '$value',
      final String value when _ratingKeyPattern.hasMatch(value) => value,
      _ => null,
    };
    if (key == null) return null;
    keys.add(key);
  }
  return keys;
}

final _ratingKeyPattern = RegExp(r'^[1-9][0-9]{0,9}$');
const _maxRatingKey = 9999999999;

/// A remote's server id: a non-blank string, else null. Checked, not cast: a
/// wrong type must not throw out of the handler.
String? parseRemoteServerId(Object? raw) => raw is String && raw.trim().isNotEmpty ? raw : null;

/// Fork (#118): a `queueEdit` request (COMPANION_PROTOCOL.md §4e), or null
/// with whatever its reply may echo when anything is off. Fields an op does
/// not use are ignored.
QueueEditParseResult parseQueueEditRequest(Object? data) {
  if (data is! Map) return const QueueEditParseResult();
  final rawRequestId = data['requestId'];
  final requestId = rawRequestId is String && rawRequestId.length <= maxQueueEditRequestIdLength ? rawRequestId : null;
  final op = switch (data['op']) {
    'get' => QueueEditOp.get,
    'add' => QueueEditOp.add,
    'remove' => QueueEditOp.remove,
    'move' => QueueEditOp.move,
    _ => null,
  };
  // A number is refused as a requestId, but echoed as a string so the
  // controller can still tell which request was refused.
  final echoedId = requestId ?? (rawRequestId is num ? '$rawRequestId' : null);
  final invalid = QueueEditParseResult(requestId: echoedId, op: op?.name);
  if (op == null || (rawRequestId != null && requestId == null)) return invalid;

  QueueEditParseResult valid(QueueEditRequest request) =>
      QueueEditParseResult(request: request, requestId: requestId, op: op.name);

  switch (op) {
    case QueueEditOp.get:
      return valid(QueueEditRequest(op: op, requestId: requestId));
    case QueueEditOp.add:
      final serverId = parseRemoteServerId(data['serverId']);
      final ratingKeys = parsePlayQueueRatingKeys(data['ratingKeys'], maxItems: maxQueueEditKeys);
      final position = switch (data['position']) {
        'next' => QueueEditPosition.next,
        'end' => QueueEditPosition.end,
        _ => null,
      };
      if (serverId == null || ratingKeys == null || position == null) return invalid;
      return valid(
        QueueEditRequest(op: op, requestId: requestId, serverId: serverId, ratingKeys: ratingKeys, position: position),
      );
    case QueueEditOp.remove:
    case QueueEditOp.move:
      final item = _queueItemId(data['item']);
      final after = op == QueueEditOp.move ? _queueItemId(data['after']) : null;
      if (item == null || (op == QueueEditOp.move && after == null)) return invalid;
      final rawRatingKey = data['ratingKey'];
      final ratingKey = rawRatingKey == null ? null : parsePlayQueueRatingKeys([rawRatingKey])?.single;
      if (rawRatingKey != null && ratingKey == null) return invalid;
      return valid(QueueEditRequest(op: op, requestId: requestId, item: item, after: after, ratingKey: ratingKey));
  }
}

/// A `playQueueItemID`: a positive whole number.
int? _queueItemId(Object? raw) => raw is int && raw > 0 ? raw : null;
