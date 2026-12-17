import 'dart:math';

import 'package:defer_pointer/defer_pointer.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/canvas/canvas_image.dart';
import 'package:saber/data/editor/text_box.dart';
import 'package:saber/data/extensions/change_notifier_extensions.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:sbn/quill_styles.dart';

/// Shows one [EditorTextBox] on a page.
///
/// - With the text tool, the box's text can be edited.
/// - With the select tool, tapping the box activates it, like a picture.
///   An active box can be dragged to move it, and its right-edge handle
///   changes its width.
class CanvasTextBox extends StatefulWidget {
  new({
    required this.textBox,
    required this.pageSize,
    required this.lineHeight,
    required this.invert,
    this.readOnly = false,
    this.textEditing = false,
    this.selectMode = false,
    this.selected = false,
    this.onMove,
    this.onDrag,
    this.onEdit,
  }) : super(
         // While dragging, the editor may move the box to another page.
         // A global key lets this widget (and the drag) follow it there.
         key: onDrag != null ? GlobalObjectKey(textBox) : ObjectKey(textBox),
       );

  final EditorTextBox textBox;
  final Size pageSize;
  final int lineHeight;
  final bool invert;
  final bool readOnly;

  /// Whether the text tool is active, so the text can be edited.
  final bool textEditing;

  /// Whether the select tool is active, so the box can be moved.
  final bool selectMode;

  /// Whether the box is part of the current lasso selection.
  final bool selected;

  /// Called when a drag or resize ends, with how far each edge moved.
  final void Function(EditorTextBox textBox, Rect offset)? onMove;

  /// Called on every step of a drag, after the box has moved, with the
  /// pointer's global position, so the editor can move it to another page
  /// while it is dragged.
  final void Function(EditorTextBox textBox, Offset globalPosition)? onDrag;

  /// Called when the box is double-tapped in select mode,
  /// to switch to text mode and edit it.
  final void Function(EditorTextBox textBox)? onEdit;

  @override
  State<CanvasTextBox> createState() => _CanvasTextBoxState();
}

class _CanvasTextBoxState extends State<CanvasTextBox> {
  final scrollController = ScrollController();

  var _active = false;

  /// Whether the box can be dragged (select mode only).
  bool get active => _active;
  set active(bool value) {
    if (_active == value) return;
    if (value) {
      // Deactivate any picture or other text box.
      CanvasImage.activeListener.notifyListenersPlease();
    }
    _active = value;
    CanvasImage.setItemActive(textBox, value);
    if (mounted) setState(() {});
  }

  /// The box's rect when the current drag started.
  Rect? dragStartRect;

  EditorTextBox get textBox => widget.textBox;

  @override
  void initState() {
    super.initState();
    CanvasImage.activeListener.addListener(_deactivate);
    textBox.quill.focusNode.addListener(_onFocusChange);
  }

