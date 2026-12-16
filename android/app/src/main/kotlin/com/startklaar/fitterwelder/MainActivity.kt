package com.startklaar.fitterwelder

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import com.google.android.gms.tasks.Tasks
import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val reports by lazy { ReportDocuments(this) }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == ReportDocuments.requestCode) reports.chooserClosed()
    }

    override fun onDestroy() {
        reports.finish(null)
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "fitterwelder/report_document")
            .setMethodCallHandler { call, result ->
                if (call.method == "share") {
                    reports.share(call.argument<String>("path"), call.argument<String>("subject"), result)
                } else {
                    result.notImplemented()
                }
            }
        registerPidPdf(flutterEngine.dartExecutor.binaryMessenger)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "fitterwelder/pid_ocr")
            .setMethodCallHandler { call, result ->
                val bytes = call.arguments as? ByteArray
                if (call.method != "read" || bytes == null) { result.notImplemented(); return@setMethodCallHandler }
                Thread {
                    val output = try {
                        recognizeDrawing(bytes)
                    } catch (e: Exception) {
                        // Let the reader keep the sheet available for manual review
                        // even when the native recognition client cannot initialize.
                        runOnUiThread { result.error("OCR", e.javaClass.simpleName, null) }
                        return@Thread
                    }
                    runOnUiThread { result.success(output) }
                }.start()
            }
    }

    private fun recognizeDrawing(bytes: ByteArray): Map<String, Any> {
        val reader = TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
        try {
            val source = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
                ?: throw IllegalArgumentException("Invalid drawing")
            try {
                var best = -1
                var output: Map<String, Any> = emptyMap()
                val pipeLabel = Regex("DN *[0-9]|[A-Z]+[0-9]+-")
                for (q in listOf(0, 3, 1, 2)) {
                    val rotated = if (q == 0) source else Bitmap.createBitmap(
                        source, 0, 0, source.width, source.height,
                        Matrix().apply { postRotate(90f * q) }, true
                    )
                    try {
                        val input = InputImage.fromBitmap(rotated, 0)
                        val lines = Tasks.await(reader.process(input)).textBlocks.flatMap { it.lines }
                        val score = lines.sumOf { line ->
                            when {
                                pipeLabel.containsMatchIn(line.text) -> 5L
                                line.text.length > 2 -> 1L
                                else -> 0L
                            }
                        }.toInt()
                        if (score > best) {
                            best = score
                            val notes = lines.mapNotNull { line ->
                                line.boundingBox?.let { b ->
                                    mapOf("text" to line.text, "box" to listOf(b.left, b.top, b.right, b.bottom))
                                }
                            }
                            output = mapOf("turns" to q, "notes" to notes)
                        }
                    } finally {
                        if (rotated !== source) rotated.recycle()
                    }
                }
                return output
            } finally {
                source.recycle()
            }
        } finally {
            reader.close()
        }
    }
}
