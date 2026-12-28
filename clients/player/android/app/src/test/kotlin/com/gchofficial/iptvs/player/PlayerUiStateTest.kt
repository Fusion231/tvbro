package com.gchofficial.iptvs.player

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class PlayerUiStateTest {
    @Test
    fun headerFollowsZapCursorWithoutChangingPlayingTitle() {
        val state = PlayerUiState("One", isLive = true)
        state.channelName = "Two"
        state.channelNumber = 2
        assertEquals("2 · Two", state.headerTitle)
        assertEquals("One", state.title)
        assertNull(state.episodeSubtitle)
    }

    @Test
    fun episodeHeaderTracksSelectionAndFallsBackWithoutSeriesMetadata() {
        val state = PlayerUiState("Pilot", isLive = false)
        state.episodes = listOf(EpisodeOption("a", "S1 · E1 · Pilot"), EpisodeOption("b", "E2 · End"))
        state.currentEpisodeId = "a"
        assertEquals("S1 · E1 · Pilot", state.headerTitle)
        assertNull(state.episodeSubtitle)
        state.seriesTitle = "Show"
        assertEquals("Show", state.headerTitle)
        assertEquals("S1 · E1 · Pilot", state.episodeSubtitle)
        state.currentEpisodeId = "b"
        assertEquals("E2 · End", state.episodeSubtitle)
        state.currentEpisodeId = "missing"
        assertEquals("Pilot", state.headerTitle)
        assertNull(state.episodeSubtitle)
    }
}
