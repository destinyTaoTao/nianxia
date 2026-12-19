package app.nianxia.nianxia

import java.util.UUID

/**
 * Only the settings tile, bound by the system in our own process, can issue a
 * short-lived recording request. A lost process or replay falls back to a tap.
 * These callbacks run on the main thread. No request is written to storage.
 */
internal object CaptureLaunch {
    const val ACTION = "app.nianxia.CAPTURE"
    const val REQUEST = "app.nianxia.TILE_REQUEST"
    private const val MAX_AGE_MS = 15_000L
    private var pending: String? = null
    private var issuedAt = 0L

    fun link(url: String): String? = when (url) {
        "nianxia://capture" -> "reviewCapture"
        "nianxia://search" -> "textSearch"
        else -> null
    }

    fun fromTile(now: Long): String {
        val id = UUID.randomUUID().toString()
        issuedAt = now
        pending = id
        return id
    }

    fun recordingAction(request: String?, now: Long): String {
        if (request == null || request != pending) return "reviewCapture"
        pending = null
        return if (now - issuedAt in 0L..MAX_AGE_MS) "capsule" else "reviewCapture"
    }
}
