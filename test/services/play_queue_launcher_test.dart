import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/i18n/strings.g.dart';
import 'package:plezy/media/media_backend.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_library.dart';

import 'package:plezy/media/media_kind.dart';
import 'package:plezy/media/media_playlist.dart';
import 'package:plezy/models/plex/play_queue_response.dart';
import 'package:plezy/providers/playback_state_provider.dart';
import 'package:plezy/services/media_list_playback_launcher.dart';
import 'package:plezy/services/play_queue_launcher.dart';
import 'package:plezy/services/plex_client.dart';
import 'package:plezy/services/settings_service.dart';

import '../test_helpers/media_items.dart';
import '../test_helpers/prefs.dart';

// Focused orchestration coverage lives here: the network response must be
// published to PlaybackStateProvider before navigation, and a navigation
// failure remains an owned PlayQueueError rather than a reported success.
// Jellyfin cancellation ownership is covered by
// jellyfin_sequential_launcher_test.dart.

class _StubPlexClient implements PlexClient {
  _StubPlexClient({this.response, this.gate, this.refetched});

  final PlayQueueResponse? response;

  /// What [getPlayQueue] returns when a launch re-reads an empty queue.
  final PlayQueueResponse? refetched;

  /// Holds [createPlayQueue] open until completed, so a test can act while the
  /// launch's loading dialog is up.
  final Completer<void>? gate;

  final List<({String? uri, int shuffle, String? librarySectionID})> createdQueues = [];

  final List<({String showRatingKey, int shuffle})> createdShowQueues = [];

  @override
  Future<String> buildFolderUri(String folderKey) async => 'server://machine-1/com.plexapp.plugins.library$folderKey';

  @override
  Future<String> buildMetadataUri(String ratingKey) async =>
      'server://machine-1/com.plexapp.plugins.library/library/metadata/$ratingKey';

  @override
  Future<PlayQueueResponse> createPlayQueue({
    String? uri,
    int? playlistID,
    required String type,
    String? key,
    int shuffle = 0,
    int repeat = 0,
    int continuous = 0,
    String? librarySectionID,
    String? librarySectionTitle,
  }) async {
    createdQueues.add((uri: uri, shuffle: shuffle, librarySectionID: librarySectionID));
    await gate?.future;
    return response!;
  }

  @override
  Future<PlayQueueResponse?> createShowPlayQueue({
    required String showRatingKey,
    int shuffle = 0,
    String? startingEpisodeKey,
    String? librarySectionID,
    String? librarySectionTitle,
  }) async {
    createdShowQueues.add((showRatingKey: showRatingKey, shuffle: shuffle));
    return response;
  }

  @override
  Future<PlayQueueResponse?> getPlayQueue(
    int playQueueId, {
    String? center,
    int window = 50,
    int includeBefore = 1,
    int includeAfter = 1,
    String? librarySectionID,
    String? librarySectionTitle,
  }) async => refetched;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<BuildContext> _pumpContext(WidgetTester tester) async {
  late BuildContext capturedContext;
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) {
            capturedContext = context;
            return const SizedBox.shrink();
          },
        ),
      ),
    ),
  );
  return capturedContext;
}

