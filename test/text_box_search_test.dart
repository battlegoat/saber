import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_quill/flutter_quill.dart'
    show FlutterQuillLocalizations, QuillSimpleToolbar;
import 'package:flutter_test/flutter_test.dart';
import 'package:golden_screenshot/golden_screenshot.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/canvas/canvas_text_box.dart';
import 'package:saber/data/editor/text_box.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/tools/_tool.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pages/editor/editor.dart';

import 'utils/test_mock_channel_handlers.dart';

void main() {
  testGoldens('Editor: search finds text in every text box', (tester) async {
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

    EditorTextBox box(int pageIndex, double top, String text) =>
        EditorTextBox(
          pageIndex: pageIndex,
          rect: Rect.fromLTWH(100, top, 300, 40),
        )..quill.controller.document.insert(0, text);

    editor.createPage(0);
    final lower = box(0, 600, 'Apples and more apples');
    final upper = box(0, 100, 'An APPLE a day');
    final onPage2 = box(1, 50, 'pineapple');
    // ignore: invalid_use_of_protected_member
    editor.setState(() {
      editor.coreInfo.pages[0].textBoxes.addAll([lower, upper]);
      editor.coreInfo.pages[1].textBoxes.add(onPage2);
    });
    await tester.pump();

    // Case is ignored; matches go page by page, top to bottom.
    final matches = editor.findInTextBoxes('apple');
    expect(
      matches.map((m) => (m.textBox, m.start, m.end)).toList(),
      [
        (upper, 3, 8),
        (lower, 0, 5),
        (lower, 16, 21),
        (onPage2, 4, 9),
      ],
    );
    expect(editor.findInTextBoxes(''), isEmpty);
    expect(editor.findInTextBoxes('pear'), isEmpty);

    // The search button opens a search field in the top bar.
    await tester.tap(find.byTooltip(t.editor.search.open));
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, 'apple');
    await tester.pump();
    expect(find.text('1 of 4'), findsOneWidget);
    expect(CanvasTextBox.searchMatch.value?.textBox, upper);

    // Enter goes to the next match; Shift+Enter goes back.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(find.text('2 of 4'), findsOneWidget);
    expect(CanvasTextBox.searchMatch.value?.start, 0);
    await tester.tap(find.byTooltip(t.editor.search.next));
    await tester.tap(find.byTooltip(t.editor.search.next));
    await tester.pump();
    expect(find.text('4 of 4'), findsOneWidget);
    expect(CanvasTextBox.searchMatch.value?.textBox, onPage2);
    await tester.tap(find.byTooltip(t.editor.search.next));
    await tester.pump();
    expect(find.text('1 of 4'), findsOneWidget, reason: 'wraps around');
    await tester.tap(find.byTooltip(t.editor.search.previous));
    await tester.pump();
    expect(find.text('4 of 4'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, 'pear');
    await tester.pump();
    expect(find.text(t.editor.search.noMatches), findsOneWidget);
    expect(CanvasTextBox.searchMatch.value, isNull);

    // Closing the search removes the highlight.
    await tester.enterText(find.byType(TextField).first, 'day');
    await tester.pump();
    expect(CanvasTextBox.searchMatch.value?.textBox, upper);
    await tester.tap(find.byTooltip(t.editor.search.close));
    await tester.pump();
    expect(CanvasTextBox.searchMatch.value, isNull);
    expect(find.byTooltip(t.editor.search.open), findsOneWidget);

    // The text formatting bar has no search button of its own.
    editor.editTextBox(upper);
    await tester.pumpAndSettle();
    expect(editor.currentTool, Tool.textEditing);
    expect(find.byType(QuillSimpleToolbar), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(QuillSimpleToolbar),
        matching: find.byIcon(Icons.search),
      ),
      findsNothing,
    );

    editor.cancelAutosaveAndMarkSaved();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });
}
