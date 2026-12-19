import 'dart:ui';

import 'package:saber/components/canvas/_stroke.dart';
import 'package:saber/data/ocr/ocr_service.dart';
import 'package:saber/data/ocr/page_ocr.dart';

/// Turns handwriting into text to put in a text box.
abstract final class HandwritingReader {
  /// A line of writing that ends further across than this was probably
  /// continued below because it ran out of room.
  static const _fullLine = 0.7;

  /// Reads [strokes], written in an area [width] wide, in the order they
  /// were written.
  ///
  /// Writing that reached the right side and went on below is joined with a
  /// space, since the text box wraps its own lines. Other line breaks are
  /// kept, e.g. for a list.
  static Future<String> read(
    List<Stroke> strokes, {
    required double width,
  }) async {
    final order = {for (final (i, stroke) in strokes.indexed) stroke: i};
    final text = StringBuffer();
    Rect? previous;
    for (final line in PageOcr.groupIntoLines(strokes)) {
      // The recogniser expects strokes in the order they were written.
      line.sort((a, b) => order[a]!.compareTo(order[b]!));
      final read = await NativeOcr.recognizeInk(line);
      if (read.isEmpty) continue;

      final bounds = PageOcr.boundsOfStrokes(line);
      if (previous != null) {
        final sameLine =
            bounds.center.dy > previous.top &&
            bounds.center.dy < previous.bottom;
        final wrapped = previous.right > width * _fullLine;
        text.write(sameLine || wrapped ? ' ' : '\n');
      }
      text.write(read);
      previous = bounds;
    }
    return text.toString();
  }

  /// [text] with the spaces it needs to go into [existing] at
  /// [start] to [end] without running into the words there.
  static String spaced(String text, String existing, int start, int end) {
    final before = start > 0 ? existing[start - 1] : ' ';
    final after = end < existing.length ? existing[end] : ' ';
    final word = RegExp(r'[\p{L}\p{N}]', unicode: true);
    final needsSpaceBefore =
        !RegExp(r'[\s(\[{"“‘/-]').hasMatch(before) &&
        !RegExp(r'^[.,;:!?)\]}]').hasMatch(text);
    return '${needsSpaceBefore ? ' ' : ''}$text'
        '${word.hasMatch(after) ? ' ' : ''}';
  }
}
