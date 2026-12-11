package io.bazel.kotlin

import org.junit.Assert.assertEquals
import org.junit.Test

class UnicodeClassNamesTest {
  @Test
  fun `nested class name includes — em dash`() {
    val value = 42
    val callback = { value }

    assertEquals(42, callback())
  }

  @Test
  fun `nested class name includes ƒ character`() {
    val value = 43
    val callback = { value }

    assertEquals(43, callback())
  }
}
