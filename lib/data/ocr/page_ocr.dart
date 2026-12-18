import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/canvas/_stroke.dart';
import 'package:saber/components/canvas/image/editor_image.dart';
import 'package:saber/data/editor/page.dart';
import 'package:sbn/tool_id.dart';

/// A line of text recognised on a page, with where it is on the page.
class OcrLine {
  const new(this.text, this.rect);

  final String text;

  /// In page coordinates.
  final Rect rect;

  factory fromJson(Map<String, dynamic> json) => OcrLine(
    json['t'] as String? ?? '',
    Rect.fromLTWH(
      (json['x'] as num?)?.toDouble() ?? 0,
      (json['y'] as num?)?.toDouble() ?? 0,
      (json['w'] as num?)?.toDouble() ?? 0,
      (json['h'] as num?)?.toDouble() ?? 0,
    ),
  );

  Map<String, dynamic> toJson() => {
    't': text,
    'x': _round(rect.left),
    'y': _round(rect.top),
    'w': _round(rect.width),
    'h': _round(rect.height),
  };

  static double _round(double value) => (value * 10).roundToDouble() / 10;

  @override
  String toString() => 'OcrLine($text, $rect)';
}

/// The text recognised on a page (handwriting, PDF text and text in
/// pictures), saved with the note so it can be searched.
class PageOcr {
  const new({
    required this.signature,
    required this.engine,
    required this.lines,
  });

  /// A fingerprint of the page content the text was recognised from.
  /// When the page changes, its text is recognised again.
  final String signature;

  /// Which engine recognised it, e.g. `device` or `claude`.
  final String engine;

  final List<OcrLine> lines;

  factory fromJson(Map<String, dynamic> json) => PageOcr(
    signature: json['s'] as String? ?? '',
    engine: json['e'] as String? ?? '',
    lines: [
      for (final line in json['l'] as List? ?? const [])
        OcrLine.fromJson((line as Map).cast<String, dynamic>()),
    ],
  );

  Map<String, dynamic> toJson() => {
    's': signature,
    'e': engine,
    'l': [for (final line in lines) line.toJson()],
  };

  /// A fingerprint of everything on [page] that OCR reads:
  /// strokes, pictures and the background (e.g. a PDF page).
  /// Text boxes are left out: they are searched directly.
  static String signatureOf(EditorPage page) {
    final buffer = StringBuffer()
      ..write(page.size.width.round())
      ..write('x')
      ..write(page.size.height.round());
    // In any order: saving a note can reorder its strokes.
    final strokes = <String>[
      for (final stroke in page.strokes)
        if (isTextStroke(stroke) && !stroke.isEmpty)
          // Not the number of points: that drops when a stroke is first
          // drawn smoothly, without the writing changing.
          '|s${stroke.toolId.id},'
              '${stroke.pathPoints.first.dx.round()},'
              '${stroke.pathPoints.first.dy.round()},'
              '${stroke.pathPoints.last.dx.round()},'
              '${stroke.pathPoints.last.dy.round()}',
    ]..sort();
    strokes.forEach(buffer.write);
    void writeImage(EditorImage image) {
      final rect = image.dstRect;
      buffer
        ..write('|i')
        ..write(image.id)
        ..write(image.extension)
        ..write(',')
        ..write(rect.left.round())
        ..write(',')
        ..write(rect.top.round())
        ..write(',')
        ..write(rect.width.round())
        ..write(',')
        ..write(rect.height.round())
        ..write(',')
        ..write(image.quarterTurns);
      if (image is PdfEditorImage) buffer.write('p${image.pdfPage}');
    }

    // Pictures in any order too.
    final images = <String>[];
    for (final image in page.images) {
      final start = buffer.length;
      writeImage(image);
      final text = buffer.toString();
      images.add(text.substring(start));
      buffer
        ..clear()
        ..write(text.substring(0, start));
    }
    (images..sort()).forEach(buffer.write);
    final background = page.backgroundImage;
    if (background != null) {
      buffer.write('|b');
      writeImage(background);
    }
    return sha1.convert(utf8.encode(buffer.toString())).toString();
  }

  /// Whether [stroke] could be handwriting. Highlighter marks and
  /// recognised shapes are left out.
  static bool isTextStroke(Stroke stroke) =>
      stroke.toolId != ToolId.highlighter &&
      stroke.toolId != ToolId.shapePen &&
      stroke.toolId != ToolId.laserPointer &&
      !stroke.isEmpty;

