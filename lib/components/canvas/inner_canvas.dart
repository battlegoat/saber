import 'package:defer_pointer/defer_pointer.dart';
import 'package:material_ui/material_ui.dart';
import 'package:one_dollar_unistroke_recognizer/one_dollar_unistroke_recognizer.dart';
import 'package:saber/components/canvas/_canvas_background_painter.dart';
import 'package:saber/components/canvas/_canvas_painter.dart';
import 'package:saber/components/canvas/_stroke.dart';
import 'package:saber/components/canvas/canvas_image.dart';
import 'package:saber/components/canvas/canvas_text_box.dart';
import 'package:saber/components/canvas/image/editor_image.dart';
import 'package:saber/components/canvas/search_highlight.dart';
import 'package:saber/data/editor/editor_core_info.dart';
import 'package:saber/data/editor/text_box.dart';
import 'package:saber/data/extensions/color_extensions.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/data/tools/select.dart';
import 'package:sbn/canvas_background_pattern.dart';

class InnerCanvas extends StatefulWidget {
  const new({
    super.key,
    required this.pageIndex,
    this.redrawPageListenable,
    required this.width,
    required this.height,
    this.showPageIndicator = true,
    this.textEditing = false,
    required this.coreInfo,
    required this.currentStroke,
    required this.currentStrokeDetectedShape,
    required this.currentSelection,
    this.setAsBackground,
    this.onRenderObjectChange,
    required this.currentToolIsSelect,
    required this.currentScale,
    this.onTapPageForText,
    this.onMoveTextBox,
    this.onDragImage,
    this.onDragTextBox,
    this.onRotateImage,
    this.onEditTextBox,
    this.onPenTapTextBox,
    this.onPointerDownOnPage,
  });

  final int pageIndex;
  final Listenable? redrawPageListenable;
  final double width;
  final double height;
  final bool showPageIndicator;
  final bool textEditing;
  final EditorCoreInfo coreInfo;
  final Stroke? currentStroke;
  final RecognizedUnistroke? currentStrokeDetectedShape;
  final SelectResult? currentSelection;
  final void Function(EditorImage image)? setAsBackground;
  final ValueChanged<RenderObject>? onRenderObjectChange;

  final bool currentToolIsSelect;

  final double currentScale;

  /// Called when the page is tapped outside any text box in text mode,
  /// with the tap position in page coordinates.
  final void Function(int pageIndex, Offset position)? onTapPageForText;

  /// Called when a text box is dragged or resized in select mode.
  final void Function(EditorTextBox textBox, Rect offset)? onMoveTextBox;

  /// Called on every step of a picture or text box drag in select mode.
  final void Function(EditorImage image, Offset globalPosition)? onDragImage;
  final void Function(EditorTextBox textBox, Offset globalPosition)?
  onDragTextBox;

  /// Turns a picture a quarter turn clockwise.
  final void Function(EditorImage image)? onRotateImage;

  /// Switches to text mode to edit a text box (double tap in select mode).
  final void Function(EditorTextBox textBox)? onEditTextBox;
  final void Function(EditorTextBox textBox)? onPenTapTextBox;

  /// Called whenever a pointer touches the page, with where it touched,
  /// so pasted pictures can go there.
  final void Function(int pageIndex, Offset position)? onPointerDownOnPage;

  static const defaultBackgroundColor = Color(0xFFFCFCFC);

  @override
  State<InnerCanvas> createState() => _InnerCanvasState();
}

class _InnerCanvasState extends State<InnerCanvas> {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final brightness = theme.brightness;
    final invert = stows.editorAutoInvert.value && brightness == .dark;
    final invertColorScheme =
        !stows.editorAutoInvert.value && brightness == .dark;

    final Color backgroundColor =
        widget.coreInfo.backgroundColor ?? InnerCanvas.defaultBackgroundColor;

