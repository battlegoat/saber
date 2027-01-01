import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onyxsdk_pen/onyxsdk_pen.dart';
import 'package:saber/components/canvas/canvas_gesture_detector.dart';
import 'package:saber/components/canvas/interactive_canvas.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pages/editor/editor.dart';

import 'utils/test_mock_channel_handlers.dart';

void main() {
  late EditorState editor;

  Future<void> open(WidgetTester tester, {required bool onyx}) async {
    setupMockPathProvider();
    setupMockPrinting();
    FlavorConfig.setup();
    await tester.runAsync(FileManager.init);
    OnyxSdkPenArea.debugIsOnyxDevice = onyx;
    addTearDown(() => OnyxSdkPenArea.debugIsOnyxDevice = false);
    stows.onyxPenLayer.value = false; // no native view in tests
    stows.onyxPageButtons.value = true;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 1280);
    addTearDown(tester.view.reset);
    CanvasTransformCache.clear();
    await tester.pumpWidget(
      TranslationProvider(child: MaterialApp(home: Editor())),
    );
    editor = tester.state<EditorState>(find.byType(Editor));
    await tester.pumpAndSettle();
    // ignore: invalid_use_of_protected_member
    editor.setState(() => editor.createPage(3));
    await tester.pumpAndSettle();
  }

  Future<void> close(WidgetTester tester) async {
    expect(tester.takeException(), isNull);
    stows.onyxPenLayer.value = true;
    editor.cancelAutosaveAndMarkSaved();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  }

  /// Presses a key; returns whether the app took it (so Android doesn't
  /// change the volume).
  Future<bool> press(WidgetTester tester, LogicalKeyboardKey key) async {
    final handled = await tester.sendKeyDownEvent(key);
    await tester.sendKeyUpEvent(key);
    await tester.pumpAndSettle();
    return handled;
  }

  testWidgets('on a Boox, the volume keys turn pages', (tester) async {
    await open(tester, onyx: true);
    expect(editor.pageMostInView, 0);
    expect(await press(tester, LogicalKeyboardKey.audioVolumeDown), isTrue);
    expect(editor.pageMostInView, 1);
    expect(await press(tester, LogicalKeyboardKey.pageDown), isTrue);
    expect(editor.pageMostInView, 2);
    expect(await press(tester, LogicalKeyboardKey.audioVolumeUp), isTrue);
    expect(editor.pageMostInView, 1);

    // Back on the first page, but scrolled down: back goes to its top.
    expect(await press(tester, LogicalKeyboardKey.audioVolumeUp), isTrue);
    expect(editor.pageMostInView, 0);
    final controller = tester
        .widget<InteractiveCanvasViewer>(find.byType(InteractiveCanvasViewer))
        .transformationController!;
    controller.value = Matrix4.translationValues(0, -200, 0);
    await tester.pumpAndSettle();
    expect(await press(tester, LogicalKeyboardKey.audioVolumeUp), isTrue);
    expect(controller.value.getTranslation().y, 0);
    expect(await press(tester, LogicalKeyboardKey.audioVolumeDown), isTrue);
    expect(editor.pageMostInView, 1);

    // Turned off in settings: the volume keys change the volume again.
    stows.onyxPageButtons.value = false;
    expect(await press(tester, LogicalKeyboardKey.audioVolumeDown), isFalse);
    expect(editor.pageMostInView, 1);
    await close(tester);
  });

  testWidgets('elsewhere, the volume keys are left alone', (tester) async {
    await open(tester, onyx: false);
    expect(await press(tester, LogicalKeyboardKey.audioVolumeDown), isFalse);
    expect(editor.pageMostInView, 0);
    await close(tester);
  });
}
