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

import java.nio.file.Path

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
