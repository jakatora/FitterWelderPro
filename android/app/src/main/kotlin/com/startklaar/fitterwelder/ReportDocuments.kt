package com.startklaar.fitterwelder

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodChannel
import java.io.File

class ReportDocumentProvider : FileProvider()

/** Only the system chooser receives this one-shot, explicitly targeted callback. */
class ReportTargetSelected : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val token = intent.action ?: return
        @Suppress("DEPRECATION")
        val chosen = intent.getParcelableExtra<ComponentName>(Intent.EXTRA_CHOSEN_COMPONENT)
        if (chosen != null) ReportDocuments.targetSelected(token, chosen.flattenToString())
    }
}

internal class ReportDocuments(private val activity: Activity) {
    companion object {
        const val requestCode = 0x4657
        private var selection: ((String, String) -> Unit)? = null
        fun targetSelected(token: String, target: String) = selection?.invoke(token, target)
    }

    private var result: MethodChannel.Result? = null
    private var selectedIntent: PendingIntent? = null

    fun share(path: String?, subject: String?, reply: MethodChannel.Result) {
        if (result != null) {
            reply.success(null)
            return
        }
        try {
            val root = File(activity.cacheDir, "fwp_reports").canonicalFile
            val file = File(requireNotNull(path)).canonicalFile
            require(file.parentFile?.parentFile == root && file.isFile)
            val uri = FileProvider.getUriForFile(activity, activity.packageName + ".reports", file)
            val send = Intent(Intent.ACTION_SEND).apply {
                type = when (file.extension.lowercase(java.util.Locale.ROOT)) {
                    "pdf" -> "application/pdf"
                    "csv" -> "text/csv"
                    "json" -> "application/json"
                    "zip" -> "application/zip"
                    "jpg", "jpeg" -> "image/jpeg"
                    "png" -> "image/png"
                    else -> activity.contentResolver.getType(uri) ?: "application/octet-stream"
                }
                putExtra(Intent.EXTRA_STREAM, uri)
                putExtra(Intent.EXTRA_SUBJECT, subject)
                clipData = ClipData.newRawUri(file.name, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            val token = file.parentFile!!.name
            val mutable = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
            val target = PendingIntent.getBroadcast(activity, 0,
                Intent(activity, ReportTargetSelected::class.java).setAction(token),
                mutable or PendingIntent.FLAG_ONE_SHOT)
            result = reply
            selectedIntent = target
            selection = { action, selected -> if (action == token) finish(selected) }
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
            if (result === expected) finish(null)
        }, 300)
    }

    fun finish(selected: String?) {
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
