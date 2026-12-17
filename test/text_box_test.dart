import 'package:flutter_test/flutter_test.dart';
import 'package:golden_screenshot/golden_screenshot.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/canvas/_asset_cache.dart';
import 'package:saber/data/editor/editor_history.dart';
import 'package:saber/data/editor/page.dart';
import 'package:saber/data/editor/text_box.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/tools/select.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pages/editor/editor.dart';

import 'utils/test_mock_channel_handlers.dart';

void main() {
  group('Text box saving and loading', () {
    EditorPage pageFromJson(Map<String, dynamic> json) => EditorPage.fromJson(
      json,
      inlineAssets: null,
      readOnly: false,
      fileVersion: 19,
      sbnPath: '',
      assetCache: AssetCache(),
    );

    test('boxes round-trip through JSON', () {
      final page = EditorPage(width: 1000, height: 1400);
      final box = EditorTextBox(
        pageIndex: 0,
        rect: const Rect.fromLTWH(100, 200, 300, 60),
      );
      box.quill.controller.document.insert(0, 'Hello');
      page.textBoxes.add(box);
      page.textBoxes.add(
        EditorTextBox(pageIndex: 0, rect: const Rect.fromLTWH(0, 0, 50, 40)),
      );

      final json = page.toJson(OrderedAssetCache());
      expect(json.containsKey('q'), isFalse);
      expect(json['tb'], hasLength(1), reason: 'empty boxes are not saved');

      final loaded = pageFromJson(json);
      expect(loaded.textBoxes, hasLength(1));
      expect(loaded.textBoxes.single.rect, box.rect);
      expect(
        loaded.textBoxes.single.quill.controller.document.toPlainText(),
        'Hello\n',
      );
    });

    test("upstream's full-page text becomes one box", () {
      final loaded = pageFromJson({
        'w': 1000.0,
        'h': 1400.0,
        'q': [
          {'insert': 'Old note text\n'},
        ],
      });
      expect(loaded.textBoxes, hasLength(1));
      final box = loaded.textBoxes.single;
      expect(box.quill.controller.document.toPlainText(), 'Old note text\n');
      expect(box.rect.left, EditorTextBox.legacyMargin);
      expect(box.rect.width, 1000 - 2 * EditorTextBox.legacyMargin);
      expect(loaded.isEmpty, isFalse);
    });

    test('a page with only empty boxes counts as empty', () {
      final page = EditorPage();
      page.textBoxes.add(
        EditorTextBox(pageIndex: 0, rect: const Rect.fromLTWH(0, 0, 50, 40)),
      );
      expect(page.isEmpty, isTrue);
    });

    test('lasso selection picks up boxes inside it', () {
      final inside = EditorTextBox(
        pageIndex: 0,
        rect: const Rect.fromLTWH(20, 20, 60, 40),
      )..quill.controller.document.insert(0, 'in');
      final outside = EditorTextBox(
        pageIndex: 0,
        rect: const Rect.fromLTWH(500, 500, 60, 40),
      )..quill.controller.document.insert(0, 'out');

      final select = Select.currentSelect;
      select.onDragStart(Offset.zero, 0);
      select.onDragUpdate(const Offset(200, 0));
      select.onDragUpdate(const Offset(200, 200));
      select.onDragUpdate(const Offset(0, 200));
      select.onDragEnd(const [], const [], [inside, outside]);

      expect(select.selectResult.textBoxes, [inside]);
      select.unselect();
    });
  });

  testGoldens('Editor: create, move and undo text boxes', (tester) async {
    TestWidgetsFlutterBinding.ensureInitialized();
    setupMockPathProvider();
    setupMockPrinting();
    FlavorConfig.setup();
    await tester.runAsync(FileManager.init);

    await tester.pumpWidget(
      TranslationProvider(
        child: ScreenshotApp(
          device: GoldenScreenshotDevices.androidPhone.device,
          home: Editor(),
        ),
      ),
    );
    final editorState = tester.state<EditorState>(find.byType(Editor));
    final pages = editorState.coreInfo.pages;

    // Two taps in text mode make two boxes on the same page.
    editorState.onTapPageForText(0, const Offset(100, 100));
    await tester.pump();
    expect(pages[0].textBoxes, hasLength(1));
    final first = pages[0].textBoxes.single;
    expect(first.quill.focusNode.hasFocus, isTrue);
    first.quill.controller.document.insert(0, 'First');
    await tester.pump();

    // A tap while editing only stops editing.
    editorState.onTapPageForText(0, const Offset(100, 400));
    await tester.pump();
    expect(first.quill.focusNode.hasFocus, isFalse);
    expect(pages[0].textBoxes, hasLength(1));

    editorState.onTapPageForText(0, const Offset(100, 400));
    await tester.pump();
    expect(pages[0].textBoxes, hasLength(2));
    final second = pages[0].textBoxes.last;
    second.quill.controller.document.insert(0, 'Second');
    await tester.pump();

    // An empty box disappears when it loses focus.
    second.quill.focusNode.unfocus();
    await tester.pump();
    editorState.onTapPageForText(0, const Offset(400, 800));
    await tester.pump();
    final empty = pages[0].textBoxes.last;
    expect(empty.isEmpty, isTrue);
    empty.quill.focusNode.unfocus();
    await tester.pump();
    expect(pages[0].textBoxes, [first, second]);

    // Moving a box (as a select-mode drag does) is undoable.
    final start = first.rect;
    first.shift(const Offset(50, 30));
    editorState.onMoveTextBox(first, const Rect.fromLTRB(50, 30, 50, 30));
    await tester.pump();
    expect(first.rect.topLeft, start.topLeft + const Offset(50, 30));
    editorState.undo();
    await tester.pump();
    expect(first.rect.topLeft, start.topLeft);

    // While a box is dragged, it moves to the next page once the pointer
    // is more than [EditorState.changePageThreshold] past the page bottom.
    final pageHeight = pages[0].size.height;
    final page0Box = pages[0].renderBox!;
    Offset pointerAt(double y) => page0Box.localToGlobal(Offset(200, y));

    editorState.onDragTextBox(
      first,
      pointerAt(pageHeight + EditorState.changePageThreshold - 10),
    );
    await tester.pump();
    expect(first.pageIndex, 0, reason: 'pointer not far enough yet');

    editorState.onDragTextBox(
      first,
      pointerAt(pageHeight + EditorState.changePageThreshold + 10),
    );
    await tester.pump();
    expect(first.pageIndex, 1);
    expect(pages[1].textBoxes, contains(first));
    expect(pages[0].textBoxes, isNot(contains(first)));

    // Letting go records the whole drag as one move.
    final end = first.rect;
    editorState.onMoveTextBox(
      first,
      Rect.fromLTRB(
        end.left - start.left,
        end.top - start.top,
        end.right - start.right,
        end.bottom - start.bottom,
      ),
    );
    await tester.pump();
    expect(first.pageIndex, 1);
    editorState.undo();
    await tester.pump();
    expect(first.pageIndex, 0);
    expect(pages[0].textBoxes, contains(first));
    expect(first.rect.topLeft, start.topLeft);

    // Deleting boxes records them so undo can bring them back.
    pages[0].textBoxes.remove(second);
    editorState.history.recordChange(
      HistoricDelete(strokes: const [], images: const [], textBoxes: [second]),
    );
    editorState.undo();
    await tester.pump();
    expect(pages[0].textBoxes, contains(second));

    // Every box still has its text.
    expect(first.quill.controller.document.toPlainText(), 'First\n');
    expect(second.quill.controller.document.toPlainText(), 'Second\n');

    editorState.cancelAutosaveAndMarkSaved();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });
}
