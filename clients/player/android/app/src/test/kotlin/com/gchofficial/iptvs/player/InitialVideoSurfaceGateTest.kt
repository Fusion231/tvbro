package com.gchofficial.iptvs.player

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class InitialVideoSurfaceGateTest {
    @Test
    fun `preview forbids fallback video output only until its first codec initialization`() {
        val gate = InitialVideoSurfaceGate(waitForSurface = true)
        assertFalse(gate.allowsFallbackOutput)

        gate.onCodecInitialized()
        assertTrue(gate.allowsFallbackOutput)
    }

    @Test
    fun `standalone playback can start decoding without a display surface`() {
        val gate = InitialVideoSurfaceGate(waitForSurface = false)
        assertTrue(gate.allowsFallbackOutput)
    }
}