  @override
  void didUpdateWidget(covariant CanvasTextBox oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.selectMode || widget.readOnly) {
      _active = false;
      CanvasImage.setItemActive(textBox, false);
    }
  }

  void _deactivate() => active = false;
  void _onFocusChange() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    CanvasImage.setItemActive(textBox, false);
    CanvasImage.activeListener.removeListener(_deactivate);
    textBox.quill.focusNode.removeListener(_onFocusChange);
    scrollController.dispose();
    super.dispose();
  }

  /// Keeps at least 5% of the box on the page, as pictures do.
  Rect _clampToPage(Rect rect) {
    final fivePercent = min(
      widget.pageSize.width * 0.05,
      widget.pageSize.height * 0.05,
    );
    return Rect.fromLTWH(
      rect.left
          .clamp(fivePercent - rect.width, widget.pageSize.width - fivePercent)
          .toDouble(),
      rect.top
          .clamp(
            fivePercent - rect.height,
            widget.pageSize.height - fivePercent,
          )
          .toDouble(),
      rect.width,
      rect.height,
    );
  }

  void _onDragStart() => dragStartRect = textBox.rect;

  void _onDragEnd() {
    final start = dragStartRect;
    dragStartRect = null;
    if (start == null || start == textBox.rect) return;
    widget.onMove?.call(
      textBox,
      Rect.fromLTRB(
        textBox.rect.left - start.left,
        textBox.rect.top - start.top,
        textBox.rect.right - start.right,
        textBox.rect.bottom - start.bottom,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = ColorScheme.of(context);
    final canMove = widget.selectMode && !widget.readOnly;
    final isActive = canMove && active;
    final hasFocus = textBox.quill.focusNode.hasFocus;

    final Color borderColor;
    if (isActive) {
      borderColor = colorScheme.onSurface;
    } else if (hasFocus && widget.textEditing) {
      borderColor = colorScheme.primary.withValues(alpha: 0.6);
    } else if (canMove || (widget.textEditing && !widget.readOnly)) {
      // A faint outline so empty-looking boxes can be found.
      borderColor = colorScheme.outline.withValues(alpha: 0.35);
    } else {
      borderColor = Colors.transparent;
    }

    final editor = QuillEditor(
      controller: textBox.quill.controller,
      focusNode: textBox.quill.focusNode,
      scrollController: scrollController,
      config: QuillEditorConfig(
        customStyles: SaberQuillStyles.get(
          invert: widget.invert,
          secondary: colorScheme.secondary,
          lineHeight: widget.lineHeight,
        ),
        scrollable: false,
        autoFocus: false,
        expands: false,
        placeholder: widget.textEditing && hasFocus
            ? t.editor.quill.typeSomething
            : null,
        showCursor: true,
        keyboardAppearance: widget.invert ? .dark : .light,
        padding: const EdgeInsets.all(4),
        showCodeBlockLineNumbers: false,
      ),
    );

    return Positioned(
      left: textBox.rect.left,
      top: textBox.rect.top,
      width: textBox.rect.width,
      child: _SizeReporter(
        onHeight: (height) {
          // Track the laid-out height for selection and page breaks.
          // No setState: nothing on screen depends on it.
          final rect = textBox.rect;
          if (rect.height != height) {
            textBox.rect = Rect.fromLTWH(
              rect.left,
              rect.top,
              rect.width,
              height,
            );
          }
        },
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: EditorTextBox.minHeight,
              ),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(color: borderColor, width: 2),
                ),
                child: IgnorePointer(
                  ignoring: !widget.textEditing || widget.readOnly,
                  child: editor,
                ),
              ),
            ),
            if (widget.selected)
              Positioned.fill(
                child: IgnorePointer(
                  child: ColoredBox(
                    color: colorScheme.primary.withValues(alpha: 0.3),
                  ),
                ),
              ),
            if (canMove)
              Positioned.fill(
                child: MouseRegion(
                  cursor: isActive
                      ? SystemMouseCursors.grab
                      : MouseCursor.defer,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => active = !active,
                    onDoubleTap: widget.onEdit == null
                        ? null
                        : () => widget.onEdit!(textBox),
                    onPanStart: isActive ? (_) => _onDragStart() : null,
                    onPanUpdate: isActive
                        ? (details) {
                            setState(() {
                              textBox.rect = _clampToPage(
                                textBox.rect.shift(details.delta),
                              );
                            });
                            widget.onDrag?.call(
                              textBox,
                              details.globalPosition,
                            );
                          }
                        : null,
                    onPanEnd: isActive ? (_) => _onDragEnd() : null,
                  ),
                ),
              ),
            if (isActive)
              Positioned(
                right: -20,
                top: 0,
                bottom: 0,
                child: Center(
                  child: DeferPointer(
                    paintOnTop: true,
                    child: MouseRegion(
                      cursor: SystemMouseCursors.resizeLeftRight,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onPanStart: (_) => _onDragStart(),
                        onPanUpdate: (details) => setState(() {
                          final rect = textBox.rect;
                          final maxWidth = widget.pageSize.width - rect.left;
                          final width = (rect.width + details.delta.dx)
                              .clamp(
                                EditorTextBox.minWidth,
                                max(EditorTextBox.minWidth, maxWidth),
                              )
                              .toDouble();
                          textBox.rect = Rect.fromLTWH(
                            rect.left,
                            rect.top,
                            width,
                            rect.height,
                          );
                        }),
                        onPanEnd: (_) => _onDragEnd(),
                        child: Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: colorScheme.onSurface,
                            shape: .circle,
                            border: Border.all(
                              color: colorScheme.surface,
                              width: 2,
                            ),
                          ),
                          child: Icon(
                            Icons.swap_horiz,
                            size: 20,
                            color: colorScheme.surface,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Reports its child's height after each layout.
class _SizeReporter extends SingleChildRenderObjectWidget {
  const new({required this.onHeight, required super.child});

  final ValueChanged<double> onHeight;

  @override
  _RenderSizeReporter createRenderObject(BuildContext context) =>
      _RenderSizeReporter(onHeight);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderSizeReporter renderObject,
  ) {
    renderObject.onHeight = onHeight;
  }
}

class _RenderSizeReporter extends RenderProxyBox {
  new(this.onHeight);

  ValueChanged<double> onHeight;

  @override
  void performLayout() {
    super.performLayout();
    onHeight(size.height);
  }
}
