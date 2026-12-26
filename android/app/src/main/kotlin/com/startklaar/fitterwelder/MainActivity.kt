package com.startklaar.fitterwelder

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.TextRecognizer
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import com.google.android.gms.tasks.Tasks
import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit

class MainActivity : FlutterActivity() {
    private val reports by lazy { ReportDocuments(this) }

    // One photo uses several channel calls: page, local strips and diagonals.
    // Only the worker touches the recognizer. Never cache pixels or readings.
    private val ocrQueue = ScheduledThreadPoolExecutor(1).apply {
        removeOnCancelPolicy = true
        setExecuteExistingDelayedTasksAfterShutdownPolicy(false)
    }
    private var reader: TextRecognizer? = null
    // Enqueue, cancel and schedule release only on the main thread.
    private var pendingOcr = 0
    private var releaseOcr: ScheduledFuture<*>? = null

    private fun releaseReader() {
        val old = reader
        reader = null
        old?.close()
    }

    private fun finishedOcr() {
        pendingOcr--
        if (pendingOcr == 0 && !ocrQueue.isShutdown) {
            releaseOcr = ocrQueue.schedule({ releaseReader() }, 12L, TimeUnit.SECONDS)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == ReportDocuments.requestCode) reports.chooserClosed()
    }

    override fun onDestroy() {
        releaseOcr?.cancel(false)
        // Let Tasks.await finish before closing the client, off the UI thread.
        if (ocrQueue.poolSize > 0) ocrQueue.execute { releaseReader() }
        ocrQueue.shutdown()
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
                val tracked = call.method == "readTracked"
                val args = call.arguments as? Map<*, *>
                val bytes = (if (tracked) args?.get("bytes") else call.arguments) as? ByteArray
                val id = if (tracked) args?.get("id") as? Number else null
                if ((call.method != "read" && call.method != "readUpright" && id == null) || bytes == null) {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val progress = id?.let {
                    MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "fitterwelder/pid_ocr/$it")
                }
                if (ocrQueue.isShutdown) {
                    result.error("OCR", "Activity closed", null)
                    return@setMethodCallHandler
                }
                releaseOcr?.cancel(false)
                pendingOcr++
                ocrQueue.execute {
                    val output = try {
                        recognizeDrawing(bytes, call.method == "readUpright") { done ->
                            if (progress != null) runOnUiThread {
                                if (!isDestroyed && flutterEngine.dartExecutor.isExecutingDart) {
                                    progress.invokeMethod("pass", done)
                                }
                            }
                        }
                    } catch (e: Exception) {
                        // Let the reader keep the sheet available for manual review
                        // even when the native recognition client cannot initialize.
                        releaseReader()
                        runOnUiThread {
                            finishedOcr()
                            result.error("OCR", e.javaClass.simpleName, null)
                        }
                        return@execute
                    }
                    runOnUiThread {
                        finishedOcr()
                        result.success(output)
                    }
                }
            }
    }

    private fun recognizeDrawing(
        bytes: ByteArray, uprightOnly: Boolean, onPass: (Int) -> Unit
    ): Map<String, Any> {
        val client = reader ?: TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
            .also { reader = it }
        val source = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
            ?: throw IllegalArgumentException("Invalid drawing")
        try {
            val passes = mutableListOf<Map<String, Any>>()
            val orientations = if (uprightOnly) listOf(0) else listOf(0, 3, 1, 2)
            for (q in orientations) {
                val rotated = if (q == 0) source else Bitmap.createBitmap(
                    source, 0, 0, source.width, source.height,
                    Matrix().apply { postRotate(90f * q) }, true
                )
                try {
                    val input = InputImage.fromBitmap(rotated, 0)
                    val lines = Tasks.await(client.process(input)).textBlocks.flatMap { it.lines }
                    val notes = lines.mapNotNull { line ->
                        line.boundingBox?.let { b ->
                            // ML Kit may also read sideways labels. Keep their boxes,
                            // but don't let them decide the orientation of the sheet.
                            val corners = line.cornerPoints
                            val upright = if (corners != null && corners.size >= 2) {
                                val dx = corners[1].x - corners[0].x
                                val dy = corners[1].y - corners[0].y
                                dx > kotlin.math.abs(dy)
                            } else b.width() >= b.height()
                            mapOf(
                                "text" to line.text,
                                "box" to listOf(b.left, b.top, b.right, b.bottom),
                                "upright" to upright
                            )
                        }
                    }
                    passes.add(mapOf("turns" to q, "notes" to notes))
                    onPass(passes.size)
                } finally {
                    if (rotated !== source) rotated.recycle()
                }
            }
            return if (uprightOnly) passes.first() else mapOf("orientations" to passes)
        } finally {
            source.recycle()
        }
    }
}
