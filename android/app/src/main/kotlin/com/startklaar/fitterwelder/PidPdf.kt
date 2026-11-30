package com.startklaar.fitterwelder

import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.pdf.PdfRenderer
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlin.math.roundToInt

internal fun registerPidPdf(messenger: BinaryMessenger) {
    val ui = Handler(Looper.getMainLooper())
    MethodChannel(messenger, "fitterwelder/pid_pdf").setMethodCallHandler { call, result ->
        if (call.method != "render") {
            result.notImplemented()
            return@setMethodCallHandler
        }
        val source = call.argument<String>("source")
        val target = call.argument<String>("target")
        val index = call.argument<Int>("page")
        val edge = call.argument<Int>("edge")
        if (source == null || target == null || index == null || edge == null || edge !in 1..3400) {
            result.error("pdf", "Invalid PDF page request", null)
            return@setMethodCallHandler
        }
        Thread {
            try {
                val count = ParcelFileDescriptor.open(File(source), ParcelFileDescriptor.MODE_READ_ONLY).use { fd ->
                    PdfRenderer(fd).use { pdf ->
                        pdf.openPage(index).use { page ->
                            val scale = edge.toFloat() / maxOf(page.width, page.height)
                            val bitmap = Bitmap.createBitmap(maxOf(1, (page.width * scale).roundToInt()),
                                maxOf(1, (page.height * scale).roundToInt()), Bitmap.Config.ARGB_8888)
                            try {
                                bitmap.eraseColor(Color.WHITE)
                                page.render(bitmap, null, Matrix().apply { setScale(scale, scale) },
                                    PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                                File(target).outputStream().use {
                                    check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it))
                                }
                            } finally {
                                bitmap.recycle()
                            }
                        }
                        pdf.pageCount
                    }
                }
                ui.post { result.success(count) }
            } catch (e: Exception) {
                ui.post { result.error("pdf", e.localizedMessage, null) }
            }
        }.start()
    }
}
