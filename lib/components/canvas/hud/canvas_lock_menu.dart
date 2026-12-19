import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/i18n/strings.g.dart';

/// A button that opens a menu to lock or unlock zooming, single-finger
/// panning and diagonal panning. It shows a closed lock if any is locked.
class CanvasLockMenu extends StatelessWidget {
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final zoom = stows.lastZoomLock;
    final singleFinger = stows.lastSingleFingerPanLock;
    final axisAligned = stows.lastAxisAlignedPanLock;

    PopupMenuItem<ValueNotifier<bool>> item(
      ValueNotifier<bool> lock,
      IconData icon,
      String label,
    ) => PopupMenuItem(
      value: lock,
      child: Row(
        spacing: 12,
        children: [
          Icon(icon),
          Flexible(child: Text(label)),
        ],
      ),
    );

    return ListenableBuilder(
      listenable: Listenable.merge([zoom, singleFinger, axisAligned]),
      builder: (context, _) => PopupMenuButton<ValueNotifier<bool>>(
        icon: Icon(
          zoom.value || singleFinger.value || axisAligned.value
              ? Icons.lock
              : Icons.lock_open,
        ),
        tooltip: t.editor.hud.menu,
        position: .under,
        onSelected: (lock) => lock.value = !lock.value,
        itemBuilder: (context) => [
          item(
            zoom,
            zoom.value ? Icons.lock : Icons.lock_open,
            zoom.value ? t.editor.hud.unlockZoom : t.editor.hud.lockZoom,
          ),
          item(
            singleFinger,
            singleFinger.value ? Icons.pinch : Icons.swipe_up,
            singleFinger.value
                ? t.editor.hud.unlockSingleFingerPan
                : t.editor.hud.lockSingleFingerPan,
          ),
          item(
            axisAligned,
            axisAligned.value ? Symbols.drag_pan : Icons.open_with,
            axisAligned.value
                ? t.editor.hud.unlockAxisAlignedPan
                : t.editor.hud.lockAxisAlignedPan,
          ),
        ],
      ),
    );
  }
}
