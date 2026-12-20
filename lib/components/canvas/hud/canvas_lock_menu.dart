import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/i18n/strings.g.dart';

/// A button that opens a menu to lock or unlock zooming, single-finger
/// panning and diagonal panning, or to go to a set zoom level.
/// It shows a closed lock if any is locked.
class CanvasLockMenu extends StatelessWidget {
  const new({super.key, required this.zoomToActual, required this.zoomToPage});

  /// Zooms to 1.0x.
  final VoidCallback zoomToActual;

  /// Zooms so that one whole page fits the screen.
  final VoidCallback zoomToPage;

  @override
  Widget build(BuildContext context) {
    final zoom = stows.lastZoomLock;
    final singleFinger = stows.lastSingleFingerPanLock;
    final axisAligned = stows.lastAxisAlignedPanLock;

    PopupMenuItem<VoidCallback> item(
      VoidCallback onSelected,
      IconData icon,
      String label,
    ) => PopupMenuItem(
      value: onSelected,
      child: Row(
        spacing: 12,
        children: [
          Icon(icon),
          Flexible(child: Text(label)),
        ],
      ),
    );

    VoidCallback toggle(ValueNotifier<bool> lock) =>
        () => lock.value = !lock.value;

    return ListenableBuilder(
      listenable: Listenable.merge([zoom, singleFinger, axisAligned]),
      builder: (context, _) => PopupMenuButton<VoidCallback>(
        icon: Icon(
          zoom.value || singleFinger.value || axisAligned.value
              ? Icons.lock
              : Icons.lock_open,
        ),
        tooltip: t.editor.hud.menu,
        position: .under,
        onSelected: (action) => action(),
        itemBuilder: (context) => [
          item(
            toggle(zoom),
            zoom.value ? Icons.lock : Icons.lock_open,
            zoom.value ? t.editor.hud.unlockZoom : t.editor.hud.lockZoom,
          ),
          item(
            toggle(singleFinger),
            singleFinger.value ? Icons.pinch : Icons.swipe_up,
            singleFinger.value
                ? t.editor.hud.unlockSingleFingerPan
                : t.editor.hud.lockSingleFingerPan,
          ),
          item(
            toggle(axisAligned),
            axisAligned.value ? Symbols.drag_pan : Icons.open_with,
            axisAligned.value
                ? t.editor.hud.unlockAxisAlignedPan
                : t.editor.hud.lockAxisAlignedPan,
          ),
          const PopupMenuDivider(),
          item(zoomToActual, Symbols.fit_width, t.editor.hud.zoomToActual),
          item(zoomToPage, Symbols.fit_page, t.editor.hud.zoomToPage),
        ],
      ),
    );
  }
}