PlayQueueResponse _queueWith(MediaItem item, {bool shuffled = false}) {
  return PlayQueueResponse(
    playQueueID: 73,
    playQueueSelectedItemID: 41,
    playQueueShuffled: shuffled,
    playQueueTotalCount: 1,
    items: [item],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    resetSharedPreferencesForTest();
    await SettingsService.getInstance();
  });

  group('launchShuffledShow pre-flight guard', () {
    testWidgets('returns PlayQueueError when metadata is not a show, season or episode', (tester) async {
      // Build a launcher inside an active Element so its `context.mounted`
      // returns true. We don't need a Provider tree because the guard runs
      // before any context.read.
      late BuildContext capturedContext;
      await tester.pumpWidget(
        Builder(
          builder: (context) {
            capturedContext = context;
            return const SizedBox.shrink();
          },
        ),
      );

      final launcher = PlexPlayQueueLauncher(context: capturedContext, client: _StubPlexClient());
      final result = await launcher.launchShuffledShow(
        // movie is not show / season / episode.
        metadata: testMediaItem(id: 'rk1', backend: MediaBackend.plex, kind: MediaKind.movie),
        showLoadingIndicator: false,
      );

      expect(result, isA<PlayQueueError>());
      final error = (result as PlayQueueError).error;
      expect(error.toString(), contains('shows, seasons and episodes'));
    });
  });

  group('launchShuffledShow from an episode', () {
    testWidgets('shuffles the whole show of the episode', (tester) async {
      final context = await _pumpContext(tester);
      final head = const MediaItem.plex(id: 'ep-5', kind: MediaKind.episode, title: 'Episode', playQueueItemId: 41);
      final client = _StubPlexClient(response: _queueWith(head, shuffled: true));
      final navigated = <MediaItem>[];
      final launcher = PlexPlayQueueLauncher(
        context: context,
        client: client,
        playbackStateForTesting: PlaybackStateProvider(),
        navigateForTesting: (selected) async => navigated.add(selected),
      );

      final result = await launcher.launchShuffledShow(
        metadata: testMediaItem(
          id: 'ep-1',
          backend: MediaBackend.plex,
          kind: MediaKind.episode,
          parentId: 'season-2',
          grandparentId: 'show-7',
        ),
        showLoadingIndicator: false,
      );

      expect(result, isA<PlayQueueSuccess>());
      expect(client.createdShowQueues, [(showRatingKey: 'show-7', shuffle: 1)]);
      expect(navigated.single.id, 'ep-5');
    });

    testWidgets('an episode without a show is an error, not a queue', (tester) async {
      final context = await _pumpContext(tester);
      final client = _StubPlexClient();
      final launcher = PlexPlayQueueLauncher(context: context, client: client, navigateForTesting: (_) async {});

      final result = await launcher.launchShuffledShow(
        metadata: testMediaItem(id: 'ep-1', backend: MediaBackend.plex, kind: MediaKind.episode),
        showLoadingIndicator: false,
      );

      expect(result, isA<PlayQueueError>());
      expect((result as PlayQueueError).error.toString(), contains('grandparentRatingKey'));
      expect(client.createdShowQueues, isEmpty);
    });
  });

  group('launchFromCollectionOrPlaylist input guard', () {
    testWidgets('returns PlayQueueError for non-collection/playlist input', (tester) async {
      late BuildContext capturedContext;
      await tester.pumpWidget(
        Builder(
          builder: (context) {
            capturedContext = context;
            return const SizedBox.shrink();
          },
        ),
      );

      final launcher = PlexPlayQueueLauncher(context: capturedContext, client: _StubPlexClient());
      // Passing a String — neither a PlexMetadata nor a PlexPlaylist.
      final result = await launcher.launchFromCollectionOrPlaylist(item: 'not-a-real-item', shuffle: false);

      expect(result, isA<PlayQueueError>());
      final error = (result as PlayQueueError).error;
      expect(error.toString(), contains('collection or playlist'));
    });
  });

  group('launchShuffledLibrary', () {
    testWidgets('queues the whole section shuffled and plays its head', (tester) async {
      final context = await _pumpContext(tester);
      final item = const MediaItem.plex(id: 'ep-9', kind: MediaKind.episode, title: 'Episode', playQueueItemId: 41);
      final client = _StubPlexClient(response: _queueWith(item, shuffled: true));
      final playbackState = PlaybackStateProvider();
      final navigated = <MediaItem>[];
      final launcher = PlexPlayQueueLauncher(
        context: context,
        client: client,
        playbackStateForTesting: playbackState,
        navigateForTesting: (selected) async => navigated.add(selected),
      );
      const library = MediaLibrary(
        id: '2',
        backend: MediaBackend.plex,
        title: 'TV Shows',
        kind: MediaKind.show,
        serverId: 'plex-1',
      );

      final result = await launcher.launchShuffledLibrary(library: library, showLoadingIndicator: false);

      expect(result, isA<PlayQueueSuccess>());
      // PMS expands a section's shows to their episodes; one URI covers both
      // movie and show libraries.
      expect(client.createdQueues, [
        (
          uri: 'server://machine-1/com.plexapp.plugins.library/library/sections/2/all',
          shuffle: 1,
          librarySectionID: '2',
        ),
      ]);
      expect(playbackState.playQueueId, 73);
      expect(navigated.single.id, 'ep-9');
    });
  });

  group('launchFromRatingKeys (companion playQueue)', () {
    testWidgets('queues the keys in order as one queue and plays its head', (tester) async {
      final context = await _pumpContext(tester);
      final item = const MediaItem.plex(id: '11', kind: MediaKind.episode, title: 'First', playQueueItemId: 41);
      final client = _StubPlexClient(response: _queueWith(item));
      final playbackState = PlaybackStateProvider();
      final navigated = <MediaItem>[];
      final order = <String>[];
      final launcher = PlexPlayQueueLauncher(
        context: context,
        client: client,
        serverId: 'plex-1',
        playbackStateForTesting: playbackState,
        navigateForTesting: (selected) async {
          order.add('navigate');
          navigated.add(selected);
        },
      );

      final result = await launcher.launchFromRatingKeys(
        ratingKeys: ['11', '22', '33'],
        beforeLaunch: () async {
          order.add('retire');
          return true;
        },
        showLoadingIndicator: false,
      );

      expect(result, isA<PlayQueueSuccess>());
      // The old player goes before the new queue is opened.
      expect(order, ['retire', 'navigate']);
      expect(client.createdQueues, [
        (
          uri: 'server://machine-1/com.plexapp.plugins.library/library/metadata/11,22,33',
          shuffle: 0,
          librarySectionID: null,
        ),
      ]);
      expect(playbackState.playQueueId, 73);
      // Not a show or playlist key, so the episode-queue rebuild can't claim it.
      expect(playbackState.shuffleContextKey, 'remote-queue-73');
      expect(navigated.single.id, '11');
      expect(navigated.single.serverId, 'plex-1');
    });

    testWidgets('a queue that comes back empty leaves the current playback alone', (tester) async {
      final context = await _pumpContext(tester);
      final client = _StubPlexClient(
        response: PlayQueueResponse(playQueueID: 74, playQueueShuffled: false, playQueueTotalCount: 0, items: const []),
        refetched: PlayQueueResponse(
          playQueueID: 74,
          playQueueShuffled: false,
          playQueueTotalCount: 0,
          items: const [],
        ),
      );
      var retired = false;
      final launcher = PlexPlayQueueLauncher(
        context: context,
        client: client,
        playbackStateForTesting: PlaybackStateProvider(),
        navigateForTesting: (_) async => fail('must not navigate'),
      );

      final result = await launcher.launchFromRatingKeys(
        ratingKeys: ['999999999'],
        beforeLaunch: () async => retired = true,
        showLoadingIndicator: false,
      );

      expect(result, isA<PlayQueueEmpty>());
      expect(retired, isFalse);
    });

    testWidgets('a newer remote command cancels the launch before anything opens', (tester) async {
      final context = await _pumpContext(tester);
      const item = MediaItem.plex(id: '11', kind: MediaKind.episode, title: 'First', playQueueItemId: 41);
      final client = _StubPlexClient(response: _queueWith(item));
      final playbackState = PlaybackStateProvider();
      final launcher = PlexPlayQueueLauncher(
        context: context,
        client: client,
        playbackStateForTesting: playbackState,
        navigateForTesting: (_) async => fail('must not navigate'),
      );

      final result = await launcher.launchFromRatingKeys(
        ratingKeys: ['11'],
        beforeLaunch: () async => false,
        showLoadingIndicator: false,
      );

      expect(result, isA<PlayQueueCancelled>());
      expect(playbackState.playQueueId, isNull);
    });

    testWidgets('a newer remote command after the retire still stops the launch', (tester) async {
      final context = await _pumpContext(tester);
      const item = MediaItem.plex(id: '11', kind: MediaKind.episode, title: 'First', playQueueItemId: 41);
      final client = _StubPlexClient(response: _queueWith(item));
      final playbackState = PlaybackStateProvider();
      var current = true;
      final launcher = PlexPlayQueueLauncher(
        context: context,
        client: client,
        playbackStateForTesting: playbackState,
        navigateForTesting: (_) async => fail('must not navigate'),
      );

      final result = await launcher.launchFromRatingKeys(
        ratingKeys: ['11'],
        // The retire lets a newer command in.
        beforeLaunch: () async {
          current = false;
          return true;
        },
        isLaunchCurrent: () => current,
        showLoadingIndicator: false,
      );

      expect(result, isA<PlayQueueCancelled>());
      expect(playbackState.playQueueId, isNull);
    });

    testWidgets('an empty list starts nothing', (tester) async {
      final context = await _pumpContext(tester);
      final client = _StubPlexClient();
      final launcher = PlexPlayQueueLauncher(
        context: context,
        client: client,
        playbackStateForTesting: PlaybackStateProvider(),
        navigateForTesting: (_) async => fail('must not navigate'),
      );

      final result = await launcher.launchFromRatingKeys(ratingKeys: const [], showLoadingIndicator: false);

      expect(result, isA<PlayQueueEmpty>());
      expect(client.createdQueues, isEmpty);
    });
  });

  group('queue application ownership', () {
    testWidgets('publishes the Plex queue before navigating to its selected item', (tester) async {
      final context = await _pumpContext(tester);
      final item = const MediaItem.plex(id: 'movie-1', kind: MediaKind.movie, title: 'Movie', playQueueItemId: 41);
      final playbackState = PlaybackStateProvider();
      final navigated = <MediaItem>[];
      final launcher = PlexPlayQueueLauncher(
        context: context,
        client: _StubPlexClient(response: _queueWith(item)),
        playbackStateForTesting: playbackState,
        navigateForTesting: (selected) async {
          expect(playbackState.isQueueActive, isTrue);
          expect(playbackState.playQueueId, 73);
          expect(playbackState.currentQueueItem, same(item));
          expect(playbackState.loadedItems.single, same(item));
          navigated.add(selected);
        },
      );
      const playlist = MediaPlaylist(id: '12', backend: MediaBackend.plex, title: 'Playlist', playlistType: 'video');

      final result = await launcher.launchFromCollectionOrPlaylist(
        item: playlist,
        shuffle: false,
        showLoadingIndicator: false,
      );

      expect(result, isA<PlayQueueSuccess>());
      expect(navigated, hasLength(1));
      expect(navigated.single, same(item));
    });

    testWidgets('Back on the loading dialog cancels the launch before it publishes or navigates', (tester) async {
      final context = await _pumpContext(tester);
      final item = const MediaItem.plex(id: 'movie-1', kind: MediaKind.movie, playQueueItemId: 41);
      final gate = Completer<void>();
      final playbackState = PlaybackStateProvider();
      var didNavigate = false;
      final launcher = PlexPlayQueueLauncher(
        context: context,
        client: _StubPlexClient(response: _queueWith(item), gate: gate),
        playbackStateForTesting: playbackState,
        navigateForTesting: (_) async => didNavigate = true,
      );
      const playlist = MediaPlaylist(id: '12', backend: MediaBackend.plex, title: 'Playlist', playlistType: 'video');

      final resultFuture = launcher.launchFromCollectionOrPlaylist(item: playlist, shuffle: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(AlertDialog), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pump();
      gate.complete();

      expect(await resultFuture, isA<PlayQueueCancelled>());
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(playbackState.isQueueActive, isFalse);
      expect(didNavigate, isFalse);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('navigation failure is returned as PlayQueueError, not success', (tester) async {
      final context = await _pumpContext(tester);
      final item = const MediaItem.plex(id: 'movie-1', kind: MediaKind.movie, playQueueItemId: 41);
      final failure = StateError('navigation failed');
      final playbackState = PlaybackStateProvider();
      final launcher = PlexPlayQueueLauncher(
        context: context,
        client: _StubPlexClient(response: _queueWith(item)),
        playbackStateForTesting: playbackState,
        navigateForTesting: (_) async => throw failure,
      );
      const playlist = MediaPlaylist(id: '12', backend: MediaBackend.plex, title: 'Playlist', playlistType: 'video');

      final result = await launcher.launchFromCollectionOrPlaylist(
        item: playlist,
        shuffle: false,
        showLoadingIndicator: false,
      );

      expect(result, isA<PlayQueueError>());
      expect((result as PlayQueueError).error, same(failure));
      expect(playbackState.isQueueActive, isTrue);
      expect(playbackState.currentQueueItem, same(item));
    });
  });

  group('loading dialog names the chosen action (#2634)', () {
    Future<String?> launchAndReadDialogTitle(WidgetTester tester, {required bool shuffle}) async {
      final context = await _pumpContext(tester);
      final item = const MediaItem.plex(id: 'movie-1', kind: MediaKind.movie, playQueueItemId: 41);
      final gate = Completer<void>();
      final playbackState = PlaybackStateProvider();
      addTearDown(playbackState.dispose);
      final launcher = PlexPlayQueueLauncher(
        context: context,
        client: _StubPlexClient(
          response: _queueWith(item, shuffled: shuffle),
          gate: gate,
        ),
        playbackStateForTesting: playbackState,
        navigateForTesting: (_) async {},
      );
      const playlist = MediaPlaylist(id: '12', backend: MediaBackend.plex, title: 'Playlist', playlistType: 'video');

      final resultFuture = launcher.launchFromCollectionOrPlaylist(item: playlist, shuffle: shuffle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final title = (tester.widget<AlertDialog>(find.byType(AlertDialog)).title as Text?)?.data;

      gate.complete();
      await tester.pumpAndSettle();
      expect(await resultFuture, isA<PlayQueueSuccess>());
      return title;
    }

    testWidgets('a sequential playlist launch is titled Play', (tester) async {
      expect(await launchAndReadDialogTitle(tester, shuffle: false), t.common.play);
    });

    testWidgets('a shuffled playlist launch is titled Shuffle', (tester) async {
      expect(await launchAndReadDialogTitle(tester, shuffle: true), t.common.shuffle);
    });
  });
  group('shuffle starts from beginning (#2303)', () {
    testWidgets('strips the launched item\'s resume offset when the pref is on', (tester) async {
      final context = await _pumpContext(tester);
      await SettingsService.instance.write(SettingsService.shuffleStartsFromBeginning, true);
      final item = const MediaItem.plex(
        id: 'ep-1',
        kind: MediaKind.episode,
        playQueueItemId: 41,
        viewOffsetMs: 120_000,
      );
      final playbackState = PlaybackStateProvider();
      final navigated = <MediaItem>[];
      final launcher = PlexPlayQueueLauncher(
        context: context,
        client: _StubPlexClient(response: _queueWith(item, shuffled: true)),
        playbackStateForTesting: playbackState,
        navigateForTesting: (m) async => navigated.add(m),
      );
      const playlist = MediaPlaylist(id: '12', backend: MediaBackend.plex, title: 'Playlist', playlistType: 'video');

      final result = await launcher.launchFromCollectionOrPlaylist(
        item: playlist,
        shuffle: true,
        showLoadingIndicator: false,
      );

      expect(result, isA<PlayQueueSuccess>());
      expect(navigated.single.viewOffsetMs, 0);
      // The queue itself keeps the server offset — only the launched copy is
      // stripped; the in-player override covers later queue items.
      expect(playbackState.loadedItems.single.viewOffsetMs, 120_000);
    });

    testWidgets('keeps the resume offset when the pref is off', (tester) async {
      final context = await _pumpContext(tester);
      final item = const MediaItem.plex(
        id: 'ep-1',
        kind: MediaKind.episode,
        playQueueItemId: 41,
        viewOffsetMs: 120_000,
      );
      final navigated = <MediaItem>[];
      final launcher = PlexPlayQueueLauncher(
        context: context,
        client: _StubPlexClient(response: _queueWith(item, shuffled: true)),
        playbackStateForTesting: PlaybackStateProvider(),
        navigateForTesting: (m) async => navigated.add(m),
      );
      const playlist = MediaPlaylist(id: '12', backend: MediaBackend.plex, title: 'Playlist', playlistType: 'video');

      final result = await launcher.launchFromCollectionOrPlaylist(
        item: playlist,
        shuffle: true,
        showLoadingIndicator: false,
      );

      expect(result, isA<PlayQueueSuccess>());
      expect(navigated.single.viewOffsetMs, 120_000);
    });

    testWidgets('keeps the resume offset on sequential launches even with the pref on', (tester) async {
      final context = await _pumpContext(tester);
      await SettingsService.instance.write(SettingsService.shuffleStartsFromBeginning, true);
      final item = const MediaItem.plex(
        id: 'ep-1',
        kind: MediaKind.episode,
        playQueueItemId: 41,
        viewOffsetMs: 120_000,
      );
      final navigated = <MediaItem>[];
      final launcher = PlexPlayQueueLauncher(
        context: context,
        client: _StubPlexClient(response: _queueWith(item)),
        playbackStateForTesting: PlaybackStateProvider(),
        navigateForTesting: (m) async => navigated.add(m),
      );
      const playlist = MediaPlaylist(id: '12', backend: MediaBackend.plex, title: 'Playlist', playlistType: 'video');

      final result = await launcher.launchFromCollectionOrPlaylist(
        item: playlist,
        shuffle: false,
        showLoadingIndicator: false,
      );

      expect(result, isA<PlayQueueSuccess>());
      expect(navigated.single.viewOffsetMs, 120_000);
    });
  });
}
