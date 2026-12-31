package coverage

import org.junit.Assert.assertEquals
import org.junit.Test

class InlineTest {
  @Test
  fun `calls an inline function of another library`() {
    var calls = 0
    twice { calls++ }
    assertEquals(2, calls)
  }
}
