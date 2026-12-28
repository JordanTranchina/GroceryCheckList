package com.example.grocery.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowBack
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import kotlinx.coroutines.launch
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import androidx.compose.material3.SwipeToDismissBox
import androidx.compose.material3.SwipeToDismissBoxState
import androidx.compose.material3.SwipeToDismissBoxValue
import androidx.compose.material3.rememberSwipeToDismissBoxState
import androidx.compose.foundation.background
import com.example.grocery.R
import com.example.grocery.data.GroceryRepository
import com.example.grocery.model.GroceryItem
import org.burnoutcrew.reorderable.ReorderableItem
import org.burnoutcrew.reorderable.detectReorderAfterLongPress
import org.burnoutcrew.reorderable.rememberReorderableLazyListState
import org.burnoutcrew.reorderable.reorderable

@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
@Composable
fun GroceryListScreen(
    repository: GroceryRepository,
    modifier: Modifier = Modifier
) {
    val items by repository.items.collectAsState(initial = emptyList())
    
    var newItemName by remember { mutableStateOf("") }
    var focusedItemId by remember { mutableStateOf<String?>(null) }
    
    // Unchecked first (by order), then Checked
    var activeItems by remember { mutableStateOf<List<GroceryItem>>(emptyList()) }
    
    val currentItems = remember(items) { items.filter { !it.isCompleted }.sortedBy { it.order } }
    
    // Only update activeItems when the underlying data changes significantly
    androidx.compose.runtime.LaunchedEffect(currentItems) {
        activeItems = currentItems
    }

    val state = rememberReorderableLazyListState(
        onMove = { from, to ->
            val fromIndex = from.index
            val toIndex = to.index
            
            if (fromIndex in activeItems.indices && toIndex in activeItems.indices) {
                activeItems = activeItems.toMutableList().apply {
                    add(toIndex, removeAt(fromIndex))
                }
            }
        },
        onDragEnd = { _, _ ->
            repository.updateOrders(activeItems)
        }
    )

    val completedItems = remember(items) { items.filter { it.isCompleted }.sortedBy { it.order } }
    
    var isCompletedExpanded by remember { mutableStateOf(true) }
    var selectedItemId by remember { mutableStateOf<String?>(null) }
    var showMenu by remember { mutableStateOf(false) }
    val coroutineScope = rememberCoroutineScope()

    var isSortingInProgress by remember { mutableStateOf(false) }
    var showDeleteAllConfirmation by remember { mutableStateOf(false) }

    // Small Undo pill at the bottom. The id restarts the timer for each new change.
    var undoMessage by remember { mutableStateOf<String?>(null) }
    var undoId by remember { mutableStateOf(0) }
    fun offerUndo(message: String) {
        undoMessage = message
        undoId++
    }
    androidx.compose.runtime.LaunchedEffect(undoId) {
        if (undoMessage != null) {
            kotlinx.coroutines.delay(UNDO_DURATION_MS)
            undoMessage = null
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { 
                    Text(
                        stringResource(R.string.app_name),
                        style = MaterialTheme.typography.titleLarge
                    ) 
                },
                navigationIcon = {
                    IconButton(onClick = { /* Handle back */ }) {
                        Icon(Icons.Default.ArrowBack, contentDescription = "Back")
                    }
                },
                actions = {
                    Box {
                        IconButton(onClick = { showMenu = true }) {
                            Icon(Icons.Default.MoreVert, contentDescription = "Menu")
                        }
                        DropdownMenu(
                            expanded = showMenu,
                            onDismissRequest = { showMenu = false }
                        ) {
                            DropdownMenuItem(
                                text = { Text(stringResource(R.string.sort_by_section)) },
                                onClick = {
                                    showMenu = false
                                    coroutineScope.launch {
                                        isSortingInProgress = true
                                        repository.sortBySection(currentItems)
                                        isSortingInProgress = false
                                    }
                                }
                            )
                            DropdownMenuItem(
                                text = { Text(stringResource(R.string.delete_all_checked_items)) },
                                onClick = {
                                    repository.deleteItems(completedItems)
                                    showMenu = false
                                }
                            )
                            DropdownMenuItem(
                                text = { Text(stringResource(R.string.delete_all_items)) },
                                onClick = {
                                    showDeleteAllConfirmation = true
                                    showMenu = false
                                }
                            )
                            DropdownMenuItem(
                                text = { Text("Undo") },
                                onClick = {
                                    repository.undoLastAction()
                                    showMenu = false
                                }
                            )
                        }
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = MaterialTheme.colorScheme.background,
                    titleContentColor = MaterialTheme.colorScheme.onSurface,
                    navigationIconContentColor = MaterialTheme.colorScheme.onSurface,
                    actionIconContentColor = MaterialTheme.colorScheme.onSurface
                )
            )
        }
    ) { innerPadding ->
        if (showDeleteAllConfirmation) {
            AlertDialog(
                onDismissRequest = { showDeleteAllConfirmation = false },
                title = { Text("Delete all items?") },
                text = { Text("This will remove all ${items.size} items from your list.") },
                confirmButton = {
                    TextButton(onClick = {
                        repository.deleteItems(items)
                        showDeleteAllConfirmation = false
                    }) { Text("Delete") }
                },
                dismissButton = {
                    TextButton(onClick = { showDeleteAllConfirmation = false }) { Text("Cancel") }
                }
            )
        }

        Box(modifier = modifier.fillMaxSize().padding(innerPadding)) {
        LazyColumn(
            state = state.listState,
            modifier = Modifier
                .fillMaxSize()
                .reorderable(state)
        ) {
            // Active Items Section
            items(activeItems, key = { it.id }) { item ->
                ReorderableItem(state, key = item.id) { isDragging ->
                    val dismissState = rememberSwipeToDismissBoxState(
                        confirmValueChange = { dismissValue ->
                            when (dismissValue) {
                                SwipeToDismissBoxValue.EndToStart -> {
                                    repository.deleteItem(item)
                                    offerUndo("Deleted")
                                    activeItems = activeItems.filter { i -> i.id != item.id }
                                    if (selectedItemId == item.id) selectedItemId = null
                                    true
                                }
                                SwipeToDismissBoxValue.StartToEnd -> {
                                    repository.toggleCompletion(item)
                                    offerUndo("Checked")
                                    activeItems = activeItems.filter { i -> i.id != item.id }
                                    if (selectedItemId == item.id) selectedItemId = null
                                    true
                                }
                                else -> false
                            }
                        },
                        positionalThreshold = { totalDistance -> totalDistance * SWIPE_COMMIT_FRACTION }
                    )

                    SwipeToDismissBox(
                        state = dismissState,
                        enableDismissFromStartToEnd = true,
                        enableDismissFromEndToStart = true,
                        backgroundContent = {
                            // Same ratios as the watch (30 pt reveal, 70 pt commit on a ~185 pt row):
                            // the color stays hidden until the reveal point, then fades in.
                            androidx.compose.foundation.layout.BoxWithConstraints(modifier = Modifier.fillMaxSize()) {
                                val width = constraints.maxWidth.toFloat()
                                val offset = kotlin.math.abs(runCatching { dismissState.requireOffset() }.getOrDefault(0f))
                                val revealAlpha = ((offset - width * SWIPE_REVEAL_FRACTION) / (width * SWIPE_FADE_FRACTION)).coerceIn(0f, 1f)
                                val color = when (dismissState.dismissDirection) {
                                    SwipeToDismissBoxValue.StartToEnd -> Color(0xFF4CAF50)
                                    SwipeToDismissBoxValue.EndToStart -> Color(0xFFE53935)
                                    else -> Color.Transparent
                                }
                                val alignment = when (dismissState.dismissDirection) {
                                    SwipeToDismissBoxValue.StartToEnd -> Alignment.CenterStart
                                    SwipeToDismissBoxValue.EndToStart -> Alignment.CenterEnd
                                    else -> Alignment.Center
                                }
                                val icon = when (dismissState.dismissDirection) {
                                    SwipeToDismissBoxValue.StartToEnd -> Icons.Default.Check
                                    SwipeToDismissBoxValue.EndToStart -> Icons.Default.Close
                                    else -> null
                                }

                                Box(
                                    modifier = Modifier
                                        .fillMaxSize()
                                        .background(color.copy(alpha = color.alpha * revealAlpha))
                                        .padding(horizontal = 20.dp),
                                    contentAlignment = alignment
                                ) {
                                    if (icon != null && revealAlpha > 0f) {
                                        Icon(
                                            imageVector = icon,
                                            contentDescription = "Action",
                                            tint = Color.White.copy(alpha = revealAlpha)
                                        )
                                    }
                                }
                            }
                        },
                        content = {
                             val focusRequester = remember { androidx.compose.ui.focus.FocusRequester() }
                             androidx.compose.runtime.LaunchedEffect(item.id, focusedItemId) {
                                 if (focusedItemId == item.id) {
                                     focusRequester.requestFocus()
                                     focusedItemId = null
                                 }
                             }

                             GroceryItemRow(
                                item = item,
                                onToggle = { 
                                    repository.toggleCompletion(it)
                                    offerUndo("Checked")
                                    activeItems = activeItems.filter { i -> i.id != it.id }
                                },
                                onDelete = { 
                                    repository.deleteItem(it)
                                    offerUndo("Deleted")
                                    activeItems = activeItems.filter { i -> i.id != it.id }
                                    if (selectedItemId == it.id) selectedItemId = null
                                },
                                onNameChange = { item, newName -> 
                                    repository.updateName(item, newName)
                                },
                                isSelected = item.id == selectedItemId,
                                onSelect = { 
                                    selectedItemId = if (selectedItemId == item.id) null else item.id 
                                },
                                onAddNewItem = {
                                    val newId = repository.addItem("")
                                    focusedItemId = newId
                                },
                                onAddMultipleItems = { newItems ->
                                    repository.addItems(newItems)
                                },
                                focusRequester = focusRequester,
                                isLoadingSection = isSortingInProgress,
                                modifier = Modifier
                                    .animateItemPlacement()
                                    .padding(vertical = if(isDragging) 4.dp else 0.dp),
                                dragModifier = Modifier.detectReorderAfterLongPress(state)
                            )
                        }
                    )
                }
            }

            // Add Item Button
            item {
                AddListButton(
                    onClick = {
                        val newId = repository.addItem("")
                        focusedItemId = newId
                    }
                )
            }

            // Completed Items Section header
            if (completedItems.isNotEmpty()) {
                item {
                    val count = completedItems.size
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable { isCompletedExpanded = !isCompletedExpanded }
                            .padding(vertical = 12.dp, horizontal = 16.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Icon(
                            imageVector = if (isCompletedExpanded) Icons.Default.KeyboardArrowUp else Icons.Default.KeyboardArrowDown,
                            contentDescription = "Expand/Collapse",
                            tint = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.6f)
                        )
                        Spacer(modifier = Modifier.width(16.dp))
                        Text(
                            text = "$count Checked item${if(count > 1) "s" else ""}",
                            style = MaterialTheme.typography.bodyLarge,
                            color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.6f)
                        )
                    }
                }
            }

            // Completed Items List
            if (isCompletedExpanded) {
                items(completedItems, key = { it.id }) { item ->
                    AnimatedVisibility(
                        visible = true,
                        enter = fadeIn() + expandVertically(),
                        exit = fadeOut() + shrinkVertically()
                    ) {
                         GroceryItemRow(
                            item = item,
                            onToggle = {
                                repository.toggleCompletion(it)
                                offerUndo("Unchecked")
                            },
                            onDelete = {
                                repository.deleteItem(it)
                                offerUndo("Deleted")
                            },
                            onNameChange = { item, newName -> 
                                repository.updateName(item, newName)
                            },
                            isSelected = item.id == selectedItemId,
                            onSelect = { selectedItemId = item.id },
                            modifier = Modifier.animateItemPlacement()
                        )
                    }
                }
            }
        }

            undoMessage?.let { message ->
                UndoPill(
                    message = message,
                    onUndo = {
                        repository.undoLastAction()
                        undoMessage = null
                    },
                    modifier = Modifier
                        .align(Alignment.BottomCenter)
                        .padding(bottom = 16.dp)
                )
            }
        }
    }
}

@Composable
fun AddListButton(
    onClick: () -> Unit
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(vertical = 12.dp, horizontal = 4.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Icon(
            imageVector = Icons.Default.Add,
            contentDescription = "Add List Item",
            tint = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.6f),
            modifier = Modifier.padding(start = 16.dp, end = 24.dp)
        )
        Text(
            text = "List item",
            style = MaterialTheme.typography.bodyLarge,
            color = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.6f)
        )
    }
}

// Swipe thresholds as fractions of row width. They match the watch: 30 pt reveal and 70 pt commit on a ~185 pt row.
private const val SWIPE_REVEAL_FRACTION = 30f / 185f
private const val SWIPE_COMMIT_FRACTION = 70f / 185f
private const val SWIPE_FADE_FRACTION = 15f / 185f
