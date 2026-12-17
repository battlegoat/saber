import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_quill/flutter_quill.dart'
    show Attribute, ChangeSource, FlutterQuillLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:golden_screenshot/golden_screenshot.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/toolbar/text_font_panel.dart';
import 'package:saber/data/editor/text_box.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pages/editor/editor.dart';

import 'utils/test_mock_channel_handlers.dart';

Future<void> tapChip(WidgetTester tester, String label) async {
  final chip = find.widgetWithText(ChoiceChip, label);
  await tester.ensureVisible(chip);
  await tester.pumpAndSettle();
  await tester.tap(chip);
  await tester.pumpAndSettle();
}

void main() {
  testGoldens('Editor: font panel changes the font and size of text', (
    tester,
  ) async {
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

    final textBox = EditorTextBox(
      pageIndex: 0,
      rect: const Rect.fromLTWH(100, 100, 300, 40),
    )..quill.controller.document.insert(0, 'Hello world');
    editor.listenToTextBox(textBox);
    // ignore: invalid_use_of_protected_member
    editor.setState(() => editor.coreInfo.pages.first.textBoxes.add(textBox));
    await tester.pump();
    editor.editTextBox(textBox);
    await tester.pumpAndSettle();

    final controller = textBox.quill.controller;
    controller.updateSelection(
      const TextSelection(baseOffset: 0, extentOffset: 5),
      ChangeSource.local,
    );
    await tester.pump();

    // The panel opens from the text formatting bar.
    expect(find.byType(TextFontPanel), findsNothing);
    await tester.tap(find.byTooltip(t.editor.fontPanel.open));
    await tester.pumpAndSettle();
    expect(find.byType(TextFontPanel), findsOneWidget);
    expect(find.text(t.editor.fontPanel.size(size: 'Default')), findsOneWidget);

    Map<String, Attribute> styleAt(int offset) =>
        controller.document.collectStyle(offset, 0).attributes;

    // Pick a font.
    await tapChip(tester, 'Dekko');
    await tester.pumpAndSettle();
    expect(styleAt(1)[Attribute.font.key]?.value, 'Dekko');
    expect(styleAt(7)[Attribute.font.key], isNull, reason: 'not selected');

    // Pick a size.
    await tapChip(tester, '48');
    await tester.pumpAndSettle();
    expect(styleAt(1)[Attribute.size.key]?.value, '48');
    expect(find.text(t.editor.fontPanel.size(size: '48')), findsOneWidget);

    // The text box kept its focus and selection.
    expect(textBox.quill.focusNode.hasFocus, isTrue);
    expect(
      controller.selection,
      const TextSelection(baseOffset: 0, extentOffset: 5),
    );

    // Back to the defaults.
    await tapChip(tester, t.editor.fontPanel.defaultFont(font: 'Neucha'));
    await tapChip(tester, t.editor.fontPanel.defaultSize);
    await tester.pumpAndSettle();
    expect(styleAt(1)[Attribute.font.key], isNull);
    expect(styleAt(1)[Attribute.size.key], isNull);

    // Undo brings the size back.
    editor.undo();
    await tester.pumpAndSettle();
    expect(styleAt(1)[Attribute.size.key]?.value, '48');

    editor.cancelAutosaveAndMarkSaved();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });
}
