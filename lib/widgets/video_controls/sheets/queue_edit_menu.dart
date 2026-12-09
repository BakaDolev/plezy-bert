import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../../../focus/dpad_navigator.dart';
import '../../../focus/input_mode_tracker.dart';
import '../../../focus/key_event_utils.dart';
import '../../../i18n/strings.g.dart';
import '../../../media/media_item.dart';
import '../../../providers/playback_state_provider.dart';
import '../../../services/companion_remote/play_queue_editor.dart';
import '../../../theme/mono_tokens.dart';
import '../../../utils/app_logger.dart';
import '../../../utils/scroll_utils.dart';
import '../../../utils/snackbar_helper.dart';
import '../../app_icon.dart';
import '../../app_menu.dart';

// Fork (#118): editing the playing queue by hand from the player's Queue
// panel. Each row after the playing one gets a ⋮ menu (Play next, Move up,
// Move down, Remove). An edit runs on the player's own queue-edit path, the
// one a companion remote's `queueEdit` takes, so the playing video is never
// paused, reloaded or moved. Adding titles by hand is not offered.

/// What a row's ⋮ menu offers.
enum QueueRowAction { playNext, moveUp, moveDown, remove }

/// Whether the panel's rows can be edited by hand: a server queue (not a
/// client-side one) whose playing entry is known and on screen at
/// [currentIndex], with a player taking edits.
bool queuePanelCanEdit(PlaybackStateProvider playbackState, {required int currentIndex}) {
  final queueId = playbackState.playQueueId;
  return queueId != null &&
      queueId > 0 &&
      playbackState.currentPlayQueueItemID != null &&
      currentIndex >= 0 &&
      playbackState.queueEditHandler != null;
}

/// The edits the row at [index] of [items] offers, in menu order, each with
/// the request it sends; [currentIndex] is the playing row. The playing row
/// and the ones before it offer none: only entries after it change, and none
/// moves above it.
Map<QueueRowAction, QueueEditRequest> queueRowEdits(
  List<MediaItem> items, {
  required int index,
  required int currentIndex,
}) {
  if (currentIndex < 0 || index <= currentIndex || index >= items.length) return const {};
  final item = items[index];
  final itemId = queueItemIdOf(item);
  if (itemId == null) return const {};
  int? idAt(int i) => i >= 0 && i < items.length ? queueItemIdOf(items[i]) : null;
  QueueEditRequest moveAfter(int after) =>
      QueueEditRequest(op: QueueEditOp.move, item: itemId, after: after, ratingKey: item.id);

  // The row right after the playing one is already next, and has no room
  // above it to move into. One row further down, moving up is playing next.
  final playingId = index > currentIndex + 1 ? idAt(currentIndex) : null;
  final twoAbove = index > currentIndex + 2 ? idAt(index - 2) : null;
  // The last loaded row has no neighbour below to name, whether the queue ends
  // there or runs on past the loaded window.
  final below = idAt(index + 1);
  return {
    if (playingId != null) QueueRowAction.playNext: moveAfter(playingId),
    if (twoAbove != null) QueueRowAction.moveUp: moveAfter(twoAbove),
    if (below != null) QueueRowAction.moveDown: moveAfter(below),
    QueueRowAction.remove: QueueEditRequest(op: QueueEditOp.remove, item: itemId, ratingKey: item.id),
  };
}

String queueRowActionLabel(QueueRowAction action) => switch (action) {
  QueueRowAction.playNext => t.music.playNext,
  QueueRowAction.moveUp => t.videoControls.moveUp,
  QueueRowAction.moveDown => t.videoControls.moveDown,
  QueueRowAction.remove => t.videoControls.removeFromQueue,
};

IconData _actionIcon(QueueRowAction action) => switch (action) {
  QueueRowAction.playNext => Symbols.playlist_play_rounded,
  QueueRowAction.moveUp => Symbols.arrow_upward_rounded,
  QueueRowAction.moveDown => Symbols.arrow_downward_rounded,
  QueueRowAction.remove => Symbols.playlist_remove_rounded,
};

/// The short message for an edit that did not go through; null when it did.
String? queueEditFailureMessage(QueueEditResult result) => switch (result) {
  QueueEditResult.ok => null,
  QueueEditResult.busy => t.videoControls.queueEditBusy,
  _ => t.videoControls.queueEditFailed,
};

/// A Queue panel row, with its ⋮ edit menu when [edits] is not empty.
///
/// D-pad model, as music's track rows: the row keeps its one focus node;
/// RIGHT moves the highlight to the ⋮ (LEFT moves it back), SELECT there or
/// the remote's menu key opens the menu, SELECT on the row still jumps to it.
/// Long-press and right-click open the same menu. Every row is wrapped alike,
/// so a row that gains or loses its menu keeps its focus.
class QueueEditRow extends StatefulWidget {
  const QueueEditRow({
    super.key,
    required this.edits,
    required this.enabled,
    required this.onEdit,
    required this.builder,
  });

