package com.example.grocery.util

import com.example.grocery.model.GroceryItem
import org.junit.Assert.assertEquals
import org.junit.Test

class GeminiAisleSorterTest {

    private fun item(name: String, order: Int, section: String = "") =
        GroceryItem(id = name, name = name, order = order, section = section)

    @Test
    fun geminiFails_usesSavedSections_andKeepsThem() {
        val items = listOf(
            item("Ice cream", 0, "FROZEN"),
            item("Apples", 1, "PRODUCE"),
            item("Bagels", 2, "BREAD"),
            item("Bananas", 3, "PRODUCE")
        )
        val (sorted, sections) = GeminiAisleSorter.arrangeBySection(items, emptyMap())
        assertEquals(listOf("Bagels", "Apples", "Bananas", "Ice cream"), sorted.map { it.name })
        assertEquals("FROZEN", sections["Ice cream"])
        assertEquals("PRODUCE", sections["Apples"])
    }

    @Test
    fun geminiFails_noSavedSections_keepsCurrentOrderNotAtoZ() {
        val items = listOf(item("Zucchini", 0), item("Milk", 1), item("Apples", 2))
        val (sorted, _) = GeminiAisleSorter.arrangeBySection(items, emptyMap())
        assertEquals(listOf("Zucchini", "Milk", "Apples"), sorted.map { it.name })
    }

    @Test
    fun geminiResultWinsOverSavedSection_tiesKeepOrder() {
        val items = listOf(item("Cheddar", 0, "DAIRY_SNACKS"), item("Steak", 1), item("Bread", 2))
        val classified = mapOf("Cheddar" to "CHEESE", "Steak" to "MEAT", "Bread" to "BREAD")
        val (sorted, sections) = GeminiAisleSorter.arrangeBySection(items, classified)
        assertEquals(listOf("Bread", "Steak", "Cheddar"), sorted.map { it.name })
        assertEquals("CHEESE", sections["Cheddar"])
    }
}
