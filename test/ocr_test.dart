import 'dart:convert';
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
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:perfect_freehand/perfect_freehand.dart';
import 'package:saber/components/canvas/_asset_cache.dart';
import 'package:saber/components/canvas/_stroke.dart';
import 'package:saber/components/canvas/canvas_text_box.dart';
import 'package:saber/components/canvas/search_highlight.dart';
import 'package:saber/data/editor/editor_core_info.dart';
import 'package:saber/data/editor/page.dart';
import 'package:saber/data/editor/text_box.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/flavor_config.dart';
import 'package:saber/data/ocr/ocr_cache.dart';
import 'package:saber/data/ocr/ocr_service.dart';
import 'package:saber/data/ocr/page_ocr.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pages/editor/editor.dart';
import 'package:sbn/has_size.dart';
import 'package:sbn/tool_id.dart';

import 'utils/test_mock_channel_handlers.dart';

Stroke stroke(List<Offset> points, {ToolId toolId = .fountainPen}) => Stroke(
  color: Stroke.defaultColor,
  pressureEnabled: false,
  options: StrokeOptions(size: 3),
  pageIndex: 0,
  page: const HasSize(Size(1000, 1400)),
  toolId: toolId,
)..addPoints(points);

/// A vertical squiggle the height of a letter, at ([x], [y]).
Stroke letter(double x, double y, {double height = 30}) => stroke([
  Offset(x, y),
  Offset(x + 5, y + height / 2),
  Offset(x, y + height),
]);

