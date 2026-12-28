package com.gchofficial.iptvs.player

import io.flutter.embedding.engine.FlutterShellArgs
import org.junit.Assert.assertEquals
import org.junit.Test

@Suppress("DEPRECATION")
class FlutterRendererCompatibilityTest {
    @Test
    fun `TCL Smart TV Pro uses SurfaceControl only on the tested chipset`() {
        val args = FlutterShellArgs(arrayOf("--trace-startup"))
        args.applyFlutterRendererCompatibility("TCL", "Smart TV Pro", "MT9689", "TCL", "other")

        assertEquals(
            setOf("--trace-startup", FlutterShellArgs.ARG_ENABLE_HCPP_AND_SURFACE_CONTROL),
            args.toArray().toSet(),
        )
    }

    @Test
    fun `TCL G10 and Realtek RTD2875P select Skia before the engine starts`() {
        for ((manufacturer, model, soc) in listOf(
            Triple("TCL", "G10", null),
            Triple("TCL", "G10", "RTD6748"),
            Triple("TCL", "Other model", " rtd2875p "),
        )) {
            val args = FlutterShellArgs(arrayOf(FlutterShellArgs.ARG_ENABLE_IMPELLER, "--trace-startup"))

            args.applyFlutterRendererCompatibility(manufacturer, model, soc, manufacturer, "other")

            assertEquals(setOf(FlutterShellArgs.ARG_DISABLE_IMPELLER, "--trace-startup"), args.toArray().toSet())
        }
    }

    @Test
    fun `only the affected Broadcom boxes bypass the crashing Vulkan compiler`() {
        for ((brand, device) in listOf("Orange" to "KSTB7259", "TELUS" to "SER2024TLU")) {
            val args = FlutterShellArgs(arrayOf(FlutterShellArgs.ARG_ENABLE_IMPELLER))
            args.applyFlutterRendererCompatibility("OEM", "TV", null, brand, device)
            assertEquals(setOf(FlutterShellArgs.ARG_DISABLE_IMPELLER), args.toArray().toSet())

            val other = FlutterShellArgs(emptyArray<String>())
            other.applyFlutterRendererCompatibility("OEM", "TV", null, brand, "${device}Pro")
            assertEquals(emptySet<String>(), other.toArray().toSet())
        }
    }

    @Test
    fun `similar model names and other chipsets keep their renderer arguments`() {
        for ((manufacturer, model, soc) in listOf(
            Triple("TCL", "G10 Pro", "RTD2875"),
            Triple("Other", "G10", "RTD2873"),
            Triple("TCL", "Smart TV Pro", "MT9685"),
            Triple("Other", "Smart TV Pro", "MT9689"),
            Triple("TCL", "Other", "MT9689"),
            Triple("Xiaomi", "MiTV", null),
        )) {
            val args = FlutterShellArgs(arrayOf(FlutterShellArgs.ARG_ENABLE_IMPELLER))

            args.applyFlutterRendererCompatibility(manufacturer, model, soc, manufacturer, "other")

            assertEquals(setOf(FlutterShellArgs.ARG_ENABLE_IMPELLER), args.toArray().toSet())
        }
    }
}
