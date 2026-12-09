import 'dart:convert';
import 'dart:math' as math;

import 'package:eazy_pos/shared/widgets/localized_text.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:flutter/gestures.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum KitchenAction {
  draft('Save as Draft', 12),
  kotPay('KOT & Pay', 18),
  sendKot('Send KOT', 10),
  printHold('Print & Hold', 10),
  kotPrint('KOT & Print', 10),
  createBill('Create Bill', 10),
  billPay('Bill & Pay', 10),
  billPrint('Bill & Print', 10);

  const KitchenAction(this.label, this.defaultWidth);
  final String label;
  final int defaultWidth;
}

enum _RowAlignment {
  start('Start', MainAxisAlignment.start),
  center('Center', MainAxisAlignment.center),
  end('End', MainAxisAlignment.end);

  const _RowAlignment(this.label, this.value);
  final String label;
  final MainAxisAlignment value;
}

typedef _Tile = ({
  KitchenAction action,
  int width,
  bool tall,
  bool newRow,
  _RowAlignment alignment,
  Rect? position,
});

List<_Tile> _defaults() => KitchenAction.values.map(_defaultTile).toList();

_Tile _defaultTile(KitchenAction action) => (
  action: action,
  width: action.defaultWidth,
  tall: false,
  newRow: false,
  alignment: _RowAlignment.start,
  position: null,
);

const _storageKey = 'kitchen_desktop_action_layout_v1';
const _columns = 30;
const _gap = 7.0;
const _sizes = {
  10: 'Third',
  12: 'Two fifths',
  15: 'Half',
  18: 'Three fifths',
  20: 'Two thirds',
  30: 'Full width',
};

class KitchenActionPanel extends StatefulWidget {
  const KitchenActionPanel({
    super.key,
    required this.compact,
    required this.buildAction,
  });

  final bool compact;
  final Widget Function(KitchenAction) buildAction;

  @override
  State<KitchenActionPanel> createState() => _KitchenActionPanelState();
}

class _KitchenActionPanelState extends State<KitchenActionPanel> {
  List<_Tile> _tiles = _defaults();
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    List<_Tile>? saved;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey);
      if (raw != null) {
        final seen = <KitchenAction>{};
        saved = [];
        for (final entry in jsonDecode(raw) as List<dynamic>) {
          if (entry is! Map<String, dynamic>) continue;
          final action = KitchenAction.values.asNameMap()[entry['action']];
          if (action == null || !seen.add(action)) continue;
          final width = entry['width'];
          saved.add((
            action: action,
            width: width is int && width >= 8 && width <= _columns
                ? width
                : action.defaultWidth,
            tall: entry['tall'] == true,
            position: _readPosition(entry['position']),
            newRow: entry['newRow'] == true,
            alignment:
                _RowAlignment.values.asNameMap()[entry['alignment']] ??
                _RowAlignment.start,
          ));
        }
      }
    } catch (_) {
      saved = null;
    }
    if (!mounted) return;
    setState(() {
      _tiles = saved ?? _defaults();
      _loaded = true;
    });
  }

  Future<void> _edit() async {
    final tiles = await showDialog<List<_Tile>>(
      context: context,
      builder: (context) {
        final theme = Theme.of(context);
        return Theme(
          data: theme.copyWith(
            popupMenuTheme: theme.popupMenuTheme.copyWith(
              labelTextStyle: WidgetStatePropertyAll(
                TextStyle(color: theme.colorScheme.onSurface),
              ),
            ),
          ),
          child: _ActionEditor(tiles: _tiles),
        );
      },
    );
    if (!mounted || tiles == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = await prefs.setString(
        _storageKey,
        jsonEncode([
          for (final tile in tiles)
            {
              'action': tile.action.name,
              'width': tile.width,
              'tall': tile.tall,
              'newRow': tile.newRow,
              'alignment': tile.alignment.name,
              if (tile.position case final rect?)
                'position': [rect.left, rect.top, rect.width, rect.height],
            },
        ]),
      );
      if (!saved) throw StateError('Could not save Kitchen POS action layout');
      if (mounted) setState(() => _tiles = tiles);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not save the action layout.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _ActionGrid(
        tiles: _tiles,
        height: widget.compact ? 44 : 50,
        buildAction: widget.buildAction,
      ),
      Align(
        alignment: AlignmentDirectional.centerEnd,
        child: TextButton.icon(
          onPressed: _loaded ? _edit : null,
          icon: const Icon(Icons.tune, size: 16),
          label: const Text('Edit actions'),
        ),
      ),
    ],
  );
}