void main() {
  group('Handwriting lines', () {
    test('strokes are grouped into lines, top to bottom', () {
      final line1 = [for (var x = 100.0; x < 300; x += 20) letter(x, 100)];
      final line2 = [for (var x = 100.0; x < 250; x += 20) letter(x, 200)];
      // The dot of an "i", just above the first line.
      final dot = stroke([const Offset(150, 92), const Offset(151, 93)]);
      final lines = PageOcr.groupIntoLines([...line2, dot, ...line1]);
      expect(lines, hasLength(2));
      expect(lines[0].toSet(), {...line1, dot});
      expect(lines[1].toSet(), line2.toSet());
    });

    test('a wide gap splits a line into two columns', () {
      final left = [for (var x = 100.0; x < 200; x += 20) letter(x, 100)];
      final right = [for (var x = 600.0; x < 700; x += 20) letter(x, 100)];
      final lines = PageOcr.groupIntoLines([...right, ...left]);
      expect(lines, hasLength(2));
      expect(lines[0].toSet(), left.toSet());
      expect(lines[1].toSet(), right.toSet());
    });

    test('highlighter strokes and shapes are left out', () {
      final lines = PageOcr.groupIntoLines([
        stroke([Offset.zero, const Offset(100, 0)], toolId: .highlighter),
        stroke([const Offset(0, 50), const Offset(100, 90)], toolId: .shapePen),
      ]);
      expect(lines, isEmpty);
    });
  });

  group('Page OCR data', () {
    test('signature changes only when the page content changes', () {
      final page = EditorPage(width: 1000, height: 1400);
      final empty = PageOcr.signatureOf(page);
      expect(PageOcr.signatureOf(EditorPage(width: 1000, height: 1400)), empty);

      page.strokes.add(letter(10, 10));
      final withStroke = PageOcr.signatureOf(page);
      expect(withStroke, isNot(empty));

      // Text boxes are searched directly, so they don't count.
      page.textBoxes.add(
        EditorTextBox(pageIndex: 0, rect: const Rect.fromLTWH(0, 0, 100, 40)),
      );
      expect(PageOcr.signatureOf(page), withStroke);

      // Highlighting doesn't change the text.
      page.strokes.add(
        stroke([Offset.zero, const Offset(50, 0)], toolId: .highlighter),
      );
      expect(PageOcr.signatureOf(page), withStroke);
    });

    test('signature ignores stroke order and point count', () {
      final a = letter(10, 10), b = letter(60, 10);
      final page = EditorPage(width: 1000, height: 1400)
        ..strokes.addAll([a, b]);
      final signature = PageOcr.signatureOf(page);

      // Saving a note can reorder its strokes.
      final reordered = EditorPage(width: 1000, height: 1400)
        ..strokes.addAll([b, a]);
      expect(PageOcr.signatureOf(reordered), signature);

      // Drawing a stroke smoothly can drop points in the middle of it.
      final dense = stroke([
        const Offset(10, 10),
        for (var i = 1; i < 20; i++) Offset(10 + i * 0.01, 10 + i * 1.5),
        const Offset(10, 40),
      ]);
      final densePage = EditorPage(width: 1000, height: 1400)
        ..strokes.add(dense);
      final before = PageOcr.signatureOf(densePage);
      dense.points.removeRange(5, 15);
      expect(PageOcr.signatureOf(densePage), before);
    });

    test('text recognised in an unchanged note is kept aside', () async {
      FlavorConfig.setup();
      final dir = await Directory.systemTemp.createTemp('saber_ocr_cache');
      addTearDown(() => dir.delete(recursive: true));
      OcrCache.directoryOverride = dir.path;
      addTearDown(() => OcrCache.directoryOverride = null);

      EditorCoreInfo note() => EditorCoreInfo(filePath: '/Shopping')
        ..pages.add(
          EditorPage(width: 1000, height: 1400)..strokes.add(letter(10, 10)),
        );
      final recognised = note();
      final page = recognised.pages.single;
      page.ocr = PageOcr(
        signature: PageOcr.signatureOf(page),
        engine: 'device',
        lines: const [OcrLine('milk', Rect.fromLTWH(10, 10, 40, 30))],
      );
      await OcrCache.save(recognised);
      expect(await OcrCache.lastModified('/Shopping'), isNotNull);

      // Opening the note again gets the text back.
      final reopened = note();
      await OcrCache.applyTo(reopened);
      expect(reopened.pages.single.ocr?.lines.single.text, 'milk');

      // But not for a page that has changed since.
      final changed = note();
      changed.pages.single.strokes.add(letter(300, 10));
      await OcrCache.applyTo(changed);
      expect(changed.pages.single.ocr, isNull);

      await OcrCache.forget('/Shopping');
      expect(await OcrCache.lastModified('/Shopping'), isNull);
    });

    test('is saved and loaded with the page', () {
      final page = EditorPage(width: 1000, height: 1400)
        ..ocr = const PageOcr(
          signature: 'abc',
          engine: 'device',
          lines: [OcrLine('Hello world', Rect.fromLTWH(10, 20, 300, 40))],
        );
      final json = jsonDecode(jsonEncode(page.toJson(OrderedAssetCache())));
      expect(json['ocr'], isNotNull);
      final loaded = PageOcr.fromJson(json['ocr'] as Map<String, dynamic>);
      expect(loaded.signature, 'abc');
      expect(loaded.engine, 'device');
      expect(loaded.lines.single.text, 'Hello world');
      expect(loaded.lines.single.rect, const Rect.fromLTWH(10, 20, 300, 40));
    });

    test('lines mostly inside another rect are covered', () {
      const box = Rect.fromLTWH(0, 0, 100, 100);
      expect(
        PageOcr.isMostlyCovered(const Rect.fromLTWH(10, 10, 50, 20), [box]),
        isTrue,
      );
      expect(
        PageOcr.isMostlyCovered(const Rect.fromLTWH(80, 80, 100, 100), [box]),
        isFalse,
      );
    });

    test('lone marks are not kept as text', () {
      expect(PageOcr.isMeaningful('-'), isFalse);
      expect(PageOcr.isMeaningful(' F .'), isFalse);
      expect(PageOcr.isMeaningful('6 Acres.'), isTrue);
      expect(PageOcr.isMeaningful('42'), isTrue);
    });

    test('a search match covers its share of the line', () {
      const match = PageTextSearchMatch(
        pageIndex: 0,
        line: OcrLine('0123456789', Rect.fromLTWH(100, 0, 200, 30)),
        start: 5,
        end: 10,
      );
      expect(match.rect, const Rect.fromLTRB(200, 0, 300, 30));
    });
  });

  group('Claude OCR', () {
    test('renders pages at a size Claude reads without resizing', () {
      for (final page in const [Size(1000, 1414), Size(1414, 1000)]) {
        final size = ClaudeOcr.renderSize(page);
        final w = size.width.toInt(), h = size.height.toInt();
        expect(w, lessThanOrEqualTo(2576));
        expect(h, lessThanOrEqualTo(2576));
        expect((w / 28).ceil() * (h / 28).ceil(), lessThanOrEqualTo(4784));
        expect(w / h, closeTo(page.width / page.height, 0.01));
        // Not needlessly small.
        expect(w * h, greaterThan(3000000));
      }
    });

    test('sends the page image and reads back lines', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      FlavorConfig.setup();
      stows.anthropicApiKey.value = 'test-key';
      stows.ocrClaudeModel.value = 0;

      late Map<String, dynamic> sent;
      late Map<String, String> headers;
      final client = MockClient((request) async {
        sent = jsonDecode(request.body) as Map<String, dynamic>;
        headers = request.headers;
        return http.Response(
          jsonEncode({
            'stop_reason': 'end_turn',
            'content': [
              {'type': 'thinking', 'thinking': ''},
              {
                'type': 'text',
                'text': jsonEncode({
                  'lines': [
                    {
                      'text': 'Buy milk',
                      'box': [10, 20, 110, 50],
                    },
                    {
                      'text': '',
                      'box': [0, 0, 1, 1],
                    },
                  ],
                }),
              },
            ],
          }),
          200,
        );
      });

      final lines = await ClaudeOcr.recognize(
        Uint8List.fromList([1, 2, 3]),
        width: 200,
        height: 300,
        client: client,
      );
      expect(lines.single.text, 'Buy milk');
      expect(lines.single.rect, const Rect.fromLTRB(10, 20, 110, 50));

      expect(headers['x-api-key'], 'test-key');
      expect(headers['anthropic-version'], '2026-10-21');
      expect(sent['model'], 'claude-opus-5-5');
      expect(sent['fallbacks'], 'default');
      expect(sent['output_config']['format']['type'], 'json_schema');
      final content = sent['messages'][0]['content'] as List;
      expect(content[0]['type'], 'image');
      expect(content[0]['source']['data'], base64Encode([1, 2, 3]));
    });

    test('a refusal or HTTP error is reported', () async {
      stows.anthropicApiKey.value = 'test-key';
      final refusal = MockClient(
        (_) async => http.Response(
          jsonEncode({'stop_reason': 'refusal', 'content': []}),
          200,
        ),
      );
      await expectLater(
        ClaudeOcr.recognize(Uint8List(0), width: 1, height: 1, client: refusal),
        throwsA(isA<ClaudeOcrException>()),
      );
      final error = MockClient((_) async => http.Response('nope', 401));
      await expectLater(
        ClaudeOcr.recognize(Uint8List(0), width: 1, height: 1, client: error),
        throwsA(isA<ClaudeOcrException>()),
      );
    });
  });

  testGoldens('Editor: handwriting is recognised and found by search', (
    tester,
  ) async {
    TestWidgetsFlutterBinding.ensureInitialized();
    setupMockPathProvider();
    setupMockPrinting();
    FlavorConfig.setup();
    stows.ocrUseClaude.value = false;
    await tester.runAsync(FileManager.init);

    // Stand in for the platform's recognisers.
    final inkCalls = <int>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('saber/ocr'),
      (call) async {
        switch (call.method) {
          case 'availability':
            return {'ink': true, 'image': true};
          case 'recognizeInk':
            final strokes = (call.arguments as Map)['strokes'] as List;
            inkCalls.add(strokes.length);
            return inkCalls.length == 1 ? 'Shopping list' : 'buy more milk';
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('saber/ocr'),
        null,
      ),
    );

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

    // Two lines of "handwriting" and a text box.
    final page = editor.coreInfo.pages.first;
    final heading = [for (var x = 100.0; x < 300; x += 20) letter(x, 100)];
    final body = [for (var x = 100.0; x < 400; x += 20) letter(x, 300)];
    final textBox = EditorTextBox(
      pageIndex: 0,
      rect: const Rect.fromLTWH(100, 600, 300, 40),
    )..quill.controller.document.insert(0, 'milk is in the fridge');
    // ignore: invalid_use_of_protected_member
    editor.setState(() {
      page.strokes.addAll([...body, ...heading]);
      page.textBoxes.add(textBox);
    });
    await tester.pump();

    await tester.runAsync(editor.runOcr);
    await tester.pump();

    // One call per line of writing, top line first.
    expect(inkCalls, [heading.length, body.length]);
    final ocr = page.ocr!;
    expect(ocr.engine, 'device');
    expect(ocr.signature, PageOcr.signatureOf(page));
    expect(ocr.lines.map((l) => l.text), ['Shopping list', 'buy more milk']);
    expect(ocr.lines[1].rect.top, closeTo(300, 1));

    // It's saved with the note.
    expect(page.toJson(OrderedAssetCache())['ocr'], isNotNull);

    // Nothing changed, so nothing is recognised again.
    await tester.runAsync(editor.runOcr);
    expect(inkCalls, hasLength(2));

    // Search finds handwriting and text boxes, in page order.
    final matches = editor.findInNote('MILK');
    expect(matches, hasLength(2));
    expect(matches[0], isA<PageTextSearchMatch>());
    expect((matches[0] as PageTextSearchMatch).line.text, 'buy more milk');
    expect(matches[1], isA<TextBoxSearchMatch>());

    await tester.tap(find.byTooltip(t.editor.search.open));
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, 'shopping');
    await tester.pump();
    expect(find.text('1 of 1'), findsOneWidget);
    expect(PageSearchHighlight.match.value?.line.text, 'Shopping list');
    expect(CanvasTextBox.searchMatch.value, isNull);
    expect(find.byType(PageSearchHighlight), findsWidgets);

    // A changed page is recognised again.
    // ignore: invalid_use_of_protected_member
    editor.setState(() => page.strokes.add(letter(500, 300)));
    expect(PageOcrRunner.isStale(page, 'device'), isTrue);

    await tester.tap(find.byTooltip(t.editor.search.close));
    await tester.pump();
    expect(PageSearchHighlight.match.value, isNull);

    // If Saber crashed during native OCR, OCR is turned off and not run.
    NativeOcr.markerDirectory = Directory('$tmpDir/saber-test-support');
    addTearDown(() => NativeOcr.markerDirectory = null);
    File('${NativeOcr.markerDirectory!.path}/ocr_in_progress')
      ..createSync(recursive: true)
      ..writeAsStringSync('crashed');
    inkCalls.clear();
    await tester.runAsync(editor.runOcr);
    await tester.pump();
    expect(stows.ocrEnabled.value, isFalse);
    expect(inkCalls, isEmpty);
    expect(find.text(t.editor.ocr.turnedOffAfterCrash), findsOneWidget);
    stows.ocrEnabled.value = true;

    editor.cancelAutosaveAndMarkSaved();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });
}
