package app.nianxia.nianxia

/** Match the Dart calendar form before handing anything to an outside editor. */
internal class CalendarDraft private constructor(
    val title: String,
    val location: String,
    val start: Long,
    val end: Long
) {
    companion object {
        private const val DART_TIME_LIMIT = 8_640_000_000_000_000L

        // StandardMessageCodec carries integers as Int or Long. In particular,
        // Number.toLong() would silently round fractional or non-finite values.
        private fun integer(value: Any?): Long? = when (value) {
            is Int -> value.toLong()
            is Long -> value
            else -> null
        }

        fun from(arguments: Any?): CalendarDraft? {
            val fields = arguments as? Map<*, *> ?: return null
            val title = fields["title"] as? String ?: return null
            val location = (fields["location"] ?: "") as? String ?: return null
            if (title.isBlank() || title.length > 200 || location.length > 200) return null
            val start = integer(fields["start"]) ?: return null
            val end = integer(fields["end"]) ?: return null
            if (start < -DART_TIME_LIMIT || end > DART_TIME_LIMIT ||
                end <= start || end - start > 604_800_000L) return null
            // Android's editor has no reliable reminder extra. Validate the
            // same contract as iOS, but leave the choice to the system editor.
            fields["reminderMinutes"]?.let {
                val minutes = integer(it) ?: return null
                if (minutes !in 0L..10_080L) return null
            }
            return CalendarDraft(title, location, start, end)
        }
    }
}
