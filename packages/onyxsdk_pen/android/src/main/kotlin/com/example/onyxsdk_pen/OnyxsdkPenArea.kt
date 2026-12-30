package com.example.onyxsdk_pen

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.util.Log
import android.view.SurfaceView
import android.view.View
import com.onyx.android.sdk.data.note.TouchPoint
import com.onyx.android.sdk.pen.RawInputCallback
import com.onyx.android.sdk.pen.TouchHelper
import com.onyx.android.sdk.pen.data.TouchPointList
import com.onyx.android.sdk.api.device.epd.EpdController
import com.onyx.android.sdk.api.device.epd.UpdateMode
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import java.util.Timer
import java.util.TimerTask
import androidx.annotation.NonNull

internal class OnyxsdkPenArea(context: Context, messenger: BinaryMessenger, id: Int, creationParams: Map<String?, Any?>?) : PlatformView, MethodCallHandler {

    // This must stay in sync with the OnyxStrokeStyle enum in Dart
    enum class StrokeStyle(val Id: Int) {
        FountainPen(0),
        Pen(1),
        Brush(2),
        Pencil(3),
        Marker(4),
        Disabled(5)
    }

    private val channel: MethodChannel = MethodChannel(messenger, "onyxsdk_pen_area")

    companion object {
        private val pointsToRedraw = 20
    }

    private var strokeWidth = 0.0f
    private var strokeColor = Color.BLACK
    private var strokeStyle = StrokeStyle.FountainPen
    private var rawDrawingEnabled = true
    private var strokeApplied = false

    /** Where raw drawing is allowed, in view pixels: the pages on screen. */
    private var limitRects: List<Rect>? = null
    private var pendingLimitRects: List<Rect>? = null
    private var isDrawing = false

    private fun updateStroke(paramsRef: Map<String, Any>?) {
        /*
         Flutter ints are variable width
         Personally, I think it is utterly dumb. I hope there is a way to fix
         int size in flutter (why would you need 64 bits to store srgb??),
         but unless or until there isn't, this stupidity should be performed
         */
        val pureColor = (paramsRef?.get("strokeColor") as? Long)?.toInt()
                              ?: paramsRef?.get("strokeColor") as? Int
                              ?: Color.BLACK
        /*
         ONYXSDK Pen saturates the colors. Whatever it deems as "light" (luma < 128?)
         gets automagically turned to white. Transparency is also accounted apparently.
         Unless this is some case-by-case situation, if resulting color, assuming
         being drawn on absolutely white background, with a fully opaque brush
         is lighter than a certain unknown arbitrary threshold, it turns white,
         otherwise, is saturated to max.
         These thoughts are, however, purely observational. Nothing in documentation
         says this and no binary artifacts have been decompiled to come to these
         conclusions. Thus, feel free to correct my incompetence if I turn out wrong
         */
        var dest = FloatArray(3)
        Color.RGBToHSV(
            Color.red(pureColor),
            Color.green(pureColor),
            Color.blue(pureColor),
            dest
        )
        /*
         Saturation
         I suppose clamping is a sound idea, but the extremes to which the lib
         takes them are unacceptable. Make it white if visually indistinguishable
         from white and colorful otherwise.
        */
        if (dest[1] < 0.05) {
            dest[1] = 0.0f
        } else {
            dest[1] = 1.0f
        }
        /*
         Value
         I want color to show
         So clamp to black if it's visually indistinguishable from black
         and to colorful otherwise. E.g. brown will look red instead of black
        */
        if (dest[2] < 0.2) {
            dest[2] = 0.0f
        } else {
            dest[2] = 1.0f
        }
        val newColor = Color.HSVToColor(dest)
        val newWidth = (paramsRef?.get("strokeWidth") as? Double ?: 3.0).toFloat()
        val newStyle = when (paramsRef?.get("strokeStyle") as? Int ?: 0) {
            0 -> StrokeStyle.FountainPen
            1 -> StrokeStyle.Pen
            2 -> StrokeStyle.Brush
            3 -> StrokeStyle.Pencil
            4 -> StrokeStyle.Marker
            5 -> StrokeStyle.Disabled
            else -> StrokeStyle.Pen
        }

        if (newStyle != StrokeStyle.Disabled) {
            val all = !strokeApplied
            if (all || newStyle != strokeStyle) touchHelper.setStrokeStyle(strokeStyleToOnyx(newStyle))
            if (all || newWidth != strokeWidth) touchHelper.setStrokeWidth(newWidth)
            if (all || newColor != strokeColor) touchHelper.setStrokeColor(newColor)
            strokeApplied = true
        }
        strokeColor = newColor
        strokeWidth = newWidth
        strokeStyle = newStyle

        // Upstream note: turning raw drawing off and on (and refreshing) is
        // fragile, and doing it while the pen is down breaks the stroke.
        // So it is only done when drawing is actually switched on or off,
        // not for every change of width or colour (e.g. while zooming).
        setRawDrawingEnabled(strokeStyle != StrokeStyle.Disabled && hasLimitRects())
    }

