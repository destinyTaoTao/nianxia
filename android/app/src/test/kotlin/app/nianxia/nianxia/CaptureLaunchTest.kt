package app.nianxia.nianxia

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class CaptureLaunchTest {
    @Test fun publicLinksRequireUserActionAndCarryNoPayload() {
        assertEquals("reviewCapture", CaptureLaunch.link("nianxia://capture"))
        assertEquals("textSearch", CaptureLaunch.link("nianxia://search"))
        for (url in listOf("nianxia://capture?start", "nianxia://capture/",
            "nianxia://capture#record", "nianxia://search/other", "nianxia://unknown")) {
            assertNull(CaptureLaunch.link(url))
        }
        assertEquals("reviewCapture", CaptureLaunch.recordingAction(null, 1000))
    }

    @Test fun onlyLatestTileRequestCanOpenTheMicrophoneOnce() {
        val first = CaptureLaunch.fromTile(3000)
        val latest = CaptureLaunch.fromTile(3001)
        assertEquals("reviewCapture", CaptureLaunch.recordingAction(first, 3002))
        assertEquals("reviewCapture", CaptureLaunch.recordingAction(null, 3003))
        assertEquals("capsule", CaptureLaunch.recordingAction(latest, 3004))
        assertEquals("reviewCapture", CaptureLaunch.recordingAction(latest, 3005))
    }

    @Test fun staleAndOutOfOrderRequestsFallBackToATap() {
        val early = CaptureLaunch.fromTile(2000)
        assertEquals("reviewCapture", CaptureLaunch.recordingAction(early, 1999))
        assertEquals("reviewCapture", CaptureLaunch.recordingAction(early, 2000))
        val stale = CaptureLaunch.fromTile(4000)
        assertEquals("reviewCapture", CaptureLaunch.recordingAction(stale, 20000))
    }
}
