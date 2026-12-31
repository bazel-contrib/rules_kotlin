package coverage

inline fun twice(block: () -> Unit) {
  block()
  block()
}
