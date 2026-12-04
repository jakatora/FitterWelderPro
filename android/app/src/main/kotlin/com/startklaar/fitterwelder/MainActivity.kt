package com.startklaar.fitterwelder

import android.content.ActivityNotFoundException
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import com.google.android.gms.tasks.Tasks
import android.content.Intent
import android.speech.tts.TextToSpeech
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
                    val reader = TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
                    try {
                        val source = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
                        var best = -1
                        var output: Map<String,Any> = emptyMap()
                        for (q in listOf(0,3,1,2)) {
                            val rotated = if(q==0) source else Bitmap.createBitmap(source,0,0,source.width,source.height,Matrix().apply { postRotate(90f*q) },true)
                            val lines = Tasks.await(reader.process(InputImage.fromBitmap(rotated,0))).textBlocks.flatMap { it.lines }
                            val score = lines.sumOf { line -> if (Regex("DN *[0-9]|[A-Z]+[0-9]+-").containsMatchIn(line.text)) 5L else if(line.text.length>2) 1L else 0L }.toInt()
                            if(score>best){
                                best=score
                                output=mapOf("turns" to q, "notes" to lines.mapNotNull { line -> line.boundingBox?.let { b -> mapOf("text" to line.text,"box" to listOf(b.left,b.top,b.right,b.bottom)) } })
                            }
                            if(rotated!==source) rotated.recycle()
                        }
                        source.recycle()
                        runOnUiThread { result.success(output) }
                    } catch (e:Exception) { runOnUiThread { result.error("OCR",e.message,null) } }
                    finally { reader.close() }
                }.start()
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "fitterwelder/voice_setup")
            .setMethodCallHandler { call, result ->
                if (call.method != "installVoiceData") {
                    result.notImplemented()
                } else {
                    try {
                        startActivity(Intent(TextToSpeech.Engine.ACTION_INSTALL_TTS_DATA))
                        result.success(true)
                    } catch (_: ActivityNotFoundException) {
                        result.success(false)
                    } catch (_: SecurityException) {
                        result.success(false)
                    }
                }
            }
    }
}