Rect? _readPosition(Object? value) {
  if (value is! List ||
      value.length != 4 ||
      value.any((item) => item is! num)) {
    return null;
  }
  final [x, y, width, height] = value.cast<num>();
  if (x < 0 ||
      y < 0 ||
      width < 8 ||
      x + width > _columns ||
      height < 2 ||
      height > 6 ||
      y + height > 512) {
    return null;
  }
  return Rect.fromLTWH(
    x.toDouble(),
    y.toDouble(),
    width.toDouble(),
    height.toDouble(),
  );
}

Map<KitchenAction, Rect> _positions(List<_Tile> tiles) {
  final positions = <KitchenAction, Rect>{};
  final rows = <List<_Tile>>[];
  var used = 0;
  for (final tile in tiles) {
    if (tile.position case final rect?) {
      positions[tile.action] = rect;
      continue;
    }
    if (rows.isEmpty || tile.newRow || used + tile.width > _columns) {
      rows.add([]);
      used = 0;
    }
    rows.last.add(tile);
    used += tile.width;
  }
  var top = _bottom(positions.values);
  for (final row in rows) {
    final remaining = _columns - row.fold(0, (sum, tile) => sum + tile.width);
    var left = switch (row.first.alignment) {
      _RowAlignment.start => 0,
      _RowAlignment.center => remaining ~/ 2,
      _RowAlignment.end => remaining,
    };
    for (final tile in row) {
      positions[tile.action] = Rect.fromLTWH(
        left.toDouble(),
        top,
        tile.width.toDouble(),
        tile.tall ? 3 : 2,
      );
      left += tile.width;
    }
    top += row.any((tile) => tile.tall) ? 3 : 2;
  }
  return positions;
}

double _bottom(Iterable<Rect> positions) =>
    positions.fold(0.0, (bottom, rect) => math.max(bottom, rect.bottom));

_Tile _at(_Tile tile, Rect? position) => (
  action: tile.action,
  width: position?.width.toInt() ?? tile.width,
  tall: position == null ? tile.tall : position.height > 2,
  newRow: tile.newRow,
  alignment: tile.alignment,
  position: position,
);

class _ActionGrid extends StatelessWidget {
  const _ActionGrid({
    required this.tiles,
    required this.height,
    required this.buildAction,
    this.onPosition,
  });

  final List<_Tile> tiles;
  final double height;
  final Widget Function(KitchenAction) buildAction;
  final void Function(KitchenAction, Rect)? onPosition;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final positions = _positions(tiles);
      final editing = onPosition != null;
      final column = (constraints.maxWidth + _gap) / _columns;
      final step = (height + _gap) / 2;
      final bottom = _bottom(positions.values);
      final canvasRows = editing ? math.max(4.0, bottom + 4) : bottom;
      final colors = Theme.of(context).colorScheme;
      final rtl = Directionality.of(context) == TextDirection.rtl;
      return SizedBox(
        height: math.max(0, canvasRows * step - _gap),
        child: Stack(
          children: [
            if (editing)
              Positioned.fill(
                child: CustomPaint(
                  painter: _GridLines(
                    column,
                    step,
                    colors.outline.withValues(alpha: .24),
                  ),
                ),
              ),
            for (final tile in tiles)
              if (positions[tile.action] case final rect?)
                PositionedDirectional(
                  key: ValueKey('grid-${tile.action.name}'),
                  start: rect.left * column,
                  top: rect.top * step,
                  width: rect.width * column - _gap,
                  height: rect.height * step - _gap,
                  child: editing
                      ? _EditableTile(
                          key: ValueKey('edit-${tile.action.name}'),
                          rect: rect,
                          column: rtl ? -column : column,
                          step: step,
                          maxBottom: canvasRows,
                          onPosition: (next) => onPosition!(tile.action, next),
                          child: buildAction(tile.action),
                        )
                      : buildAction(tile.action),
                ),
          ],
        ),
      );
    },
  );
}

class _GridLines extends CustomPainter {
  const _GridLines(this.column, this.step, this.color);
  final double column;
  final double step;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    for (var x = 0.0; x < size.width; x += column) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
    for (var y = 0.0; y < size.height; y += step) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
  }

  @override
  bool shouldRepaint(_GridLines oldDelegate) =>
      oldDelegate.column != column ||
      oldDelegate.step != step ||
      oldDelegate.color != color;
}

