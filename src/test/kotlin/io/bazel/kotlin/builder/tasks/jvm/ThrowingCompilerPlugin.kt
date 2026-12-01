/*
 * Copyright 2026 The Bazel Authors. All rights reserved.
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *    http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
package io.bazel.kotlin.builder.tasks.jvm

import org.jetbrains.kotlin.codegen.ClassFileFactory
import org.jetbrains.kotlin.codegen.extensions.ClassFileFactoryFinalizerExtension
import org.jetbrains.kotlin.compiler.plugin.CompilerPluginRegistrar
import org.jetbrains.kotlin.compiler.plugin.ExperimentalCompilerApi
import org.jetbrains.kotlin.config.CompilerConfiguration

/**
 * A compiler plugin that fails the compilation after codegen, as a plugin with a defect does. A
 * test passes its jar to the compiler to observe how the executor reports the exception.
 */
@OptIn(ExperimentalCompilerApi::class)
class ThrowingCompilerPlugin : CompilerPluginRegistrar() {
  override val pluginId: String = ID

  override val supportsK2: Boolean
    get() = true

  override fun ExtensionStorage.registerExtensions(configuration: CompilerConfiguration) {
    ClassFileFactoryFinalizerExtension.registerExtension(
      object : ClassFileFactoryFinalizerExtension {
        override fun finalizeClassFactory(factory: ClassFileFactory) {
          error(MESSAGE)
        }
      },
    )
  }

  companion object {
    const val ID = "io.bazel.kotlin.builder.tasks.jvm.ThrowingCompilerPlugin"
    const val MESSAGE = "ThrowingCompilerPlugin fails the compilation on purpose"
  }
}
