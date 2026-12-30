import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:perfect_freehand/perfect_freehand.dart';
import 'package:saber/components/canvas/_canvas_painter.dart';
import 'package:saber/components/canvas/_stroke.dart';
import 'package:saber/components/canvas/inner_canvas.dart';
import 'package:saber/data/editor/editor_core_info.dart';
import 'package:saber/data/editor/page.dart';
import 'package:saber/data/flavor_config.dart';

const _pageSize = Size(300, 400);

void main() {
  setUp(FlavorConfig.setup);
  tearDown(() => InnerCanvas.snapshotInkWhileDrawing = true);

  testWidgets('ink snapshot only exists while a stroke is drawn', (
    tester,
  ) async {
    final coreInfo = _coreInfo();
    final stroke = _stroke(const Offset(20, 300), const Offset(280, 380));

    await tester.pumpWidget(_canvas(coreInfo, currentStroke: null));
    expect(_snapshot(tester), isNull);
    expect(_painter(tester).cachedInk, isNull);

    await tester.pumpWidget(_canvas(coreInfo, currentStroke: stroke));
    final snapshot = _snapshot(tester);
    expect(snapshot, isNotNull);
    expect(_painter(tester).cachedInk, same(snapshot));
    // The whole page is small enough to snapshot at once.
    expect(snapshot!.rect.contains(Offset.zero), isTrue);
    expect(snapshot.rect.right, greaterThanOrEqualTo(_pageSize.width));
    expect(snapshot.rect.bottom, greaterThanOrEqualTo(_pageSize.height));
    // At the screen's resolution.
    final dpr = tester.view.devicePixelRatio;
    expect(snapshot.image.width, (_pageSize.width * dpr).ceil());

    // The same snapshot is kept while the stroke grows.
    stroke.addPoint(const Offset(200, 390));
    await tester.pumpWidget(_canvas(coreInfo, currentStroke: stroke));
    expect(_snapshot(tester), same(snapshot));

    // And dropped when the stroke ends.
    await tester.pumpWidget(_canvas(coreInfo, currentStroke: null));
    expect(_snapshot(tester), isNull);
    expect(_painter(tester).cachedInk, isNull);
  });

  testWidgets('no snapshot for a page without ink', (tester) async {
    final coreInfo = _coreInfo(strokes: 0);
    final stroke = _stroke(const Offset(20, 300), const Offset(280, 380));
    await tester.pumpWidget(_canvas(coreInfo, currentStroke: stroke));
    expect(_snapshot(tester), isNull);
  });

  test('a large page only snapshots the part in view', () {
    final page = EditorPage(size: const Size(1000, 1400));
    page.strokes.add(_stroke(const Offset(10, 10), const Offset(990, 1390)));
    final painter = _painterFor(page);

    final snapshot = InkSnapshot.capture(
      painter: painter,
      pageSize: page.size,
      visibleRect: const Rect.fromLTWH(400, 600, 200, 200),
      pixelsPerUnit: 10, // 10000 x 14000 px for the whole page
    )!;
    addTearDown(snapshot.dispose);

    expect(snapshot.rect.contains(const Offset(500, 700)), isTrue);
    expect(snapshot.rect.width, lessThan(page.size.width));
    expect(snapshot.image.width, lessThanOrEqualTo(InkSnapshot.maxSide));
    expect(snapshot.image.height, lessThanOrEqualTo(InkSnapshot.maxSide));
  });

  testWidgets('the page looks the same drawn from the snapshot', (
    tester,
  ) async {
    final coreInfo = _coreInfo();
    final stroke = _stroke(const Offset(20, 300), const Offset(280, 380));

    Future<ui.Image> render() async {
      await tester.pumpWidget(_canvas(coreInfo, currentStroke: stroke));
      await tester.pump();
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(_boundaryKey),
      );
      return (await tester.runAsync(
        () => boundary.toImage(pixelRatio: tester.view.devicePixelRatio),
      ))!;
    }

    InnerCanvas.snapshotInkWhileDrawing = false;
    final vector = await render();
    expect(_snapshot(tester), isNull);

    // A fresh widget, so the snapshot is taken.
    await tester.pumpWidget(const SizedBox());
    InnerCanvas.snapshotInkWhileDrawing = true;
    final cached = await render();
    expect(_snapshot(tester), isNotNull);

    final a = (await tester.runAsync(() => vector.toByteData()))!;
    final b = (await tester.runAsync(() => cached.toByteData()))!;
    expect(a.lengthInBytes, b.lengthInBytes);

    var differentPixels = 0;
    var inkPixels = 0;
    for (var i = 0; i < a.lengthInBytes; i += 4) {
      var maxDiff = 0;
      for (var c = 0; c < 3; c++) {
        maxDiff = max(maxDiff, (a.getUint8(i + c) - b.getUint8(i + c)).abs());
      }
      if (maxDiff > 48) differentPixels++;
      if (a.getUint8(i) < 128) inkPixels++;
    }
    expect(inkPixels, greaterThan(1000), reason: 'the page has ink on it');
    // Only antialiasing at stroke edges may differ.
    expect(differentPixels, lessThan(inkPixels * 0.02));
  });
}

const _boundaryKey = Key('page');

EditorCoreInfo _coreInfo({int strokes = 40}) {
  final page = EditorPage(size: _pageSize);
  final random = Random(1);
  for (var i = 0; i < strokes; i++) {
    page.strokes.add(
      _stroke(
        Offset(random.nextDouble() * 300, random.nextDouble() * 280),
        Offset(random.nextDouble() * 300, random.nextDouble() * 280),
      ),
    );
  }
  return EditorCoreInfo(filePath: '/ink_snapshot_test')..pages.add(page);
}

Stroke _stroke(Offset from, Offset to) {
  final stroke = Stroke(
    color: Colors.black,
    pressureEnabled: false,
    options: StrokeOptions(size: 4),
    pageIndex: 0,
    page: EditorPage(size: _pageSize),
    toolId: .ballpointPen,
  );
  for (var t = 0.0; t <= 1; t += 0.05) {
    stroke.addPoint(Offset.lerp(from, to, t)!);
  }
  return stroke;
}

Widget _canvas(EditorCoreInfo coreInfo, {required Stroke? currentStroke}) {
  return MaterialApp(
    home: Align(
      alignment: Alignment.topLeft,
      child: RepaintBoundary(
        key: _boundaryKey,
        child: InnerCanvas(
          pageIndex: 0,
          width: _pageSize.width,
          height: _pageSize.height,
          showPageIndicator: false,
          coreInfo: coreInfo,
          currentStroke: currentStroke,
          currentStrokeDetectedShape: null,
          currentSelection: null,
          currentToolIsSelect: false,
          currentScale: 1,
        ),
      ),
    ),
  );
}

InkSnapshot? _snapshot(WidgetTester tester) {
  // ignore: invalid_use_of_visible_for_testing_member
  return (tester.state(find.byType(InnerCanvas)) as dynamic).inkSnapshot
      as InkSnapshot?;
}

CanvasPainter _painter(WidgetTester tester) {
  return tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .map((p) => p.foregroundPainter)
          .whereType<CanvasPainter>()
          .single;
}

CanvasPainter _painterFor(EditorPage page) => CanvasPainter(
  strokes: page.strokes,
  laserStrokes: const [],
  currentStroke: null,
  currentSelection: null,
  primaryColor: Colors.blue,
  page: page,
  showPageIndicator: false,
  pageIndex: 0,
  totalPages: 1,
  currentScale: 1,
  defaultTextStyle: const TextStyle(),
);
