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

class RequestPathsTest {
  // Bazel names the sandbox_dir of a request relative to the worker's working directory.
  private val sandboxDir = Paths.get("__sandbox", "3", "_main")
  private val sandbox = Paths.get("").toAbsolutePath().resolve(sandboxDir)
  private val paths = RequestPaths.sandboxed(sandboxDir)

  private val jar = Paths.get("bazel-out", "bin", "lib.jar").toString()

  @Test
  fun `request paths resolve into the sandbox`() {
    assertThat(Paths.get(paths.resolve(jar))).isEqualTo(sandbox.resolve(jar))
    assertThat(Paths.get(paths.resolve("bazel-out/bin/lib.jar"))).isEqualTo(sandbox.resolve(jar))
  }

  @Test
  fun `absolute paths are not resolved`() {
    val jdk = Paths.get("").toAbsolutePath().root.resolve("jdk").toString()
    assertThat(paths.resolve(jdk)).isEqualTo(jdk)
  }

  @Test
  fun `the working directory leaves the paths as they are`() {
    assertThat(RequestPaths.WORKING_DIRECTORY.resolve(jar)).isEqualTo(jar)
  }
}