    private fun hasLimitRects(): Boolean = limitRects?.isNotEmpty() ?: true

    private fun setRawDrawingEnabled(enabled: Boolean) {
        if (enabled == rawDrawingEnabled) return
        rawDrawingEnabled = enabled
        touchHelper.setRawDrawingEnabled(enabled)
        if (!enabled) EpdController.invalidate(view, UpdateMode.GU)
    }

    /** Limits raw drawing to [rects] (the pages on screen, in view pixels). */
    private fun setLimitRects(rects: List<Rect>) {
        if (isDrawing) {
            // Changing the limits mid-stroke would end the stroke.
            pendingLimitRects = rects
            return
        }
        pendingLimitRects = null
        if (rects == limitRects) return
        limitRects = rects
        if (rects.isEmpty()) {
            setRawDrawingEnabled(false)
            return
        }
        // Already in screen pixels (from Dart): this view's own position
        // is reported as 0,0 wherever Flutter shows it.
        val location = IntArray(2)
        view.getLocationOnScreen(location)
        val onScreen = rects
        Log.d("onyxsdk_pen", "limit rects (screen) $rects; view reports ${location.toList()} size ${view.width}x${view.height}")
        touchHelper.setLimitRect(onScreen, emptyList())
        if (strokeStyle != StrokeStyle.Disabled) {
            // The new limits only take effect after re-enabling.
            rawDrawingEnabled = true
            touchHelper.setRawDrawingEnabled(false)
            touchHelper.setRawDrawingEnabled(true)
        }
    }

    private val touchHelper: TouchHelper by lazy { TouchHelper.create(view, callback) }

    private val view: SurfaceView = SurfaceView(context)
    override fun getView(): View {
        return view
    }

    private val paint: Paint = Paint()
    private var pointsSinceLastRedraw = 0

    private val currentStroke: ArrayList<TouchPoint> = ArrayList()

    private var refreshTimerTask: TimerTask? = null
    private val refreshDelayMs: Long by lazy { (creationParams?.get("refreshDelayMs") as? Number)?.toLong() ?: 1000 }

    private val callback: RawInputCallback = object: RawInputCallback() {
        fun reset() {
            currentStroke.clear()
            pointsSinceLastRedraw = 0
            drawPreview()
            refreshTimerTask?.cancel()
        }
        fun update(touchPoint: TouchPoint) {
            pointsSinceLastRedraw++
            if (pointsSinceLastRedraw < pointsToRedraw) return
            pointsSinceLastRedraw = 0

            currentStroke.add(touchPoint)

            drawPreview()
        }

        fun scheduleRefresh() {
            refreshTimerTask?.cancel()
            refreshTimerTask = object : TimerTask() {
                override fun run() {
                    forceRefresh()
                }
            }
            Timer().schedule(refreshTimerTask, refreshDelayMs)
        }


        override fun onBeginRawDrawing(b: Boolean, touchPoint: TouchPoint) {
            // begin of stylus data
            isDrawing = true
            reset()
        }

        override fun onEndRawDrawing(b: Boolean, touchPoint: TouchPoint) {
            // end of stylus data
            isDrawing = false
            reset()
            scheduleRefresh()
            pendingLimitRects?.let { view.post { setLimitRects(it) } }
        }

        override fun onRawDrawingTouchPointMoveReceived(touchPoint: TouchPoint) {
            // stylus data during stylus moving
            update(touchPoint)
        }

        override fun onRawDrawingTouchPointListReceived(touchPointList: TouchPointList) {
        }

        override fun onBeginRawErasing(b: Boolean, touchPoint: TouchPoint) {
            isDrawing = true
            reset()
        }

        override fun onEndRawErasing(b: Boolean, touchPoint: TouchPoint) {
            isDrawing = false
            reset()
            scheduleRefresh()
            pendingLimitRects?.let { view.post { setLimitRects(it) } }
        }

        override fun onRawErasingTouchPointMoveReceived(touchPoint: TouchPoint) {
            update(touchPoint)
        }

        override fun onRawErasingTouchPointListReceived(touchPointList: TouchPointList) {
        }
    }

