package com.adilhanney.saber

import android.graphics.BitmapFactory
import com.google.mlkit.common.model.DownloadConditions
import com.google.mlkit.common.model.RemoteModelManager
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.digitalink.DigitalInkRecognition
import com.google.mlkit.vision.digitalink.DigitalInkRecognitionModel
import com.google.mlkit.vision.digitalink.DigitalInkRecognitionModelIdentifier
import com.google.mlkit.vision.digitalink.DigitalInkRecognizer
import com.google.mlkit.vision.digitalink.DigitalInkRecognizerOptions
import com.google.mlkit.vision.digitalink.Ink
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.TextRecognizer
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * The "saber/ocr" method channel on Android, using Google ML Kit:
 * Digital Ink Recognition for handwriting (from pen strokes) and
 * Text Recognition for text in images.
 *
 * The English handwriting model (about 20 MB) is downloaded the first
 * time OCR runs; until then only image OCR is available.
 */
class OcrHandler : MethodChannel.MethodCallHandler {
    private val inkModel: DigitalInkRecognitionModel by lazy {
        DigitalInkRecognitionModel.builder(
            DigitalInkRecognitionModelIdentifier.fromLanguageTag("en-US")!!
        ).build()
    }
    private var inkRecognizer: DigitalInkRecognizer? = null
    private var downloading = false
    private val textRecognizer: TextRecognizer by lazy {
        TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
    }

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, "saber/ocr").setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "availability" -> availability(result)
            "recognizeInk" -> recognizeInk(call, result)
            "recognizeImage" -> recognizeImage(call, result)
            else -> result.notImplemented()
        }
    }

    private fun availability(result: MethodChannel.Result) {
        RemoteModelManager.getInstance().isModelDownloaded(inkModel)
            .addOnSuccessListener { downloaded ->
                if (!downloaded) downloadInkModel()
                result.success(mapOf("ink" to downloaded, "image" to true))
            }
            .addOnFailureListener {
                result.success(mapOf("ink" to false, "image" to true))
            }
    }

    private fun downloadInkModel() {
        if (downloading) return
        downloading = true
        RemoteModelManager.getInstance()
            .download(inkModel, DownloadConditions.Builder().build())
            .addOnCompleteListener { downloading = false }
    }

    private fun recognizeInk(call: MethodCall, result: MethodChannel.Result) {
        val strokes = call.argument<List<Any?>>("strokes").orEmpty()
        val ink = Ink.builder()
        // ML Kit wants timestamps; space the points evenly.
        var time = 0L
        for (stroke in strokes) {
            val points = stroke as? DoubleArray ?: continue
            if (points.size < 2) continue
            val builder = Ink.Stroke.builder()
            var i = 0
            while (i + 1 < points.size) {
                builder.addPoint(
                    Ink.Point.create(points[i].toFloat(), points[i + 1].toFloat(), time)
                )
                time += 10
                i += 2
            }
            ink.addStroke(builder.build())
            time += 200
        }
        val recognizer = inkRecognizer ?: DigitalInkRecognition.getClient(
            DigitalInkRecognizerOptions.builder(inkModel).build()
        ).also { inkRecognizer = it }
        recognizer.recognize(ink.build())
            .addOnSuccessListener { recognized ->
                result.success(recognized.candidates.firstOrNull()?.text ?: "")
            }
            .addOnFailureListener { e ->
                result.error("ink_failed", e.message, null)
            }
    }

    private fun recognizeImage(call: MethodCall, result: MethodChannel.Result) {
        val png = call.argument<ByteArray>("png")
        val bitmap = png?.let { BitmapFactory.decodeByteArray(it, 0, it.size) }
        if (bitmap == null) {
            result.error("bad_args", "Expected png bytes", null)
            return
        }
        textRecognizer.process(InputImage.fromBitmap(bitmap, 0))
            .addOnSuccessListener { text ->
                val lines = mutableListOf<Map<String, Any>>()
                for (block in text.textBlocks) {
                    for (line in block.lines) {
                        val box = line.boundingBox ?: continue
                        lines.add(
                            mapOf(
                                "text" to line.text,
                                "l" to box.left.toDouble(),
                                "t" to box.top.toDouble(),
                                "r" to box.right.toDouble(),
                                "b" to box.bottom.toDouble(),
                            )
                        )
                    }
                }
                bitmap.recycle()
                result.success(lines)
            }
            .addOnFailureListener { e ->
                bitmap.recycle()
                result.error("image_failed", e.message, null)
            }
    }
}
