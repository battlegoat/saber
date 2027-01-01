package com.adilhanney.saber

import android.os.Bundle
import android.view.KeyEvent
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.content.Intent.FLAG_ACTIVITY_NEW_TASK

class MainActivity: FlutterActivity() {
    /** Turns pages with the volume (and page) keys while the editor asks. */
    private var pageButtons: MethodChannel? = null
    private var pageButtonsEnabled = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Handwriting and text recognition ("saber/ocr").
        OcrHandler().register(flutterEngine.dartExecutor.binaryMessenger)

        // A Boox's page buttons send volume keys. They're caught here, before
        // any view: the Boox pen layer, a native view, can hold the key
        // focus, and then Flutter never sees them and the volume changes.
        pageButtons = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger, "saber/page_buttons"
        ).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "setEnabled" -> {
                        pageButtonsEnabled = call.arguments as? Boolean ?: false
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (pageButtonsEnabled) {
            val forward = when (event.keyCode) {
                KeyEvent.KEYCODE_VOLUME_DOWN, KeyEvent.KEYCODE_PAGE_DOWN -> true
                KeyEvent.KEYCODE_VOLUME_UP, KeyEvent.KEYCODE_PAGE_UP -> false
                else -> null
            }
            if (forward != null) {
                if (event.action == KeyEvent.ACTION_DOWN) {
                    pageButtons?.invokeMethod("turnPage", forward)
                }
                return true
            }
        }
        return super.dispatchKeyEvent(event)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        if (intent.getIntExtra("org.chromium.chrome.extra.TASK_ID", -1) == this.taskId) {
            this.finish()
            intent.addFlags(FLAG_ACTIVITY_NEW_TASK);
            startActivity(intent);
        }
        super.onCreate(savedInstanceState)

        WindowCompat.setDecorFitsSystemWindows(window, false)

        val windowInsetsController = WindowCompat.getInsetsController(window, window.decorView)
        windowInsetsController.isAppearanceLightNavigationBars = true
    }
}
