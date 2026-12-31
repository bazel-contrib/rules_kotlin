/*
 * Copyright 2026 The Bazel Authors. All rights reserved.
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
package io.bazel.worker

import com.google.common.truth.Truth.assertThat
import org.junit.Test
import java.nio.file.Paths

class SandboxPathsTest {
  // Bazel names the sandbox_dir of a request relative to the worker's working directory; the
  // task resolves it.
  private val sandboxDir = Paths.get("__sandbox", "3", "_main")
  private val sandbox = Paths.get("").toAbsolutePath().resolve(sandboxDir)

  // In a sandbox the paths take the platform's separators, as Path.resolve spells them.
  private val jar = Paths.get("bazel-out", "bin", "lib.jar").toString()
  private val source = Paths.get("pkg", "A.kt").toString()

  @Test
  fun `request paths resolve into the sandbox`() {
    assertThat(Paths.get(sandbox.resolveRequestPath(jar))).isEqualTo(sandbox.resolve(jar))
    assertThat(Paths.get(sandbox.resolveRequestPath("bazel-out/bin/lib.jar")))
      .isEqualTo(sandbox.resolve(jar))
  }

  @Test
  fun `absolute paths are not resolved`() {
    val jdk = Paths.get("").toAbsolutePath().root.resolve("jdk").toString()
    assertThat(sandbox.resolveRequestPath(jdk)).isEqualTo(jdk)
  }

  @Test
  fun `resolved paths relativize to the request paths`() {
    assertThat(sandbox.relativizeIn(sandbox.resolveRequestPath(jar))).isEqualTo(jar)
    assertThat(sandbox.relativizeIn(sandbox.resolveRequestPath("bazel-out/bin/lib.jar")))
      .isEqualTo(jar)
  }

  @Test
  fun `paths outside of the sandbox are not relativized`() {
    val elsewhere = Paths.get("").toAbsolutePath().resolve(jar).toString()
    assertThat(sandbox.relativizeIn(elsewhere)).isEqualTo(elsewhere)
    assertThat(sandbox.relativizeIn(jar)).isEqualTo(jar)
    // Another request's sandbox.
    val other = Paths.get("__sandbox", "13", "_main").resolve(jar).toString()
    assertThat(sandbox.relativizeIn(other)).isEqualTo(other)
  }

  @Test
  fun `diagnostics name the sources the way the request does`() {
    val message = ":2:5: error: unresolved reference"
    // Compilers print a source absolute, as a file URI, or relative to the working directory. The
    // rest of the path keeps the separators it was printed with: a URI's are forward slashes on
    // every platform, as the request spells the source.
    for ((printed, expected) in listOf(
      sandbox.resolve(source).toString() to source,
      sandbox.resolve(source).toUri().toString() to "pkg/A.kt",
      sandboxDir.resolve(source).toString() to source,
    )) {
      assertThat(sandbox.relativizeIn("$printed$message")).isEqualTo("$expected$message")
    }
    assertThat(sandbox.relativizeIn("warning: ${sandbox.resolveRequestPath(jar)} does not exist"))
      .isEqualTo("warning: $jar does not exist")
  }

  @Test
  fun `the working directory leaves the paths as the request spells them`() {
    val workingDirectory = Paths.get("")
    // Bazel names the paths with forward slashes on every platform.
    assertThat(workingDirectory.resolveRequestPath("bazel-out/bin/lib.jar"))
      .isEqualTo("bazel-out/bin/lib.jar")
    val absolute = Paths.get("").toAbsolutePath().resolve(jar).toString()
    assertThat(workingDirectory.resolveRequestPath(absolute)).isEqualTo(absolute)
    assertThat(workingDirectory.relativizeIn(absolute)).isEqualTo(absolute)
    assertThat(workingDirectory.relativizeIn("bazel-out/bin/lib.jar"))
      .isEqualTo("bazel-out/bin/lib.jar")
  }
}
