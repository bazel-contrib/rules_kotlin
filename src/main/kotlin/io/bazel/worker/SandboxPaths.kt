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

import java.io.File
import java.nio.file.Path
import java.nio.file.Paths

/*
 * Functions of a request's [WorkerContext.TaskContext.sandboxDir]: the absolute sandbox directory
 * under multiplex sandboxing, otherwise the empty path, the working directory.
 */

/**
 * The path the worker reads or writes for [path], a path the work request names, as a string for
 * the task's arguments.
 *
 * Outside of a sandbox it is [path] as the request spells it. [Path.resolve] would rewrite the
 * separators on Windows, and the task records some of these paths, e.g. in the jdeps and the
 * coverage metadata, where they must match the paths Bazel names.
 */
fun Path.resolveRequestPath(path: String): String =
  if (isAbsolute) {
    resolve(path).toString()
  } else {
    path
  }

/**
 * [text], a path resolved into this sandbox or a message that contains some, with the paths named
 * the way the work request names them. It is for what a worker records or reports rather than
 * opens, e.g. jdeps files or compiler diagnostics.
 *
 * The sandbox directory starts a resolved path in text in three forms: absolute, as a file URI,
 * and relative to the working directory, as compilers print source paths. Paths outside of the
 * sandbox are left as they are, and so is all of [text] outside of a sandbox.
 */
fun Path.relativizeIn(text: String): String {
  if (!isAbsolute) {
    return text
  }
  val workingDirectory = Paths.get("").toAbsolutePath()
  val prefixes =
    listOfNotNull(
      toUri().toString().removeSuffix("/") + "/",
      toString() + File.separator,
      workingDirectory
        .takeIf { startsWith(it) && this != it }
        ?.relativize(this)
        ?.let { it.toString() + File.separator },
    )
  return prefixes.fold(text) { relativized, prefix -> relativized.replace(prefix, "") }
}
