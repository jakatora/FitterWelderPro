package com.startklaar.fitterwelder

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodChannel
import java.io.File

class ReportDocumentProvider : FileProvider()

/** The immutable, one-shot callback is dispatched only after a target is selected. */
class ReportTargetSelected : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        intent.action?.let { ReportDocuments.targetSelected(it) }
    }
}

internal class ReportDocuments(private val activity: Activity) {
    companion object {
        const val requestCode = 0x4657
        private var selection: ((String) -> Unit)? = null
        fun targetSelected(token: String) = selection?.invoke(token)
    }

    private var result: MethodChannel.Result? = null
    private var selectedIntent: PendingIntent? = null

    fun share(path: String?, subject: String?, reply: MethodChannel.Result) {
        if (result != null) {
            reply.success(false)
            return
        }
        try {
            val root = File(activity.cacheDir, "fwp_reports").canonicalFile
            val file = File(requireNotNull(path)).canonicalFile
            require(file.parentFile?.parentFile == root && file.isFile &&
                    file.extension.equals("pdf", ignoreCase = true))
            val uri = FileProvider.getUriForFile(activity, activity.packageName + ".reports", file)
            val send = Intent(Intent.ACTION_SEND).apply {
                type = "application/pdf"
                putExtra(Intent.EXTRA_STREAM, uri)
                putExtra(Intent.EXTRA_SUBJECT, subject)
                clipData = ClipData.newRawUri(file.name, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            val token = file.parentFile!!.name
            val target = PendingIntent.getBroadcast(activity, 0,
                Intent(activity, ReportTargetSelected::class.java).setAction(token),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_ONE_SHOT)
            result = reply
            selectedIntent = target
            selection = { action -> if (action == token) finish(true) }
            activity.startActivityForResult(Intent.createChooser(send, null, target.intentSender), requestCode)
        } catch (e: Exception) {
            if (result === reply) clear()
            reply.error("REPORT_SHARE", e.message, null)
        }
    }

    fun chooserClosed() {
        // Some devices enqueue the selection broadcast just after the Activity result.
        val expected = result ?: return
        Handler(Looper.getMainLooper()).postDelayed({
            if (result === expected) finish(false)
        }, 300)
    }

    fun finish(selected: Boolean) {
        val pending = result ?: return
        clear()
        pending.success(selected)
    }

    private fun clear() {
        result = null
        selection = null
        selectedIntent?.cancel()
        selectedIntent = null
    }
}
