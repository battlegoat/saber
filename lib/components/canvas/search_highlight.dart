import 'package:material_ui/material_ui.dart';
import 'package:saber/data/ocr/page_ocr.dart';

/// A search match in text recognised on a page (handwriting, PDF text
/// or text in a picture).
class PageTextSearchMatch {
  const new({
    required this.pageIndex,
    required this.line,
    required this.start,
    required this.end,
  });

  final int pageIndex;
  final OcrLine line;

  /// Where the match starts and ends in [line]'s text.
  final int start;
  final int end;

  /// Roughly where the matched words are: the part of the line's box
  /// in proportion to where they fall in its text.
  Rect get rect {
    final length = line.text.length;
    if (length == 0) return line.rect;
    final box = line.rect;
    final left = box.left + box.width * start / length;
    final right = box.left + box.width * end / length;
    return Rect.fromLTRB(left, box.top, right, box.bottom);
  }
}

/// Highlights the current [PageTextSearchMatch] on its page.
class PageSearchHighlight extends StatelessWidget {
  const new({super.key, required this.pageIndex});

  final int pageIndex;

  static final match = ValueNotifier<PageTextSearchMatch?>(null);

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: match,
      builder: (context, match, _) {
        if (match == null || match.pageIndex != pageIndex) {
          return const SizedBox.shrink();
        }
        return Positioned.fromRect(
          rect: match.rect.inflate(4),
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Colors.orange.withValues(alpha: 0.35),
                border: Border.all(color: Colors.orange, width: 2),
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ),
        );
      },
    );
  }
}
