import 'dart:io';
import 'dart:math' as math;

import 'package:collapsible/collapsible.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:keybinder/keybinder.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/canvas/canvas_image.dart';
import 'package:saber/components/theming/adaptive_icon.dart';
import 'package:saber/components/theming/dynamic_material_app.dart';
import 'package:saber/components/theming/uni_icon.dart';
import 'package:saber/components/toolbar/color_bar.dart';
import 'package:saber/components/toolbar/export_bar.dart';
import 'package:saber/components/toolbar/pen_modal.dart';
import 'package:saber/components/toolbar/selection_bar.dart';
import 'package:saber/components/toolbar/size_picker.dart';
import 'package:saber/components/toolbar/text_font_panel.dart';
import 'package:saber/components/toolbar/toolbar_button.dart';
import 'package:saber/data/editor/page.dart';
import 'package:saber/data/extensions/color_extensions.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/data/tools/_tool.dart';
import 'package:saber/data/tools/eraser.dart';
import 'package:saber/data/tools/highlighter.dart';
import 'package:saber/data/tools/laser_pointer.dart';
import 'package:saber/data/tools/pen.dart';
import 'package:saber/data/tools/pencil.dart';
import 'package:saber/data/tools/select.dart';
import 'package:saber/i18n/strings.g.dart';

class Toolbar extends StatefulWidget {
  const new({
    super.key,
    required this.readOnly,
    required this.setTool,
    required this.currentTool,
    required this.setColor,
    required this.quillFocus,
    required this.textEditing,
    required this.toggleTextEditing,
    required this.undo,
    required this.isUndoPossible,
    required this.redo,
    required this.isRedoPossible,
    required this.toggleFingerDrawing,
    required this.pickPhoto,
    required this.paste,
    required this.cut,
    required this.deleteSelected,
    required this.escape,
    required this.duplicateSelection,
    required this.deleteSelection,
    required this.convertSelectionToText,
    required this.exportAsSba,
    required this.exportAsPdf,
    required this.exportAsPng,
  });

  final bool readOnly;

  final ValueChanged<Tool> setTool;
  final Tool currentTool;
  final ValueChanged<Color> setColor;

  final ValueNotifier<QuillStruct?> quillFocus;
  final bool textEditing;
  final VoidCallback toggleTextEditing;

  final VoidCallback undo;
  final bool isUndoPossible;
  final VoidCallback redo;
  final bool isRedoPossible;

  final VoidCallback toggleFingerDrawing;

  final VoidCallback pickPhoto;

  final VoidCallback paste;

  /// Ctrl+X: cuts the selected picture, text box or lasso selection.
  /// The paste button offers it instead while a picture or text box is
  /// selected.
  final VoidCallback cut;

  /// Delete or Backspace: deletes the selected picture, text box
  /// or lasso selection.
  final VoidCallback deleteSelected;

  /// Esc (desktop only): switches to the select tool.
  /// Returns whether it did.
  final bool Function() escape;

  final VoidCallback duplicateSelection;
  final VoidCallback deleteSelection;
  final VoidCallback? convertSelectionToText;

  final Future Function(BuildContext)? exportAsSba;
  final Future Function(BuildContext)? exportAsPdf;
  final Future Function(BuildContext)? exportAsPng;

  @override
  State<Toolbar> createState() => _ToolbarState();

  /// How a [Wrap] lays out [items] (each so many buttons long) with room
  /// for [perLine] buttons a line: how many lines, and how many buttons
  /// are on the last.
  @visibleForTesting
  static (int lines, int lastLine) wrapLines(List<int> items, int perLine) {
    var lines = 1, line = 0;
    for (final item in items) {
      if (line > 0 && line + item > perLine) {
        lines++;
        line = 0;
      }
      line += item;
    }
    return (lines, line);
  }

  /// Whether the combined drawing tools list is open over the canvas.
  /// The Boox fast ink layer stays off meanwhile, so the pen can tap it.
  static final drawingToolsOpen = ValueNotifier(false);

  static const _buttonPaddingHorizontal = EdgeInsets.symmetric(horizontal: 6);
  static const _buttonPaddingVertical = EdgeInsets.symmetric(vertical: 6);
}

class _ToolbarState extends State<Toolbar> {
  ValueNotifier<bool> showExportOptions = ValueNotifier(false);
  ValueNotifier<bool> showColorOptions = ValueNotifier(false);
  ValueNotifier<bool> showFontOptions = ValueNotifier(false);
  ValueNotifier<ToolOptions> toolOptionsType = ValueNotifier(ToolOptions.hide);

