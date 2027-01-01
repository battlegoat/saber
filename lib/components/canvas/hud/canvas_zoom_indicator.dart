import 'package:material_ui/material_ui.dart' hide TransformationController;

class CanvasZoomIndicator extends StatelessWidget {
  const new({
    super.key,
    required this.scale,
    required this.resetZoom,
    this.page,
    this.pageCount = 0,
  });

  final double scale;
  final VoidCallback? resetZoom;

  /// The page in view (from 1), shown as e.g. "2/14" just above the zoom.
  final int? page;
  final int pageCount;

  @override
  Widget build(BuildContext context) {
    final colorScheme = ColorScheme.of(context);
    return InkWell(
      onTap: resetZoom,
      child: Container(
        decoration: BoxDecoration(
          color: colorScheme.surface.withValues(alpha: 0.5),
          borderRadius: const .all(.circular(16)),
        ),
        padding: const .all(5),
        child: Text(
          [
            if (page != null) '$page/$pageCount',
            '${scale.toStringAsFixed(1)}x',
          ].join('\n'),
          textAlign: .end,
          style: TextStyle(color: colorScheme.onSurface, height: 1.2),
        ),
      ),
    );
  }
}
