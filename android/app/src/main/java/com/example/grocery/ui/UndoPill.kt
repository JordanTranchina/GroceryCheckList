package com.example.grocery.ui

import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/** How long the Undo pill stays on screen. */
const val UNDO_DURATION_MS = 4_000L

/**
 * A small Undo pill for the bottom of the screen. It is at most 48 dp high, so it
 * stays well inside the bottom fourth of the app.
 */
@Composable
fun UndoPill(message: String, onUndo: () -> Unit, modifier: Modifier = Modifier) {
    Surface(
        modifier = modifier.heightIn(max = 48.dp).widthIn(max = 280.dp),
        shape = RoundedCornerShape(50),
        color = MaterialTheme.colorScheme.inverseSurface,
        contentColor = MaterialTheme.colorScheme.inverseOnSurface,
        shadowElevation = 3.dp
    ) {
        Row(
            modifier = Modifier.padding(start = 16.dp, end = 4.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(message, fontSize = 14.sp, maxLines = 1)
            TextButton(onClick = onUndo) {
                Text("Undo", fontSize = 14.sp, color = MaterialTheme.colorScheme.inversePrimary)
            }
        }
    }
}
