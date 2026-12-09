// ignore_for_file: invalid_annotation_target
import 'package:freezed_annotation/freezed_annotation.dart';

import '../../utils/json_converters.dart';

part 'remote_command.freezed.dart';
part 'remote_command.g.dart';

enum RemoteCommandType {
  dpadUp,
  dpadDown,
  dpadLeft,
  dpadRight,
  select,
  back,
  contextMenu,

  play,
  pause,
  playPause,
  stop,
  seekForward,
  seekBackward,
  nextTrack,
  previousTrack,
  skipIntro,
  skipCredits,

  volumeUp,
  volumeDown,
  volumeMute,
  volumeSet,

  tabNext,
  tabPrevious,
  tabDiscover,
  tabLibraries,
  tabSearch,
  tabDownloads,
  tabSettings,

  home,
  search,
  subtitles,
  audioTracks,
  qualitySettings,
  fullscreen,

  ping,
  pong,
  deviceInfo,
  disconnect,
  ack,
  syncState,

  playMedia,
  seekTo,
  shuffleMedia,
  markWatched,
  markUnwatched,
  setSubtitleTrack,
  setAudioTrack,
  setQuality,
  setAudioDevice,
  setSubtitleSync,
  setAudioSync,
  setSpeed,
  setSecondarySubtitleTrack,
  setZoom,
  setFullscreen,
  // Fork: switch the host to another profile (55); the host answers with
  // switchProfileResult (56). COMPANION_PROTOCOL.md §4b.
  switchProfile,
  switchProfileResult,
  // Fork: play an ordered list of items as one queue (57). COMPANION_PROTOCOL.md §4d.
  playQueue,
  // Fork (#118): read or edit the playing queue (58); every request gets one
  // queueState (59) back. COMPANION_PROTOCOL.md §4e.
  queueEdit,
  queueState,
}

class _RemoteCommandTypeConverter extends IndexedEnumConverter<RemoteCommandType> {
  const _RemoteCommandTypeConverter() : super(RemoteCommandType.values, RemoteCommandType.ping);
}

@freezed
sealed class RemoteCommand with _$RemoteCommand {
  const factory RemoteCommand({
    @JsonKey(name: 't') @_RemoteCommandTypeConverter() required RemoteCommandType type,
    @JsonKey(name: 'd') Map<String, dynamic>? data,
  }) = _RemoteCommand;

  factory RemoteCommand.fromJson(Map<String, dynamic> json) => _$RemoteCommandFromJson(json);
}