  /// Measures one toolbar button, to tell how the toolbar will wrap.
  final _measuredButtonKey = GlobalKey();
  double? _buttonExtent;

  /// Which drawing tool the combined button shows when another tool
  /// (like select) is in use: the last one used.
  var _lastDrawingTool = 0;

  final _drawingToolsList = OverlayPortalController();
  final _toolbarLink = LayerLink();
  final _toolbarKey = GlobalKey();
  final _combinedButtonKey = GlobalKey();

  @override
  void initState() {
    _assignKeybindings();

    DynamicMaterialApp.addFullscreenListener(_setState);

    super.initState();
  }

  void _setState() => setState(() {});

  Keybinding? _ctrlF;
  Keybinding? _ctrlE;
  Keybinding? _ctrlC;
  Keybinding? _ctrlShiftS;
  Keybinding? _f11;
  Keybinding? _ctrlV;
  Keybinding? _ctrlX;
  Keybinding? _delete;
  Keybinding? _backspace;
  Keybinding? _escape;
  void _assignKeybindings() {
    _ctrlF = Keybinding([
      KeyCode.ctrl,
      KeyCode.from(LogicalKeyboardKey.keyF),
    ], inclusive: true);
    _ctrlE = Keybinding([
      KeyCode.ctrl,
      KeyCode.from(LogicalKeyboardKey.keyE),
    ], inclusive: true);
    _ctrlC = Keybinding([
      KeyCode.ctrl,
      KeyCode.from(LogicalKeyboardKey.keyC),
    ], inclusive: true);
    _ctrlShiftS = Keybinding([
      KeyCode.ctrl,
      KeyCode.shift,
      KeyCode.from(LogicalKeyboardKey.keyS),
    ], inclusive: true);
    _f11 = Keybinding([KeyCode.from(LogicalKeyboardKey.f11)], inclusive: true);
    _ctrlV = Keybinding([
      KeyCode.ctrl,
      KeyCode.from(LogicalKeyboardKey.keyV),
    ], inclusive: true);

    Keybinder.bind(_ctrlF!, widget.toggleFingerDrawing);
    Keybinder.bind(_ctrlE!, toggleEraser);
    Keybinder.bind(_ctrlC!, toggleColorOptions);
    Keybinder.bind(_ctrlShiftS!, toggleExportBar);
    Keybinder.bind(_f11!, toggleFullscreen);
    _ctrlX = Keybinding([
      KeyCode.ctrl,
      KeyCode.from(LogicalKeyboardKey.keyX),
    ], inclusive: true);
    _delete = Keybinding([KeyCode.from(LogicalKeyboardKey.delete)]);
    _backspace = Keybinding([KeyCode.from(LogicalKeyboardKey.backspace)]);

    Keybinder.bind(_ctrlV!, widget.paste);
    Keybinder.bind(_ctrlX!, widget.cut);
    Keybinder.bind(_delete!, widget.deleteSelected);
    Keybinder.bind(_backspace!, widget.deleteSelected);

    if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
      _escape = Keybinding([KeyCode.from(LogicalKeyboardKey.escape)]);
      Keybinder.bind(_escape!, _onEscape);
    }
  }

  void _onEscape() {
    if (widget.escape()) toolOptionsType.value = .hide;
  }

  void _removeKeybindings() {
    if (_ctrlF != null) Keybinder.remove(_ctrlF!);
    if (_ctrlE != null) Keybinder.remove(_ctrlE!);
    if (_ctrlC != null) Keybinder.remove(_ctrlC!);
    if (_ctrlShiftS != null) Keybinder.remove(_ctrlShiftS!);
    if (_f11 != null) Keybinder.remove(_f11!);
    if (_ctrlV != null) Keybinder.remove(_ctrlV!);
    if (_ctrlX != null) Keybinder.remove(_ctrlX!);
    if (_delete != null) Keybinder.remove(_delete!);
    if (_backspace != null) Keybinder.remove(_backspace!);
    if (_escape != null) Keybinder.remove(_escape!);
  }

  void toggleEraser() {
    toolOptionsType.value = .hide;
    widget.setTool(Eraser()); // this toggles eraser
  }

  void toggleColorOptions() {
    showColorOptions.value = !showColorOptions.value;
  }

  void toggleExportBar() {
    showExportOptions.value = !showExportOptions.value;
  }

  void toggleFullscreen() async {
    DynamicMaterialApp.setFullscreen(
      !DynamicMaterialApp.isFullscreen,
      updateSystem: true,
    );
  }

  /// Whether to put the pen, pencil, highlighter, laser pointer and eraser
  /// behind one button: when the toolbar wraps onto another line that
  /// would hold 4 buttons or fewer, which is what combining them saves.
  bool _shouldCombineDrawingTools({
    required double available,
    required bool vertical,
  }) {
    final box = _measuredButtonKey.currentContext?.findRenderObject();
    if (box is RenderBox && box.hasSize) {
      final extent = vertical ? box.size.height : box.size.width;
      if (extent > 0 && extent != _buttonExtent) {
        // Measured after this layout: lay out again with the new size.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() => _buttonExtent = extent);
        });
      }
    } else if (_buttonExtent == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    }
    final extent = _buttonExtent;
    if (extent == null || !available.isFinite) return false;

    final perLine = (available / extent + 1e-6).floor();
    final (lines, lastLine) = Toolbar.wrapLines([
      for (var i = 0; i < 7; i++) 1, // drawing tools, colors, select
      1, 1, 1, // photo, paste, text
      if (!stows.hideFingerDrawingToggle.value) 1,
      1, // fullscreen
      2, // undo and redo, kept together
      1, // export
    ], perLine);
    return lines >= 2 && lastLine <= 4;
  }

  void _openDrawingTools(_DrawingTool current) {
    _drawingToolsList.show();
    Toolbar.drawingToolsOpen.value = true;
    toolOptionsType.value = current.options ?? .hide;
  }

  void _closeDrawingTools() {
    if (!_drawingToolsList.isShowing) return;
    _drawingToolsList.hide();
    Toolbar.drawingToolsOpen.value = false;
    toolOptionsType.value = .hide;
  }

  /// Picks a tool from the open list, which then closes.
  void _chooseDrawingTool(_DrawingTool tool) {
    if (!tool.selected) tool.select();
    _closeDrawingTools();
  }

  /// The combined button: picks the last drawing tool on the first tap,
  /// and opens or closes the list of them on the next.
  void _onCombinedButtonPressed(
    List<_DrawingTool> tools,
    _DrawingTool shownTool,
  ) {
    final current = tools.where((tool) => tool.selected).firstOrNull;
    if (current == null) {
      toolOptionsType.value = .hide;
      shownTool.select();
    } else if (_drawingToolsList.isShowing) {
      _closeDrawingTools();
    } else {
      _openDrawingTools(current);
    }
  }

  Widget _buildDrawingToolsList(
    BuildContext context,
    List<_DrawingTool> tools,
  ) {
    final alignment = stows.editorToolbarAlignment.value;
    final vertical = alignment == .left || alignment == .right;
    final toolbar = _toolbarKey.currentContext?.findRenderObject();
    final button = _combinedButtonKey.currentContext?.findRenderObject();
    if (toolbar is! RenderBox || button is! RenderBox) {
      return const SizedBox.shrink();
    }
    final buttonCenter = toolbar.globalToLocal(
      button.localToGlobal(button.size.center(Offset.zero)),
    );

    // A vertical list for a horizontal toolbar, sliding out of the
    // toolbar's edge that faces the canvas, lined up with the button.
    const listWidth = 200.0, tileWidth = 48.0, listHeight = 48.0;
    final listLength = tools.length * tileWidth;
    double clampOffset(double offset, double available, double length) =>
        offset.clamp(4, math.max(4, available - length - 4)).toDouble();
    final (targetAnchor, followerAnchor, offset, slide) = switch (alignment) {
      .up => (
        Alignment.bottomLeft,
        Alignment.topLeft,
        Offset(
          clampOffset(
            buttonCenter.dx - listWidth / 2,
            toolbar.size.width,
            listWidth,
          ),
          4,
        ),
        const Offset(0, -16),
      ),
      .left => (
        Alignment.topRight,
        Alignment.topLeft,
        Offset(
          4,
          clampOffset(
            buttonCenter.dy - listHeight / 2,
            toolbar.size.height,
            listHeight,
          ),
        ),
        const Offset(-16, 0),
      ),
      .right => (
        Alignment.topLeft,
        Alignment.topRight,
        Offset(
          -4,
          clampOffset(
            buttonCenter.dy - listHeight / 2,
            toolbar.size.height,
            listHeight,
          ),
        ),
        const Offset(16, 0),
      ),
      _ => (
        Alignment.topLeft,
        Alignment.bottomLeft,
        Offset(
          clampOffset(
            buttonCenter.dx - listWidth / 2,
            toolbar.size.width,
            listWidth,
          ),
          -4,
        ),
        const Offset(0, 16),
      ),
    };

    final colorScheme = ColorScheme.of(context);
    final list = Material(
      elevation: 4,
      color: colorScheme.surfaceContainer,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: vertical
          ? SizedBox(
              width: listLength,
              child: Row(
                crossAxisAlignment: .start,
                children: [
                  for (final tool in tools)
                    _DrawingToolTile(
                      tool: tool,
                      vertical: false,
                      onTap: () => _chooseDrawingTool(tool),
                    ),
                ],
              ),
            )
          : SizedBox(
              width: listWidth,
              child: Column(
                mainAxisSize: .min,
                children: [
                  for (final tool in tools)
                    _DrawingToolTile(
                      tool: tool,
                      vertical: true,
                      onTap: () => _chooseDrawingTool(tool),
                    ),
                ],
              ),
            ),
    );

    return Align(
      alignment: Alignment.topLeft,
      child: CompositedTransformFollower(
        link: _toolbarLink,
        showWhenUnlinked: false,
        targetAnchor: targetAnchor,
        followerAnchor: followerAnchor,
        offset: offset,
        child: TapRegion(
          groupId: _toolbarKey,
          onTapOutside: (_) => _closeDrawingTools(),
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: const Duration(milliseconds: 150),
            curve: Curves.easeOut,
            builder: (context, value, child) => Opacity(
              opacity: value,
              child: Transform.translate(
                offset: slide * (1 - value),
                child: child,
              ),
            ),
            child: list,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = ColorScheme.of(context);

    final brightness = Theme.brightnessOf(context);
    final invert = stows.editorAutoInvert.value && brightness == .dark;

    final isToolbarVertical =
        stows.editorToolbarAlignment.value == .left ||
        stows.editorToolbarAlignment.value == .right;

    final buttonPadding = isToolbarVertical
        ? Toolbar._buttonPaddingVertical
        : Toolbar._buttonPaddingHorizontal;

    final currentColor = switch (widget.currentTool) {
      final Pen pen => pen.color,
      final Select select => select.getDominantStrokeColor(),
      _ => null,
    };

    if (widget.currentTool == Select.currentSelect) {
      // Enable selection bar only when selection is done
      toolOptionsType.value = Select.currentSelect.doneSelecting
          ? .select
          : .hide;
    }

    final drawingTools = <_DrawingTool>[
      _DrawingTool(
        label: Pen.currentPen.name,
        selected: widget.currentTool == Pen.currentPen,
        enabled: !widget.readOnly,
        onPressed: () {
          if (widget.currentTool == Pen.currentPen) {
            if (toolOptionsType.value == .pen) {
              toolOptionsType.value = .hide;
            } else {
              toolOptionsType.value = .pen;
            }
          } else {
            toolOptionsType.value = .hide;
            widget.setTool(Pen.currentPen);
          }
        },
        select: () => widget.setTool(Pen.currentPen),
        options: .pen,
        icon: UniIcon(Pen.currentPen.icon, size: 16),
      ),
      _DrawingTool(
        label: t.editor.pens.pencil,
        selected: widget.currentTool == Pencil.currentPencil,
        enabled: !widget.readOnly,
        onPressed: () {
          if (widget.currentTool == Pencil.currentPencil) {
            if (toolOptionsType.value == .pencil) {
              toolOptionsType.value = .hide;
            } else {
              toolOptionsType.value = .pencil;
            }
          } else {
            toolOptionsType.value = .hide;
            widget.setTool(Pencil.currentPencil);
          }
        },
        select: () => widget.setTool(Pencil.currentPencil),
        options: .pencil,
        icon: const FaIcon(Pencil.pencilIcon, size: 16),
      ),
      _DrawingTool(
        label: t.editor.pens.highlighter,
        selected: widget.currentTool == Highlighter.currentHighlighter,
        enabled: !widget.readOnly,
        onPressed: () {
          if (widget.currentTool == Highlighter.currentHighlighter) {
            if (toolOptionsType.value == .highlighter) {
              toolOptionsType.value = .hide;
            } else {
              toolOptionsType.value = .highlighter;
            }
          } else {
            toolOptionsType.value = .hide;
            widget.setTool(Highlighter.currentHighlighter);
          }
        },
        select: () => widget.setTool(Highlighter.currentHighlighter),
        options: .highlighter,
        icon: const FaIcon(Highlighter.highlighterIcon, size: 16),
      ),
      _DrawingTool(
        label: t.editor.pens.laserPointer,
        selected: widget.currentTool == LaserPointer.currentLaserPointer,
        enabled: true, // even in read-only mode
        onPressed: () {
          toolOptionsType.value = .hide;
          widget.setTool(LaserPointer.currentLaserPointer);
        },
        select: () => widget.setTool(LaserPointer.currentLaserPointer),
        icon: const Icon(Symbols.stylus_laser_pointer),
      ),
      _DrawingTool(
        label: t.editor.toolbar.eraser,
        tooltip: t.editor.toolbar.toggleEraser,
        selected: widget.currentTool is Eraser,
        enabled: !widget.readOnly,
        onPressed: toggleEraser,
        select: () {
          if (widget.currentTool is! Eraser) toggleEraser();
        },
        icon: const FaIcon(FontAwesomeIcons.eraser, size: 16),
      ),
    ];
    final selectedDrawingTool = drawingTools.indexWhere(
      (tool) => tool.selected,
    );
    if (selectedDrawingTool != -1) _lastDrawingTool = selectedDrawingTool;
    if (selectedDrawingTool == -1 && _drawingToolsList.isShowing) {
      // Another tool was picked some other way (like a shortcut).
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _closeDrawingTools();
      });
    }

    ToolbarIconButton drawingToolButton(_DrawingTool tool) => ToolbarIconButton(
      tooltip: tool.tooltip ?? tool.label,
      selected: tool.selected,
      enabled: tool.enabled,
      onPressed: tool.onPressed,
      padding: buttonPadding,
      child: tool.icon,
    );

    final bars = <Widget>[
      ValueListenableBuilder(
        valueListenable: showExportOptions,
        builder: (context, showExportOptions, child) {
          return Collapsible(
            axis: isToolbarVertical ? .horizontal : .vertical,
            maintainState: true,
            collapsed: !showExportOptions,
            child: child!,
          );
        },
        child: ExportBar(
          axis: isToolbarVertical ? .vertical : .horizontal,
          toggleExportBar: toggleExportBar,
          exportAsSba: widget.exportAsSba,
          exportAsPdf: widget.exportAsPdf,
          exportAsPng: widget.exportAsPng,
        ),
      ),
      ValueListenableBuilder(
        valueListenable: toolOptionsType,
        builder: (context, toolOptionsType, _) {
          return Collapsible(
            axis: isToolbarVertical ? .horizontal : .vertical,
            maintainState: true,
            collapsed: toolOptionsType == .hide,
            child: switch (toolOptionsType) {
              .hide => const SizedBox.square(dimension: SizePicker.smallLength),
              .pen => PenModal(
                getTool: () => Pen.currentPen,
                setTool: widget.setTool,
              ),
              .highlighter => PenModal(
                getTool: () => Highlighter.currentHighlighter,
                setTool: widget.setTool,
              ),
              .pencil => PenModal(
                getTool: () => Pencil.currentPencil,
                setTool: widget.setTool,
              ),
              .select => SelectionBar(
                duplicateSelection: widget.duplicateSelection,
                cutSelection: widget.cut,
                deleteSelection: widget.deleteSelection,
                convertSelectionToText: widget.convertSelectionToText,
              ),
            },
          );
        },
      ),
      ValueListenableBuilder(
        valueListenable: showColorOptions,
        builder: (context, showColorOptions, child) {
          return Collapsible(
            axis: isToolbarVertical ? .horizontal : .vertical,
            maintainState: true,
            collapsed: !showColorOptions,
            child: child!,
          );
        },
        child: ColorBar(
          axis: isToolbarVertical ? .vertical : .horizontal,
          setColor: widget.setColor,
          currentColor: currentColor,
          invert: invert,
        ),
      ),
      ValueListenableBuilder(
        valueListenable: widget.quillFocus,
        builder: (context, quill, _) {
          final baseButtonStyle =
              IconButtonTheme.of(context).style ?? const ButtonStyle();

          final iconTheme = QuillIconTheme(
            iconButtonUnselectedData: IconButtonData(
              style: baseButtonStyle.copyWith(
                backgroundColor: WidgetStateProperty.all(Colors.transparent),
                foregroundColor: WidgetStateProperty.all(colorScheme.primary),
              ),
            ),
            iconButtonSelectedData: IconButtonData(
              style: baseButtonStyle.copyWith(
                backgroundColor: WidgetStateProperty.all(colorScheme.primary),
                foregroundColor: WidgetStateProperty.all(colorScheme.onPrimary),
              ),
            ),
          );
          return Collapsible(
            axis: isToolbarVertical ? .horizontal : .vertical,
            maintainState: false,
            collapsed: !widget.textEditing || quill == null,
            child: quill != null
                // Clicks here mustn't take focus from the text box,
                // so formatting applies to its selection.
                ? TextFieldTapRegion(
                    child: Flex(
                      direction: isToolbarVertical ? .horizontal : .vertical,
                      mainAxisSize: .min,
                      children: [
                        ValueListenableBuilder(
                          valueListenable: showFontOptions,
                          builder: (context, showFontOptions, _) => Collapsible(
                            axis: isToolbarVertical ? .horizontal : .vertical,
                            maintainState: false,
                            collapsed: !showFontOptions,
                            child: TextFontPanel(
                              controller: quill.controller,
                              vertical: isToolbarVertical,
                            ),
                          ),
                        ),
                        QuillSimpleToolbar(
                          controller: quill.controller,
                          config: QuillSimpleToolbarConfig(
                            axis: isToolbarVertical ? .vertical : .horizontal,
                            buttonOptions: QuillSimpleToolbarButtonOptions(
                              base: QuillToolbarBaseButtonOptions(
                                iconTheme: iconTheme,
                              ),
                            ),
                            // scrollable on Android and iOS
                            multiRowsDisplay:
                                !Platform.isAndroid && !Platform.isIOS,
                            showUndo: false,
                            showRedo: false,
                            showFontSize: false,
                            showFontFamily: false,
                            showClearFormat: false,
                            // Search is in the editor's top bar instead,
                            // and covers every text box.
                            showSearchButton: false,
                            customButtons: [
                              QuillToolbarCustomButtonOptions(
                                icon: const Icon(Icons.format_size),
                                tooltip: t.editor.fontPanel.open,
                                onPressed: () => showFontOptions.value =
                                    !showFontOptions.value,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  )
                : const SizedBox.shrink(),
          );
        },
      ),
      Center(
        child: Padding(
          padding: const .all(8),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final combine = _shouldCombineDrawingTools(
                available: isToolbarVertical
                    ? constraints.maxHeight
                    : constraints.maxWidth,
                vertical: isToolbarVertical,
              );
              var shownTool = drawingTools[_lastDrawingTool];
              if (!shownTool.enabled) {
                shownTool = drawingTools.firstWhere(
                  (tool) => tool.enabled,
                  orElse: () => shownTool,
                );
              }
              if (!combine && _drawingToolsList.isShowing) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) _closeDrawingTools();
                });
              }
              return Wrap(
                direction: isToolbarVertical ? .vertical : .horizontal,
                alignment: WrapAlignment.center,
                runSpacing: 8,
                children: [
                  if (combine)
                    OverlayPortal(
                      controller: _drawingToolsList,
                      overlayChildBuilder: (context) =>
                          _buildDrawingToolsList(context, drawingTools),
                      child: ToolbarIconButton(
                        key: _combinedButtonKey,
                        tooltip: t.editor.toolbar.drawingTools,
                        selected: shownTool.selected,
                        enabled: shownTool.enabled,
                        onPressed: () =>
                            _onCombinedButtonPressed(drawingTools, shownTool),
                        padding: buttonPadding,
                        child: shownTool.icon,
                      ),
                    )
                  else ...[
                    drawingToolButton(drawingTools[0]),
                    drawingToolButton(drawingTools[1]),
                    drawingToolButton(drawingTools[2]),
                  ],
                  ValueListenableBuilder(
                    valueListenable: showColorOptions,
                    builder: (context, showColorOptions, child) {
                      return ToolbarIconButton(
                        tooltip: t.editor.toolbar.toggleColors,
                        selected: showColorOptions,
                        enabled: !widget.readOnly,
                        onPressed: toggleColorOptions,
                        padding: buttonPadding,
                        child: child!,
                      );
                    },
                    child: currentColor == null
                        ? const Icon(Icons.palette)
                        : Container(
                            width: 18,
                            height: 18,
                            decoration: BoxDecoration(
                              color: currentColor
                                  .withInversion(invert)
                                  .withValues(alpha: 1),
                              shape: .circle,
                              border: Border.all(
                                color: colorScheme.primary,
                                width: 2,
                              ),
                            ),
                          ),
                  ),
                  ToolbarIconButton(
                    key: _measuredButtonKey,
                    tooltip: t.editor.toolbar.select,
                    selected: widget.currentTool is Select,
                    enabled: !widget.readOnly,
                    onPressed: () {
                      toolOptionsType.value = .hide;
                      widget.setTool(Select.currentSelect);
                    },
                    padding: buttonPadding,
                    child: Icon(
                      CupertinoIcons.lasso,
                      shadows: !widget.readOnly
                          ? [
                              BoxShadow(
                                color: colorScheme.primary,
                                blurRadius: 0.1,
                                spreadRadius: 10,
                                blurStyle: BlurStyle.solid,
                              ),
                            ]
                          : null,
                    ),
                  ),
                  if (!combine) ...[
                    drawingToolButton(drawingTools[3]),
                    drawingToolButton(drawingTools[4]),
                  ],
                  ToolbarIconButton(
                    tooltip: t.editor.toolbar.photo,
                    enabled: !widget.readOnly,
                    onPressed: widget.pickPhoto,
                    padding: buttonPadding,
                    child: const AdaptiveIcon(
                      icon: Icons.photo,
                      cupertinoIcon: CupertinoIcons.photo,
                    ),
                  ),
                  ValueListenableBuilder(
                    valueListenable: CanvasImage.activeItemNotifier,
                    builder: (context, activeItem, _) =>
                        activeItem != null && widget.currentTool is Select
                        ? ToolbarIconButton(
                            tooltip: t.editor.selectionBar.cut,
                            enabled: !widget.readOnly,
                            onPressed: widget.cut,
                            padding: buttonPadding,
                            child: const AdaptiveIcon(
                              icon: Icons.content_cut,
                              cupertinoIcon: CupertinoIcons.scissors,
                            ),
                          )
                        : ToolbarIconButton(
                            tooltip: t.editor.toolbar.pastePhoto,
                            enabled: !widget.readOnly,
                            onPressed: widget.paste,
                            padding: buttonPadding,
                            child: const AdaptiveIcon(
                              icon: Icons.content_paste,
                              cupertinoIcon: CupertinoIcons.doc_on_clipboard,
                            ),
                          ),
                  ),
                  ToolbarIconButton(
                    tooltip: t.editor.toolbar.text,
                    selected: widget.textEditing,
                    enabled: !widget.readOnly,
                    onPressed: widget.toggleTextEditing,
                    padding: buttonPadding,
                    child: const AdaptiveIcon(
                      icon: Icons.text_fields,
                      cupertinoIcon: CupertinoIcons.text_cursor,
                    ),
                  ),
                  if (!stows.hideFingerDrawingToggle.value)
                    ValueListenableBuilder(
                      valueListenable: stows.editorFingerDrawing,
                      builder: (context, value, child) {
                        return ToolbarIconButton(
                          tooltip: t.editor.toolbar.toggleFingerDrawing,
                          selected: value,
                          enabled: !widget.readOnly,
                          onPressed: widget.toggleFingerDrawing,
                          padding: buttonPadding,
                          child: const Icon(CupertinoIcons.hand_draw),
                        );
                      },
                    ),
                  ToolbarIconButton(
                    tooltip: t.editor.toolbar.fullscreen,
                    selected: DynamicMaterialApp.isFullscreen,
                    enabled: !widget.readOnly,
                    onPressed: toggleFullscreen,
                    padding: buttonPadding,
                    child: AdaptiveIcon(
                      icon: DynamicMaterialApp.isFullscreen
                          ? Icons.fullscreen_exit
                          : Icons.fullscreen,
                      cupertinoIcon: DynamicMaterialApp.isFullscreen
                          ? CupertinoIcons.fullscreen_exit
                          : CupertinoIcons.fullscreen,
                    ),
                  ),
                  Wrap(
                    direction: isToolbarVertical ? .vertical : .horizontal,
                    children: [
                      ToolbarIconButton(
                        tooltip: t.editor.toolbar.undo,
                        enabled: !widget.readOnly && widget.isUndoPossible,
                        onPressed: widget.undo,
                        padding: buttonPadding,
                        child: const AdaptiveIcon(
                          icon: Icons.undo,
                          cupertinoIcon: CupertinoIcons.arrow_uturn_left,
                        ),
                      ),
                      ToolbarIconButton(
                        tooltip: t.editor.toolbar.redo,
                        enabled: !widget.readOnly && widget.isRedoPossible,
                        onPressed: widget.redo,
                        padding: buttonPadding,
                        child: const AdaptiveIcon(
                          icon: Icons.redo,
                          cupertinoIcon: CupertinoIcons.arrow_uturn_right,
                        ),
                      ),
                    ],
                  ),
                  ValueListenableBuilder(
                    valueListenable: showExportOptions,
                    builder: (context, showExportOptions, child) {
                      return ToolbarIconButton(
                        tooltip: t.editor.toolbar.export,
                        selected: showExportOptions,
                        enabled: !widget.readOnly,
                        onPressed: toggleExportBar,
                        padding: buttonPadding,
                        child: child!,
                      );
                    },
                    child: const AdaptiveIcon(
                      icon: Icons.share,
                      cupertinoIcon: CupertinoIcons.share,
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    ];

    final toolbar = Flex(
      key: _toolbarKey,
      direction: isToolbarVertical ? .horizontal : .vertical,
      textDirection: switch (stows.editorToolbarAlignment.value) {
        .left => .rtl,
        .right => .ltr,
        _ => null,
      },
      verticalDirection: switch (stows.editorToolbarAlignment.value) {
        .down => .down,
        .up => .up,
        _ => .down,
      },
      children: bars,
    );
    return CompositedTransformTarget(
      link: _toolbarLink,
      // Taps on the toolbar (like the size options) keep the list open.
      child: TapRegion(groupId: _toolbarKey, child: toolbar),
    );
  }

  @override
  void dispose() {
    if (_drawingToolsList.isShowing) Toolbar.drawingToolsOpen.value = false;
    DynamicMaterialApp.removeFullscreenListener(_setState);
    DynamicMaterialApp.setFullscreen(false, updateSystem: true);

    _removeKeybindings();
    super.dispose();
  }
}

enum ToolOptions { hide, pen, highlighter, pencil, select }

/// One of the drawing tools that can share a single toolbar button.
class _DrawingTool {
  const new({
    required this.label,
    this.tooltip,
    required this.selected,
    required this.enabled,
    required this.onPressed,
    required this.select,
    this.options,
    required this.icon,
  });

  final String label;
  final String? tooltip;
  final bool selected;
  final bool enabled;

  /// What its own toolbar button does.
  final VoidCallback onPressed;

  /// Makes it the current tool.
  final VoidCallback select;

  /// Its size and other options, if it has any.
  final ToolOptions? options;
  final Widget icon;
}

/// A tool in the combined list: a row with its name in a vertical list,
/// or just its icon (its name in a tooltip) in a horizontal one.
class _DrawingToolTile extends StatelessWidget {
  const new({required this.tool, required this.vertical, required this.onTap});

  final _DrawingTool tool;
  final bool vertical;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = ColorScheme.of(context);
    final icon = IconTheme.merge(
      data: IconThemeData(
        size: 20,
        color: tool.selected ? colorScheme.onPrimary : colorScheme.primary,
      ),
      child: Container(
        width: 36,
        height: 36,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: tool.selected ? colorScheme.primary : Colors.transparent,
          shape: .circle,
        ),
        child: tool.icon,
      ),
    );
    final label = Text(
      tool.label,
      textAlign: .center,
      maxLines: 1,
      overflow: .ellipsis,
      style: TextTheme.of(context).labelLarge,
    );
    return Semantics(
      button: true,
      selected: tool.selected,
      child: InkWell(
        onTap: tool.enabled ? onTap : null,
        child: Opacity(
          opacity: tool.enabled ? 1 : 0.4,
          child: vertical
              ? Padding(
                  padding: const .symmetric(horizontal: 12, vertical: 6),
                  child: Row(
                    children: [
                      icon,
                      const SizedBox(width: 12),
                      Expanded(child: label),
                    ],
                  ),
                )
              : Tooltip(
                  message: tool.tooltip ?? tool.label,
                  child: SizedBox.square(
                    dimension: 48,
                    child: Center(child: icon),
                  ),
                ),
        ),
      ),
    );
  }
}
