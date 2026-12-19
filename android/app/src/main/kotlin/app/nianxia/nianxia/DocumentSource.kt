package app.nianxia.nianxia

import java.io.File
import java.io.IOException
import java.io.OutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** Accept a published leaf name, never a path or a URI supplied by Flutter. */
internal class DocumentSource private constructor(
    private val directory: String,
    private val leaf: String,
    val suggestedName: String,
    val mime: String
) {
    companion object {
        private const val ID = "[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}"

        fun parse(kind: String?, leaf: String?): DocumentSource? {
            if (leaf == null || leaf.length > 64) return null
            val label = when (kind) {
                "backup" -> "念下备份"
                "readable" -> "念下文字与音频"
                "encrypted" -> "念下密码备份"
                "recovery" -> "念下待恢复资料"
                "diagnostics" -> "念下诊断"
                else -> return null
            }
            val prefix = if (kind == "diagnostics" || kind == "recovery") kind else "nianxia"
            val extension = when (kind) {
                "encrypted" -> ".zip.age"
                "diagnostics" -> ".jsonl"
                else -> ".zip"
            }
            if (!Regex("$prefix-$ID" + Regex.escape(extension)).matches(leaf)) return null
            val folder = if (kind == "diagnostics") "nianxia/diagnostics/exports" else "nianxia/exports"
            val mime = if (extension == ".zip") "application/zip" else "application/octet-stream"
            val stamp = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.ROOT).format(Date())
            return DocumentSource(folder, leaf, "$label-$stamp$extension", mime)
        }
    }

    /** Recheck after the picker returns. Only a successful close completes a transfer. */
    fun write(filesDir: File, open: () -> OutputStream?) {
        val file = File(File(filesDir.canonicalFile, directory), leaf)
        if (file.canonicalFile != file || !file.isFile) throw IOException("Invalid export")
        val size = file.length()
        if (size <= 0) throw IOException("Empty export")
        file.inputStream().use { input ->
            val output = open() ?: throw IOException("Destination unavailable")
            output.use {
                if (input.copyTo(it, 64 * 1024) != size) throw IOException("Export changed")
                it.flush()
            }
        }
    }
}
