/*
 * Copyright 2020 The Bazel Authors. All rights reserved.
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *   http://www.apache.org/licenses/LICENSE-2.0
 *
 *  Unless required by applicable law or agreed to in writing, software
 *  distributed under the License is distributed on an "AS IS" BASIS,
 *  WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 *  See the License for the specific language governing permissions and
 *  limitations under the License.
 *
 */
package io.bazel.kotlin.builder.tasks.jvm;

import com.google.common.truth.Truth.assertThat
import io.bazel.kotlin.builder.DirectoryType
import io.bazel.kotlin.builder.KotlinJvmTestBuilder
import org.junit.Test
import org.junit.runner.RunWith
import org.junit.runners.JUnit4
import java.nio.file.Files
import java.util.function.Consumer
import java.util.zip.ZipFile

@RunWith(JUnit4::class)
class KotlinBuilderJvmCoverageTest {
  val ctx = KotlinJvmTestBuilder()

  @Test
  fun `generates coverage metadata`() {
    ctx.runCompileTask(Consumer { c: KotlinJvmTestBuilder.TaskBuilder ->
      c.addSource("KotlinClass.kt",
        """
            package something
            
            class KotlinClass{}
          """)
      c.outputJar()
      c.compileKotlin()
      c.coverage()
      c.outputJdeps()
    })

    ctx.assertFilesExist(DirectoryType.COVERAGE_METADATA, "something/KotlinClass.class.uninstrumented")
    ctx.assertFilesExist(DirectoryType.COVERAGE_METADATA, "jar_file.jar-paths-for-coverage.txt")
  }

  @Test
  fun `generates coverage metadata for multiple Kotlin classes`() {
    val deps = ctx.runCompileTask(Consumer { c: KotlinJvmTestBuilder.TaskBuilder ->
      c.addSource("KotlinClass.kt",
        """
          package something;
          
          class KotlinClass {}
        """)
      c.addSource("AnotherKotlinClass.kt",
        """
            package something
            
            class AnotherKotlinClass {}
          """)
      c.outputJar()
      c.compileKotlin()
      c.coverage()
      c.outputJdeps()
    })

    ctx.assertFilesExist(DirectoryType.COVERAGE_METADATA, "something/KotlinClass.class.uninstrumented")
    ctx.assertFilesExist(DirectoryType.COVERAGE_METADATA, "something/AnotherKotlinClass.class.uninstrumented")
    ctx.assertFilesExist(DirectoryType.COVERAGE_METADATA, "jar_file.jar-paths-for-coverage.txt")
  }

  @Test
  fun `instruments only the runtime jar`() {
    ctx.runCompileTask(Consumer { c: KotlinJvmTestBuilder.TaskBuilder ->
      c.addSource("KotlinClass.kt",
        """
            package something

            class KotlinClass
          """)
      c.outputJar()
      c.outputUninstrumentedJar()
      c.compileKotlin()
      c.coverage()
      c.outputJdeps()
    })
    val outputs = ctx.buildTask().outputs

    assertThat(classBytes(outputs.jar)).contains("jacocoInit")
    assertThat(classBytes(outputs.uninstrumentedJar)).doesNotContain("jacocoInit")
  }

  private fun classBytes(jar: String): String =
    ZipFile(jar).use { zip ->
      zip.getInputStream(zip.getEntry("something/KotlinClass.class")).use {
        String(it.readBytes(), Charsets.ISO_8859_1)
      }
    }

  @Test
  fun `maps sources outside their package directory to the package`() {
    ctx.runCompileTask(Consumer { c: KotlinJvmTestBuilder.TaskBuilder ->
      c.addSource("Flat.kt",
        """
            package some.thing

            class Flat
          """)
      c.addSource("some/thing/Nested.kt",
        """
            package some.thing

            class Nested
          """)
      c.outputJar()
      c.compileKotlin()
      c.coverage()
      c.outputJdeps()
    })

    val sources = ctx.directory(DirectoryType.SOURCES).toAbsolutePath()
    val paths = ctx.directory(DirectoryType.COVERAGE_METADATA).resolve("jar_file.jar-paths-for-coverage.txt")
    assertThat(Files.readAllLines(paths)).containsExactly(
      "${sources.resolve("Flat.kt")}////some/thing/Flat.kt",
      "${sources.resolve("some/thing/Nested.kt")}",
    )
  }
}