  static Rect strokeBounds(Stroke stroke) {
    var left = double.infinity, top = double.infinity;
    var right = double.negativeInfinity, bottom = double.negativeInfinity;
    for (final point in stroke.pathPoints) {
      left = min(left, point.dx);
      top = min(top, point.dy);
      right = max(right, point.dx);
      bottom = max(bottom, point.dy);
    }
    return Rect.fromLTRB(left, top, right, bottom);
  }

  /// Groups handwriting strokes into lines of writing, top to bottom,
  /// so each line can be recognised on its own.
  ///
  /// Strokes overlapping vertically form a line. Small strokes (dots,
  /// accents) join the nearest line. A wide gap splits a line, so two
  /// columns of notes don't merge.
  static List<List<Stroke>> groupIntoLines(Iterable<Stroke> strokes) {
    final items = [
      for (final stroke in strokes)
        if (isTextStroke(stroke)) (stroke: stroke, rect: strokeBounds(stroke)),
    ];
    if (items.isEmpty) return const [];

    final heights = [for (final item in items) item.rect.height]..sort();
    final medianHeight = max(heights[heights.length ~/ 2], 4.0);
    final minHeight = medianHeight * 0.35;

    final big = items.where((i) => i.rect.height >= minHeight).toList()
      ..sort((a, b) => a.rect.center.dy.compareTo(b.rect.center.dy));
    final small = items.where((i) => i.rect.height < minHeight);

    final lines = <({List<Stroke> strokes, Rect rect})>[];
    for (final item in big) {
      final r = item.rect;
      int? best;
      var bestOverlap = 0.0;
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i].rect;
        final overlap = min(r.bottom, line.bottom) - max(r.top, line.top);
        final needed = 0.4 * min(r.height, line.height);
        if (overlap > needed && overlap > bestOverlap) {
          best = i;
          bestOverlap = overlap;
        }
      }
      if (best == null) {
        lines.add((strokes: [item.stroke], rect: r));
      } else {
        final line = lines[best];
        lines[best] = (
          strokes: line.strokes..add(item.stroke),
          rect: line.rect.expandToInclude(r),
        );
      }
    }

    for (final item in small) {
      final center = item.rect.center;
      int? best;
      var bestDistance = double.infinity;
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i].rect;
        final dy = center.dy < line.top
            ? line.top - center.dy
            : center.dy > line.bottom
            ? center.dy - line.bottom
            : 0.0;
        final dx = center.dx < line.left
            ? line.left - center.dx
            : center.dx > line.right
            ? center.dx - line.right
            : 0.0;
        final distance = dy + dx;
        if (dy <= medianHeight &&
            dx <= medianHeight &&
            distance < bestDistance) {
          best = i;
          bestDistance = distance;
        }
      }
      if (best == null) {
        lines.add((strokes: [item.stroke], rect: item.rect));
      } else {
        final line = lines[best];
        lines[best] = (
          strokes: line.strokes..add(item.stroke),
          rect: line.rect.expandToInclude(item.rect),
        );
      }
    }

    // Split each line where there's a wide horizontal gap.
    final result = <List<Stroke>>[];
    final ordered = [...lines]
      ..sort((a, b) => a.rect.top.compareTo(b.rect.top));
    for (final line in ordered) {
      final sorted = [...line.strokes]
        ..sort((a, b) => strokeBounds(a).left.compareTo(strokeBounds(b).left));
      final gapLimit = max(line.rect.height, medianHeight) * 3;
      var current = <Stroke>[];
      var currentRight = double.negativeInfinity;
      for (final stroke in sorted) {
        final bounds = strokeBounds(stroke);
        if (current.isNotEmpty && bounds.left - currentRight > gapLimit) {
          result.add(current);
          current = [];
          currentRight = double.negativeInfinity;
        }
        current.add(stroke);
        currentRight = max(currentRight, bounds.right);
      }
      if (current.isNotEmpty) result.add(current);
    }
    return result;
  }

  static Rect boundsOfStrokes(Iterable<Stroke> strokes) =>
      strokes.map(strokeBounds).reduce((a, b) => a.expandToInclude(b));

  /// Whether recognised [text] is worth keeping: at least two letters
  /// or digits, so lone marks like "-" or "F" are dropped.
  static bool isMeaningful(String text) =>
      RegExp(r'[\p{L}\p{N}]', unicode: true).allMatches(text).length >= 2;

  /// Whether most of [line] lies inside one of [covered], e.g. text
  /// already found another way.
  static bool isMostlyCovered(Rect line, Iterable<Rect> covered) {
    final area = line.width * line.height;
    if (area <= 0) return false;
    for (final rect in covered) {
      final overlap = line.intersect(rect);
      if (overlap.width <= 0 || overlap.height <= 0) continue;
      if (overlap.width * overlap.height >= area * 0.5) return true;
    }
    return false;
  }
}
