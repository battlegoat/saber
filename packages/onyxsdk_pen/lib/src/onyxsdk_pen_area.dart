import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:onyxsdk_pen/onyxsdk_pen.dart';

/// Renders a native Android view which uses the Onyx SDK to draw on the screen.
class OnyxSdkPenArea extends StatefulWidget {
  const new({
    super.key,
    this.refreshDelay = const Duration(seconds: 1),
    this.strokeStyle = OnyxStrokeStyle.fountainPen,
    this.strokeColor = const Color(0xFF000000),
    this.strokeWidth = 3.0,
    this.limitRects,
    required this.child,
  });

  /// The delay after the pen stroke is finished before the screen is refreshed.
  ///
  /// Setting this too low will cause the screen to refresh while the user
  /// is still writing, which will make the screen get stuck in a half-drawn
  /// state.
  final Duration refreshDelay;
  final OnyxStrokeStyle strokeStyle;
  final Color strokeColor;

  /// The stroke width in physical pixels.
  final double strokeWidth;

  /// Where the pen draws natively, in [area]'s logical coordinates
  /// (sent to Onyx in screen pixels)
  /// (e.g. the pages on screen), asked for once scrolling or zooming
  /// settles. Null means the whole area.
  final List<Rect> Function(RenderBox area)? limitRects;

  final Widget child;

  /// Whether this is an Onyx device, once [init] has finished.
  static bool get isOnyxDevice => _OnyxSdkPenAreaState._isOnyxDevice ?? false;

  /// Pretends to be on (or off) an Onyx device, for tests.
  @visibleForTesting
  static set debugIsOnyxDevice(bool value) =>
      _OnyxSdkPenAreaState._isOnyxDevice = value;

  @override
  State<OnyxSdkPenArea> createState() => _OnyxSdkPenAreaState();

  /// Optional method to initialize the onyxsdk_pen package.
  ///
  /// This method should be called in the main() method before runApp(),
  /// or before the first OnyxSdkPenArea widget is created.
  ///
  /// Returns true if the device is an Onyx device, false otherwise.
  static Future<bool> init() async {
    return await _OnyxSdkPenAreaState._findIsOnyxDevice();
  }
}

class _OnyxSdkPenAreaState extends State<OnyxSdkPenArea>
    with WidgetsBindingObserver {
  static bool? _isOnyxDevice = (kIsWeb || !Platform.isAndroid) ? false : null;
  static Future<bool> _findIsOnyxDevice() async {
    if (_isOnyxDevice != null) return _isOnyxDevice!;

    // use the platform interface to check if the device is an Onyx device
    return _isOnyxDevice = await OnyxsdkPenPlatform.instance.isOnyxDevice();
  }

  bool get isOnyxDevice {
    if (_isOnyxDevice != null) return _isOnyxDevice!;

    _findIsOnyxDevice().then((isOnyxDevice) {
      if (isOnyxDevice != _isOnyxDevice) {
        setState(() {
          _isOnyxDevice = isOnyxDevice;
        });
      }
    });

    // assume it's an Onyx device until the Future completes
    return _isOnyxDevice = true;
  }

  /// Parameters to pass to the platform side
  late final creationParams = <String, dynamic>{
    'refreshDelayMs': widget.refreshDelay.inMilliseconds,
    'strokeStyle': widget.strokeStyle.value,
    'strokeColor': widget.strokeColor.toARGB32(),
    'strokeWidth': widget.strokeWidth,
  };
  static const channel = MethodChannel('onyxsdk_pen_area');

  /// This is used in the platform side to register the view.
  static const viewType = 'onyxsdk_pen_area';

  @override
  void didUpdateWidget(OnyxSdkPenArea oldWidget) {
    super.didUpdateWidget(oldWidget);

    final newParams = <String, dynamic>{
      'refreshDelayMs': widget.refreshDelay.inMilliseconds,
      'strokeStyle': widget.strokeStyle.value,
      'strokeColor': widget.strokeColor.toARGB32(),
      'strokeWidth': widget.strokeWidth,
    };
    if (!mapEquals(newParams, _sentParams)) {
      creationParams.addAll(newParams);
      // Only the style switches drawing on or off, so send it at once;
      // width changes (zooming) come in bursts, so wait for them to settle.
      final styleChanged =
          newParams['strokeStyle'] != _sentParams['strokeStyle'];
      _strokeTimer?.cancel();
      if (styleChanged) {
        _sendStroke();
      } else {
        _strokeTimer = Timer(_settleDelay, _sendStroke);
      }
    }

    _scheduleLimitRects();
  }

  static const _settleDelay = Duration(milliseconds: 150);
  late var _sentParams = Map<String, dynamic>.of(creationParams);
  Timer? _strokeTimer;
  Timer? _limitTimer;
  List<int>? _sentLimitRects;

  void _sendStroke() {
    _sentParams = Map<String, dynamic>.of(creationParams);
    channel.invokeMethod('updateStroke', creationParams).catchError((e) {});
  }

  void _scheduleLimitRects() {
    _limitTimer?.cancel();
    _limitTimer = Timer(_settleDelay, _sendLimitRects);
  }

  void _sendLimitRects() {
    if (!mounted) return;
    final box = context.findRenderObject();
    if (widget.limitRects == null || box is! RenderBox || !box.hasSize) return;
    // Onyx wants screen coordinates. The native view can't tell where it
    // is on screen (Android places it at 0,0 however Flutter shows it),
    // so they are worked out here: Flutter's view fills the screen.
    final origin = box.localToGlobal(Offset.zero);
    final rects = widget.limitRects!(box).map((r) => r.shift(origin));
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;
    final flat = <int>[
      for (final rect in rects) ...[
        (rect.left * dpr).floor(),
        (rect.top * dpr).floor(),
        (rect.right * dpr).ceil(),
        (rect.bottom * dpr).ceil(),
      ],
    ];
    if (listEquals(flat, _sentLimitRects)) return;
    _sentLimitRects = flat;
    channel.invokeMethod('setLimitRects', flat).catchError((e) {});
  }

  @override
  void dispose() {
    _strokeTimer?.cancel();
    _limitTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void initState() {
    WidgetsBinding.instance.addObserver(this);
    super.initState();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) async {
    switch (state) {
      case AppLifecycleState.resumed:
        channel.invokeMethod('setDraw', true).catchError((e) {});
      case AppLifecycleState.paused:
        channel.invokeMethod('setDraw', false).catchError((e) {});
      default:
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!isOnyxDevice) return widget.child;
    return Stack(
      fit: StackFit.expand,
      children: [
        Opacity(
          opacity: 0,
          child: AndroidView(
            viewType: viewType,
            onPlatformViewCreated: (_) => _scheduleLimitRects(),
            creationParams: creationParams,
            creationParamsCodec: const StandardMessageCodec(),
            gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
              Factory<OneSequenceGestureRecognizer>(
                () => EagerGestureRecognizer(),
              ),
            },
          ),
        ),
        widget.child,
      ],
    );
  }
}
