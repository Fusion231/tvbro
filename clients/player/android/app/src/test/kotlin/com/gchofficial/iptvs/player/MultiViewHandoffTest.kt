package com.gchofficial.iptvs.player

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MultiViewHandoffTest {
    @Test
    fun `MultiView chrome is limited to enabled VOD outside picture in picture`() {
        val state = PlayerUiState(title = "Film", isLive = false)
        assertFalse(state.showMultiViewButton)

        state.showMultiView = true
        assertTrue(state.showMultiViewButton)
        state.inPip = true
        assertFalse(state.showMultiViewButton)
        state.inPip = false
        state.isLive = true
        assertFalse(state.showMultiViewButton)
    }

    @Test
    fun `handoff is single shot and only completes for its original active open`() {
        val gate = MultiViewHandoffGuard()
        assertFalse(gate.begin(41L, allowed = false))
        assertFalse(gate.begin(0L, allowed = true))
        assertTrue(gate.begin(41L, allowed = true))
        assertFalse(gate.begin(41L, allowed = true))
        assertFalse(gate.mayComplete(41L, currentOpenId = 42L, inactivityReset = false, finishing = false))
        assertFalse(gate.mayComplete(41L, currentOpenId = 41L, inactivityReset = true, finishing = false))
        assertFalse(gate.mayComplete(41L, currentOpenId = 41L, inactivityReset = false, finishing = true))
        assertTrue(gate.mayComplete(41L, currentOpenId = 41L, inactivityReset = false, finishing = false))

        gate.cancel()
        assertFalse(gate.mayComplete(41L, currentOpenId = 41L, inactivityReset = false, finishing = false))
    }
}