    final primaryColor = colorScheme.primary.withInversion(invertColorScheme);
    final secondaryColor = colorScheme.secondary.withInversion(
      invertColorScheme,
    );

    if (widget.coreInfo.pages.isEmpty) {
      return SizedBox(width: widget.width, height: widget.height);
    }

    final page = widget.coreInfo.pages[widget.pageIndex];

    return RepaintBoundary(
      child: CustomPaint(
        painter: CanvasBackgroundPainter(
          invert: invert,
          backgroundColor: () {
            if (page.backgroundImage != null) {
              return Colors.white;
            } else {
              return backgroundColor;
            }
          }(),
          backgroundPattern: () {
            if (page.backgroundImage != null) {
              return CanvasBackgroundPattern.none;
            } else {
              return widget.coreInfo.backgroundPattern;
            }
          }(),
          lineHeight: widget.coreInfo.lineHeight,
          lineThickness: widget.coreInfo.lineThickness,
          primaryColor: primaryColor,
          secondaryColor: secondaryColor,
        ),
        foregroundPainter: CanvasPainter(
          repaint: widget.redrawPageListenable,
          invert: invert,
          strokes: page.strokes,
          laserStrokes: page.laserStrokes,
          currentStroke: widget.currentStroke,
          currentSelection: widget.currentSelection,
          primaryColor: primaryColor,
          page: page,
          showPageIndicator: widget.showPageIndicator,
          pageIndex: widget.pageIndex,
          totalPages: widget.coreInfo.pages.length,
          currentScale: widget.currentScale,
          defaultTextStyle: theme.textTheme.bodyMedium!,
        ),
        isComplex: true,
        willChange: true,
        child: SizedBox(
          width: widget.width,
          height: widget.height,
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: widget.onPointerDownOnPage == null
                ? null
                : (event) => widget.onPointerDownOnPage!(
                    widget.pageIndex,
                    event.localPosition,
                  ),
            child: DeferredPointerHandler(
              child: Stack(
                children: [
                  if (page.backgroundImage != null)
                    CanvasImage(
                      filePath: widget.coreInfo.filePath,
                      image: page.backgroundImage!,
                      pageSize: Size(widget.width, widget.height),
                      setAsBackground: null,
                      isBackground: true,
                      readOnly: true,
                    ),
                  if (widget.textEditing && !widget.coreInfo.readOnly)
                    Positioned.fill(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapUp: (details) => widget.onTapPageForText?.call(
                          widget.pageIndex,
                          details.localPosition,
                        ),
                      ),
                    ),
                  for (int i = 0; i < page.images.length; i++)
                    CanvasImage(
                      filePath: widget.coreInfo.filePath,
                      image: page.images[i],
                      pageSize: Size(widget.width, widget.height),
                      setAsBackground: widget.setAsBackground,
                      readOnly:
                          widget.coreInfo.readOnly ||
                          !widget.currentToolIsSelect,
                      selected:
                          widget.currentSelection?.images.contains(
                            page.images[i],
                          ) ??
                          false,
                      onDrag: widget.onDragImage,
                      onRotate: widget.onRotateImage,
                    ),
                  for (final textBox in page.textBoxes)
                    CanvasTextBox(
                      textBox: textBox,
                      pageSize: Size(widget.width, widget.height),
                      lineHeight: widget.coreInfo.lineHeight,
                      invert: invert,
                      readOnly: widget.coreInfo.readOnly,
                      textEditing: widget.textEditing,
                      selectMode: widget.currentToolIsSelect,
                      selected:
                          widget.currentSelection?.textBoxes.contains(
                            textBox,
                          ) ??
                          false,
                      onMove: widget.onMoveTextBox,
                      onDrag: widget.onDragTextBox,
                      onEdit: widget.onEditTextBox,
                      onPenTap: widget.onPenTapTextBox,
                    ),
                  PageSearchHighlight(pageIndex: widget.pageIndex),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
