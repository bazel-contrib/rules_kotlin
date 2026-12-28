package io.bazel.kotlin

import test.DEFAULT_FRIEND
import test.Service
import test.other.OtherService

/**
 * This test validates that internal visibility is working. Services and DEFAULT_FRIEND are
 * internal another compilation unit, and OtherService is internal in a third one.
 */
class KotlinJvmAssociatesBasicVisibilityTest {
  val service: Service = Service()

  @org.junit.Test
  fun testCanAccessFriendMembers() {
    println(service.value)
    println(service.iSayHolla(DEFAULT_FRIEND))
  }

  // The JVM name of an internal member contains the module name of its library.
  @org.junit.Test
  fun testCanAccessMembersOfAnotherModule() {
    kotlin.test.assertEquals("Hey World", OtherService().iSayHey("World"))
  }
}
