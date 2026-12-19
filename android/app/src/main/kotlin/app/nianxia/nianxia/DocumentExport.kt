package app.nianxia.nianxia

import android.app.Activity
import android.content.ContentResolver
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.system.ErrnoException
import android.system.OsConstants
import io.flutter.plugin.common.MethodChannel
import kotlin.concurrent.thread

/** One explicit system file choice per operation. No persistent URI access. */
internal class DocumentExport(private val activity: Activity) {
    companion object {
        const val REQUEST = 9012
    }

    private class Request(val source: DocumentSource, val reply: MethodChannel.Result)
    private var pending: Request? = null
    private var writing = false

    fun start(kind: String?, name: String?, reply: MethodChannel.Result) {
        val source = DocumentSource.parse(kind, name)
        if (source == null || pending != null || activity.isFinishing || activity.isDestroyed) {
            reply.success("failed")
            return
        }
        val create = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = source.mime
            putExtra(Intent.EXTRA_TITLE, source.suggestedName)
        }
        pending = Request(source, reply)
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(create, REQUEST)
        } catch (_: RuntimeException) {
            finish("unavailable")
        }
    }

    fun onResult(code: Int, data: Intent?) {
        val request = pending ?: return
        if (writing) return
        if (code == Activity.RESULT_CANCELED) return finish("cancelled")
        val uri = data?.data
        if (code != Activity.RESULT_OK || uri == null ||
            uri.scheme != ContentResolver.SCHEME_CONTENT || uri.authority.isNullOrBlank()) {
            return finish("failed")
        }

        val context = activity.applicationContext
        val main = Handler(Looper.getMainLooper())
        writing = true
        thread(name = "nianxia-export") {
            val outcome = try {
                val permission = context.checkUriPermission(
                    uri, Process.myPid(), Process.myUid(), Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                )
                if (permission != PackageManager.PERMISSION_GRANTED) throw SecurityException()
                request.source.write(context.filesDir) {
                    context.contentResolver.openOutputStream(uri, "wt")
                }
                "written"
            } catch (error: Exception) {
                // Paths, provider details and exception messages never cross the channel.
                if (generateSequence<Throwable>(error) { it.cause }.take(6).any {
                    it is ErrnoException && it.errno == OsConstants.ENOSPC
                }) "full" else "failed"
            }
            main.post {
                if (pending === request) finish(outcome)
            }
        }
    }

    fun detach() = finish("failed")

    private fun finish(code: String) {
        val request = pending ?: return
        pending = null
        writing = false
        request.reply.success(code)
    }
}