  /// The row's edits ([queueRowEdits]). Read again when the menu closes, so
  /// a queue that changed meanwhile is edited as it now stands.
  final Map<QueueRowAction, QueueEditRequest> edits;

  /// False while an edit runs: the menu stays shut.
  final bool enabled;

  final Future<void> Function(QueueEditRequest request) onEdit;

  /// Builds the row: [menuButton] goes in its trailing slot and [openMenu] is
  /// its long-press; both are null when the row has no edits.
  final Widget Function(BuildContext context, Widget? menuButton, VoidCallback? openMenu) builder;

  @override
  State<QueueEditRow> createState() => _QueueEditRowState();
}

class _QueueEditRowState extends State<QueueEditRow> {
  /// 0 = the row (SELECT jumps), 1 = the ⋮ (SELECT opens the menu).
  int _column = 0;
  bool _hasFocus = false;
  bool _menuOpen = false;
  final _menuButtonKey = GlobalKey();

  bool get _hasMenu => widget.edits.isNotEmpty;

  @override
  void didUpdateWidget(QueueEditRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_hasMenu) _column = 0;
  }

  void _onFocusChange(bool hasFocus) {
    if (hasFocus == _hasFocus) return;
    setState(() {
      _hasFocus = hasFocus;
      if (!hasFocus) _column = 0;
    });
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    // The rest of a select press that picked an item in this row's menu
    // (held, it repeats) must not reach the row, which would jump to it.
    if (SelectKeyUpSuppressor.consumeIfSuppressed(event)) return KeyEventResult.handled;
    if (!_hasMenu) return KeyEventResult.ignored;
    if (event.logicalKey.isContextMenuKey) {
      if (event is KeyDownEvent) _showMenu();
      return KeyEventResult.handled;
    }
    // On the ⋮, Space selects too; left to the row it would jump to it.
    if (_column == 1 && event.logicalKey == LogicalKeyboardKey.space) {
      if (event is KeyDownEvent) _showMenu();
      return KeyEventResult.handled;
    }
    return dpadKeyHandler(
      onSelect: _column == 1 ? _showMenu : null,
      onLeft: _column == 1 ? () => setState(() => _column = 0) : null,
      onRight: _column == 0 ? () => setState(() => _column = 1) : null,
      trapHorizontalEdges: true,
    )(node, event);
  }

  void _showMenu() => unawaited(_openMenu());

  Future<void> _openMenu() async {
    if (!_hasMenu || !widget.enabled || _menuOpen) return;
    final box = _menuButtonKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final anchorRect = box.localToGlobal(Offset.zero) & box.size;
    _menuOpen = true;
    final QueueRowAction? action;
    try {
      action = await showAppMenu<QueueRowAction>(
        context,
        anchorRect: anchorRect,
        anchorAlignment: AppMenuAnchorAlignment.end,
        focusFirstItem: InputModeTracker.isKeyboardMode(context, listen: false),
        entries: [
          for (final option in widget.edits.keys)
            AppMenuItem(
              value: option,
              label: queueRowActionLabel(option),
              icon: _actionIcon(option),
              destructive: option == QueueRowAction.remove,
            ),
        ],
      );
    } finally {
      _menuOpen = false;
      // A menu item picked with a select key closes the menu on key-down;
      // the rest of that press (held, it repeats) lands on the row below.
      if (HardwareKeyboard.instance.logicalKeysPressed.any((key) => key.isSelectKey)) {
        SelectKeyUpSuppressor.suppressSelectUntilKeyUp();
      }
    }
    if (!mounted || action == null || !widget.enabled) return;
    final request = widget.edits[action];
    if (request != null) unawaited(widget.onEdit(request));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tk = tokens(context);
    final onMenu = _hasMenu && _hasFocus && _column == 1 && InputModeTracker.isKeyboardMode(context);

    Widget? menuButton;
    if (_hasMenu) {
      menuButton = DecoratedBox(
        key: _menuButtonKey,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: onMenu ? tk.text.withValues(alpha: 0.12) : Colors.transparent,
        ),
        // The row's focus node carries the D-pad; the button is for pointers.
        child: ExcludeFocus(
          child: IconButton(
            icon: AppIcon(
              Symbols.more_vert_rounded,
              fill: 1,
              size: 20,
              color: widget.enabled ? tk.textMuted : tk.textMuted.withValues(alpha: 0.38),
            ),
            tooltip: MaterialLocalizations.of(context).showMenuTooltip,
            // Never disabled: a disabled button would let the tap through to
            // the row, which jumps to the item. The menu itself stays shut.
            onPressed: _showMenu,
          ),
        ),
      );
    }

    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKeyEvent,
      onFocusChange: _onFocusChange,
      child: GestureDetector(
        onSecondaryTap: _hasMenu ? _showMenu : null,
        child: Theme(
          // While the highlight is on the ⋮ the row does not paint its own.
          data: onMenu ? theme.copyWith(focusColor: Colors.transparent) : theme,
          child: widget.builder(context, menuButton, _hasMenu ? _showMenu : null),
        ),
      ),
    );
  }
}

