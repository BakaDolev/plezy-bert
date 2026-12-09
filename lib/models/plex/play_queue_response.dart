import '../../media/media_item.dart';

/// Response from Plex play queue API.
/// Contains queue metadata and a window of items in neutral [MediaItem] form.
class PlayQueueResponse {
  final int playQueueID;
  final int? playQueueSelectedItemID;
  final bool playQueueShuffled;
  final int? playQueueTotalCount;
  final int? size; // Number of items in this response window
  final List<MediaItem>? items;

  /// Fork (#118): bumped by the server on every change to the queue, so a
  /// window read before an edit can be told from one read after it.
  final int? playQueueVersion;

  /// Fork (#118): the item the server added last. An add whose key the server
  /// does not know leaves it unchanged.
  final int? playQueueLastAddedItemID;

  PlayQueueResponse({
    required this.playQueueID,
    this.playQueueSelectedItemID,
    required this.playQueueShuffled,
    required this.playQueueTotalCount,
    this.size,
    this.items,
    this.playQueueVersion,
    this.playQueueLastAddedItemID,
  });

  /// Get the current selected item from the queue. Items in a Plex
  /// `PlayQueueResponse` are always [PlexMediaItem]; the cast is safe.
  MediaItem? get selectedItem {
    if (items == null || playQueueSelectedItemID == null) return null;
    try {
      return items!.firstWhere((item) => item is PlexMediaItem && item.playQueueItemId == playQueueSelectedItemID);
    } catch (e) {
      return null;
    }
  }
}
