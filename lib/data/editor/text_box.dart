import 'package:flutter_quill/flutter_quill.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/data/editor/page.dart';

/// A movable box of rich text on a page.
///
/// A page can hold any number of these. They replace the single
/// full-page text layer that upstream Saber has.
class EditorTextBox {
  new({required this.pageIndex, required this.rect, QuillStruct? quill})
    : quill =
          quill ??
          QuillStruct(
            controller: QuillController.basic(),
            focusNode: FocusNode(debugLabel: 'Text box focus node'),
          );

  /// The index of the page this box is on.
  int pageIndex;

  /// Where the box sits on its page, in page coordinates.
  ///
  /// The width is set by the user. The height follows the text and is
  /// updated each time the box is laid out; it's used for selection,
  /// dragging over page breaks and the page preview.
  Rect rect;

  final QuillStruct quill;

  /// Width of a box created by tapping on the page.
  static const double defaultWidth = 300;

  /// Narrowest a box can be resized to.
  static const double minWidth = 40;

  /// Height of a box before its text has been laid out.
  static const double minHeight = 40;

  /// Margin used when converting upstream's full-page text into a box.
  static const double legacyMargin = 20;

  bool get isEmpty => quill.controller.document.isEmpty();

  /// Moves the box by [offset].
  void shift(Offset offset) => rect = rect.shift(offset);

  /// A new box with a copy of this box's text.
  EditorTextBox copy() => EditorTextBox(
    pageIndex: pageIndex,
    rect: rect,
    quill: QuillStruct(
      controller: QuillController(
        document: Document.fromDelta(quill.controller.document.toDelta()),
        selection: const TextSelection.collapsed(offset: 0),
      ),
      focusNode: FocusNode(debugLabel: 'Text box focus node'),
    ),
  );

  /// A copy for screenshots and exports that never shares a controller
  /// with the editor.
  EditorTextBox cloneForScreenshot() => EditorTextBox(
    pageIndex: pageIndex,
    rect: rect,
    quill: quill.cloneForScreenshot(),
  );

  void dispose() => quill.dispose();

  factory fromJson(Map<String, dynamic> json, {required int pageIndex}) {
    final delta = json['q'] as List?;
    return EditorTextBox(
      pageIndex: pageIndex,
      rect: Rect.fromLTWH(
        (json['x'] as num?)?.toDouble() ?? 0,
        (json['y'] as num?)?.toDouble() ?? 0,
        (json['w'] as num?)?.toDouble() ?? defaultWidth,
        (json['h'] as num?)?.toDouble() ?? minHeight,
      ),
      quill: QuillStruct(
        controller: delta != null
            ? QuillController(
                document: Document.fromJson(delta),
                selection: const TextSelection.collapsed(offset: 0),
              )
            : QuillController.basic(),
        focusNode: FocusNode(debugLabel: 'Text box focus node'),
      ),
    );
  }

  /// Converts upstream Saber's full-page text (the page's `q` field) into
  /// one box spanning the page's width.
  factory fromLegacyPageText(
    List delta, {
    required int pageIndex,
    required Size pageSize,
  }) => EditorTextBox(
    pageIndex: pageIndex,
    rect: Rect.fromLTWH(
      legacyMargin,
      legacyMargin,
      pageSize.width - 2 * legacyMargin,
      minHeight,
    ),
    quill: QuillStruct(
      controller: QuillController(
        document: Document.fromJson(delta),
        selection: const TextSelection.collapsed(offset: 0),
      ),
      focusNode: FocusNode(debugLabel: 'Text box focus node'),
    ),
  );

  Map<String, dynamic> toJson() => {
    'x': rect.left,
    'y': rect.top,
    'w': rect.width,
    'h': rect.height,
    'q': quill.controller.document.toDelta().toJson(),
  };
}
