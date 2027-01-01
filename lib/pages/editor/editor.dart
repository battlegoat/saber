import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:collapsible/collapsible.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart' as flutter_quill;
import 'package:image_picker/image_picker.dart';
import 'package:keybinder/keybinder.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onyxsdk_pen/onyxsdk_pen.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';
import 'package:saber/components/canvas/_asset_cache.dart';
import 'package:saber/components/canvas/_stroke.dart';
import 'package:saber/components/canvas/canvas.dart';
import 'package:saber/components/canvas/canvas_gesture_detector.dart';
import 'package:saber/components/canvas/canvas_image.dart';
import 'package:saber/components/canvas/canvas_text_box.dart';
import 'package:saber/components/canvas/handwriting_pad.dart';
import 'package:saber/components/canvas/hud/canvas_lock_menu.dart';
import 'package:saber/components/canvas/image/editor_image.dart';
import 'package:saber/components/canvas/save_indicator.dart';
import 'package:saber/components/canvas/search_highlight.dart';
import 'package:saber/components/editor/previous_version_banner.dart';
import 'package:saber/components/editor/read_only_banner.dart';
import 'package:saber/components/theming/adaptive_alert_dialog.dart';
import 'package:saber/components/theming/adaptive_icon.dart';
import 'package:saber/components/theming/dynamic_material_app.dart';
import 'package:saber/components/theming/saber_theme.dart';
import 'package:saber/components/toolbar/editor_bottom_sheet.dart';
import 'package:saber/components/toolbar/editor_page_manager.dart';
import 'package:saber/components/toolbar/toolbar.dart';
import 'package:saber/data/editor/editor_core_info.dart';
import 'package:saber/data/editor/editor_exporter.dart';
import 'package:saber/data/editor/editor_history.dart';
import 'package:saber/data/editor/page.dart';
import 'package:saber/data/editor/page_clipboard.dart';
import 'package:saber/data/editor/text_box.dart';
import 'package:saber/data/extensions/change_notifier_extensions.dart';
import 'package:saber/data/extensions/matrix4_extensions.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/file_manager/note_dates.dart';
import 'package:saber/data/is_this_a_test.dart';
import 'package:saber/data/nextcloud/saber_syncer.dart';
import 'package:saber/data/ocr/handwriting_reader.dart';
import 'package:saber/data/ocr/ocr_cache.dart';
import 'package:saber/data/ocr/ocr_service.dart';
import 'package:saber/data/ocr/page_ocr.dart';
import 'package:saber/data/page_buttons.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/data/sync/note_versions.dart';
import 'package:saber/data/tools/_tool.dart';
import 'package:saber/data/tools/eraser.dart';
import 'package:saber/data/tools/highlighter.dart';
import 'package:saber/data/tools/laser_pointer.dart';
import 'package:saber/data/tools/pen.dart';
import 'package:saber/data/tools/pencil.dart';
import 'package:saber/data/tools/select.dart';
import 'package:saber/data/tools/shape_pen.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pages/home/whiteboard.dart';
import 'package:sbn/change.dart';
import 'package:sbn/quill_styles.dart';
import 'package:sbn/tool_id.dart';
import 'package:super_clipboard/super_clipboard.dart';

enum _PhotoSource { camera, files }

class const _PhotoInfo(final Uint8List bytes, final String extension);

/// Strokes, pictures and text boxes from one page,
/// e.g. a selection or what was cut.
class _SelectedItems {
  new({
    required this.pageIndex,
    this.strokes = const [],
    this.images = const [],
    this.textBoxes = const [],
  });

  final int pageIndex;
  final List<Stroke> strokes;
  final List<EditorImage> images;
  final List<EditorTextBox> textBoxes;

  /// The smallest rectangle around all the items.
  Rect get bounds {
    Rect? bounds;
    void add(Rect rect) => bounds = bounds?.expandToInclude(rect) ?? rect;
    for (final stroke in strokes) {
      add(stroke.lowQualityPath.getBounds());
    }
    images.map((image) => image.dstRect).forEach(add);
    textBoxes.map((textBox) => textBox.rect).forEach(add);
    return bounds ?? Rect.zero;
  }
}

class Editor extends StatefulWidget {
  new({
    super.key,
    String? path,
    this.customTitle,
    this.pdfPath,
    this.initialSearch,
    this.initialSearchPage,
    this.previousVersion,
  }) : initialPath = path != null
           ? Future.value(path)
           : FileManager.newFilePath('/'),
       needsNaming = path == null;

  final Future<String> initialPath;
  final bool needsNaming;

  final String? customTitle;
  final String? pdfPath;

  /// If given, the note opens with its search showing this text, at the
  /// first match on or after page [initialSearchPage] (counting from 0).
  final String? initialSearch;
  final int? initialSearchPage;

  /// If given, this is an older version of a note, shown read-only.
  /// Restoring it as a copy closes the editor with the copy's path.
  final OpenedNoteVersion? previousVersion;

  /// The file extension used by the app.
  /// Files with this extension are
  /// encoded in BSON format.
  static const extension = '.sbn2';

  /// The old file extension used by the app.
  /// Files with this extension are
  /// encoded in JSON format.
  static const extensionOldJson = '.sbn';

  static const double gapBetweenPages = 16;

  /// Returns true if [path] belongs to a hidden file
  /// used by other functions of the app
  static bool isReservedPath(String path) {
    return _reservedFilePaths.any((regex) => regex.hasMatch(path));
  }

  static final _reservedFilePaths = <RegExp>[
    RegExp(RegExp.escape(Whiteboard.filePath)),
  ];

  /// Whether the platform can rasterize a pdf
  static var canRasterPdf = true;

  @override
  State<Editor> createState() => EditorState();
}

class EditorState extends State<Editor> {
  final log = Logger('EditorState');

  late var coreInfo = EditorCoreInfo.placeholder;

  final _canvasGestureDetectorKey = GlobalKey<CanvasGestureDetectorState>();
  final _transformationController = TransformationController();

  /// The canvas's scroll and zoom, for tests.
  @visibleForTesting
  TransformationController get transformationController =>
      _transformationController;
  double get scrollY {
    final transformation = _transformationController.value;
    final scale = transformation.approxScale;
    final translation = transformation.getTranslation();
    final gestureDetector = _canvasGestureDetectorKey.currentState;

    if (gestureDetector == null) {
      log.warning('scrollY: Could not find CanvasGestureDetectorState');
      return translation.y / scale;
    } else {
      final middle = gestureDetector.containerBounds.maxHeight / 2;
      return (translation.y - middle) / scale + middle;
    }
  }

  var history = EditorHistory();

  late bool needsNaming = widget.needsNaming && stows.editorPromptRename.value;

  late Tool _currentTool = () {
    switch (stows.lastTool.value) {
      case .fountainPen:
        if (Pen.currentPen.toolId != stows.lastTool.value) {
          Pen.currentPen = Pen.fountainPen();
        }
        return Pen.currentPen;
      case .ballpointPen:
        if (Pen.currentPen.toolId != stows.lastTool.value) {
          Pen.currentPen = Pen.ballpointPen();
        }
        return Pen.currentPen;
      case .shapePen:
        if (Pen.currentPen.toolId != stows.lastTool.value) {
          Pen.currentPen = ShapePen();
        }
        return Pen.currentPen;
      case .highlighter:
        return Highlighter.currentHighlighter;
      case .pencil:
        return Pencil.currentPencil;
      case .eraser:
        return Eraser();
      case .select:
        return Select.currentSelect;
      case .textEditing:
        return Tool.textEditing;
      case .laserPointer:
        return LaserPointer.currentLaserPointer;
    }
  }();
  Tool get currentTool => _currentTool;
  set currentTool(Tool tool) {
    _currentTool = tool;
    if (tool is! Eraser) _lastNonEraserTool = tool;
    stows.lastTool.value = tool.toolId;
  }

  ValueNotifier<SavingState> savingState = ValueNotifier(SavingState.saved);
  Timer? _delayedSaveTimer;
  Timer? _watchServerTimer;

  // used to prevent accidentally drawing when pinch zooming
  var lastSeenPointerCount = 0;
  Timer? _lastSeenPointerCountTimer;

  ValueNotifier<QuillStruct?> quillFocus = ValueNotifier(null);

  /// The last non-Eraser [currentTool] value.
  late Tool _lastNonEraserTool = Pen.currentPen;

  /// If the stylus button is pressed, or was pressed, during the current draw gesture.
  ///
  /// For now, this also includes when an [PointerDeviceKind.inverseStylus] is
  /// used since the stylus rear-end and stylus button currently act the same.
  /// If we add customized button bindings, we may have to separate this again.
  var stylusButtonWasPressed = false;

  @override
  void initState() {
    DynamicMaterialApp.addFullscreenListener(_setState);

    _initAsync();
    _assignKeybindings();

    super.initState();
    HardwareKeyboard.instance.addHandler(_onPageButton);
    stows.onyxPageButtons.addListener(_listenToPageButtons);
    _listenToPageButtons();
  }

  void _initAsync() async {
    final filePath = await widget.initialPath;
    filenameTextEditingController.text = p.basename(filePath);

    if (needsNaming) {
      filenameTextEditingController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: filenameTextEditingController.text.length,
      );
    }

    await _loadCoreInfo(filePath);

