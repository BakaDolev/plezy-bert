import 'package:flutter/material.dart';
import '../../../media/ids.dart';
import 'package:plezy/widgets/app_icon.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../../../i18n/strings.g.dart';
import '../../../media/media_item.dart';
import '../../../media/media_item_labels.dart';
import '../../../media/media_item_types.dart';
import '../../../providers/playback_state_provider.dart';
import '../../../services/settings_service.dart';
import '../../../theme/mono_tokens.dart';
import '../../../utils/provider_extensions.dart';
import '../../../utils/scroll_utils.dart';
import '../../../widgets/focusable_list_tile.dart';
import '../../../widgets/overlay_sheet.dart';
import '../../../widgets/settings_builder.dart';
import '../widgets/media_selector_thumbnail.dart';
import 'base_video_control_sheet.dart';
import 'queue_edit_menu.dart';
import '../../optimized_media_image.dart';

const _kThumbWidth = 60.0;
const _kThumbHeight = 34.0;

/// Bottom sheet for viewing and navigating the play queue
class QueueSheet extends StatefulWidget {
  final Function(MediaItem) onItemSelected;

  const QueueSheet({super.key, required this.onItemSelected});

  @override
  State<QueueSheet> createState() => _QueueSheetState();
}

// Fork (#118): QueuePanelEditing adds the hand edits (queue_edit_menu.dart).
class _QueueSheetState extends State<QueueSheet> with QueuePanelEditing<QueueSheet> {
  final _initialScroll = InitialItemScrollController();

  /// Fork (#118): the queue entry of the row first built at the top. The
  /// initial scroll measures that row through a GlobalKey; the key stays with
  /// the entry, so a remote taking the top row out never hands it to the row
  /// that moves up into its place within one frame.
  int? _firstRowId;

  @override
  ScrollController get queueScrollController => _initialScroll.controller;

  @override
  void initState() {
    super.initState();
    focusPlayingQueueRowOnOpen(); // Fork (#118)
  }

  @override
  void dispose() {
    _initialScroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SettingValueBuilder<bool>(
      pref: SettingsService.hideSpoilers,
      builder: (context, hideSpoilers, _) => Consumer<PlaybackStateProvider>(
        builder: (context, playbackState, _) {
          final items = playbackState.loadedItems;
          final currentItemID = playbackState.currentPlayQueueItemID;

          Widget content;
          if (items.isEmpty) {
            content = Padding(
              padding: const EdgeInsets.symmetric(vertical: 32),
              child: Center(
                heightFactor: 1,
                child: Text(t.videoControls.noQueueItems, style: TextStyle(color: tokens(context).textMuted)),
              ),
            );
          } else {
            // Fork (#118): rows are known by their queue entry. With no
            // playing entry, no row is current (null == null marked them all).
            final rowIds = [for (final item in items) playbackState.playQueueItemIdFor(item)];
            final currentIndex = currentItemID == null ? -1 : rowIds.indexOf(currentItemID);
            _firstRowId ??= rowIds.first;
            _initialScroll.maybeScrollTo(currentIndex);
            final canEdit = queuePanelCanEdit(playbackState, currentIndex: currentIndex);

            content = ListView.builder(
              shrinkWrap: true,
              controller: _initialScroll.controller,
              itemCount: items.length,
              // Fork (#118): a moved row keeps its element, so its focus too.
              findChildIndexCallback: (key) {
                final index = key is ValueKey<int> ? rowIds.indexOf(key.value) : -1;
                return index < 0 ? null : index;
              },
              itemBuilder: (context, index) {
                final item = items[index];
                final isCurrent = index == currentIndex;
                final rowId = rowIds[index];

                final primaryColor = Theme.of(context).colorScheme.primary;
                // Fork (#118): the ⋮ edit menu on rows after the playing one.
                return QueueEditRow(
                  key: rowId == null ? null : ValueKey<int>(rowId),
                  edits: canEdit ? queueRowEdits(items, index: index, currentIndex: currentIndex) : const {},
                  enabled: !queueEditInFlight,
                  onEdit: (request) => runQueueEdit(request, items),
                  builder: (context, menuButton, openMenu) => FocusableListTile(
                    key: (rowId == null ? index == 0 : rowId == _firstRowId) ? _initialScroll.firstItemKey : null,
                    focusNode: rowId == null ? null : queueRowFocusNode(rowId),
                    leading: _buildThumbnail(context, item, isCurrent, hideSpoilers: hideSpoilers),
                    title: Text(
                      item.title ?? '',
                      style: TextStyle(
                        color: isCurrent ? primaryColor : null,
                        fontWeight: isCurrent ? FontWeight.bold : FontWeight.normal,
                      ),
                      maxLines: 1,
                      overflow: .ellipsis,
                    ),
                    subtitle: Text(
                      formatQueueItemSubtitle(item),
                      style: TextStyle(
                        color: isCurrent ? primaryColor.withValues(alpha: 0.7) : tokens(context).textMuted,
                        fontSize: 12,
                      ),
                      maxLines: 1,
                      overflow: .ellipsis,
                    ),
                    trailing: isCurrent
                        ? AppIcon(Symbols.play_circle_rounded, fill: 1, color: primaryColor)
                        : menuButton,
                    onLongPress: openMenu,
                    onTap: () {
                      widget.onItemSelected(item);
                      OverlaySheetController.of(context).close();
                    },
                  ),
                );
              },
            );
            // Fork (#118): a thin bar over the list while a hand edit runs.
            content = Stack(
              children: [
                content,
                if (queueEditInFlight)
                  const Positioned(top: 0, left: 0, right: 0, child: LinearProgressIndicator(minHeight: 2)),
              ],
            );
          }

          return BaseVideoControlSheet(title: t.videoControls.queue, icon: Symbols.queue_rounded, child: content);
        },
      ),
    );
  }

  Widget? _buildThumbnail(BuildContext context, MediaItem item, bool isCurrent, {required bool hideSpoilers}) {
    if (item.thumbPath == null) return null;

    // Try to get client for thumbnails, may fail in offline mode
    final client = context.tryGetMediaClientForServer(serverIdOrNull(item.serverId));

    return MediaSelectorThumbnail(
      width: _kThumbWidth,
      height: _kThumbHeight,
      thumbnail: OptimizedMediaImage.thumb(
        client: client,
        imagePath: item.thumbPath,
        width: _kThumbWidth,
        height: _kThumbHeight,
        fit: BoxFit.cover,
        errorWidget: (context, url, error) =>
            AppIcon(Symbols.image_rounded, fill: 1, color: Colors.white54, size: _kThumbHeight),
      ),
      isCurrent: isCurrent,
      borderColor: Theme.of(context).colorScheme.primary,
      blurThumbnail: hideSpoilers && item.shouldHideSpoiler,
    );
  }
}