    private fun strokeStyleToOnyx(style: StrokeStyle): Int {
        return when (style) {
            StrokeStyle.FountainPen -> TouchHelper.STROKE_STYLE_FOUNTAIN
            StrokeStyle.Pen -> TouchHelper.STROKE_STYLE_PENCIL
            StrokeStyle.Brush -> TouchHelper.STROKE_STYLE_NEO_BRUSH
            StrokeStyle.Pencil -> TouchHelper.STROKE_STYLE_CHARCOAL
            StrokeStyle.Marker -> TouchHelper.STROKE_STYLE_MARKER
            StrokeStyle.Disabled -> TouchHelper.STROKE_STYLE_PENCIL
        }
    }

    fun setDraw(enabled: Boolean) {
        if (enabled) {
            touchHelper.openRawDrawing()
            touchHelper.setRawDrawingRenderEnabled(true)
            // Keep it off for tools that don't use it (eraser, shape pen...)
            touchHelper.setRawDrawingEnabled(rawDrawingEnabled)
        } else {
            touchHelper.closeRawDrawing()
        }
    }

    fun drawPreview() {
        currentStroke.clear()
    }

    fun forceRefresh() {
        touchHelper.setRawDrawingEnabled(false)
        // GU, not GC: swaps Boox's ink for Saber's stroke without the
        // full-screen black flash of a GC refresh.
        EpdController.invalidate(view, UpdateMode.GU)
        if (rawDrawingEnabled) touchHelper.setRawDrawingEnabled(true)
    }

    init {
        channel.setMethodCallHandler(this)
        view.addOnLayoutChangeListener { _, left, top, right, bottom, oldLeft, oldTop, oldRight, oldBottom ->
            if (right - left == oldRight - oldLeft && bottom - top == oldBottom - oldTop) {
                return@addOnLayoutChangeListener
            }
            if (limitRects != null) {
                // Re-apply the page limits after a resize (keyboard etc.)
                val rects = limitRects!!
                limitRects = null
                setLimitRects(rects)
                return@addOnLayoutChangeListener
            }
            val limit = Rect()
            val exclude = emptyList<Rect>()
            view.getLocalVisibleRect(limit)
            touchHelper.setLimitRect(limit, exclude)

            if (rawDrawingEnabled) {
                touchHelper.setRawDrawingEnabled(false)
                touchHelper.setRawDrawingEnabled(true)
            }
        }

        paint.setStrokeWidth(strokeWidth)
        paint.setColor(strokeColor)

        touchHelper.openRawDrawing()
        touchHelper.setRawDrawingEnabled(true)
        // Upstream turned rendering off here and only on in setDraw(true),
        // which runs when the app comes back from the background: so a new
        // layer showed no fast ink until you switched apps and back.
        touchHelper.setRawDrawingRenderEnabled(true)

        drawPreview()

        @Suppress("UNCHECKED_CAST")
        updateStroke(creationParams?.filterKeys { it != null } as? Map<String, Any>)
    }

    override fun onMethodCall(@NonNull call: MethodCall, @NonNull result: Result) {
        if (call.method == "updateStroke") {
            val params = call.arguments<Map<String, Any>?>()
            updateStroke(params)
            result.success(null)
        } else if (call.method == "setLimitRects") {
            val flat = call.arguments<List<Int>>() ?: emptyList()
            val rects = flat.chunked(4).filter { it.size == 4 }.map { Rect(it[0], it[1], it[2], it[3]) }
            setLimitRects(rects)
            result.success(null)
        } else if (call.method == "setDraw") {
            setDraw(call.arguments<Boolean>()!!)
            result.success(null)
        } else {
            result.notImplemented()
        }
    }

    override fun dispose() {
        touchHelper.closeRawDrawing()
    }
}