/// The Queue panel's side of hand edits: one edit at a time, a stable focus
/// node per queue entry, focus on the playing row when the panel opens, and,
/// after an edit, focus on the moved row or on the row that took a removed
/// row's place (the one above it at the end).
mixin QueuePanelEditing<T extends StatefulWidget> on State<T> {
  final Map<int, FocusNode> _rowFocusNodes = {};
  bool _editInFlight = false;

  /// The panel's list, for bringing an edited row into view.
  ScrollController get queueScrollController;

  /// Whether an edit from this panel is running.
  bool get queueEditInFlight => _editInFlight;

  /// The focus node of the row for queue entry [id]; it stays with the entry
  /// when the row moves.
  FocusNode queueRowFocusNode(int id) => _rowFocusNodes.putIfAbsent(id, () => FocusNode(debugLabel: 'QueueRow$id'));

  @override
  void dispose() {
    for (final node in _rowFocusNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  /// On TV, focus the playing row once the panel is open, over the sheet
  /// host's focus-the-first-row default (music's queue does the same). Call
  /// from initState.
  void focusPlayingQueueRowOnOpen() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !InputModeTracker.isKeyboardMode(context, listen: false)) return;
      // The host asked for its own second-frame focus pass before this panel
      // was built, so this one, asked for now, runs right after it.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final id = context.read<PlaybackStateProvider>().currentPlayQueueItemID;
        final node = id == null ? null : _rowFocusNodes[id];
        if (node != null && _isOnScreen(node)) node.requestFocus();
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    });
  }

  /// Runs one hand edit on the player. The row menus are shut meanwhile; a
  /// refusal or a failure shows a short message. [items] are the rows the
  /// edit was picked from.
  Future<void> runQueueEdit(QueueEditRequest request, List<MediaItem> items) async {
    final handler = context.read<PlaybackStateProvider>().queueEditHandler;
    final itemId = request.item;
    if (_editInFlight || handler == null || itemId == null) return;

    // Where focus goes after it: a moved row keeps it; a removed row hands it
    // to the row below, or at the end to the row above.
    final ids = [for (final item in items) queueItemIdOf(item)];
    final index = ids.indexOf(itemId);
    final focusCandidates = request.op == QueueEditOp.remove
        ? [if (index >= 0 && index + 1 < ids.length) ?ids[index + 1], if (index > 0) ?ids[index - 1]]
        : [itemId];

    setState(() => _editInFlight = true);
    QueueEditResult result;
    try {
      result = await handler(request);
    } catch (e, st) {
      appLogger.w('Queue panel: edit failed', error: e, stackTrace: st);
      result = QueueEditResult.failed;
    }
    if (!mounted) return;
    setState(() => _editInFlight = false);

    final message = queueEditFailureMessage(result);
    if (message != null) {
      if (result == QueueEditResult.busy) {
        showAppSnackBar(context, message);
      } else {
        showErrorSnackBar(context, message);
      }
      return;
    }
    if (InputModeTracker.isKeyboardMode(context, listen: false)) _focusRowAfterEdit(focusCandidates);
  }

  /// Focus the first of [candidates] still in the queue, once the edited
  /// queue is on screen.
  void _focusRowAfterEdit(List<int> candidates) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ids = [for (final item in context.read<PlaybackStateProvider>().loadedItems) queueItemIdOf(item)];
      final id = candidates.where(ids.contains).firstOrNull;
      if (id == null) return;
      final node = _rowFocusNodes[id];
      if (node != null && _isOnScreen(node)) {
        if (node.hasFocus) {
          scrollContextToCenter(node.context);
        } else {
          node.requestFocus();
        }
        return;
      }
      // The row was built away: Play next carried it far up the list. Bring
      // it into view, then focus it.
      scrollIndexIntoView(queueScrollController, ids.indexOf(id));
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 250), () {
          final node = _rowFocusNodes[id];
          if (mounted && node != null && _isOnScreen(node)) node.requestFocus();
        }),
      );
    });
  }

  bool _isOnScreen(FocusNode node) => node.context?.mounted ?? false;
}
