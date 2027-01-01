import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/canvas/_canvas_background_painter.dart';

/// Paints a lined page and returns the set of colors in its pixels.
Future<Set<int>> _pixelColors({required bool eink}) async {
  const size = Size(200, 200);
  final recorder = ui.PictureRecorder();
  CanvasBackgroundPainter(
    invert: false,
    eink: eink,
    backgroundColor: Colors.white,
    backgroundPattern: .lined,
    lineHeight: 40,
    lineThickness: 3,
  ).paint(Canvas(recorder), size);
  final image = await recorder.endRecording().toImage(200, 200);
  final bytes = (await image.toByteData())!;
  image.dispose();
  return {for (var i = 0; i < bytes.lengthInBytes; i += 4) bytes.getUint32(i)};
}

/// How many rows of a column of the lined page are not white.
Future<int> _inkedRows({required bool eink}) async {
  final recorder = ui.PictureRecorder();
  CanvasBackgroundPainter(
    invert: false,
    eink: eink,
    backgroundColor: Colors.white,
    backgroundPattern: .lined,
    lineHeight: 40,
    lineThickness: 3,
  ).paint(Canvas(recorder), const Size(200, 200));
  final image = await recorder.endRecording().toImage(200, 200);
  final bytes = (await image.toByteData())!;
  image.dispose();
  var rows = 0;
  for (var y = 0; y < 200; y++) {
    if (bytes.getUint32((y * 200 + 100) * 4) != 0xFFFFFFFF) rows++;
  }
  return rows;
}

void main() {
  const white = 0xFFFFFFFF, black = 0x000000FF; // RGBA

  test('lines are light colors normally', () async {
    final colors = await _pixelColors(eink: false);
    expect(colors, contains(white));
    expect(colors, isNot(contains(black)));
    expect(colors.length, greaterThan(1));
  });

  test('on e-ink, lines are solid black, with no grey', () async {
    final colors = await _pixelColors(eink: true);
    expect(colors, {white, black});
  });

  test('on e-ink, lines are hairlines', () async {
    final normal = await _inkedRows(eink: false);
    final eink = await _inkedRows(eink: true);
    expect(eink, greaterThan(0));
    expect(eink, lessThan(normal / 2));
  });
}