class _EditableTile extends StatefulWidget {
  const _EditableTile({
    super.key,
    required this.rect,
    required this.column,
    required this.step,
    required this.maxBottom,
    required this.onPosition,
    required this.child,
  });

  final Rect rect;
  final double column;
  final double step;
  final double maxBottom;
  final ValueChanged<Rect> onPosition;
  final Widget child;

  @override
  State<_EditableTile> createState() => _EditableTileState();
}

class _TileDragRecognizer extends PanGestureRecognizer {
  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    // A gesture that begins on a tile belongs to the tile, including vertical moves.
    resolve(GestureDisposition.accepted);
  }
}

class _EditableTileState extends State<_EditableTile> {
  late Rect _start;
  late double _maxBottom;
  Offset _drag = Offset.zero;

  Widget _handle({required Widget child, required bool resize}) => MouseRegion(
    cursor: resize
        ? widget.column < 0
              ? SystemMouseCursors.resizeDownLeft
              : SystemMouseCursors.resizeDownRight
        : SystemMouseCursors.move,
    child: RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: {
        _TileDragRecognizer:
            GestureRecognizerFactoryWithHandlers<_TileDragRecognizer>(
              _TileDragRecognizer.new,
              (recognizer) => recognizer
                ..dragStartBehavior = DragStartBehavior.down
                ..onStart = (_) {
                  _start = widget.rect;
                  _maxBottom = widget.maxBottom;
                  _drag = Offset.zero;
                }
                ..onUpdate = (event) {
                  _drag += event.delta;
                  final dx = (_drag.dx / widget.column).roundToDouble();
                  final dy = (_drag.dy / widget.step).roundToDouble();
                  final rect = resize
                      ? Rect.fromLTWH(
                          _start.left,
                          _start.top,
                          (_start.width + dx).clamp(
                            8.0,
                            _columns - _start.left,
                          ),
                          (_start.height + dy).clamp(
                            2.0,
                            math.min(6.0, _maxBottom - _start.top),
                          ),
                        )
                      : _start.shift(
                          Offset(
                            (_start.left + dx).clamp(
                                  0.0,
                                  _columns - _start.width,
                                ) -
                                _start.left,
                            (_start.top + dy).clamp(
                                  0.0,
                                  _maxBottom - _start.height,
                                ) -
                                _start.top,
                          ),
                        );
                  widget.onPosition(rect);
                },
            ),
      },
      child: child,
    ),
  );

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      _handle(child: widget.child, resize: false),
      PositionedDirectional(
        end: 0,
        bottom: 0,
        child: _handle(
          resize: true,
          child: Tooltip(
            message: 'Drag to resize',
            child: SizedBox(
              width: 24,
              height: 24,
              child: Icon(
                Icons.open_in_full,
                size: 13,
                color: Theme.of(context).colorScheme.onSecondaryContainer,
              ),
            ),
          ),
        ),
      ),
    ],
  );
}

class _ActionEditor extends StatefulWidget {
  const _ActionEditor({required this.tiles});
  final List<_Tile> tiles;

  @override
  State<_ActionEditor> createState() => _ActionEditorState();
}

class _ActionEditorState extends State<_ActionEditor> {
  late List<_Tile> _tiles = [...widget.tiles];