    if (widget.pdfPath != null) {
      await importPdfFromFilePath(widget.pdfPath!);
    }
  }

  Future _loadCoreInfo(String filePath) async {
    coreInfo = await EditorCoreInfo.loadFromFilePath(filePath);
    if (widget.previousVersion != null &&
        coreInfo.readOnlyReason != .corrupted) {
      coreInfo.readOnlyReason = .previousVersion;
    }
    await OcrCache.applyTo(coreInfo);
    if (coreInfo.readOnly) {
      log.info('Loaded file as read-only: ${coreInfo.readOnlyReason}');
    }

    for (final page in coreInfo.pages) {
      for (final textBox in page.textBoxes) {
        listenToTextBox(textBox);
      }
    }

    if (coreInfo.isEmpty) {
      createPage(-1);
    } else {
      for (final page in coreInfo.pages) {
        page.backgroundImage?.onMoveImage = onMoveImage;
        page.backgroundImage?.onDeleteImage = onDeleteImage;
        page.backgroundImage?.onMiscChange = autosaveAfterDelay;
        for (final image in page.images) {
          image.onMoveImage = onMoveImage;
          image.onDeleteImage = onDeleteImage;
          image.onMiscChange = autosaveAfterDelay;
        }
      }
    }

    // In text mode, nothing is focused until a text box is tapped.
    if (currentTool == Tool.textEditing) quillFocus.value = null;

    if (coreInfo.filePath == Whiteboard.filePath &&
        stows.autoClearWhiteboardOnExit.value &&
        Whiteboard.needsToAutoClearWhiteboard) {
      // clear whiteboard (and add to history)
      clearAllPages();

      // save cleared whiteboard
      await saveToFile();
      Whiteboard.needsToAutoClearWhiteboard = false;
    } else {
      setState(() {});
    }

    _scheduleOcr(delay: const Duration(seconds: 2));

    final search = widget.initialSearch;
    if (search != null && search.isNotEmpty && mounted) {
      // After the pages are laid out, so the match can be scrolled to.
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => openSearchFor(search, page: widget.initialSearchPage ?? 0),
      );
    }
  }

  /// Opens the search with [query], showing the first match on or after
  /// [page].
  void openSearchFor(String query, {int page = 0}) {
    if (!mounted) return;
    final matches = findInNote(query);
    var index = matches.indexWhere((m) => _pageOfMatch(m) >= page);
    if (index < 0 && matches.isNotEmpty) index = 0;
    setState(() {
      _searching = true;
      _searchAutofocus = false;
      _searchController.text = query;
      _searchMatches = matches;
      _searchIndex = index;
    });
    _showSearchMatch();
  }

  void _setState() => setState(() {});

  Keybinding? _ctrlZ, _ctrlY, _ctrlShiftZ;
  void _assignKeybindings() {
    _ctrlZ = Keybinding([
      KeyCode.ctrl,
      KeyCode.from(LogicalKeyboardKey.keyZ),
    ], inclusive: true);
    _ctrlY = Keybinding([
      KeyCode.ctrl,
      KeyCode.from(LogicalKeyboardKey.keyY),
    ], inclusive: true);
    _ctrlShiftZ = Keybinding([
      KeyCode.ctrl,
      KeyCode.shift,
      KeyCode.from(LogicalKeyboardKey.keyZ),
    ], inclusive: true);
    Keybinder.bind(_ctrlZ!, undo);
    Keybinder.bind(_ctrlY!, redo);
    Keybinder.bind(_ctrlShiftZ!, redo);
  }

  void _removeKeybindings() {
    if (_ctrlZ != null) Keybinder.remove(_ctrlZ!);
    if (_ctrlY != null) Keybinder.remove(_ctrlY!);
    if (_ctrlShiftZ != null) Keybinder.remove(_ctrlShiftZ!);
  }

  /// Creates pages until the given page index exists,
  /// plus an extra blank page
  void createPage(int pageIndex) {
    while (pageIndex >= coreInfo.pages.length - 1) {
      final page = EditorPage();
      coreInfo.pages.add(page);
    }
  }

  void removeExcessPages() {
    bool removedAPage = false;

    // remove excess pages if all pages >= this one are empty
    for (int i = coreInfo.pages.length - 1; i >= 1; --i) {
      final thisPage = coreInfo.pages[i];
      final prevPage = coreInfo.pages[i - 1];
      if (thisPage.isEmpty && prevPage.isEmpty) {
        final page = coreInfo.pages.removeAt(i);
        page.dispose();
        removedAPage = true;
      } else {
        break;
      }
    }

    if (removedAPage) {
      // scroll to the last page (only if we're below the last page)

      final scrollY = this.scrollY;
      late final topOfLastPage = -CanvasGestureDetector.getTopOfPage(
        pageIndex: coreInfo.pages.length - 1,
        pages: coreInfo.pages,
        screenWidth: MediaQuery.sizeOf(context).width,
      );
      final bottomOfLastPage = -CanvasGestureDetector.getTopOfPage(
        pageIndex: coreInfo.pages.length,
        pages: coreInfo.pages,
        screenWidth: MediaQuery.sizeOf(context).width,
      );

      if (scrollY < bottomOfLastPage) {
        _transformationController.value = Matrix4.translationValues(
          0,
          // Slight upwards offset so that the page is not flush with the top of the screen
          topOfLastPage + 50,
          0,
        );
      }
    }
  }

  void undo([Historic? historic]) {
    if (historic == null) {
      if (!history.canUndo) return;

      // if we disabled redo, re-enable it
      if (!history.canRedo) {
        // no redo is possible, so clear the redo stack
        history.clearRedo();
        // don't disable redoing anymore
        history.canRedo = true;
      }

      historic = history.undo();
    }

    switch (historic) {
      case (final HistoricAdd historic):
        for (final stroke in historic.strokes) {
          coreInfo.pages[stroke.pageIndex].strokes.remove(stroke);
        }
        for (final image in historic.images) {
          coreInfo.pages[image.pageIndex].images.remove(image);
        }
        for (final textBox in historic.textBoxes) {
          textBox.quill.focusNode.unfocus();
          coreInfo.pages[textBox.pageIndex].textBoxes.remove(textBox);
        }
        removeExcessPages();

      case (final HistoricDelete historic):
        for (final stroke in historic.strokes) {
          createPage(stroke.pageIndex);
          coreInfo.pages[stroke.pageIndex].insertStroke(stroke);
        }
        for (final image in historic.images) {
          createPage(image.pageIndex);
          coreInfo.pages[image.pageIndex].images.add(image);
          image.newImage = true;
        }
        for (final textBox in historic.textBoxes) {
          _restoreTextBox(textBox);
        }

      case (final HistoricReplace historic):
        undo(historic.added);
        undo(historic.removed);

      case (final HistoricPageDelete historic):
        // make sure we already have a (blank/otherwise) page at this index
        createPage(historic.pageIndex - 1);

        // insert the page at the correct index
        coreInfo.pages.insert(historic.pageIndex, historic.page);

        // fix the page indices of all following pages
        for (int i = historic.pageIndex + 1; i < coreInfo.pages.length; ++i) {
          final page = coreInfo.pages[i];
          page.updatePageIndex(i);
        }

      case (final HistoricMultiplePageDelete historic):
        // make sure we already have a (blank/otherwise) page at this index
        createPage(historic.pageIndex - 1);

        // insert the pages at the correct index
        coreInfo.pages.insertAll(historic.pageIndex, historic.pages);

        // fix the page indices of all following pages
        for (
          var i = historic.pageIndex + historic.pages.length;
          i < coreInfo.pages.length;
          ++i
        ) {
          final page = coreInfo.pages[i];
          page.updatePageIndex(i);
        }

      case (final HistoricPageInsert historic):
        // remove the page at the given index
        coreInfo.pages.removeAt(historic.pageIndex);

        // fix the page indices of all following pages
        for (int i = historic.pageIndex; i < coreInfo.pages.length; ++i) {
          final page = coreInfo.pages[i];
          page.updatePageIndex(i);
        }

      case (final HistoricMultiplePageInsert historic):
        // remove the page at the given index
        coreInfo.pages.removeRange(
          historic.pageIndex,
          historic.pageIndex + historic.pages.length,
        );

        // fix the page indices of all following pages
        for (var i = historic.pageIndex; i < coreInfo.pages.length; ++i) {
          final page = coreInfo.pages[i];
          page.updatePageIndex(i);
        }

      case (final HistoricMove historic):
        for (final stroke in historic.strokes) {
          stroke.shift(Offset(-historic.offset.left, -historic.offset.top));
          if (historic.pageIndex != historic.prevPageIndex) {
            moveStrokeToPage(
              stroke,
              historic.pageIndex,
              historic.prevPageIndex,
            );
          }
        }
        final select = Select.currentSelect;
        if (select.doneSelecting) {
          select.selectResult.path = select.selectResult.path.shift(
            Offset(-historic.offset.left, -historic.offset.top),
          );
          if (historic.pageIndex != historic.prevPageIndex) {
            select.selectResult.pageIndexStart = historic.prevPageIndex;
            select.selectResult.pageIndex = historic.prevPageIndex;
          }
        }
        for (final image in historic.images) {
          image.dstRect = .fromLTRB(
            image.dstRect.left - historic.offset.left,
            image.dstRect.top - historic.offset.top,
            image.dstRect.right - historic.offset.right,
            image.dstRect.bottom - historic.offset.bottom,
          );
          if (historic.pageIndex != historic.prevPageIndex) {
            moveImageToPage(image, historic.pageIndex, historic.prevPageIndex);
          }
        }
        for (final textBox in historic.textBoxes) {
          textBox.rect = .fromLTRB(
            textBox.rect.left - historic.offset.left,
            textBox.rect.top - historic.offset.top,
            textBox.rect.right - historic.offset.right,
            textBox.rect.bottom - historic.offset.bottom,
          );
          if (historic.pageIndex != historic.prevPageIndex) {
            moveTextBoxToPage(
              textBox,
              historic.pageIndex,
              historic.prevPageIndex,
            );
          }
        }

      case (final HistoricQuillChange historic):
        _restoreTextBox(historic.textBox);
        historic.textBox.quill.controller.undo();
        _removeTextBoxIfEmptyAndUnfocused(historic.textBox);

      case (final HistoricQuillReverseChange historic):
        _restoreTextBox(historic.textBox);
        historic.textBox.quill.controller.redo();

      case (final HistoricImageRotate historic):
        historic.image.quarterTurns = historic.previousQuarterTurns;
        historic.image.dstRect = historic.previousRect;

      case (final HistoricColorChange historic):
        for (final entry in historic.colorChanges.entries) {
          entry.key.color = entry.value.previous;
        }

      case (final HistoricBackgroundPatternChange historic):
        coreInfo.backgroundPattern = historic.change.previous;
    }

    if (historic is! HistoricMove) {
      Select.currentSelect.unselect();
    }

    if (mounted) setState(() {});

    autosaveAfterDelay();
  }

  void redo() {
    if (!history.canRedo) return;
    final historic = history.redo();
    undo(historic.reverse());
  }

  int? onWhichPageIsFocalPoint(Offset focalPoint) {
    for (int i = 0; i < coreInfo.pages.length; ++i) {
      final renderBox = coreInfo.pages[i].renderBox;
      if (renderBox == null) continue;

      final pageBounds = Offset.zero & coreInfo.pages[i].size;
      if (pageBounds.contains(renderBox.globalToLocal(focalPoint))) {
        return i;
      }
    }
    return null;
  }

  /// The position of the previous draw gesture event.
  /// Used to move a selection.
  Offset previousPosition = .zero;

  /// The total offset of the current move gesture.
  /// Used to record a move in the history.
  Offset moveOffset = .zero;

  var isHovering = true;
  int? dragPageIndex;
  PointerDeviceKind? currentPointerKind;
  double? currentPressure;
  bool isDrawGesture(ScaleStartDetails details) {
    if (coreInfo.readOnly) return false;

    CanvasImage.activeListener
        .notifyListenersPlease(); // un-select active image

    _lastSeenPointerCountTimer?.cancel();
    if (lastSeenPointerCount >= 2) {
      // was a zoom gesture, ignore
      lastSeenPointerCount = lastSeenPointerCount;
      return false;
    } else if (details.pointerCount >= 2) {
      // is a zoom gesture, remove accidental stroke
      if (lastSeenPointerCount == 1 &&
          stows.editorFingerDrawing.value &&
          (currentTool is Pen || currentTool is Eraser)) {
        final item = history.removeAccidentalStroke();
        if (item != null) undo(item);
      }
      lastSeenPointerCount = details.pointerCount;
      return false;
    } else {
      // is a stroke
      lastSeenPointerCount = details.pointerCount;
    }

    if (currentTool == Tool.textEditing) return false;

    if (!stows.editorFingerDrawing.value &&
        currentPointerKind != .stylus &&
        currentPointerKind != .invertedStylus &&
        currentPressure == null) {
      log.fine('Non-stylus found, rejected stroke');
      return false;
    }

    dragPageIndex = onWhichPageIsFocalPoint(details.focalPoint);
    return dragPageIndex != null;
  }

  static const changePageThreshold = 50.0;

  void onDrawStart(ScaleStartDetails details) {
    final page = coreInfo.pages[dragPageIndex!];
    final position = page.renderBox!.globalToLocal(details.focalPoint);
    history.canRedo = false;

    if (currentTool is Pen) {
      (currentTool as Pen).onDragStart(
        position,
        page,
        dragPageIndex!,
        currentPressure,
      );
    } else if (currentTool is Eraser) {
      for (final stroke in (currentTool as Eraser).checkForOverlappingStrokes(
        position,
        page.strokes,
      )) {
        page.strokes.remove(stroke);
      }
      removeExcessPages();
    } else if (currentTool is Select) {
      final select = currentTool as Select;
      if (select.doneSelecting &&
          select.selectResult.pageIndex == dragPageIndex! &&
          select.selectResult.path.contains(position)) {
        // drag selection in onDrawUpdate
      } else {
        select.onDragStart(position, dragPageIndex!);
        history.canRedo = true; // selection doesn't affect history
      }
    } else if (currentTool is LaserPointer) {
      (currentTool as LaserPointer).onDragStart(position, page, dragPageIndex!);
    }

    previousPosition = position;
    moveOffset = .zero;

    if (currentTool is! Select) {
      Select.currentSelect.unselect();
    }

    // setState to let canvas know about currentStroke
    setState(() {});
  }

  void onDrawUpdate(ScaleUpdateDetails details) {
    if (dragPageIndex == null) {
      return;
    }
    final page = coreInfo.pages[dragPageIndex!];
    Offset position = page.renderBox!.globalToLocal(details.focalPoint);
    Offset offset = position - previousPosition;

    if (currentTool is Pen) {
      (currentTool as Pen).onDragUpdate(position, currentPressure);
      page.redrawStrokes();
    } else if (currentTool is Eraser) {
      for (final stroke in (currentTool as Eraser).checkForOverlappingStrokes(
        position,
        page.strokes,
      )) {
        page.strokes.remove(stroke);
      }
      page.redrawStrokes();
      removeExcessPages();
    } else if (currentTool is Select) {
      final select = currentTool as Select;
      if (select.doneSelecting) {
        // Between -1 and 1
        int pageOffset = 0;
        if (position.dy > page.size.height + changePageThreshold) {
          // Selection is dragged past the bottom of the original page
          if (coreInfo.pages.length > select.selectResult.pageIndex + 1) {
            offset = Offset(
              offset.dx,
              offset.dy - (page.size.height + changePageThreshold),
            );
            pageOffset = 1;
          }
        } else if (position.dy < -changePageThreshold) {
          // Selection is dragged past the top of the original page
          if (select.selectResult.pageIndex > 0) {
            offset = Offset(
              offset.dx,
              offset.dy + (page.size.height + changePageThreshold),
            );
            pageOffset = -1;
          }
        }
        for (final stroke in select.selectResult.strokes) {
          stroke.shift(offset);
        }
        for (final image in select.selectResult.images) {
          image.dstRect = image.dstRect.shift(offset);
        }
        for (final textBox in select.selectResult.textBoxes) {
          textBox.shift(offset);
        }
        select.selectResult.path = select.selectResult.path.shift(offset);

        if (pageOffset != 0) {
          offset = position - previousPosition;
          selectionOffsetPage(select, pageOffset);
          dragPageIndex = onWhichPageIsFocalPoint(details.focalPoint);

          if (dragPageIndex == null) {
            return;
          }
          final pageNew = coreInfo.pages[dragPageIndex!];
          // Recalculate position according new drag page
          position = pageNew.renderBox!.globalToLocal(details.focalPoint);
          // Recalculate the offset as if the selection were always moving to one page. Important for undo/redo
          offset = Offset(
            offset.dx,
            offset.dy - pageOffset * (page.size.height + changePageThreshold),
          );
          pageNew.redrawStrokes();
        }
        _autoScrollWhileDragging(_lassoDrag, details.focalPoint);
      } else {
        select.onDragUpdate(position);
      }
      page.redrawStrokes();
    } else if (currentTool is LaserPointer) {
      (currentTool as LaserPointer).onDragUpdate(position);
      page.redrawStrokes();
    }
    previousPosition = position;
    moveOffset += offset;
  }

  bool moveStrokeToPage(Stroke stroke, int pageIndexOrig, int pageIndexDest) {
    if (pageIndexOrig == pageIndexDest ||
        pageIndexOrig == -1 ||
        pageIndexDest == -1) {
      return false;
    }
    if (pageIndexOrig < 0 || pageIndexOrig > coreInfo.pages.length - 1) {
      return false;
    }
    if (pageIndexDest < 0 || pageIndexDest > coreInfo.pages.length - 1) {
      return false;
    }
    final pageOrig = coreInfo.pages[pageIndexOrig];
    final pageDest = coreInfo.pages[pageIndexDest];

    pageOrig.strokes.remove(stroke);
    stroke.pageIndex = pageIndexDest;
    stroke.page = pageDest;
    pageDest.insertStroke(stroke);
    return true;
  }

  bool moveImageToPage(
    EditorImage image,
    int pageIndexOrig,
    int pageIndexDest,
  ) {
    if (pageIndexOrig == pageIndexDest ||
        pageIndexOrig == -1 ||
        pageIndexDest == -1) {
      return false;
    }
    if (pageIndexOrig < 0 || pageIndexOrig > coreInfo.pages.length - 1) {
      return false;
    }
    if (pageIndexDest < 0 || pageIndexDest > coreInfo.pages.length - 1) {
      return false;
    }
    final pageOrig = coreInfo.pages[pageIndexOrig];
    final pageDest = coreInfo.pages[pageIndexDest];

    pageOrig.images.remove(image);
    image.pageIndex = pageIndexDest;
    pageDest.images.add(image);
    return true;
  }

  bool moveTextBoxToPage(
    EditorTextBox textBox,
    int pageIndexOrig,
    int pageIndexDest,
  ) {
    if (pageIndexOrig == pageIndexDest) return false;
    if (pageIndexOrig < 0 || pageIndexOrig > coreInfo.pages.length - 1) {
      return false;
    }
    if (pageIndexDest < 0 || pageIndexDest > coreInfo.pages.length - 1) {
      return false;
    }
    coreInfo.pages[pageIndexOrig].textBoxes.remove(textBox);
    textBox.pageIndex = pageIndexDest;
    coreInfo.pages[pageIndexDest].textBoxes.add(textBox);
    return true;
  }

  /// The page that a drag pointer at [globalPosition] has crossed into from
  /// page [pageIndex], or null if it hasn't. Like a lasso selection, the
  /// pointer must be more than [changePageThreshold] past the page's bottom
  /// (or top).
  int? _pageCrossedByPointer(int pageIndex, Offset globalPosition) {
    if (pageIndex < 0 || pageIndex >= coreInfo.pages.length) return null;
    final page = coreInfo.pages[pageIndex];
    final box = page.renderBox;
    if (box == null || !box.attached) return null;
    // A finger over the toolbar or off the screen counts as at the edge of
    // the canvas: what's past it isn't in view.
    final y = box.globalToLocal(_pointerInCanvas(globalPosition)).dy;
    final int target;
    if (y > page.size.height + changePageThreshold) {
      target = pageIndex + 1;
    } else if (y < -changePageThreshold && pageIndex > 0) {
      target = pageIndex - 1;
    } else {
      return null;
    }
    // Only onto a page that's on screen. One scrolled out of view isn't
    // built, so the item would vanish there and its drag would end;
    // auto-scroll brings the page into view first.
    if (target < coreInfo.pages.length && !_pageOnScreen(target)) return null;
    return target;
  }

  /// Whether some of page [pageIndex] shows in the canvas.
  bool _pageOnScreen(int pageIndex) {
    final box = coreInfo.pages[pageIndex].renderBox;
    final canvasBox = _canvasGestureDetectorKey.currentContext
        ?.findRenderObject();
    if (box == null || !box.attached) return false;
    if (canvasBox is! RenderBox || !canvasBox.attached) return true;
    final top = canvasBox.globalToLocal(box.localToGlobal(Offset.zero)).dy;
    final bottom = canvasBox
        .globalToLocal(box.localToGlobal(box.size.bottomLeft(Offset.zero)))
        .dy;
    return bottom > 0 && top < canvasBox.size.height;
  }

  /// Where [rect] on page [fromIndex] goes on page [toIndex] to stay in the
  /// same place on screen, with at least 5% of it on the page, as
  /// CanvasImage keeps it. Makes page [toIndex] if needed.
  Offset _topLeftOnPage(Rect rect, int fromIndex, int toIndex) {
    createPage(toIndex);
    final oldPage = coreInfo.pages[fromIndex];
    final newPage = coreInfo.pages[toIndex];

    final oldBox = oldPage.renderBox;
    final newBox = newPage.renderBox;
    Offset newTopLeft;
    if (oldBox != null &&
        newBox != null &&
        oldBox.attached &&
        newBox.attached) {
      newTopLeft = newBox.globalToLocal(oldBox.localToGlobal(rect.topLeft));
    } else {
      // Not laid out yet: pages are stacked with a fixed gap between them.
      final dy = toIndex > fromIndex
          ? -(oldPage.size.height + Editor.gapBetweenPages)
          : newPage.size.height + Editor.gapBetweenPages;
      newTopLeft = rect.topLeft.translate(0, dy);
    }

    final fivePercent = min(
      newPage.size.width * 0.05,
      newPage.size.height * 0.05,
    );
    return Offset(
      newTopLeft.dx
          .clamp(fivePercent - rect.width, newPage.size.width - fivePercent)
          .toDouble(),
      newTopLeft.dy
          .clamp(fivePercent - rect.height, newPage.size.height - fivePercent)
          .toDouble(),
    );
  }

  void selectionOffsetPage(Select select, int pageOffset) {
    final int oldPage = select.selectResult.pageIndex;
    final int newPage = select.selectResult.pageIndex + pageOffset;
    if (oldPage < 0 || oldPage > coreInfo.pages.length - 1) {
      return;
    }
    if (newPage < 0 || newPage > coreInfo.pages.length - 1) {
      return;
    }
    final strokes = select.selectResult.strokes;
    final images = select.selectResult.images;

    setState(() {
      for (final stroke in strokes) {
        moveStrokeToPage(stroke, oldPage, newPage);
      }
      for (final image in images) {
        moveImageToPage(image, oldPage, newPage);
      }
      for (final textBox in select.selectResult.textBoxes) {
        moveTextBoxToPage(textBox, oldPage, newPage);
      }
      select.selectResult.pageIndex += pageOffset;
    });
  }

  void onDrawEnd(ScaleEndDetails details) {
    _stopAutoScroll();
    if (dragPageIndex == null) {
      return;
    }
    final page = coreInfo.pages[dragPageIndex!];
    bool shouldSave = true;
    setState(() {
      if (currentTool is Pen) {
        final newStroke = (currentTool as Pen).onDragEnd();
        if (newStroke == null) return;
        if (newStroke.isEmpty) return;

        if (stows.autoStraightenLines.value &&
            currentTool is! ShapePen &&
            newStroke.isStraightLine()) {
          newStroke.convertToLine();
        }

        createPage(newStroke.pageIndex);
        page.insertStroke(newStroke);
        history.recordChange(HistoricAdd(strokes: [newStroke], images: []));
      } else if (currentTool is Eraser) {
        final erased = (currentTool as Eraser).onDragEnd();
        if (stylusButtonWasPressed || stows.disableEraserAfterUse.value) {
          // restore previous tool
          stylusButtonWasPressed = false;
          currentTool = _lastNonEraserTool;
        }
        if (erased.isEmpty) return;
        history.recordChange(HistoricDelete(strokes: erased, images: []));
      } else if (currentTool is Select) {
        if (moveOffset == .zero) return;
        final select = currentTool as Select;
        if (select.doneSelecting) {
          history.recordChange(
            HistoricMove(
              pageIndex: select.selectResult.pageIndex,
              prevPageIndex: select.selectResult.pageIndexStart!,
              strokes: select.selectResult.strokes,
              images: select.selectResult.images,
              textBoxes: select.selectResult.textBoxes,
              offset: .fromLTRB(
                moveOffset.dx,
                moveOffset.dy,
                moveOffset.dx,
                moveOffset.dy,
              ),
            ),
          );
          select.selectResult.pageIndexStart = select.selectResult.pageIndex;
        } else {
          shouldSave = false;
          select.onDragEnd(page.strokes, page.images, page.textBoxes);

          if (select.selectResult.isEmpty) {
            Select.currentSelect.unselect();
          }
        }
      } else if (currentTool is LaserPointer) {
        shouldSave = false;
        final newStroke = (currentTool as LaserPointer).onDragEnd(
          page.redrawStrokes,
          (Stroke stroke) {
            page.laserStrokes.remove(stroke);
          },
        );
        if (newStroke != null) page.laserStrokes.add(newStroke);
      }
    });

    if (shouldSave) autosaveAfterDelay();
  }

  void onInteractionEnd(ScaleEndDetails details) {
    // reset after 1ms to keep track of the same gesture only
    _lastSeenPointerCountTimer?.cancel();
    _lastSeenPointerCountTimer = Timer(const Duration(milliseconds: 10), () {
      lastSeenPointerCount = 0;
    });
  }

  /// When fingers pan instead of drawing, with any tool: a swipe from the
  /// right goes forward a page, and one from the left goes back.
  bool onPageSwipe({required bool fromLeft}) {
    if (stows.editorFingerDrawing.value ||
        currentPointerKind != PointerDeviceKind.touch) {
      return false;
    }
    final pageIndex = pageMostInView + (fromLeft ? -1 : 1);
    if (pageIndex < 0 || pageIndex >= coreInfo.pages.length) return false;
    _canvasGestureDetectorKey.currentState?.showPage(pageIndex);
    return true;
  }

  bool get _usePageButtons =>
      OnyxSdkPenArea.isOnyxDevice && stows.onyxPageButtons.value;

  /// Catches a Boox's page buttons (see [PageButtons]) while the setting
  /// is on, so they turn pages instead of changing the volume.
  void _listenToPageButtons() =>
      PageButtons.listen(_usePageButtons ? _turnPageWithButton : null);

  /// Down goes forward a page and up goes back; not over dialogs, menus
  /// and other pages.
  void _turnPageWithButton(bool forward) {
    if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
    final pageIndex = pageMostInView + (forward ? 1 : -1);
    final canvas = _canvasGestureDetectorKey.currentState;
    // Back from the first page: to its top, if not there already.
    if (pageIndex < 0) return canvas?.showTop();
    if (pageIndex >= coreInfo.pages.length) return;
    canvas?.showPage(pageIndex);
  }

  /// The same buttons when they reach Flutter as keys (the native hook in
  /// [PageButtons] usually takes them first).
  bool _onPageButton(KeyEvent event) {
    if (!_usePageButtons) return false;
    final forward = switch (event.logicalKey) {
      LogicalKeyboardKey.audioVolumeDown || LogicalKeyboardKey.pageDown => true,
      LogicalKeyboardKey.audioVolumeUp || LogicalKeyboardKey.pageUp => false,
      _ => null,
    };
    if (forward == null) return false;
    if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    if (event is KeyDownEvent || event is KeyRepeatEvent) {
      _turnPageWithButton(forward);
    }
    return true; // also at the first and last page: no volume change
  }

  void updatePointerData(PointerDeviceKind kind, double? pressure) {
    currentPointerKind = kind;
    currentPressure = pressure;
  }

  void onHovering() {
    isHovering = true;
  }

  void onHoveringEnd() {
    isHovering = false;
  }

  void onStylusButtonChanged(bool buttonIsPressed) {
    stylusButtonWasPressed |= buttonIsPressed;

    if (!isHovering) return;
    if (buttonIsPressed) {
      // button pressed while hovering, switch to Eraser
      if (currentTool is! Eraser) {
        currentTool = Eraser();
      }
    } else {
      // button was released while hovering, switch back to non-Eraser
      if (currentTool is Eraser) {
        currentTool = _lastNonEraserTool;
      }
    }

    if (mounted) setState(() {});
  }

  /// The page each picture or text box was on when its current drag started,
  /// if the drag has already moved it to another page.
  final _dragStartPageIndex = <Object, int>{};

  /// Called on every step of a picture drag, with the pointer's position:
  /// moves the picture to the next (or previous) page as soon as the
  /// pointer crosses onto it, like a lasso selection.
  void onDragImage(EditorImage image, Offset globalPosition) {
    final fromIndex = image.pageIndex;
    if (fromIndex < 0 || fromIndex >= coreInfo.pages.length) return;
    if (identical(coreInfo.pages[fromIndex].backgroundImage, image)) return;
    _autoScrollWhileDragging(image, globalPosition);
    final toIndex = _pageCrossedByPointer(fromIndex, globalPosition);
    if (toIndex == null) return;

    final topLeft = _topLeftOnPage(image.dstRect, fromIndex, toIndex);
    setState(() {
      image.dstRect = topLeft & image.dstRect.size;
      moveImageToPage(image, fromIndex, toIndex);
    });
    removeExcessPages();
    _noteDragPageChange(image, fromIndex, toIndex);
  }

  /// Like [onDragImage], for a text box.
  void onDragTextBox(EditorTextBox textBox, Offset globalPosition) {
    _autoScrollWhileDragging(textBox, globalPosition);
    final fromIndex = textBox.pageIndex;
    final toIndex = _pageCrossedByPointer(fromIndex, globalPosition);
    if (toIndex == null) return;

    final topLeft = _topLeftOnPage(textBox.rect, fromIndex, toIndex);
    setState(() {
      textBox.rect = topLeft & textBox.rect.size;
      moveTextBoxToPage(textBox, fromIndex, toIndex);
    });
    removeExcessPages();
    _noteDragPageChange(textBox, fromIndex, toIndex);
  }

  /// Stands for a lasso selection being dragged, in [_autoScrollItem].
  static final _lassoDrag = Object();

  /// What's being dragged while the canvas scrolls under it: an
  /// [EditorImage], an [EditorTextBox] or [_lassoDrag].
  Object? _autoScrollItem;
  Offset? _autoScrollPointer;
  Timer? _autoScrollTimer;

  /// Where the dragged picture or text box's top left was on screen
  /// relative to the pointer when scrolling started. Each step puts it
  /// back there, so it stays under the pointer however far the canvas
  /// really scrolled.
  Offset? _autoScrollGrab;

  /// How far, in screen pixels, the canvas scrolls each step while the
  /// pointer is right at the top or bottom edge.
  static const autoScrollMaxStep = 18.0;
  static const _autoScrollInterval = Duration(milliseconds: 16);

  /// Called on each step of a drag of [item]: while the pointer is near
  /// the top or bottom of the canvas, scrolls that way and carries [item]
  /// along, until the pointer moves away from the edge or is let go.
  void _autoScrollWhileDragging(Object item, Offset globalPosition) {
    _autoScrollItem = item;
    _autoScrollPointer = globalPosition;
    if (_autoScrollDistance(globalPosition) == 0) return _stopAutoScroll();
    if (_autoScrollTimer != null) return;
    final itemTopLeft = switch (item) {
      final EditorImage image => _globalTopLeftOnPage(
        image.pageIndex,
        image.dstRect.topLeft,
      ),
      final EditorTextBox textBox => _globalTopLeftOnPage(
        textBox.pageIndex,
        textBox.rect.topLeft,
      ),
      _ => null,
    };
    _autoScrollGrab = itemTopLeft == null
        ? null
        : itemTopLeft - _pointerInCanvas(globalPosition);
    GestureBinding.instance.pointerRouter.addGlobalRoute(
      _stopAutoScrollOnPointerUp,
    );
    _autoScrollTimer = Timer.periodic(
      _autoScrollInterval,
      (_) => _autoScrollStep(),
    );
  }

  void _stopAutoScrollOnPointerUp(PointerEvent event) {
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      _stopAutoScroll();
    }
  }

  void _stopAutoScroll() {
    if (_autoScrollTimer != null) {
      GestureBinding.instance.pointerRouter.removeGlobalRoute(
        _stopAutoScrollOnPointerUp,
      );
    }
    _autoScrollTimer?.cancel();
    _autoScrollTimer = null;
    _autoScrollItem = null;
    _autoScrollPointer = null;
    _autoScrollGrab = null;
  }

  Offset? _globalTopLeftOnPage(int pageIndex, Offset topLeft) {
    if (pageIndex < 0 || pageIndex >= coreInfo.pages.length) return null;
    final box = coreInfo.pages[pageIndex].renderBox;
    if (box == null || !box.attached) return null;
    return box.localToGlobal(topLeft);
  }

  /// [globalPosition], moved inside the canvas if it's above or below it
  /// (e.g. over the toolbar), so whatever follows it stays on screen and
  /// its page stays built.
  Offset _pointerInCanvas(Offset globalPosition) {
    final canvasBox = _canvasGestureDetectorKey.currentContext
        ?.findRenderObject();
    if (canvasBox is! RenderBox || !canvasBox.attached) return globalPosition;
    final local = canvasBox.globalToLocal(globalPosition);
    return canvasBox.localToGlobal(
      Offset(local.dx, local.dy.clamp(0.0, canvasBox.size.height)),
    );
  }

  /// How far to scroll this step, in screen pixels (positive is down),
  /// for a drag pointer at [globalPosition]: faster nearer the edge, and
  /// never past the first or last page.
  double _autoScrollDistance(Offset globalPosition) {
    final canvasBox = _canvasGestureDetectorKey.currentContext
        ?.findRenderObject();
    if (canvasBox is! RenderBox || !canvasBox.attached) return 0;
    final view = canvasBox.size;
    final y = canvasBox.globalToLocal(globalPosition).dy;
    final zone = (view.height * 0.12).clamp(40.0, 100.0);

    double distance;
    if (y < zone) {
      distance = -autoScrollMaxStep * ((zone - y) / zone).clamp(0.2, 1.0);
    } else if (y > view.height - zone) {
      distance =
          autoScrollMaxStep *
          ((y - (view.height - zone)) / zone).clamp(0.2, 1.0);
    } else {
      return 0;
    }

    double? canvasY(int pageIndex, double pageY) {
      final box = coreInfo.pages[pageIndex].renderBox;
      if (box == null || !box.attached) return null;
      return canvasBox.globalToLocal(box.localToGlobal(Offset(0, pageY))).dy;
    }

    if (distance < 0) {
      // Stop when the first page's top reaches the top of the canvas.
      final firstTop = canvasY(0, 0);
      if (firstTop != null) distance = max(distance, min(0.0, firstTop));
    } else {
      // Stop when the last page's bottom reaches the bottom.
      final last = coreInfo.pages.length - 1;
      final lastBottom = canvasY(last, coreInfo.pages[last].size.height);
      if (lastBottom != null) {
        distance = min(distance, max(0.0, lastBottom - view.height));
      }
    }
    return distance.abs() < 0.5 ? 0 : distance;
  }

  void _autoScrollStep() {
    final item = _autoScrollItem, pointer = _autoScrollPointer;
    if (!mounted || item == null || pointer == null) return _stopAutoScroll();
    final distance = _autoScrollDistance(pointer);
    if (distance == 0) return _stopAutoScroll();

    // First catch up with the scrolling so far (now laid out): put the
    // item back under the pointer, as it was when scrolling started.
    final follow = _pointerInCanvas(pointer);
    switch (item) {
      case final EditorImage image:
        final top = _topUnderPointer(image.pageIndex, follow);
        if (top == null) return _stopAutoScroll();
        setState(() {
          image.dstRect = _withTopOnPage(
            image.dstRect,
            top,
            coreInfo.pages[image.pageIndex].size,
          );
        });
        onDragImage(image, follow);
      case final EditorTextBox textBox:
        final top = _topUnderPointer(textBox.pageIndex, follow);
        if (top == null) return _stopAutoScroll();
        setState(() {
          textBox.rect = _withTopOnPage(
            textBox.rect,
            top,
            coreInfo.pages[textBox.pageIndex].size,
          );
        });
        onDragTextBox(textBox, follow);
      default:
        // A lasso selection: replaying the pointer where it is moves the
        // selection by however far the page has scrolled under it.
        onDrawUpdate(ScaleUpdateDetails(focalPoint: pointer));
    }

    // Then scroll a little more.
    _transformationController.value = _transformationController.value.clone()
      ..leftTranslateByDouble(0, -distance, 0, 1);
  }

  /// The top, on page [pageIndex], that puts the dragged item where it was
  /// relative to [pointer] when scrolling started; null if that page isn't
  /// laid out.
  double? _topUnderPointer(int pageIndex, Offset pointer) {
    final grab = _autoScrollGrab;
    if (grab == null) return null;
    if (pageIndex < 0 || pageIndex >= coreInfo.pages.length) return null;
    final box = coreInfo.pages[pageIndex].renderBox;
    if (box == null || !box.attached) return null;
    return box.globalToLocal(pointer + grab).dy;
  }

  /// [rect] with its top at [top], keeping at least 5% of it on the page,
  /// as dragging a picture or text box does.
  static Rect _withTopOnPage(Rect rect, double top, Size pageSize) {
    final fivePercent = min(pageSize.width * 0.05, pageSize.height * 0.05);
    top = top
        .clamp(fivePercent - rect.height, pageSize.height - fivePercent)
        .toDouble();
    return Offset(rect.left, top) & rect.size;
  }

  void _noteDragPageChange(Object item, int fromIndex, int toIndex) {
    final startIndex = _dragStartPageIndex.putIfAbsent(item, () => fromIndex);
    // Back where it started: nothing to remember.
    if (startIndex == toIndex) _dragStartPageIndex.remove(item);
  }

  void onMoveImage(EditorImage image, Rect offset) {
    // Dragging may have moved it to another page on the way.
    final prevPageIndex = _dragStartPageIndex.remove(image) ?? image.pageIndex;

    history.recordChange(
      HistoricMove(
        pageIndex: image.pageIndex,
        prevPageIndex: prevPageIndex,
        strokes: [],
        images: [image],
        offset: offset,
      ),
    );
    // setState to update undo button
    setState(() {});
    autosaveAfterDelay();
  }

  /// Turns [image] a quarter turn clockwise about its centre.
  void onRotateImage(EditorImage image) {
    final previousQuarterTurns = image.quarterTurns;
    final previousRect = image.dstRect;
    image.rotateClockwise();
    history.recordChange(
      HistoricImageRotate(
        image: image,
        previousQuarterTurns: previousQuarterTurns,
        previousRect: previousRect,
        quarterTurns: image.quarterTurns,
        rect: image.dstRect,
      ),
    );
    setState(() {});
    autosaveAfterDelay();
  }

  void onDeleteImage(EditorImage image) {
    history.recordChange(HistoricDelete(strokes: [], images: [image]));
    setState(() {
      coreInfo.pages[image.pageIndex].images.remove(image);
    });
    autosaveAfterDelay();
  }

  /// Records a text box that was dragged or resized in select mode,
  /// moving it to another page if it was dropped over a page break.
  void onMoveTextBox(EditorTextBox textBox, Rect offset) {
    // Dragging may have moved it to another page on the way.
    final prevPageIndex =
        _dragStartPageIndex.remove(textBox) ?? textBox.pageIndex;

    history.recordChange(
      HistoricMove(
        pageIndex: textBox.pageIndex,
        prevPageIndex: prevPageIndex,
        strokes: const [],
        images: const [],
        textBoxes: [textBox],
        offset: offset,
      ),
    );
    setState(() {});
    autosaveAfterDelay();
  }

  /// In text mode, a tap on a page outside any text box.
  ///
  /// If a text box is being edited, this just stops editing it.
  /// Otherwise it creates a new text box at [position] and focuses it.
  void onTapPageForText(int pageIndex, Offset position) {
    if (coreInfo.readOnly) return;

    final focused = _focusedTextBox();
    if (focused != null) {
      focused.quill.focusNode.unfocus();
      return;
    }

    final page = coreInfo.pages[pageIndex];
    final width = min(
      EditorTextBox.defaultWidth,
      max(EditorTextBox.minWidth, page.size.width - position.dx),
    );
    final textBox = EditorTextBox(
      pageIndex: pageIndex,
      rect: Rect.fromLTWH(
        position.dx.clamp(0, page.size.width - width).toDouble(),
        // Put the first line of text where the tap was.
        (position.dy - EditorTextBox.minHeight / 2)
            .clamp(0, page.size.height - EditorTextBox.minHeight)
            .toDouble(),
        width,
        EditorTextBox.minHeight,
      ),
    );
    listenToTextBox(textBox);
    setState(() => page.textBoxes.add(textBox));

    // Focus once the box is on screen.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      textBox.quill.focusNode.requestFocus();
      quillFocus.value = textBox.quill;
      _keepCaretVisible();
    });
  }

  /// Space to leave between the text cursor and the canvas's edges.
  static const _caretMargin = 24.0;

  /// Whether [_keepCaretVisible] is waiting for the next layout. Scrolling
  /// twice for one layout would go twice as far as needed.
  var _keepCaretVisiblePending = false;

  /// After the next layout, scrolls just enough to show the text cursor of
  /// the text box being edited, e.g. when the on-screen keyboard opens
  /// over it. Does nothing if the cursor is already in view.
  void _keepCaretVisible() {
    if (_keepCaretVisiblePending) return;
    _keepCaretVisiblePending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _keepCaretVisiblePending = false;
      if (!mounted) return;
      final textBox = _focusedTextBox();
      if (textBox == null) return;
      final caret = globalTypingRect(textBox);
      final canvasBox = _canvasGestureDetectorKey.currentContext
          ?.findRenderObject();
      if (caret == null || canvasBox is! RenderBox || !canvasBox.attached) {
        return;
      }

      final top = canvasBox.globalToLocal(caret.topLeft).dy;
      final bottom = canvasBox.globalToLocal(caret.bottomRight).dy;
      final viewHeight = canvasBox.size.height;
      final double dy;
      if (top < _caretMargin || bottom - top > viewHeight - 2 * _caretMargin) {
        dy = _caretMargin - top;
      } else if (bottom > viewHeight - _caretMargin) {
        dy = viewHeight - _caretMargin - bottom;
      } else {
        return;
      }
      if (dy.abs() < 0.5) return;
      _transformationController.value = _transformationController.value.clone()
        ..leftTranslateByDouble(0, dy, 0, 1);
    });
  }

  /// Whether the search bar is showing in place of the title.
  var _searching = false;

  /// Whether the search field takes the focus when it shows. Not when the
  /// note is opened from a search of all notes: the keyboard would cover
  /// the match.
  var _searchAutofocus = true;
  final _searchController = TextEditingController();
  final _searchFocusNode = FocusNode(debugLabel: 'Text box search');

  /// [TextBoxSearchMatch]es and [PageTextSearchMatch]es, in page order.
  List<Object> _searchMatches = const [];
  var _searchIndex = -1;

  void openSearch() {
    if (_searching) {
      _searchFocusNode.requestFocus();
      _searchController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _searchController.text.length,
      );
      return;
    }
    setState(() {
      _searching = true;
      _searchAutofocus = true;
    });
  }

  void closeSearch() {
    CanvasTextBox.searchMatch.value = null;
    PageSearchHighlight.match.value = null;
    setState(() {
      _searching = false;
      _searchController.clear();
      _searchMatches = const [];
      _searchIndex = -1;
    });
  }

  /// Every place [query] appears in a text box, in reading order:
  /// page by page, then top to bottom and left to right on the page.
  /// Case is ignored.
  @visibleForTesting
  List<TextBoxSearchMatch> findInTextBoxes(String query) {
    final needle = query.toLowerCase();
    if (needle.isEmpty) return const [];
    final matches = <TextBoxSearchMatch>[];
    for (final page in coreInfo.pages) {
      final boxes = [...page.textBoxes]
        ..sort((a, b) {
          final byTop = a.rect.top.compareTo(b.rect.top);
          return byTop != 0 ? byTop : a.rect.left.compareTo(b.rect.left);
        });
      for (final textBox in boxes) {
        final text = textBox.quill.controller.document
            .toPlainText()
            .toLowerCase();
        var start = text.indexOf(needle);
        while (start >= 0) {
          matches.add(
            TextBoxSearchMatch(
              textBox: textBox,
              start: start,
              end: start + needle.length,
            ),
          );
          start = text.indexOf(needle, start + needle.length);
        }
      }
    }
    return matches;
  }

  /// Every place [query] appears in the note: in text boxes and in text
  /// recognised by OCR (handwriting, PDFs, pictures), in reading order.
  @visibleForTesting
  List<Object> findInNote(String query) {
    final needle = query.toLowerCase();
    if (needle.isEmpty) return const [];
    final matches = <({Object match, int page, Rect rect})>[
      for (final match in findInTextBoxes(query))
        (match: match, page: match.textBox.pageIndex, rect: match.textBox.rect),
    ];
    for (var pageIndex = 0; pageIndex < coreInfo.pages.length; pageIndex++) {
      for (final line in coreInfo.pages[pageIndex].ocr?.lines ?? const []) {
        final text = line.text.toLowerCase();
        var start = text.indexOf(needle);
        while (start >= 0) {
          final match = PageTextSearchMatch(
            pageIndex: pageIndex,
            line: line,
            start: start,
            end: start + needle.length,
          );
          matches.add((match: match, page: pageIndex, rect: match.rect));
          start = text.indexOf(needle, start + needle.length);
        }
      }
    }
    // Stable sort: matches inside one text box keep their order.
    final indexed = matches.indexed.toList()
      ..sort((a, b) {
        final x = a.$2, y = b.$2;
        if (x.page != y.page) return x.page.compareTo(y.page);
        if (x.rect.top != y.rect.top) return x.rect.top.compareTo(y.rect.top);
        if (x.rect.left != y.rect.left) {
          return x.rect.left.compareTo(y.rect.left);
        }
        return a.$1.compareTo(b.$1);
      });
    return [for (final (_, m) in indexed) m.match];
  }

  static int _pageOfMatch(Object match) => switch (match) {
    final TextBoxSearchMatch m => m.textBox.pageIndex,
    final PageTextSearchMatch m => m.pageIndex,
    _ => 0,
  };

  void _onSearchChanged(String query) {
    final matches = findInNote(query);
    // Start from the first match on or after the page being looked at.
    final page = currentPageIndex;
    var index = matches.indexWhere((m) => _pageOfMatch(m) >= page);
    if (index < 0 && matches.isNotEmpty) index = 0;
    setState(() {
      _searchMatches = matches;
      _searchIndex = index;
    });
    _showSearchMatch();
  }

  /// Goes to the next match, or the previous one if [forward] is false,
  /// wrapping around at the ends.
  void stepSearch({bool forward = true}) {
    if (_searchMatches.isEmpty) return;
    final count = _searchMatches.length;
    setState(() {
      _searchIndex = (_searchIndex + (forward ? 1 : -1)) % count;
      if (_searchIndex < 0) _searchIndex += count;
    });
    _showSearchMatch();
  }

  void _showSearchMatch() {
    if (_searchIndex < 0 || _searchIndex >= _searchMatches.length) {
      CanvasTextBox.searchMatch.value = null;
      PageSearchHighlight.match.value = null;
      return;
    }
    switch (_searchMatches[_searchIndex]) {
      case final TextBoxSearchMatch match:
        PageSearchHighlight.match.value = null;
        CanvasTextBox.searchMatch.value = match;
        _scrollToRect(match.textBox.pageIndex, () => match.textBox.rect);
      case final PageTextSearchMatch match:
        CanvasTextBox.searchMatch.value = null;
        PageSearchHighlight.match.value = match;
        _scrollToRect(match.pageIndex, () => match.rect);
    }
  }

  /// Scrolls (keeping the zoom) so [getRect], on page [pageIndex], is on
  /// screen, unless it already is.
  void _scrollToRect(
    int pageIndex,
    Rect Function() getRect, {
    bool retry = true,
  }) {
    if (!mounted) return;
    if (pageIndex < 0 || pageIndex >= coreInfo.pages.length) return;
    final pageBox = coreInfo.pages[pageIndex].renderBox;
    final canvasBox = _canvasGestureDetectorKey.currentContext
        ?.findRenderObject();
    if (pageBox == null ||
        !pageBox.attached ||
        canvasBox is! RenderBox ||
        !canvasBox.attached) {
      // The page isn't laid out (e.g. far off screen): jump to it first.
      if (!retry) return;
      CanvasGestureDetector.scrollToPage(
        pageIndex: pageIndex,
        pages: coreInfo.pages,
        screenWidth: MediaQuery.sizeOf(context).width,
        transformationController: _transformationController,
      );
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _scrollToRect(pageIndex, getRect, retry: false),
      );
      return;
    }

    final topLeft = canvasBox.globalToLocal(
      pageBox.localToGlobal(getRect().topLeft),
    );
    final bottomRight = canvasBox.globalToLocal(
      pageBox.localToGlobal(getRect().bottomRight),
    );
    final view = canvasBox.size;
    var dx = 0.0, dy = 0.0;
    if (topLeft.dy < view.height * 0.1 || topLeft.dy > view.height * 0.7) {
      dy = view.height / 3 - topLeft.dy;
    }
    if (topLeft.dx < 0 || bottomRight.dx > view.width) {
      final boxWidth = bottomRight.dx - topLeft.dx;
      dx = boxWidth < view.width
          ? (view.width - boxWidth) / 2 - topLeft.dx
          : 16 - topLeft.dx;
    }
    if (dx == 0 && dy == 0) return;
    _transformationController.value = _transformationController.value.clone()
      ..leftTranslateByDouble(dx, dy, 0, 1);
  }

  Widget _searchField(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): closeSearch,
        const SingleActivator(LogicalKeyboardKey.enter, shift: true): () =>
            stepSearch(forward: false),
        const SingleActivator(LogicalKeyboardKey.enter): stepSearch,
        const SingleActivator(LogicalKeyboardKey.numpadEnter): stepSearch,
      },
      child: TextField(
        controller: _searchController,
        focusNode: _searchFocusNode,
        autofocus: _searchAutofocus,
        decoration: InputDecoration(
          border: InputBorder.none,
          hintText: t.editor.search.hint,
        ),
        textInputAction: TextInputAction.search,
        onChanged: _onSearchChanged,
        onSubmitted: (_) {
          stepSearch();
          _searchFocusNode.requestFocus();
        },
      ),
    );
  }

  List<Widget> _searchActions() {
    final hasQuery = _searchController.text.isNotEmpty;
    return [
      if (hasQuery)
        Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text(
              _searchMatches.isEmpty
                  ? t.editor.search.noMatches
                  : t.editor.search.matchCount(
                      current: _searchIndex + 1,
                      total: _searchMatches.length,
                    ),
            ),
          ),
        ),
      IconButton(
        icon: const Icon(Icons.keyboard_arrow_up),
        tooltip: t.editor.search.previous,
        onPressed: _searchMatches.isEmpty
            ? null
            : () => stepSearch(forward: false),
      ),
      IconButton(
        icon: const Icon(Icons.keyboard_arrow_down),
        tooltip: t.editor.search.next,
        onPressed: _searchMatches.isEmpty ? null : stepSearch,
      ),
      IconButton(
        icon: const Icon(Icons.close),
        tooltip: t.editor.search.close,
        onPressed: closeSearch,
      ),
    ];
  }

  /// Esc on desktop: leaves the current tool (e.g. stops editing a text
  /// box) and switches to the select tool. Pressed again in select mode,
  /// it clears the selection.
  ///
  /// Returns false, doing nothing, while a dialog or menu is open or the
  /// search field has focus, since Esc closes those.
  bool escapeToSelect() {
    if (!mounted || coreInfo.readOnly) return false;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    if (_searchFocusNode.hasFocus) return false;

    if (currentTool is Select) {
      Select.currentSelect.unselect();
      CanvasImage.activeListener.notifyListenersPlease();
      setState(() {});
      return true;
    }

    // Stop editing a text box or the title.
    _focusedTextBox()?.quill.focusNode.unfocus();
    quillFocus.value = null;
    final focus = FocusManager.instance.primaryFocus;
    if (focus?.context?.findAncestorStateOfType<EditableTextState>() != null ||
        focus?.context?.widget is EditableText) {
      focus!.unfocus();
    }

    setState(() => currentTool = Select.currentSelect);
    return true;
  }

  /// Switches to text mode and starts editing [textBox],
  /// e.g. after it was double-tapped in select mode.
  void editTextBox(EditorTextBox textBox) {
    if (coreInfo.readOnly) return;
    setState(() {
      Select.currentSelect.unselect();
      currentTool = Tool.textEditing;
    });
    // Focus once the box is editable.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      textBox.quill.controller.moveCursorToEnd();
      textBox.quill.focusNode.requestFocus();
      quillFocus.value = textBox.quill;
      _keepCaretVisible();
    });
  }

  /// The text box whose handwriting pad is open. It's kept while it has no
  /// focus, even if it's empty.
  EditorTextBox? _writingTextBox;

  /// Opens a pad to write in by hand, and puts the writing in [textBox] as
  /// text, at its cursor.
  Future<void> writeInTextBox(EditorTextBox textBox) async {
    if (coreInfo.readOnly || !HandwritingPad.isSupported) return;
    if (_writingTextBox != null) return;
    _writingTextBox = textBox;
    final String? text;
    try {
      text = await HandwritingPad.show(context);
    } finally {
      _writingTextBox = null;
    }
    if (!mounted) return;

    if (text != null) {
      final controller = textBox.quill.controller;
      final existing = controller.document.toPlainText();
      final end = controller.selection.end.clamp(0, existing.length - 1);
      final start = controller.selection.start.clamp(0, end);
      final inserted = HandwritingReader.spaced(text, existing, start, end);
      controller.replaceText(
        start,
        end - start,
        inserted,
        TextSelection.collapsed(offset: start + inserted.length),
      );
    }

    // Keep editing the box, so another pen tap writes more.
    textBox.quill.focusNode.requestFocus();
    quillFocus.value = textBox.quill;
    if (text == null) return;
    // Focusing it opens the keyboard, which is in the way of a pen.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
    });
  }

  EditorTextBox? _focusedTextBox() {
    for (final page in coreInfo.pages) {
      for (final textBox in page.textBoxes) {
        if (textBox.quill.focusNode.hasFocus) return textBox;
      }
    }
    return null;
  }

  /// Puts [textBox] back on its page if it was removed, e.g. for being
  /// empty, so undo and redo can change its text.
  void _restoreTextBox(EditorTextBox textBox) {
    createPage(textBox.pageIndex);
    final page = coreInfo.pages[textBox.pageIndex];
    if (!page.textBoxes.contains(textBox)) page.textBoxes.add(textBox);
  }

  /// Empty text boxes are removed once they're no longer being edited.
  void _removeTextBoxIfEmptyAndUnfocused(EditorTextBox textBox) {
    if (!textBox.isEmpty || textBox.quill.focusNode.hasFocus) return;
    if (textBox == _writingTextBox) return;
    if (textBox.pageIndex < 0 || textBox.pageIndex >= coreInfo.pages.length) {
      return;
    }
    final page = coreInfo.pages[textBox.pageIndex];
    if (!page.textBoxes.remove(textBox)) return;
    if (quillFocus.value == textBox.quill) quillFocus.value = null;
    removeExcessPages();
    if (mounted) setState(() {});
  }

  /// Records [textBox]'s text changes in the history and tracks its focus.
  void listenToTextBox(EditorTextBox textBox) {
    final quill = textBox.quill;
    quill.changeSubscription?.cancel();
    quill.changeSubscription = quill.controller.changes.listen((event) {
      final undoRedoButtonsNeedUpdating = !history.canUndo || history.canRedo;
      _addQuillChangeToHistory(textBox: textBox, event: event);
      createPage(textBox.pageIndex); // create empty last page
      if (undoRedoButtonsNeedUpdating) {
        setState(() {});
      }
      _keepCaretVisible();
      autosaveAfterDelay();
    });
    quill.focusNode.addListener(() => _onTextBoxFocusChange(textBox));
  }

  void _onTextBoxFocusChange(EditorTextBox textBox) {
    if (textBox.quill.focusNode.hasFocus) {
      quillFocus.value = textBox.quill;
    } else {
      _removeTextBoxIfEmptyAndUnfocused(textBox);
    }
  }

  void _addQuillChangeToHistory({
    required EditorTextBox textBox,
    required flutter_quill.DocChange event,
  }) {
    final quill = textBox.quill;
    final eventWasUndo = quill.controller.hasRedo;
    if (eventWasUndo) return;

    // the change subscription sometimes fires multiple times for the same change
    // so compare the "before" of each change to merge them
    if (history.canUndo && !history.canRedo) {
      final lastChange = history.peekUndo();
      if (lastChange is HistoricQuillChange &&
          lastChange.textBox == textBox &&
          lastChange.quillChange.before == event.before) {
        // Remove the last change, to be replaced.
        // This only pops it from the list; [this.undo] is not called.
        history.undo();
      }
    }

    history.recordChange(
      HistoricQuillChange(textBox: textBox, quillChange: event),
    );
  }

  void _refreshCurrentNote() async {
    if (coreInfo.readOnlyReason != .watchingServer) return;
    if (!stows.loggedIn) return;

    final relativeFilePath = coreInfo.filePath;
    assert(relativeFilePath.isNotEmpty, 'Cannot refresh unnamed file');
    final syncFile = await SaberSyncFile.relative(
      relativeFilePath + Editor.extension,
    );

    final bestFile = await SaberSyncInterface.getBestFile(
      syncFile,
      onLocalFileNotFound: .local,
      onEqualFiles: .local,
      preferCache: false,
    );
    if (bestFile != .remote) return;

    late final StreamSubscription<SaberSyncFile> subscription;
    void listener(SaberSyncFile transferred) {
      if (transferred != syncFile) return;
      subscription.cancel();
      _loadCoreInfo(relativeFilePath)
          .then((_) => coreInfo.readOnlyReason = .watchingServer);
    }

    subscription = syncer.downloader.transferStream.listen(listener);

    await syncer.downloader.enqueue(syncFile: syncFile);
    syncer.downloader.bringToFront(syncFile);
  }

  /// Text recognised by OCR hasn't been saved yet. OCR isn't an undoable
  /// change, so the history doesn't track it.
  var _ocrDirty = false;
  Timer? _ocrTimer;
  var _ocrRunning = false, _ocrAgain = false, _ocrErrorShown = false;

  /// OCR is off in widget tests unless a test turns it on.
  @visibleForTesting
  static var ocrInTests = false;

  /// Recognises the text on changed pages, after [delay], in the
  /// background. Called after each save and when a note is opened.
  void _scheduleOcr({Duration delay = const Duration(seconds: 3)}) {
    if (!stows.ocrEnabled.value || coreInfo.readOnly) return;
    if (isThisATest && !ocrInTests) return;
    _ocrTimer?.cancel();
    _ocrTimer = Timer(delay, () => unawaited(runOcr()));
  }

  /// Recognises the text on every page that changed since it was last
  /// recognised, one page at a time, then saves it with the note.
  @visibleForTesting
  Future<void> runOcr() async {
    if (_ocrRunning) {
      _ocrAgain = true;
      return;
    }
    _ocrRunning = true;
    try {
      if (await NativeOcr.crashedLastTime()) {
        // Don't crash again on the same page: turn OCR off and say why.
        stows.ocrEnabled.value = false;
        log.severe('Saber crashed during OCR last time; turned OCR off');
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(t.editor.ocr.turnedOffAfterCrash)),
          );
        }
        return;
      }
      final runner = PageOcrRunner(coreInfo);
      final engine = await runner.preferredEngine();
      var changed = false;
      for (var i = 0; i < coreInfo.pages.length; i++) {
        if (!mounted) return;
        final page = coreInfo.pages[i];
        if (!PageOcrRunner.isStale(page, engine)) continue;
        // Wait while the user is drawing.
        while (Pen.currentStroke != null && mounted) {
          await Future.delayed(const Duration(milliseconds: 500));
        }
        if (!mounted || i >= coreInfo.pages.length) return;
        final result = await runner.run(i, engine);
        if (!mounted || i >= coreInfo.pages.length) return;
        // Skip it if the page changed while it was being read.
        final current = coreInfo.pages[i];
        if (!identical(current, page) ||
            PageOcr.signatureOf(current) != result.signature) {
          _ocrAgain = true;
          continue;
        }
        current.ocr = result;
        changed = true;
      }
      if (changed && mounted) {
        if (history.isCurrentStateSaved) {
          // Nothing else to save: keep the text aside rather than saving
          // (and so updating) a note that wasn't changed.
          await OcrCache.save(coreInfo);
        } else {
          _ocrDirty = true;
          autosaveAfterDelay();
        }
      }
    } catch (e, st) {
      log.warning('OCR failed: $e', e, st);
      if (mounted && !_ocrErrorShown && e is ClaudeOcrException) {
        _ocrErrorShown = true;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(t.editor.ocr.claudeFailed(error: e.message))),
        );
      }
    } finally {
      _ocrRunning = false;
      if (_ocrAgain && mounted) {
        _ocrAgain = false;
        _scheduleOcr();
      }
    }
  }

  void autosaveAfterDelay() {
    if (history.isCurrentStateSaved && !_ocrDirty) {
      return cancelAutosaveAndMarkSaved();
    }

    late final void Function() callback;

    void startTimer() {
      _delayedSaveTimer?.cancel();
      if (stows.autosaveDelay.value < 0) return;
      _delayedSaveTimer = Timer(
        Duration(milliseconds: stows.autosaveDelay.value),
        callback,
      );
    }

    callback = () {
      if (Pen.currentStroke != null) {
        // don't save yet if the pen is currently drawing
        startTimer();
        return;
      }
      saveToFile();
    };

    savingState.value = .waitingToSave;
    startTimer();
  }

  void cancelAutosaveAndMarkSaved() {
    _delayedSaveTimer?.cancel();
    savingState.value = .saved;
    history.markLastChangeAsSaved();
  }

  Future<void> saveToFile() async {
    if (coreInfo.readOnly) return;

    switch (savingState.value) {
      case .saved:
        // avoid saving if nothing has changed
        return;
      case .saving:
        // avoid saving if already saving
        log.warning('saveToFile() called while already saving');
        return;
      case .waitingToSave:
        // continue
        _delayedSaveTimer?.cancel();
        savingState.value = .saving;
    }
    if (history.isCurrentStateSaved && !_ocrDirty) {
      return cancelAutosaveAndMarkSaved();
    }

    await _renameFileNow();

    final filePath = coreInfo.filePath + Editor.extension;
    // Notes from before creation dates were kept: the file's own date.
    coreInfo.created ??= NoteDates.fileCreated(filePath) ?? DateTime.now();
    final Uint8List bson;
    final OrderedAssetCache assets;
    coreInfo.assetCache.allowRemovingAssets = false;
    final hadOcrChanges = _ocrDirty;
    _ocrDirty = false;
    try {
      (bson, assets) = coreInfo.saveToBinary(
        currentPageIndex: currentPageIndex,
      );
    } finally {
      coreInfo.assetCache.allowRemovingAssets = true;
    }
    try {
      // Assets first, so a synced note never refers to a missing one.
      await FileManager.writeNoteAssets(filePath, assets);
      await FileManager.writeFile(filePath, bson, awaitWrite: true);
      savingState.value = .saved;
      history.markLastChangeAsSaved();
      // Any text recognised before is in the note now.
      unawaited(OcrCache.forget(coreInfo.filePath));
      _scheduleOcr();
    } catch (e, st) {
      log.severe('Failed to save file: $e', e, st);
      savingState.value = .waitingToSave;
      _ocrDirty |= hadOcrChanges;
      if (kDebugMode) rethrow;
      return;
    }

    if (!mounted) return;
    final page = coreInfo.pages.first;
    final previewHeight = page.previewHeight(lineHeight: coreInfo.lineHeight);
    final thumbnailSize = Size(720, 720 * previewHeight / page.size.width);
    final thumbnail = await EditorExporter.screenshotPage(
      coreInfo: coreInfo,
      pageIndex: 0,
      rasterizeAllStrokes: true,
      targetSize: thumbnailSize,
      cropHeight: previewHeight,
      pixelRatio: 1,
    );
    final thumbnailPng = await thumbnail.toByteData(format: .png);
    thumbnail.dispose();
    await FileManager.writeFileIfChanged(
      // Note that this ends with .sbn2.p
      '$filePath.p',
      thumbnailPng!.buffer.asUint8List(),
    );
  }

  late final _filenameFormKey = GlobalKey<FormState>();
  late final filenameTextEditingController = TextEditingController();
  Timer? _renameTimer;
  void renameFile([String? _]) {
    _renameTimer?.cancel();
    _renameTimer = Timer(const Duration(seconds: 5), _renameFileNow);
  }

  Future<void> _renameFileNow() async {
    final newName = filenameTextEditingController.text.trim();
    if (newName == coreInfo.fileName) return;

    if (_filenameFormKey.currentState?.validate() ??
        _validateFilenameTextField(newName) == null) {
      coreInfo.filePath = await FileManager.moveFile(
        coreInfo.filePath + Editor.extension,
        newName.trim() + Editor.extension,
      );
      coreInfo.filePath = coreInfo.filePath.substring(
        0,
        coreInfo.filePath.lastIndexOf(Editor.extension),
      );
      needsNaming = false;
    }

    final actualName = coreInfo.fileName;
    if (actualName != newName) {
      // update text field if renamed differently
      filenameTextEditingController.value = filenameTextEditingController.value
          .copyWith(
            text: actualName,
            selection: TextSelection.fromPosition(
              TextPosition(offset: actualName.length),
            ),
            composing: TextRange.empty,
          );
    }
  }

  String? _validateFilenameTextField(String? newName) {
    if (newName == null) return null;
    return FileManager.validateFilename(newName);
  }

  /// Prompts the user to pick photos from their device.
  /// Returns the number of photos picked.
  ///
  /// If [photoInfos] is provided, it will be used instead of the file picker.
  /// Adds pictures to the note, picking them with a file picker if
  /// [photoInfos] isn't given.
  ///
  /// They go in the middle of the current page, or with their top left at
  /// [at] if given (each one a little lower and to the right of the one
  /// before).
  Future<int> _pickPhotos(
    List<_PhotoInfo>? photoInfos, {
    ({int pageIndex, Offset position})? at,
  }) async {
    if (coreInfo.readOnly) return 0;

    final currentPageIndex = at?.pageIndex ?? pageMostInView;
    createPage(currentPageIndex);
    // Without [at], this is where the first picture's centre goes.
    var nextTopLeft =
        at?.position ??
        coreInfo.pages[currentPageIndex].size.center(Offset.zero);
    Rect nextDstRect() {
      // Width and height 0: the picture sets its own size when it loads.
      final rect = Rect.fromLTWH(nextTopLeft.dx, nextTopLeft.dy, 0, 0);
      nextTopLeft += const Offset(20, 20);
      return rect;
    }

    photoInfos ??= await _pickPhotosFromUser();
    if (photoInfos.isEmpty) return 0;

    /// Some Android platforms allow selecting a pdf here.
    /// Tell user to use the Import PDF function instead.
    var triedToPickPdf = false;

    final images = <EditorImage>[];
    for (final _PhotoInfo photoInfo in photoInfos) {
      if (photoInfo.extension.toLowerCase() == '.pdf') {
        triedToPickPdf = true;
        continue;
      } else if (photoInfo.extension.toLowerCase() == '.svg') {
        images.add(
          SvgEditorImage(
            id: coreInfo.nextImageId++,
            svgString: utf8.decode(photoInfo.bytes),
            svgFile: null,
            pageIndex: currentPageIndex,
            pageSize: coreInfo.pages[currentPageIndex].size,
            onMoveImage: onMoveImage,
            onDeleteImage: onDeleteImage,
            onMiscChange: autosaveAfterDelay,
            onLoad: () => setState(() {}),
            assetCache: coreInfo.assetCache,
            dstRect: nextDstRect(),
          )..placeCentered = at == null,
        );
      } else {
        images.add(
          PngEditorImage(
            id: coreInfo.nextImageId++,
            extension: photoInfo.extension,
            imageProvider: MemoryImage(photoInfo.bytes),
            pageIndex: currentPageIndex,
            pageSize: coreInfo.pages[currentPageIndex].size,
            onMoveImage: onMoveImage,
            onDeleteImage: onDeleteImage,
            onMiscChange: autosaveAfterDelay,
            onLoad: () => setState(() {}),
            assetCache: coreInfo.assetCache,
            dstRect: nextDstRect(),
          )..placeCentered = at == null,
        );
      }
    }

    if (images.isNotEmpty && mounted) {
      // Rebuild now, so the pictures show without touching the page.
      setState(() {
        // use the Select tool so that the user can move the new image
        currentTool = Select.currentSelect;

        history.recordChange(HistoricAdd(strokes: const [], images: images));
        createPage(currentPageIndex);
        coreInfo.pages[currentPageIndex].images.addAll(images);
      });
      autosaveAfterDelay();
    }

    if (triedToPickPdf && mounted) {
      await showDialog(
        context: context,
        builder: (context) => AdaptiveAlertDialog(
          title: Text(t.editor.photoPdfError.title),
          content: Text(t.editor.photoPdfError.message),
          actions: [
            CupertinoDialogAction(
              child: Text(t.common.done),
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
        ),
      );
    }

    return images.length;
  }

  /// The page that fills the most of the canvas, e.g. a new page scrolled
  /// into view under the bottom of the one before. [currentPageIndex] is
  /// the page at the top of the screen instead.
  int get pageMostInView {
    final canvasBox = _canvasGestureDetectorKey.currentContext
        ?.findRenderObject();
    if (canvasBox is! RenderBox || !canvasBox.attached) {
      return currentPageIndex;
    }
    final view = Offset.zero & canvasBox.size;
    var best = currentPageIndex;
    var bestArea = 0.0;
    for (var i = 0; i < coreInfo.pages.length; i++) {
      final box = coreInfo.pages[i].renderBox;
      if (box == null || !box.attached) continue;
      final rect = Rect.fromPoints(
        canvasBox.globalToLocal(box.localToGlobal(Offset.zero)),
        canvasBox.globalToLocal(
          box.localToGlobal(box.size.bottomRight(Offset.zero)),
        ),
      ).intersect(view);
      if (rect.isEmpty) continue;
      final area = rect.width * rect.height;
      if (area > bestArea) {
        bestArea = area;
        best = i;
      }
    }
    return best;
  }

  /// Adds a picture as the picture button does, without asking for it.
  @visibleForTesting
  Future<int> addPicture(Uint8List bytes, String extension) =>
      _pickPhotos([_PhotoInfo(bytes, extension)]);

  /// Asks for pictures: on Android, from the camera or from files;
  /// elsewhere, from files.
  Future<List<_PhotoInfo>> _pickPhotosFromUser() async {
    if (!Platform.isAndroid || isThisATest) {
      return _pickPhotosWithFilePicker();
    }
    final source = await showModalBottomSheet<_PhotoSource>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: .min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_camera),
              title: Text(t.editor.photoSource.camera),
              onTap: () => Navigator.of(context).pop(_PhotoSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library),
              title: Text(t.editor.photoSource.files),
              onTap: () => Navigator.of(context).pop(_PhotoSource.files),
            ),
          ],
        ),
      ),
    );
    switch (source) {
      case null:
        return const [];
      case _PhotoSource.files:
        return _pickPhotosWithFilePicker();
      case _PhotoSource.camera:
        return _takePhoto();
    }
  }

  /// Takes a photo with the device's camera app.
  Future<List<_PhotoInfo>> _takePhoto() async {
    try {
      final photo = await ImagePicker().pickImage(
        source: ImageSource.camera,
        // Saber shrinks big pictures anyway; this keeps the transfer small.
        maxWidth: 3000,
        maxHeight: 3000,
        imageQuality: 90,
      );
      if (photo == null) return const [];
      var extension = p.extension(photo.name);
      if (extension.isEmpty) extension = '.jpg';
      return [_PhotoInfo(await photo.readAsBytes(), extension)];
    } catch (e, st) {
      log.warning('Taking a photo failed: $e', e, st);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(t.editor.photoSource.cameraFailed)),
        );
      }
      return const [];
    }
  }

  Future<List<_PhotoInfo>> _pickPhotosWithFilePicker() async {
    final List<PlatformFile> files = await FilePicker.pickFiles(
      type: FileType.custom,
      // Taken from
      // https://github.com/brendan-duncan/image/blob/main/doc/formats.md
      // (plus .svg)
      allowedExtensions: [
        'jpg',
        'jpeg',
        'png',
        'gif',
        'tiff',
        'bmp',
        'tga',
        'ico',
        'pvrtc',
        'svg',
        'webp',
        'psd',
        'exr',
      ],
    );
    if (files.isEmpty) return const [];

    return Future.wait([
      for (final file in files)
        () async {
          final extension = p.extension(file.path ?? file.name);
          if (extension.isEmpty) return null;
          final bytes = await file.readAsBytes();
          return _PhotoInfo(bytes, extension);
        }(),
    ]).then((list) => list.nonNulls.toList());
  }

  /// Prompts the user to pick a PDF to import.
  /// Returns whether a PDF was picked.
  Future<bool> importPdf() async {
    if (coreInfo.readOnly) return false;
    if (!Editor.canRasterPdf) return false;

    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
    );
    if (file == null) return false;

    return importPdfFromFilePath(file.path!);
  }

  Future<bool> importPdfFromFilePath(String path) async {
    final pdfDocument = await coreInfo.assetCache.pdfDocumentCache.load(path);
    if (pdfDocument.pages.isEmpty) {
      return false;
    }

    // insert before the empty page
    final startPageIndex = coreInfo.pages.length - 1;
    final newPages = <EditorPage>[];

    for (final pdfPage in pdfDocument.pages) {
      assert(pdfPage.pageNumber >= 1, 'pdfrx page numbers start at 1');

      // Resize to a similar size to other pages
      final pageSize = EditorPage.normalizePageSize(
        pdfPage.width,
        pdfPage.height,
      );

      final pageIndex = coreInfo.pages.length - 1;
      final page = EditorPage(
        size: pageSize,
        backgroundImage: PdfEditorImage(
          id: coreInfo.nextImageId++,
          pdfBytes: null,
          pdfFile: File(path),
          pdfPage: pdfPage.pageNumber - 1,
          pageIndex: pageIndex,
          pageSize: pageSize,
          naturalSize: pdfPage.size,
          onMoveImage: onMoveImage,
          onDeleteImage: onDeleteImage,
          onMiscChange: autosaveAfterDelay,
          onLoad: () => setState(() {}),
          assetCache: coreInfo.assetCache,
        ),
      );
      coreInfo.pages.insert(pageIndex, page);
      newPages.add(page);
    }

    history.recordChange(
      HistoricMultiplePageInsert(pageIndex: startPageIndex, pages: newPages),
    );

    if (mounted) setState(() {});

    autosaveAfterDelay();

    return true;
  }

  /// Clipboard formats a picture can be pasted from, best first,
  /// with the file extension for each.
  ///
  /// On Windows, a copied bitmap (e.g. a screenshot) is offered as PNG.
  static const Map<SimpleFileFormat, String> _pasteFormats = {
    Formats.png: '.png',
    Formats.jpeg: '.jpeg',
    Formats.webp: '.webp',
    Formats.gif: '.gif',
    Formats.bmp: '.bmp',
    Formats.tiff: '.tiff',
    Formats.ico: '.ico',
    Formats.svg: '.svg',
  };

  /// Extensions of image files that can be pasted after being copied
  /// in a file manager.
  static const _pasteFileExtensions = {
    '.png', '.jpg', '.jpeg', '.webp', '.gif', '.bmp', '.tif', '.tiff', //
    '.ico', '.svg',
  };

  /// Pastes pictures from the clipboard (Ctrl+V or the toolbar button).
  ///
  /// Each copied item becomes at most one picture, even if the clipboard
  /// offers it in several formats. Pictures go where the page was last
  /// tapped or clicked, if that spot is still on screen.
  Future<void> paste() async {
    if (coreInfo.readOnly) return;
    // A text box or text field being edited pastes text itself.
    final editingText = _isTypingText();

    ClipboardReader? reader;
    try {
      reader = await SystemClipboard.instance?.read();
    } catch (e, st) {
      log.warning('Failed to read the clipboard', e, st);
    }

    // Something cut with Ctrl+X, in this or another note, if nothing
    // else was copied since (or there's no clipboard to check).
    if (ItemClipboard.hasItems &&
        !editingText &&
        (reader == null || await _clipboardStillHoldsCut(reader))) {
      _pasteCutItems();
      return;
    }

    final List<_PhotoInfo> photoInfos = [];
    if (reader != null) {
      try {
        for (final item in reader.items) {
          final photoInfo = await _readPastedPhoto(item);
          if (photoInfo != null) photoInfos.add(photoInfo);
        }
      } catch (e, st) {
        log.warning('Failed to read pictures from the clipboard', e, st);
      }
    }

    if (photoInfos.isEmpty) {
      if (!editingText && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(t.editor.toolbar.noPhotoToPaste)),
        );
      }
      return;
    }

    await _pickPhotos(photoInfos, at: _lastPageTapOnScreen());
  }

  static String _normalizeClipboardText(String text) =>
      text.replaceAll('\r\n', '\n').trim();

  Future<bool> _clipboardStillHoldsCut(ClipboardReader reader) async {
    final expected = ItemClipboard.clipboardText;
    if (expected == null) return true; // the clipboard couldn't be written
    try {
      if (!reader.canProvide(Formats.plainText)) return false;
      final text = await reader.readValue(Formats.plainText);
      return text != null && _normalizeClipboardText(text) == expected;
    } catch (e, st) {
      log.warning('Failed to read text from the clipboard', e, st);
      return true;
    }
  }

  /// Whether the keyboard is busy with text (a text box or a text field),
  /// so Delete, Backspace and Ctrl+X belong to it.
  bool _isTypingText() {
    if (_focusedTextBox() != null) return true;
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext == null) return false;
    return focusContext.widget is EditableText ||
        focusContext.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  /// The lasso selection, or else the active (tapped) picture or text box,
  /// in select mode.
  _SelectedItems? _selectedItems() {
    if (currentTool is! Select) return null;
    final select = Select.currentSelect;
    if (select.doneSelecting && !select.selectResult.isEmpty) {
      return _SelectedItems(
        pageIndex: select.selectResult.pageIndex,
        strokes: [...select.selectResult.strokes],
        images: [...select.selectResult.images],
        textBoxes: [...select.selectResult.textBoxes],
      );
    }

    final active = CanvasImage.activeItem;
    if (active is EditorImage &&
        active.pageIndex >= 0 &&
        active.pageIndex < coreInfo.pages.length &&
        coreInfo.pages[active.pageIndex].images.contains(active)) {
      return _SelectedItems(pageIndex: active.pageIndex, images: [active]);
    }
    if (active is EditorTextBox &&
        active.pageIndex >= 0 &&
        active.pageIndex < coreInfo.pages.length &&
        coreInfo.pages[active.pageIndex].textBoxes.contains(active)) {
      return _SelectedItems(pageIndex: active.pageIndex, textBoxes: [active]);
    }
    return null;
  }

  void _removeItems(_SelectedItems items) {
    setState(() {
      final page = coreInfo.pages[items.pageIndex];
      items.strokes.forEach(page.strokes.remove);
      items.images.forEach(page.images.remove);
      items.textBoxes.forEach(page.textBoxes.remove);
      Select.currentSelect.unselect();
      CanvasImage.activeItem = null;
      history.recordChange(
        HistoricDelete(
          strokes: items.strokes,
          images: items.images,
          textBoxes: items.textBoxes,
        ),
      );
    });
    removeExcessPages();
    autosaveAfterDelay();
  }

  /// Delete or Backspace: deletes the selected picture, text box
  /// or lasso selection.
  void deleteSelected() {
    if (coreInfo.readOnly || _isTypingText()) return;
    final items = _selectedItems();
    if (items == null) return;
    _removeItems(items);
  }

  /// The strokes in the lasso selection that could be handwriting.
  List<Stroke> _selectedHandwriting() {
    final select = currentTool;
    if (select is! Select || !select.doneSelecting) return const [];
    return select.selectResult.strokes.where(PageOcr.isTextStroke).toList();
  }

  var _convertingToText = false;

  /// Replaces the handwriting in the lasso selection with a text box in
  /// the same place. Anything that can't be read is left as it is.
  Future<void> convertSelectionToText() async {
    final strokes = _selectedHandwriting();
    if (coreInfo.readOnly || _convertingToText || strokes.isEmpty) return;
    final page = coreInfo.pages[Select.currentSelect.selectResult.pageIndex];

    void showMessage(String message) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }

    _convertingToText = true;
    final ({String text, List<Stroke> strokes}) read;
    try {
      // This also starts downloading the recogniser if it's missing.
      if (!(await NativeOcr.availability()).ink) {
        showMessage(
          Platform.isAndroid
              ? t.editor.handwriting.downloading
              : t.editor.handwriting.notInstalled,
        );
        return;
      }
      read = await HandwritingReader.read(strokes, width: page.size.width);
    } catch (e, st) {
      log.warning('Converting handwriting failed: $e', e, st);
      showMessage(t.editor.handwriting.couldNotRead);
      return;
    } finally {
      _convertingToText = false;
    }
    if (!mounted) return;
    if (read.text.isEmpty) {
      showMessage(t.editor.handwriting.couldNotRead);
      return;
    }
    // The page or its strokes may have been deleted in the meantime.
    final pageIndex = coreInfo.pages.indexOf(page);
    if (pageIndex < 0 || !read.strokes.every(page.strokes.contains)) return;

    final textBox = EditorTextBox(
      pageIndex: pageIndex,
      rect: _rectForConvertedText(
        read.text,
        PageOcr.boundsOfStrokes(read.strokes),
        page.size,
      ),
    )..quill.controller.document.insert(0, read.text);
    listenToTextBox(textBox);
    setState(() {
      read.strokes.forEach(page.strokes.remove);
      page.textBoxes.add(textBox);
      Select.currentSelect.unselect();
      history.recordChange(
        HistoricReplace(
          removed: HistoricDelete(strokes: read.strokes, images: const []),
          added: HistoricAdd(
            strokes: const [],
            images: const [],
            textBoxes: [textBox],
          ),
        ),
      );
    });
    autosaveAfterDelay();
  }

  /// Where the handwriting was, but wide enough for each line of [text],
  /// as far as the page allows.
  Rect _rectForConvertedText(String text, Rect handwriting, Size pageSize) {
    final styles = SaberQuillStyles.get(
      invert: false,
      secondary: ColorScheme.of(context).secondary,
      lineHeight: coreInfo.lineHeight,
    );
    final painter = TextPainter(
      text: TextSpan(text: text, style: styles.paragraph!.style),
      textDirection: TextDirection.ltr,
    )..layout();
    // Room for the box's border and padding, and the cursor.
    final textWidth = painter.width + 20;
    painter.dispose();
    final width = max(
      handwriting.width,
      textWidth,
    ).clamp(EditorTextBox.minWidth, pageSize.width).toDouble();
    return Rect.fromLTWH(
      handwriting.left.clamp(0, pageSize.width - width).toDouble(),
      handwriting.top
          .clamp(0, pageSize.height - EditorTextBox.minHeight)
          .toDouble(),
      width,
      EditorTextBox.minHeight,
    );
  }

  /// Ctrl+X: cuts the selected picture, text box or lasso selection,
  /// to paste with Ctrl+V, e.g. on another page.
  Future<void> cut() async {
    if (coreInfo.readOnly || _isTypingText()) return;
    final items = _selectedItems();
    if (items == null) return;
    // Kept app-wide, so they can be pasted into another note too.
    final clipped = ItemClipboard.cut(
      pageSize: coreInfo.pages[items.pageIndex].size,
      strokes: items.strokes,
      images: items.images,
      textBoxes: items.textBoxes,
    );
    _removeItems(items);
    await clipped;

    // Put the cut text (or a placeholder) on the system clipboard, both so
    // it can be pasted into other apps and so a later copy elsewhere
    // takes priority over the cut items.
    final texts = items.textBoxes
        .map((box) => box.quill.controller.document.toPlainText().trim())
        .where((text) => text.isNotEmpty);
    final text = _normalizeClipboardText(
      texts.isEmpty ? '[Saber: cut items]' : texts.join('\n\n'),
    );
    final clipboard = SystemClipboard.instance;
    if (clipboard == null) return;
    try {
      await clipboard.write([DataWriterItem()..add(Formats.plainText(text))]);
      ItemClipboard.clipboardText = text;
    } catch (e, st) {
      log.warning('Failed to write the cut text to the clipboard', e, st);
    }
  }

  /// Pastes copies of the cut items ([ItemClipboard]) where the page was
  /// last tapped (or in their old spot on the current page).
  void _pasteCutItems() {
    final clipped = ItemClipboard.paste(coreInfo);
    if (clipped == null) return;
    final cut = _SelectedItems(
      pageIndex: 0,
      strokes: clipped.strokes,
      images: clipped.images,
      textBoxes: clipped.textBoxes,
    );
    final at = _lastPageTapOnScreen();
    final pageIndex = at?.pageIndex ?? currentPageIndex;
    final offset = at == null ? Offset.zero : at.position - cut.bounds.topLeft;

    final strokes = [
      for (final stroke in cut.strokes)
        stroke
          ..pageIndex = pageIndex
          ..shift(offset),
    ];
    final images = [
      for (final image in cut.images)
        image
          ..pageIndex = pageIndex
          ..dstRect = image.dstRect.shift(offset)
          ..onMoveImage = onMoveImage
          ..onDeleteImage = onDeleteImage
          ..onMiscChange = autosaveAfterDelay,
    ];
    final textBoxes = [
      for (final textBox in cut.textBoxes)
        textBox
          ..pageIndex = pageIndex
          ..shift(offset),
    ];
    textBoxes.forEach(listenToTextBox);

    setState(() {
      createPage(pageIndex);
      final page = coreInfo.pages[pageIndex];
      page.strokes.addAll(strokes);
      page.images.addAll(images);
      page.textBoxes.addAll(textBoxes);
      history.recordChange(
        HistoricAdd(strokes: strokes, images: images, textBoxes: textBoxes),
      );
    });
    autosaveAfterDelay();
  }

  /// Reads one picture from a clipboard [item], or null if it has none.
  Future<_PhotoInfo?> _readPastedPhoto(ClipboardDataReader item) async {
    for (final MapEntry(key: format, value: formatExtension)
        in _pasteFormats.entries) {
      if (!item.canProvide(format)) continue;

      final completer = Completer<_PhotoInfo?>();
      void finish(_PhotoInfo? photoInfo) {
        if (!completer.isCompleted) completer.complete(photoInfo);
      }

      final progress = item.getFile(
        format,
        (file) async {
          try {
            final bytes = await file.readAll();
            if (bytes.isEmpty) {
              log.warning('Pasted empty file: $file ($formatExtension)');
              return finish(null);
            }
            // Trust the file name's extension only if it's an image one.
            final nameExtension = p.extension(file.fileName ?? '');
            final extension =
                _pasteFileExtensions.contains(nameExtension.toLowerCase())
                ? nameExtension
                : formatExtension;
            finish(_PhotoInfo(bytes, extension));
          } catch (e, st) {
            log.warning('Failed to read pasted $formatExtension', e, st);
            finish(null);
          }
        },
        onError: (e) {
          log.warning('Failed to read pasted $formatExtension: $e');
          finish(null);
        },
      );
      if (progress == null) continue;

      final photoInfo = await completer.future.timeout(
        const Duration(seconds: 20),
        onTimeout: () => null,
      );
      if (photoInfo != null) return photoInfo;
    }

    // An image file copied in a file manager.
    if (item.canProvide(Formats.fileUri)) {
      try {
        final uri = await item.readValue(Formats.fileUri);
        if (uri != null && uri.isScheme('file')) {
          final path = uri.toFilePath();
          final extension = p.extension(path).toLowerCase();
          if (_pasteFileExtensions.contains(extension)) {
            final bytes = await File(path).readAsBytes();
            if (bytes.isNotEmpty) return _PhotoInfo(bytes, extension);
          }
        }
      } catch (e, st) {
        log.warning('Failed to read pasted file', e, st);
      }
    }

    return null;
  }

  /// Where the page was last touched, set by [onPointerDownOnPage].
  ({int pageIndex, Offset position})? _lastPageTap;

  void onPointerDownOnPage(int pageIndex, Offset position) {
    _lastPageTap = (pageIndex: pageIndex, position: position);

    // Touching the page leaves a text field such as the note's title,
    // so keys like Delete act on the page again.
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext != null &&
        (focusContext.widget is EditableText ||
            focusContext.findAncestorWidgetOfExactType<EditableText>() !=
                null)) {
      FocusManager.instance.primaryFocus?.unfocus();
    }
  }

  /// [_lastPageTap], if that spot is still visible in the editor.
  ({int pageIndex, Offset position})? _lastPageTapOnScreen() {
    final tap = _lastPageTap;
    if (tap == null || tap.pageIndex >= coreInfo.pages.length) return null;
    final pageBox = coreInfo.pages[tap.pageIndex].renderBox;
    final editorBox = context.findRenderObject();
    if (pageBox == null || !pageBox.attached) return null;
    if (editorBox is! RenderBox || !editorBox.attached) return null;
    final onEditor = editorBox.globalToLocal(
      pageBox.localToGlobal(tap.position),
    );
    if (!(Offset.zero & editorBox.size).contains(onEditor)) return null;
    return tap;
  }

  Future exportAsPdf(BuildContext context) async {
    final pdf = await EditorExporter.generatePdf(coreInfo, context);
    final bytes = await pdf.save();
    if (!context.mounted) return;
    await FileManager.exportFile(
      '${coreInfo.fileName}.pdf',
      bytes,
      context: context,
    );
  }

  /// Exports the current note as an SBA (Saber Archive) file.
  Future exportAsSba(BuildContext context) async {
    final sba = await coreInfo.saveToSba(currentPageIndex: currentPageIndex);
    if (!context.mounted) return;
    await FileManager.exportFile(
      '${coreInfo.fileName}.sba',
      Uint8List.fromList(sba),
      context: context,
    );
  }

  /// Exports the current page as a PNG image file.
  ///
  /// This captures the canvas natively via [EditorExporter.screenshotPage],
  /// which guarantees the correct background color and omits UI elements
  /// like selection bounds or the text cursor. It computes a dynamic [pixelRatio]
  /// to ensure high quality while averting Out-Of-Memory exceptions on large canvases.
  Future exportAsPng(BuildContext context) async {
    final page = coreInfo.pages[currentPageIndex];

    const maxRasterizableSize = 3000.0;
    var targetPixelRatio = maxRasterizableSize / page.size.longestSide;
    if (targetPixelRatio > 1) targetPixelRatio = 1;

    try {
      final image = await EditorExporter.screenshotPage(
        coreInfo: coreInfo,
        pageIndex: currentPageIndex,
        rasterizeAllStrokes: true,
        pixelRatio: targetPixelRatio,
      );
      final pngBytes = await image.toByteData(format: .png);
      image.dispose();

      if (!context.mounted) return;
      await FileManager.exportFile(
        '${coreInfo.fileName}_page_${currentPageIndex + 1}.png',
        pngBytes!.buffer.asUint8List(),
        isImage: true,
        context: context,
      );
    } catch (e, st) {
      log.severe('Failed to export PNG', e, st);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = ColorScheme.of(context);
    final platform = Theme.of(context).platform;
    final isToolbarVertical =
        stows.editorToolbarAlignment.value == .left ||
        stows.editorToolbarAlignment.value == .right;

    final Widget canvasDetector = CanvasGestureDetector(
      key: _canvasGestureDetectorKey,
      filePath: coreInfo.filePath,
      isDrawGesture: isDrawGesture,
      onInteractionEnd: onInteractionEnd,
      onDrawStart: onDrawStart,
      onDrawUpdate: onDrawUpdate,
      onDrawEnd: onDrawEnd,
      onHovering: onHovering,
      onHoveringEnd: onHoveringEnd,
      onStylusButtonChanged: onStylusButtonChanged,
      updatePointerData: updatePointerData,
      undo: undo,
      redo: redo,
      pages: coreInfo.pages,
      initialPageIndex: coreInfo.initialPageIndex,
      pageBuilder: pageBuilder,
      isTextEditing: () => currentTool == Tool.textEditing,
      onPageSwipe: onPageSwipe,
      placeholderPageBuilder: (BuildContext context, int pageIndex) {
        return Canvas(
          path: coreInfo.filePath,
          page: coreInfo.pages[pageIndex],
          pageIndex: 0,
          textEditing: false,
          coreInfo: EditorCoreInfo.placeholder,
          currentStroke: null,
          currentStrokeDetectedShape: null,
          currentSelection: null,
          placeholder: true,
          setAsBackground: null,
          currentTool: currentTool,
          currentScale: double.minPositive,
        );
      },
      transformationController: _transformationController,
    );
    // The canvas shrinks when the on-screen keyboard opens.
    final Widget canvas = NotificationListener<SizeChangedLayoutNotification>(
      onNotification: (_) {
        _keepCaretVisible();
        return true;
      },
      child: SizeChangedLayoutNotifier(child: _onyxPenLayer(canvasDetector)),
    );

    final previousVersion = widget.previousVersion;
    final Widget readonlyBanner =
        previousVersion != null && coreInfo.readOnlyReason == .previousVersion
        ? PreviousVersionBanner(previousVersion)
        : ReadOnlyBanner(
            coreInfo.readOnlyReason,
            action: coreInfo.readOnlyReason == .versionTooNew
                ? showVersionTooNewDialog
                : null,
          );

    final Widget toolbar = Collapsible(
      axis: isToolbarVertical ? .horizontal : .vertical,
      collapsed:
          DynamicMaterialApp.isFullscreen &&
          !stows.editorToolbarShowInFullscreen.value,
      maintainState: true,
      child: SafeArea(
        bottom: stows.editorToolbarAlignment.value != .up,
        child: Toolbar(
          readOnly: coreInfo.readOnly,
          setTool: (tool) {
            if (tool is Eraser && currentTool is Eraser) {
              // setTool(Eraser) is a special case to toggle the eraser on/off
              tool = _lastNonEraserTool;
            }

            currentTool = tool;

            if (tool is Highlighter) {
              Highlighter.currentHighlighter = tool;
            } else if (tool is Pencil) {
              Pencil.currentPencil = tool;
            } else if (tool is Pen) {
              Pen.currentPen = tool;
            }

            if (mounted) setState(() {});
          },
          currentTool: currentTool,
          convertSelectionToText:
              HandwritingPad.isSupported && _selectedHandwriting().isNotEmpty
              ? convertSelectionToText
              : null,
          duplicateSelection: () {
            final select = currentTool as Select;
            if (!select.doneSelecting) return;

            setState(() {
              final page = coreInfo.pages[select.selectResult.pageIndex];
              final strokes = select.selectResult.strokes;
              final images = select.selectResult.images;

              const duplicationFeedbackOffset = Offset(25, -25);

              final duplicatedStrokes = strokes.map((stroke) {
                return stroke.copy()..shift(duplicationFeedbackOffset);
              }).toList();

              final duplicatedImages = images.map((image) {
                return image.copy()
                  ..id = coreInfo.nextImageId++
                  ..dstRect.shift(duplicationFeedbackOffset);
              }).toList();

              final duplicatedTextBoxes = select.selectResult.textBoxes.map((
                textBox,
              ) {
                return textBox.copy()..shift(duplicationFeedbackOffset);
              }).toList();

              page.strokes.addAll(duplicatedStrokes);
              page.images.addAll(duplicatedImages);
              page.textBoxes.addAll(duplicatedTextBoxes);
              duplicatedTextBoxes.forEach(listenToTextBox);

              select.selectResult = select.selectResult.copyWith(
                strokes: duplicatedStrokes,
                images: duplicatedImages,
                textBoxes: duplicatedTextBoxes,
                path: select.selectResult.path.shift(duplicationFeedbackOffset),
              );

              history.recordChange(
                HistoricAdd(
                  strokes: duplicatedStrokes,
                  images: duplicatedImages,
                  textBoxes: duplicatedTextBoxes,
                ),
              );
              autosaveAfterDelay();
            });
          },
          deleteSelection: () {
            final select = currentTool as Select;
            if (!select.doneSelecting) {
              return;
            }

            setState(() {
              final page = coreInfo.pages[select.selectResult.pageIndex];
              final strokes = select.selectResult.strokes;
              final images = select.selectResult.images;

              for (final stroke in strokes) {
                page.strokes.remove(stroke);
              }
              for (final image in images) {
                page.images.remove(image);
              }
              final textBoxes = select.selectResult.textBoxes;
              for (final textBox in textBoxes) {
                page.textBoxes.remove(textBox);
              }

              select.unselect();

              history.recordChange(
                HistoricDelete(
                  strokes: strokes,
                  images: images,
                  textBoxes: textBoxes,
                ),
              );
              autosaveAfterDelay();
            });
          },
          setColor: (color) {
            setState(() {
              stows.recentColors.save(color);

              if (currentTool is Highlighter) {
                (currentTool as Highlighter).color = color.withAlpha(
                  Highlighter.alpha,
                );
              } else if (currentTool is Pen) {
                (currentTool as Pen).color = color;
              } else if (currentTool is Select) {
                // Changes color of selected strokes
                final select = currentTool as Select;
                if (select.doneSelecting) {
                  final strokes = select.selectResult.strokes;

                  final colorChanges = <Stroke, Change<Color>>{};
                  for (final stroke in strokes) {
                    colorChanges[stroke] = Change(
                      previous: stroke.color,
                      current: color,
                    );
                    stroke.color = color;
                  }

                  history.recordChange(
                    HistoricColorChange(
                      pageIndex: strokes.first.pageIndex,
                      colorChanges: colorChanges,
                    ),
                  );
                  autosaveAfterDelay();
                }
              }
            });
          },
          quillFocus: quillFocus,
          textEditing: currentTool == Tool.textEditing,
          toggleTextEditing: () => setState(() {
            if (currentTool == Tool.textEditing) {
              currentTool = Pen.currentPen;
              _focusedTextBox()?.quill.focusNode.unfocus();
              quillFocus.value = null;
            } else {
              // Tap the page to add a text box, or a box to edit it.
              currentTool = Tool.textEditing;
              quillFocus.value = null;
            }
          }),
          undo: undo,
          isUndoPossible: history.canUndo,
          redo: redo,
          isRedoPossible: history.canRedo,
          toggleFingerDrawing: () {
            stows.editorFingerDrawing.value = !stows.editorFingerDrawing.value;
            lastSeenPointerCount = 0;
          },
          pickPhoto: () => _pickPhotos(null),
          paste: paste,
          cut: cut,
          escape: escapeToSelect,
          deleteSelected: deleteSelected,
          exportAsSba: exportAsSba,
          exportAsPdf: exportAsPdf,
          exportAsPng: exportAsPng,
        ),
      ),
    );

    final Widget body;
    if (isToolbarVertical) {
      final editorToolbarAlignment = stows.editorToolbarAlignment.value;
      body = Row(
        textDirection: editorToolbarAlignment == .left ? .ltr : .rtl,
        children: [
          toolbar,
          Expanded(
            child: Column(
              children: [
                Expanded(
                  child: SafeArea(
                    left: editorToolbarAlignment != .left,
                    right: editorToolbarAlignment != .right,
                    child: canvas,
                  ),
                ),
                readonlyBanner,
              ],
            ),
          ),
        ],
      );
    } else {
      final editorToolbarAlignment = stows.editorToolbarAlignment.value;
      body = Column(
        verticalDirection: editorToolbarAlignment == .up ? .up : .down,
        children: [
          Expanded(
            child: SafeArea(
              top: editorToolbarAlignment != .up,
              bottom: editorToolbarAlignment != .down,
              child: canvas,
            ),
          ),
          toolbar,
          readonlyBanner,
        ],
      );
    }

    return ValueListenableBuilder(
      valueListenable: savingState,
      builder: (context, savingState, child) {
        // don't allow user to go back until saving is done
        return PopScope(
          canPop: savingState == .saved,
          onPopInvokedWithResult: (didPop, _) {
            switch (savingState) {
              case .waitingToSave:
                assert(!didPop);
                saveToFile(); // trigger save now
                snackBarNeedsToSaveBeforeExiting();
              case .saving:
                assert(!didPop);
                snackBarNeedsToSaveBeforeExiting();
              case .saved:
                break;
            }
          },
          child: child!,
        );
      },
      child: Scaffold(
        appBar: DynamicMaterialApp.isFullscreen
            ? null
            : AppBar(
                toolbarHeight: kToolbarHeight,
                title: _searching
                    ? _searchField(context)
                    : widget.customTitle != null
                    ? Text(widget.customTitle!)
                    : Form(
                        key: _filenameFormKey,
                        autovalidateMode: AutovalidateMode.onUserInteraction,
                        child: TextFormField(
                          decoration: const InputDecoration(
                            border: InputBorder.none,
                          ),
                          controller: filenameTextEditingController,
                          onChanged: renameFile,
                          autofocus: needsNaming,
                          validator: _validateFilenameTextField,
                        ),
                      ),
                leading: SaveIndicator(
                  savingState: savingState,
                  triggerSave: saveToFile,
                ),
                actions: _searching
                    ? _searchActions()
                    : [
                        IconButton(
                          icon: const AdaptiveIcon(
                            icon: Icons.search,
                            cupertinoIcon: CupertinoIcons.search,
                          ),
                          tooltip: t.editor.search.open,
                          onPressed: openSearch,
                        ),
                        CanvasLockMenu(
                          zoomToActual: () => _canvasGestureDetectorKey
                              .currentState
                              ?.zoomToActual(),
                          zoomToPage: () => _canvasGestureDetectorKey
                              .currentState
                              ?.zoomToPage(pageMostInView),
                        ),
                        IconButton(
                          icon: const AdaptiveIcon(
                            icon: Icons.insert_page_break,
                            cupertinoIcon: CupertinoIcons.add,
                          ),
                          tooltip: t.editor.menu.insertPage,
                          onPressed: () => setState(() {
                            final currentPageIndex = this.currentPageIndex;
                            insertPageAfter(currentPageIndex);
                            CanvasGestureDetector.scrollToPage(
                              pageIndex: currentPageIndex + 1,
                              pages: coreInfo.pages,
                              screenWidth: MediaQuery.sizeOf(context).width,
                              transformationController:
                                  _transformationController,
                            );
                          }),
                        ),
                        IconButton(
                          icon: const AdaptiveIcon(
                            icon: Icons.grid_view,
                            cupertinoIcon: CupertinoIcons.rectangle_grid_2x2,
                          ),
                          tooltip: t.editor.pages,
                          onPressed: () {
                            showDialog(
                              context: context,
                              builder: (context) => AdaptiveAlertDialog(
                                title: Text(t.editor.pages),
                                content: pageManager(context),
                                actions: const [],
                              ),
                            );
                          },
                        ),
                        IconButton(
                          icon: const AdaptiveIcon(
                            icon: Icons.more_vert,
                            cupertinoIcon: CupertinoIcons.ellipsis_vertical,
                          ),
                          onPressed: () {
                            showModalBottomSheet(
                              context: context,
                              builder: (context) => bottomSheet(context),
                              isScrollControlled: true,
                              showDragHandle: true,
                              backgroundColor: colorScheme.surface,
                              constraints: const BoxConstraints(maxWidth: 500),
                            );
                          },
                        ),
                      ],
              ),
        body: body,
        floatingActionButton:
            (DynamicMaterialApp.isFullscreen &&
                !stows.editorToolbarShowInFullscreen.value)
            ? FloatingActionButton(
                shape: platform.isCupertino ? const CircleBorder() : null,
                onPressed: () {
                  DynamicMaterialApp.setFullscreen(false, updateSystem: true);
                },
                child: const Icon(Icons.fullscreen_exit),
              )
            : null,
      ),
    );
  }

  void snackBarNeedsToSaveBeforeExiting() {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(t.editor.needsToSaveBeforeExiting)));
  }

  Widget bottomSheet(BuildContext context) {
    final Brightness brightness = Theme.brightnessOf(context);
    final invert = stows.editorAutoInvert.value && brightness == .dark;
    final int currentPageIndex = this.currentPageIndex;

    return EditorBottomSheet(
      invert: invert,
      coreInfo: coreInfo,
      currentPageIndex: currentPageIndex,
      setBackgroundPattern: (pattern) => setState(() {
        if (coreInfo.readOnly) return;
        final previous = coreInfo.backgroundPattern;
        coreInfo.backgroundPattern = pattern;
        stows.lastBackgroundPattern.value = pattern;
        history.recordChange(
          HistoricBackgroundPatternChange(
            pageIndex: currentPageIndex,
            change: Change(previous: previous, current: pattern),
          ),
        );
        autosaveAfterDelay();
      }),
      setLineHeight: (lineHeight) => setState(() {
        if (coreInfo.readOnly) return;
        coreInfo.lineHeight = lineHeight;
        stows.lastLineHeight.value = lineHeight;
        autosaveAfterDelay();
      }),
      setLineThickness: (lineThickness) => setState(() {
        if (coreInfo.readOnly) return;
        coreInfo.lineThickness = lineThickness;
        stows.lastLineThickness.value = lineThickness;
        autosaveAfterDelay();
      }),
      removeBackgroundImage: () => setState(() {
        if (coreInfo.readOnly) return;

        final page = coreInfo.pages[currentPageIndex];
        if (page.backgroundImage == null) return;
        page.images.add(page.backgroundImage!);
        page.backgroundImage = null;

        autosaveAfterDelay();
      }),
      redrawImage: () => setState(() {}),
      clearPage: () {
        clearPage(currentPageIndex);
      },
      clearAllPages: clearAllPages,
      redrawAndSave: () => setState(() {
        if (coreInfo.readOnly) return;
        autosaveAfterDelay();
      }),
      pickPhotos: () => _pickPhotos(null),
      importPdf: importPdf,
      canRasterPdf: Editor.canRasterPdf,
      getIsWatchingServer: () => _watchServerTimer?.isActive ?? false,
      setIsWatchingServer: (bool watch) {
        if (coreInfo.readOnlyReason == .previousVersion) return;
        if (watch) {
          _watchServerTimer ??= Timer.periodic(
            const Duration(seconds: 5),
            (_) => _refreshCurrentNote(),
          );
          if (coreInfo.readOnlyReason != .watchingServer) {
            assert(coreInfo.readOnlyReason == null);
            coreInfo.readOnlyReason = .watchingServer;
            if (mounted) setState(() {});
          }
        } else {
          _watchServerTimer?.cancel();
          _watchServerTimer = null;
          if (coreInfo.readOnlyReason == .watchingServer) {
            coreInfo.readOnlyReason = null;
            if (mounted) setState(() {});
          }
        }
      },
    );
  }

  // Onyx Boox pen layer

  /// Whether Boox's fast ink layer is used, over all pages at once.
  /// (Upstream had one per page, which fought over the pen when two
  /// pages were on screen, so ink often stopped showing at once.)
  bool get _useOnyxPenLayer =>
      OnyxSdkPenArea.isOnyxDevice &&
      stows.onyxPenLayer.value &&
      !coreInfo.readOnly;

  OnyxStrokeStyle _onyxStrokeStyle(BuildContext context) {
    // Not over dialogs, menus and other pages.
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return .disabled;
    // Nor over the toolbar's list of drawing tools.
    if (Toolbar.drawingToolsOpen.value) return .disabled;
    if (coreInfo.readOnly) return .disabled;
    return switch (currentTool.toolId) {
      ToolId.fountainPen => .fountainPen,
      ToolId.ballpointPen => .pen,
      ToolId.highlighter => .marker,
      ToolId.pencil => .pencil,
      ToolId.select => .pen,
      ToolId.laserPointer => .pen,
      _ => .disabled,
    };
  }

  Color _onyxStrokeColor() {
    final tool = currentTool;
    return tool is Pen ? tool.color : Colors.black;
  }

  /// Page units to logical screen pixels, from a page on screen.
  double _pageToScreenScale() {
    for (final page in coreInfo.pages) {
      if (!page.isRendered) continue;
      final box = page.renderBox;
      if (box == null || !box.attached) continue;
      final scale = box.getTransformTo(null).getMaxScaleOnAxis();
      if (scale.isFinite && scale > 0) return scale;
    }
    return _transformationController.value.approxScale;
  }

  /// The pen's width on screen, in physical pixels, so Boox's ink is as
  /// wide as Saber's stroke at any zoom.
  double _onyxStrokeWidth(BuildContext context) {
    final tool = currentTool;
    if (tool is! Pen) return 3;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return tool.options.size *
        _pageToScreenScale() *
        dpr *
        stows.onyxInkWidthScale.value;
  }

  /// The pages on screen, in [area]'s coordinates: Boox only draws there.
  List<Rect> _onyxLimitRects(RenderBox area) {
    final areaRect = Offset.zero & area.size;
    final rects = <Rect>[];
    for (final page in coreInfo.pages) {
      if (!page.isRendered) continue;
      final box = page.renderBox;
      if (box == null || !box.attached || !box.hasSize) continue;
      final rect = MatrixUtils.transformRect(
        box.getTransformTo(area),
        Offset.zero & box.size,
      ).intersect(areaRect);
      if (rect.width > 0 && rect.height > 0) rects.add(rect);
    }
    return rects;
  }

  Widget _onyxPenLayer(Widget child) {
    if (!_useOnyxPenLayer) return child;
    return ListenableBuilder(
      listenable: Listenable.merge([
        _transformationController,
        Toolbar.drawingToolsOpen,
      ]),
      builder: (context, child) => OnyxSdkPenArea(
        refreshDelay: const Duration(milliseconds: 600),
        strokeStyle: _onyxStrokeStyle(context),
        strokeColor: _onyxStrokeColor(),
        strokeWidth: _onyxStrokeWidth(context),
        limitRects: _onyxLimitRects,
        child: child!,
      ),
      child: child,
    );
  }

  Widget pageBuilder(BuildContext context, int pageIndex) {
    final page = coreInfo.pages[pageIndex];
    final currentStroke = Pen.currentStroke?.pageIndex == pageIndex
        ? Pen.currentStroke
        : null;
    return Canvas(
      path: coreInfo.filePath,
      page: page,
      pageIndex: pageIndex,
      textEditing: currentTool == Tool.textEditing,
      coreInfo: coreInfo,
      currentStroke: currentStroke,
      onTapPageForText: onTapPageForText,
      onMoveTextBox: onMoveTextBox,
      onDragImage: onDragImage,
      onDragTextBox: onDragTextBox,
      onRotateImage: onRotateImage,
      onEditTextBox: editTextBox,
      onPenTapTextBox: writeInTextBox,
      onPointerDownOnPage: onPointerDownOnPage,
      currentStrokeDetectedShape:
          currentTool is ShapePen && currentStroke != null
          ? ShapePen.detectedShape
          : null,
      currentSelection: () {
        if (currentTool is! Select) return null;
        final selectResult = (currentTool as Select).selectResult;
        if (selectResult.pageIndex != pageIndex) return null;
        return selectResult;
      }(),
      setAsBackground: (EditorImage image) {
        if (page.backgroundImage != null) {
          // restore previous background image as normal image
          page.images.add(page.backgroundImage!);
        }
        page.images.remove(image);
        page.backgroundImage = image;

        CanvasImage.activeListener
            .notifyListenersPlease(); // un-select active image

        autosaveAfterDelay();
        setState(() {});
      },
      currentTool: currentTool,
      currentScale: _transformationController.value.approxScale,
    );
  }

  Widget pageManager(BuildContext context) {
    return EditorPageManager(
      coreInfo: coreInfo,
      currentPageIndex: currentPageIndex,
      redrawAndSave: () => setState(() {
        if (coreInfo.readOnly) return;
        autosaveAfterDelay();
      }),
      insertPageAfter: insertPageAfter,
      duplicatePage: (int pageIndex) => setState(() {
        if (coreInfo.readOnly) return;
        final page = coreInfo.pages[pageIndex];
        final newPage = page.copyWith(
          strokes: page.strokes
              .map((stroke) => stroke.copy()..pageIndex += 1)
              .toList(),
          images: page.images
              .map((image) => image.copy()..pageIndex += 1)
              .toList(),
          textBoxes: page.textBoxes
              .map((textBox) => textBox.copy()..pageIndex += 1)
              .toList(),
          backgroundImage: page.backgroundImage?.copy()?..pageIndex += 1,
        );
        coreInfo.pages.insert(pageIndex + 1, newPage);
        newPage.textBoxes.forEach(listenToTextBox);
        history.recordChange(
          HistoricPageInsert(pageIndex: pageIndex + 1, page: newPage),
        );
        autosaveAfterDelay();
      }),
      cutPage: cutPage,
      pastePageAfter: pastePageAfter,
      clearPage: clearPage,
      deletePage: deletePage,
      transformationController: _transformationController,
    );
  }

  void deletePage(int pageIndex) => setState(() {
    if (coreInfo.readOnly) return;
    final page = coreInfo.pages.removeAt(pageIndex);
    createPage(pageIndex - 1);
    for (var i = pageIndex; i < coreInfo.pages.length; ++i) {
      coreInfo.pages[i].updatePageIndex(i);
    }
    history.recordChange(HistoricPageDelete(pageIndex: pageIndex, page: page));
    autosaveAfterDelay();
  });

  /// Cuts a page, to paste with [pastePageAfter] here or in another notebook.
  Future<void> cutPage(int pageIndex) async {
    if (coreInfo.readOnly) return;
    await PageClipboard.cut(coreInfo.pages[pageIndex]);
    if (!mounted) return;
    deletePage(pageIndex);
  }

  /// Pastes the page last cut (in any notebook) after page [pageIndex].
  void pastePageAfter(int pageIndex) {
    if (coreInfo.readOnly) return;
    final page = PageClipboard.paste(coreInfo);
    if (page == null) return;
    page.backgroundImage
      ?..onMoveImage = onMoveImage
      ..onDeleteImage = onDeleteImage
      ..onMiscChange = autosaveAfterDelay;
    for (final image in page.images) {
      image
        ..onMoveImage = onMoveImage
        ..onDeleteImage = onDeleteImage
        ..onMiscChange = autosaveAfterDelay;
    }
    page.textBoxes.forEach(listenToTextBox);
    setState(() {
      coreInfo.pages.insert(pageIndex + 1, page);
      for (var i = pageIndex + 1; i < coreInfo.pages.length; ++i) {
        coreInfo.pages[i].updatePageIndex(i);
      }
      history.recordChange(
        HistoricPageInsert(pageIndex: pageIndex + 1, page: page),
      );
    });
    autosaveAfterDelay();
  }

  void insertPageAfter(int pageIndex) => setState(() {
    if (coreInfo.readOnly) return;
    final page = EditorPage();
    coreInfo.pages.insert(pageIndex + 1, page);
    history.recordChange(
      HistoricPageInsert(pageIndex: pageIndex + 1, page: page),
    );
    autosaveAfterDelay();
  });

  void clearPage(int pageIndex) {
    if (coreInfo.readOnly) return;
    final page = coreInfo.pages[pageIndex];
    setState(() {
      final removedStrokes = page.strokes.toList();
      final removedImages = page.images.toList();
      final removedTextBoxes = page.textBoxes.toList();
      page.strokes.clear();
      page.images.clear();
      page.textBoxes.clear();
      removeExcessPages();
      history.recordChange(
        HistoricDelete(
          strokes: removedStrokes,
          images: removedImages,
          textBoxes: removedTextBoxes,
        ),
      );
      autosaveAfterDelay();
    });
  }

  void clearAllPages() {
    if (coreInfo.readOnly) return;
    setState(() {
      final removedStrokes = <Stroke>[];
      final removedImages = <EditorImage>[];
      final removedTextBoxes = <EditorTextBox>[];
      for (final page in coreInfo.pages) {
        removedStrokes.addAll(page.strokes);
        removedImages.addAll(page.images);
        removedTextBoxes.addAll(page.textBoxes);
        page.strokes.clear();
        page.images.clear();
        page.textBoxes.clear();
      }
      removeExcessPages();
      history.recordChange(
        HistoricDelete(
          strokes: removedStrokes,
          images: removedImages,
          textBoxes: removedTextBoxes,
        ),
      );
    });
    autosaveAfterDelay();
  }

  Future<void> showVersionTooNewDialog() async {
    final disableReadOnly =
        await showDialog(
          context: context,
          builder: (context) => AdaptiveAlertDialog(
            title: Text(t.editor.versionTooNew.title),
            content: Text(t.editor.versionTooNew.subtitle),
            actions: [
              CupertinoDialogAction(
                child: Text(t.common.cancel),
                onPressed: () => Navigator.pop(context, false),
              ),
              CupertinoDialogAction(
                child: Text(t.editor.versionTooNew.allowEditing),
                onPressed: () => Navigator.pop(context, true),
              ),
            ],
          ),
        ) ??
        false;

    if (!mounted) return;
    if (!disableReadOnly) return;

    if (coreInfo.readOnlyReason == .versionTooNew) {
      coreInfo.readOnlyReason = null;
      if (mounted) setState(() {});
    }
  }

  late int _lastCurrentPageIndex = coreInfo.initialPageIndex ?? 0;

  /// The index of the page that is currently centered on screen.
  int get currentPageIndex {
    if (!mounted) return _lastCurrentPageIndex;

    final screenWidth = MediaQuery.sizeOf(context).width;

    return _lastCurrentPageIndex = getPageIndexFromScrollPosition(
      scrollY: -scrollY,
      screenWidth: screenWidth,
      pages: coreInfo.pages,
    );
  }

  @visibleForTesting
  static int getPageIndexFromScrollPosition({
    required double scrollY,
    required double screenWidth,
    required List<EditorPage> pages,
  }) {
    for (int pageIndex = 0; pageIndex < pages.length; pageIndex++) {
      final bottomOfPage = CanvasGestureDetector.getTopOfPage(
        pageIndex: pageIndex + 1, // top of next page
        pages: pages,
        screenWidth: screenWidth,
      );

      if (scrollY < bottomOfPage) {
        return pageIndex;
      }
    }
    // below the last page
    return pages.length - 1;
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onPageButton);
    stows.onyxPageButtons.removeListener(_listenToPageButtons);
    PageButtons.listen(null);
    unawaited(_cleanUpAsync());

    DynamicMaterialApp.removeFullscreenListener(_setState);

    _delayedSaveTimer?.cancel();
    _watchServerTimer?.cancel();
    _ocrTimer?.cancel();
    _stopAutoScroll();
    _lastSeenPointerCountTimer?.cancel();

    _removeKeybindings();

    CanvasTextBox.searchMatch.value = null;
    PageSearchHighlight.match.value = null;
    _searchController.dispose();
    _searchFocusNode.dispose();

    // manually save pen properties since the listeners don't fire if a property is changed
    stows.lastFountainPenOptions.notifyListeners();
    stows.lastBallpointPenOptions.notifyListeners();
    stows.lastHighlighterOptions.notifyListeners();
    stows.lastPencilOptions.notifyListeners();
    stows.lastShapePenOptions.notifyListeners();

    super.dispose();
  }

  Future<void> _cleanUpAsync() async {
    try {
      if (_renameTimer?.isActive ?? false) {
        _renameTimer!.cancel();
        await _renameFileNow();
        filenameTextEditingController.dispose();
      }
      await saveToFile();
    } finally {
      coreInfo.dispose();
    }
  }
}
