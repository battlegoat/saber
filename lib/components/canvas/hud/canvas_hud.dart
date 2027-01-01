import 'dart:async';

import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/canvas/hud/canvas_zoom_indicator.dart';
import 'package:saber/data/extensions/matrix4_extensions.dart';

class CanvasHud extends HookWidget {
  const new({
    super.key,
    required this.transformationController,
    required this.resetZoom,
    this.currentPage,
    this.pageCount = 0,
  });

  final TransformationController transformationController;
  final VoidCallback? resetZoom;

  /// The page mostly in view (from 0), for the page number above the zoom.
  final int Function()? currentPage;
  final int pageCount;

  @override
  Widget build(BuildContext context) {
    /// The opacity of the HUD
    final opacity = useState(0.0);

    /// A timer to set the opacity to 0 after inactivity
    final hideTimer = useRef<Timer?>(null);
    useEffect(
      () =>
          () => hideTimer.value?.cancel(),
      const [],
    );

    void onTransform() {
      opacity.value = 1;
      hideTimer.value?.cancel();
      hideTimer.value = Timer(
        const Duration(seconds: 5),
        () => opacity.value = 0,
      );
    }

    useOnListenableChange(transformationController, onTransform);

    return IgnorePointer(
      ignoring: opacity.value < 0.5,
      child: AnimatedOpacity(
        opacity: opacity.value,
        duration: const Duration(milliseconds: 200),
        child: Stack(
          children: [
            Positioned(
              top: 5,
              right: 5,
              child: AnimatedBuilder(
                animation: transformationController,
                builder: (context, _) => CanvasZoomIndicator(
                  scale: transformationController.value.approxScale,
                  resetZoom: resetZoom,
                  page: currentPage != null && pageCount > 0
                      ? currentPage!().clamp(0, pageCount - 1) + 1
                      : null,
                  pageCount: pageCount,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
