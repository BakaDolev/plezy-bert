import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/mpv/player/platform/player_android.dart';
import 'package:plezy/mpv/player/player.dart';
import 'package:plezy/mpv/player/player_native.dart';
import 'package:plezy/services/settings_service.dart';

import '../test_helpers/mock_player_channels.dart';
import '../test_helpers/prefs.dart';

/// Fork (#110, #37): when a call or another app takes the sound, the Android
/// video players pause and stay paused until Play. They report it as an
/// `audio-focus-pause` event, which the player hands to the screen on
/// `streams.audioFocusPause` so it can drop its play intent.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    await SettingsService.getInstance();
  });

  Future<int> countAudioFocusPauses({
    required String channel,
    required Player Function() create,
    required void Function(Player player) send,
  }) async {
    var count = 0;
    await withMockPlayerChannels(
      methodChannelName: channel,
      eventChannelName: '$channel/events',
      methodHandler: (call) async => call.method == 'initialize' ? true : null,
      testBody: () async {
        final player = create();
        final sub = player.streams.audioFocusPause.listen((_) => count++);
        try {
          send(player);
          await pumpEventQueue();
        } finally {
          await sub.cancel();
          await player.dispose();
        }
      },
    );
    return count;
  }

  test('mpv video player reports an audio-focus pause', () async {
    final count = await countAudioFocusPauses(
      channel: 'com.plezy/mpv_player',
      create: PlayerNative.new,
      send: (player) => (player as PlayerNative).handlePlayerEvent('audio-focus-pause', null),
    );
    expect(count, 1);
  });

  test('ExoPlayer reports an audio-focus pause', () async {
    final count = await countAudioFocusPauses(
      channel: 'com.plezy/exo_player',
      create: PlayerAndroid.new,
      send: (player) => (player as PlayerAndroid).handlePlayerEvent('audio-focus-pause', null),
    );
    expect(count, 1);
  });

  test('other events do not report an audio-focus pause', () async {
    final count = await countAudioFocusPauses(
      channel: 'com.plezy/mpv_player',
      create: PlayerNative.new,
      send: (player) => (player as PlayerNative).handlePlayerEvent('file-loaded', null),
    );
    expect(count, 0);
  });
}
