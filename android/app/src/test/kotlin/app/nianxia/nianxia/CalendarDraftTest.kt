package app.nianxia.nianxia

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

class CalendarDraftTest {
    private val full = "文".repeat(198) + "🌕"
    private val start = 1_798_757_100_000L
    private val limit = 604_800_000L
    private val valid = mapOf<String, Any?>(
        "title" to full, "location" to "302", "start" to start,
        "end" to start + 90 * 60_000, "reminderMinutes" to 15
    )

    @Test fun carriesOnlyTheEditorFieldsAndAcceptsBothCodecIntegerSizes() {
        val draft = requireNotNull(CalendarDraft.from(valid))
        assertEquals(full, draft.title)
        assertEquals("302", draft.location)
        assertEquals(start, draft.start)
        assertEquals(start + 5_400_000, draft.end)
        val minimal = mapOf("title" to "x", "start" to -1, "end" to 0)
        assertEquals("", requireNotNull(CalendarDraft.from(minimal)).location)
        for (alarm in listOf(null, 0, 10080L)) {
            assertNotNull(CalendarDraft.from(valid + mapOf(
                "reminderMinutes" to alarm, "end" to start + limit, "location" to full
            )))
        }
    }

    @Test fun rejectsIncompleteAndIllTypedEditorFieldsBeforeLaunching() {
        assertNull(CalendarDraft.from(null))
        assertNull(CalendarDraft.from(listOf(1)))
        for ((field, value) in listOf(
            "title" to " \n", "title" to full + "x", "title" to 9, "title" to null,
            "location" to full + "x", "location" to false, "start" to 0.5, "start" to null,
            "start" to start + 5_400_000, "end" to start, "end" to start - 1,
            "end" to start + limit + 1, "end" to (start + 60_000).toString(),
            "reminderMinutes" to -1, "reminderMinutes" to 10081L, "reminderMinutes" to false,
            "reminderMinutes" to 1.0, "reminderMinutes" to "15"
        )) assertNull(field, CalendarDraft.from(valid + (field to value)))
    }

    @Test fun neverCoercesATimestampOrOverflowsTheInterval() {
        for ((begin, end) in listOf(
            false to 1, 0 to true, 1.0 to 2.0, Double.NaN to 1,
            Long.MIN_VALUE to Long.MAX_VALUE, Long.MAX_VALUE - 1 to Long.MAX_VALUE
        )) assertNull(CalendarDraft.from(valid + mapOf("start" to begin, "end" to end)))
    }
}
