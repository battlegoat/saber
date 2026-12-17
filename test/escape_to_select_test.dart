import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_quill/flutter_quill.dart'
    show FlutterQuillLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:golden_screenshot/golden_screenshot.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/data/editor/text_box.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/tools/_tool.dart';
import 'package:saber/data/tools/pen.dart';
import 'package:saber/data/tools/select.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pages/editor/editor.dart';

import 'utils/test_mock_channel_handlers.dart';

void main() {
  // Real key presses only work in a file's first test: the test
  // framework drops keybinder's keyboard handler between tests.
  testGoldens('Editor: Esc switches to select mode', (tester) async {
    TestWidgetsFlutterBinding.ensureInitialized();
    setupMockPathProvider();
    setupMockPrinting();
    FlavorConfig.setup();
    await tester.runAsync(FileManager.init);

    await tester.pumpWidget(
      TranslationProvider(
        child: ScreenshotApp(
          device: GoldenScreenshotDevices.androidPhone.device,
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
    final editor = tester.state<EditorState>(find.byType(Editor));
    addTearDown(editor.cancelAutosaveAndMarkSaved);

    // Editing a text box: Esc stops editing and selects.
    final textBox = EditorTextBox(
      pageIndex: 0,
      rect: const Rect.fromLTWH(100, 100, 300, 40),
    )..quill.controller.document.insert(0, 'Hello');
    editor.listenToTextBox(textBox);
    // ignore: invalid_use_of_protected_member
    editor.setState(() => editor.coreInfo.pages.first.textBoxes.add(textBox));
    await tester.pump();
    editor.editTextBox(textBox);
    await tester.pumpAndSettle();
    expect(editor.currentTool, Tool.textEditing);
    expect(textBox.quill.focusNode.hasFocus, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(editor.currentTool, Select.currentSelect);
    expect(textBox.quill.focusNode.hasFocus, isFalse);
    expect(editor.quillFocus.value, isNull);
    expect(editor.coreInfo.pages.first.textBoxes, contains(textBox));

    // From a pen too.
    // ignore: invalid_use_of_protected_member
    editor.setState(() => editor.currentTool = Pen.currentPen);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(editor.currentTool, Select.currentSelect);

    // In the search field, Esc closes the search and keeps the tool.
    // ignore: invalid_use_of_protected_member
    editor.setState(() => editor.currentTool = Pen.currentPen);
    await tester.tap(find.byTooltip(t.editor.search.open));
    await tester.pumpAndSettle();
    expect(find.byTooltip(t.editor.search.close), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byTooltip(t.editor.search.close), findsNothing);
    expect(editor.currentTool, Pen.currentPen);

    editor.cancelAutosaveAndMarkSaved();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  }, skip: !(Platform.isWindows || Platform.isMacOS || Platform.isLinux));
}
