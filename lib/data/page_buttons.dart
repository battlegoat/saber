import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// A Boox's page buttons, which it sends as volume keys. While [enabled],
/// Android's main activity catches them before any view (and before the
/// volume changes) and passes them on to [onTurnPage].
abstract final class PageButtons {
  static const _channel = MethodChannel('saber/page_buttons');

  /// Called with `true` to go forward a page, `false` to go back.
  static ValueChanged<bool>? _onTurnPage;

  static var _enabled = false;

  /// Catches the buttons and sends them to [onTurnPage]; or with null,
  /// lets them change the volume again.
  static Future<void> listen(ValueChanged<bool>? onTurnPage) async {
    _onTurnPage = onTurnPage;
    final enabled = onTurnPage != null;
    if (enabled == _enabled || kIsWeb || !Platform.isAndroid) return;
    _enabled = enabled;
    _channel.setMethodCallHandler(_handle);
    try {
      await _channel.invokeMethod('setEnabled', enabled);
    } on MissingPluginException {
      // Not in this build of the app.
    }
  }

  static Future<void> _handle(MethodCall call) async {
    if (call.method == 'turnPage') _onTurnPage?.call(call.arguments as bool);
  }
}