  void _move(int from, int to) {
    setState(() {
      _tiles.insert(to, _tiles.removeAt(from));
      _tiles = _tiles.map((tile) => _at(tile, null)).toList();
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final hidden = KitchenAction.values.where(
      (action) => !_tiles.any((tile) => tile.action == action),
    );
    return AlertDialog(
      backgroundColor: colors.surface,
      surfaceTintColor: Colors.transparent,
      titleTextStyle: Theme.of(
        context,
      ).textTheme.headlineSmall?.copyWith(color: colors.onSurface),
      contentTextStyle: Theme.of(
        context,
      ).textTheme.bodyMedium?.copyWith(color: colors.onSurface),
      title: const Text('Edit actions'),
      content: SizedBox(
        width: 560,
        child: ListView(
          key: const ValueKey('kitchen-action-editor-scroll'),
          shrinkWrap: true,
          children: [
            const Text('Drag buttons to move them. Drag a corner to resize.'),
            const SizedBox(height: 8),
            _ActionGrid(
              tiles: _tiles,
              onPosition: _place,
              height: 44,
              buildAction: (action) => DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.secondaryContainer,
                  border: Border.all(color: colors.outline),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Center(
                    child: Text(
                      action.label,
                      style: TextStyle(color: colors.onSecondaryContainer),
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            const Divider(),
            const Text('Available actions'),
            if (hidden.isEmpty) const Text('All actions are on the panel.'),
            Wrap(
              spacing: 8,
              children: [
                for (final action in hidden)
                  ActionChip(
                    key: ValueKey('restore-${action.name}'),
                    avatar: Icon(
                      Icons.add,
                      size: 18,
                      color: colors.onSecondaryContainer,
                    ),
                    backgroundColor: colors.secondaryContainer,
                    labelStyle: TextStyle(color: colors.onSecondaryContainer),
                    label: Text(action.label),
                    onPressed: () =>
                        setState(() => _tiles.add(_defaultTile(action))),
                  ),
              ],
            ),
            const Divider(),
            ReorderableListView(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              onReorder: (from, to) => _move(from, to > from ? to - 1 : to),
              children: [
                for (final (index, tile) in _tiles.indexed)
                  ListTile(
                    key: ValueKey(tile.action),
                    contentPadding: EdgeInsets.zero,
                    leading: ReorderableDragStartListener(
                      index: index,
                      child: const Padding(
                        padding: EdgeInsets.all(8),
                        child: Icon(Icons.drag_indicator),
                      ),
                    ),
                    textColor: colors.onSurface,
                    iconColor: colors.onSurfaceVariant,
                    title: Text(tile.action.label),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        PopupMenuButton<String>(
                          tooltip: 'Move, resize or align',
                          color: colors.surface,
                          icon: const Icon(Icons.more_vert),
                          onSelected: (value) => _update(index, tile, value),
                          itemBuilder: (context) => [
                            if (index > 0)
                              const PopupMenuItem(
                                value: 'up',
                                child: Text('Move earlier'),
                              ),
                            if (index + 1 < _tiles.length)
                              const PopupMenuItem(
                                value: 'down',
                                child: Text('Move later'),
                              ),
                            for (final entry in _sizes.entries)
                              CheckedPopupMenuItem(
                                value: 'width:${entry.key}',
                                checked: tile.width == entry.key,
                                child: Text(entry.value),
                              ),
                            CheckedPopupMenuItem(
                              value: 'tall',
                              checked: tile.tall,
                              child: const Text('Taller button'),
                            ),
                            if (index > 0)
                              CheckedPopupMenuItem(
                                value: 'row',
                                checked: tile.newRow,
                                child: const Text('Start new row'),
                              ),
                            for (final alignment in _RowAlignment.values)
                              PopupMenuItem(
                                value: 'align:${alignment.name}',
                                child: Text('Align row: ${alignment.label}'),
                              ),
                          ],
                        ),
                        IconButton(
                          tooltip: 'Remove action',
                          onPressed: () =>
                              setState(() => _tiles.removeAt(index)),
                          icon: const Icon(Icons.remove_circle_outline),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => setState(() => _tiles = _defaults()),
          child: const Text('Reset layout'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _tiles),
          child: const Text('Save layout'),
        ),
      ],
    );
  }

  void _place(KitchenAction action, Rect next) {
    final positions = _positions(_tiles);
    if (positions[action] == next ||
        positions.entries.any(
          (entry) => entry.key != action && entry.value.overlaps(next),
        )) {
      return;
    }
    setState(() {
      _tiles = [
        for (final tile in _tiles)
          _at(tile, tile.action == action ? next : positions[tile.action]),
      ];
    });
  }

  void _update(int index, _Tile tile, String value) {
    if (value == 'up' || value == 'down') {
      _move(index, index + (value == 'up' ? -1 : 1));
      return;
    }
    final alignment = _RowAlignment.values.asNameMap()[value.split(':').last];
    setState(() {
      _tiles = _tiles.map((tile) => _at(tile, null)).toList();
      _tiles[index] = (
        action: tile.action,
        width: value.startsWith('width:')
            ? int.parse(value.split(':').last)
            : tile.width,
        tall: value == 'tall' ? !tile.tall : tile.tall,
        newRow: alignment != null
            ? index > 0
            : value == 'row'
            ? !tile.newRow
            : tile.newRow,
        alignment: alignment ?? tile.alignment,
        position: null,
      );
    });
  }
}
