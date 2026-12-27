package com.example.grocery.ui

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlin.math.sign

/** Swipe distances. Change them here to tune the feel. */
object SwipeTuning {
    /** Extra sideways travel, after the system touch slop, before the row moves. */
    val startDistance = 4.dp
    /** Release past this distance to commit. The color shows only once the row is past it. */
    val commitDistance = 96.dp
    /** How much the row follows the finger past the commit point (rubber band). */
    const val overshoot = 0.35f
}

/**
 * A row that you swipe right or left to act on. It commits on distance only, never on a
 * quick flick. It stays gray until the commit point, then shows the action color with a
 * haptic tick. Vertical moves go to the list, because the drag starts only on a sideways move.
 */
@Composable
fun SwipeRow(
    onSwipeRight: () -> Unit,
    onSwipeLeft: () -> Unit,
    rightColor: Color,
    rightIcon: ImageVector,
    leftColor: Color,
    leftIcon: ImageVector,
    modifier: Modifier = Modifier,
    content: @Composable () -> Unit
) {
    val density = LocalDensity.current
    val haptics = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()
    val swipe = remember { Animatable(0f) }
    var rawDrag by remember { mutableFloatStateOf(0f) }

    BoxWithConstraints(modifier = modifier.fillMaxWidth()) {
        val width = constraints.maxWidth.toFloat()
        val commitPx = with(density) { SwipeTuning.commitDistance.toPx() }
        val startPx = with(density) { SwipeTuning.startDistance.toPx() }
        val current = swipe.value
        val past = abs(current) >= commitPx

        val bg by animateColorAsState(
            targetValue = when {
                current == 0f -> Color.Transparent
                !past -> Color(0xFF8A8F9C)
                current > 0 -> rightColor
                else -> leftColor
            },
            animationSpec = tween(100),
            label = "swipeColor"
        )
        val iconScale by animateFloatAsState(if (past) 1.15f else 0.8f, label = "swipeIcon")

        Box(
            modifier = Modifier
                .matchParentSize()
                .background(bg)
                .padding(horizontal = 20.dp),
            contentAlignment = if (current >= 0) Alignment.CenterStart else Alignment.CenterEnd
        ) {
            if (current != 0f) {
                Icon(
                    imageVector = if (current > 0) rightIcon else leftIcon,
                    contentDescription = null,
                    tint = Color.White,
                    modifier = Modifier.scale(iconScale)
                )
            }
        }

        Box(
            modifier = Modifier
                .offset { IntOffset(swipe.value.roundToInt(), 0) }
                .background(MaterialTheme.colorScheme.background)
                .pointerInput(commitPx, startPx) {
                    detectHorizontalDragGestures(
                        onDragStart = { rawDrag = 0f },
                        onHorizontalDrag = { change, amount ->
                            change.consume()
                            rawDrag += amount
                            val travel = (abs(rawDrag) - startPx).coerceAtLeast(0f)
                            val distance = if (travel > commitPx) commitPx + (travel - commitPx) * SwipeTuning.overshoot else travel
                            val next = sign(rawDrag) * distance
                            if ((abs(swipe.value) >= commitPx) != (abs(next) >= commitPx)) {
                                haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                            }
                            scope.launch { swipe.snapTo(next) }
                        },
                        onDragEnd = {
                            scope.launch {
                                val end = swipe.value
                                if (abs(end) >= commitPx) {
                                    swipe.animateTo(sign(end) * width, tween(180))
                                    if (end > 0) onSwipeRight() else onSwipeLeft()
                                    swipe.snapTo(0f)
                                } else {
                                    swipe.animateTo(0f, spring())
                                }
                            }
                        },
                        onDragCancel = { scope.launch { swipe.animateTo(0f, spring()) } }
                    )
                }
        ) {
            content()
        }
    }
}
