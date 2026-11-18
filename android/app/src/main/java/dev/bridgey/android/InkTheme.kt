package dev.bridgey.android

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import kotlin.math.pow

/** The product name shown to the user. One constant, so a later rename is a one-line change. */
object ProductName {
    const val DISPLAY = "Bridgey"
}

/** Reskin (docs/reskin.md §3): the Telun Ink palette, always dark. Every Bridgey colour comes from here. */
object Ink {
    const val PAPER = 0xFF0E0F12
    const val PANEL = 0xFF16171B
    const val CHIP = 0xFF212328
    const val LINE = 0xFF2A2C32
    const val INK = 0xFFECE7DD
    const val MUTED = 0xFF9B9CA4
    const val FILAMENT = 0xFFF1ECE2
    const val ERROR = 0xFFF2B8B5
    const val ERROR_CONTAINER = 0xFF601410

    val paper = Color(PAPER)
    val panel = Color(PANEL)
    val chip = Color(CHIP)
    val line = Color(LINE)
    val ink = Color(INK)
    val muted = Color(MUTED)
    val filament = Color(FILAMENT)

    /** WCAG 2.x contrast of two opaque 0xAARRGGBB colours. */
    fun contrast(a: Long, b: Long): Double {
        val la = luminance(a)
        val lb = luminance(b)
        return (maxOf(la, lb) + 0.05) / (minOf(la, lb) + 0.05)
    }

    private fun luminance(argb: Long): Double {
        fun linear(channel: Long): Double {
            val c = channel / 255.0
            return if (c <= 0.04045) c / 12.92 else ((c + 0.055) / 1.055).pow(2.4)
        }
        return 0.2126 * linear((argb shr 16) and 0xFF) + 0.7152 * linear((argb shr 8) and 0xFF) + 0.0722 * linear(argb and 0xFF)
    }

    /**
     * Every Material 3 role is mapped, so no default (purple) role leaks through: surfaces are paper /
     * panel, the chip is the only container step, filament is the one highlight, surfaceTint is off.
     */
    val colorScheme: ColorScheme = darkColorScheme(
        primary = filament,
        onPrimary = paper,
        primaryContainer = panel,
        onPrimaryContainer = ink,
        inversePrimary = paper,
        secondary = filament,
        onSecondary = paper,
        secondaryContainer = chip,
        onSecondaryContainer = ink,
        tertiary = filament,
        onTertiary = paper,
        tertiaryContainer = panel,
        onTertiaryContainer = ink,
        background = paper,
        onBackground = ink,
        surface = paper,
        onSurface = ink,
        surfaceVariant = panel,
        onSurfaceVariant = muted,
        surfaceTint = Color.Transparent,
        inverseSurface = ink,
        inverseOnSurface = paper,
        error = Color(ERROR),
        onError = paper,
        errorContainer = Color(ERROR_CONTAINER),
        onErrorContainer = ink,
        outline = muted,
        outlineVariant = line,
        scrim = Color.Black,
        surfaceBright = panel,
        surfaceDim = paper,
        surfaceContainerLowest = paper,
        surfaceContainerLow = panel,
        surfaceContainer = panel,
        surfaceContainerHigh = panel,
        surfaceContainerHighest = panel,
    )

    val shapes = Shapes(
        extraSmall = RoundedCornerShape(6.dp),
        small = RoundedCornerShape(8.dp),
        medium = RoundedCornerShape(12.dp),
        large = RoundedCornerShape(16.dp),
        extraLarge = RoundedCornerShape(16.dp),
    )
}

/** Decision 1: always dark, also when the phone is in light mode. */
@Composable
internal fun InkTheme(content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = Ink.colorScheme, shapes = Ink.shapes, content = content)
}

/** The status dot (8 dp), always next to words: filled filament = connected / on, muted ring = not. */
internal enum class InkStatus { CONNECTED, CONNECTING, NOT_CONNECTED }

@Composable
internal fun InkStatusDot(status: InkStatus) {
    val dot = Modifier.size(8.dp).clearAndSetSemantics {}
    when (status) {
        InkStatus.CONNECTED -> Box(dot.background(Ink.filament, CircleShape))
        InkStatus.CONNECTING -> Box(dot.border(1.5.dp, Ink.filament, CircleShape))
        InkStatus.NOT_CONNECTED -> Box(dot.border(1.5.dp, Ink.muted, CircleShape))
    }
}
