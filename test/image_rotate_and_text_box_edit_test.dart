import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_quill/flutter_quill.dart'
    show FlutterQuillLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:golden_screenshot/golden_screenshot.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/canvas/_asset_cache.dart';
import 'package:saber/components/canvas/canvas_image.dart';
import 'package:saber/components/canvas/canvas_text_box.dart';
import 'package:saber/components/canvas/image/editor_image.dart';
import 'package:saber/data/editor/text_box.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/tools/_tool.dart';
import 'package:saber/data/tools/select.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pages/editor/editor.dart';

import 'utils/test_mock_channel_handlers.dart';

void main() {
  Future<EditorState> pumpEditor(WidgetTester tester) async {
    TestWidgetsFlutterBinding.ensureInitialized();
    setupMockPathProvider();
    setupMockPrinting();
    FlavorConfig.setup();
    await tester.runAsync(FileManager.init);

    await tester.pumpWidget(
      TranslationProvider(
        child: ScreenshotApp(
          device: GoldenScreenshotDevices.androidPhone.device,
          // Text mode shows the Quill toolbar, which needs these.
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            FlutterQuillLocalizations.delegate,
          ],
          home: Editor(),
        ),
      ),
    );
    final editorState = tester.state<EditorState>(find.byType(Editor));
    addTearDown(editorState.cancelAutosaveAndMarkSaved);
    return editorState;
  }

  Future<void> unmountEditor(WidgetTester tester, EditorState editor) async {
    editor.cancelAutosaveAndMarkSaved();
    await tester.pumpWidget(const SizedBox());
    // Let the images' delayed unload timers finish.
    await tester.pump(const Duration(seconds: 10));
  }

  testGoldens('Editor: rotating a picture a quarter turn, with undo', (
    tester,
  ) async {
    final editorState = await pumpEditor(tester);
    final pages = editorState.coreInfo.pages;

    final imageBytes = await tester.runAsync(
      () => File('assets/icon/icon.png').readAsBytes(),
    );
    const startRect = Rect.fromLTWH(100, 100, 300, 100);
    final image = PngEditorImage(
      id: editorState.coreInfo.nextImageId++,
      extension: '.png',
      imageProvider: MemoryImage(imageBytes!),
      pageIndex: 0,
      pageSize: pages.first.size,
      onMoveImage: editorState.onMoveImage,
      onDeleteImage: null,
      onMiscChange: null,
      assetCache: editorState.coreInfo.assetCache,
      dstRect: startRect,
      newImage: false,
    );
    // ignore: invalid_use_of_protected_member
    editorState.setState(() => pages.first.images.add(image));
    await tester.pump();

    // A quarter turn swaps width and height about the centre.
    editorState.onRotateImage(image);
    await tester.pump();
    expect(image.quarterTurns, 1);
    expect(image.dstRect.center, startRect.center);
    expect(image.dstRect.size, const Size(100, 300));

    // The picture is drawn turned.
    final rotatedBox = tester.widget<RotatedBox>(
      find.descendant(
        of: find.byType(CanvasImage),
        matching: find.byType(RotatedBox),
      ),
    );
    expect(rotatedBox.quarterTurns, 1);

    // Four turns bring it back round.
    editorState.onRotateImage(image);
    editorState.onRotateImage(image);
    editorState.onRotateImage(image);
    await tester.pump();
    expect(image.quarterTurns, 0);
    expect(image.dstRect.size, startRect.size);

    // Each turn undoes on its own.
    editorState.undo();
    await tester.pump();
    expect(image.quarterTurns, 3);
    expect(image.dstRect.size, const Size(100, 300));
    editorState.undo();
    editorState.undo();
    editorState.undo();
    await tester.pump();
    expect(image.quarterTurns, 0);
    expect(image.dstRect, startRect);

    editorState.redo();
    await tester.pump();
    expect(image.quarterTurns, 1);

    // The turn is saved and loaded with the note.
    final json = image.toJson(OrderedAssetCache());
    expect(json['r'], 1);
    json
      ..remove('a')
      ..['b'] = imageBytes;
    final loaded = PngEditorImage.fromJson(
      json,
      inlineAssets: null,
      sbnPath: '/test',
      assetCache: editorState.coreInfo.assetCache,
    );
    expect(loaded.quarterTurns, 1);
    expect(loaded.dstRect, image.dstRect);

    // Unrotated pictures don't write the key.
    image.quarterTurns = 0;
    expect(image.toJson(OrderedAssetCache()).containsKey('r'), isFalse);

    await unmountEditor(tester, editorState);
  });

  testGoldens('Editor: double-tapping a text box in select mode edits it', (
    tester,
  ) async {
    final editorState = await pumpEditor(tester);
    final pages = editorState.coreInfo.pages;

    final textBox = EditorTextBox(
      pageIndex: 0,
      rect: const Rect.fromLTWH(100, 100, 300, 40),
    )..quill.controller.document.insert(0, 'Hello');
    editorState.listenToTextBox(textBox);
    // ignore: invalid_use_of_protected_member
    editorState.setState(() {
      pages.first.textBoxes.add(textBox);
      editorState.currentTool = Select.currentSelect;
    });
    await tester.pumpAndSettle();

    final boxFinder = find.byType(CanvasTextBox);
    expect(boxFinder, findsOneWidget);
    expect(textBox.quill.focusNode.hasFocus, isFalse);

    // Double tap.
    final center = tester.getCenter(boxFinder);
    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump();

    expect(editorState.currentTool, Tool.textEditing);
    expect(textBox.quill.focusNode.hasFocus, isTrue);
    expect(editorState.quillFocus.value, textBox.quill);
    // The cursor goes after the existing text.
    expect(textBox.quill.controller.selection.baseOffset, 'Hello'.length);

    await unmountEditor(tester, editorState);
  });
}
