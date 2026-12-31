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

package io.bazel.kotlin.builder.utils

class ArgMap(
  private val map: Map<String, List<String>>,
) {
  /**
   * Get the mandatory single value from a key
   */
  private fun mandatorySingle(key: String): String =
    optionalSingle(key) ?: throw IllegalArgumentException("$key is not optional")

  private fun optionalSingle(key: String): String? =
    optional(key)?.let {
      when (it.size) {
        0 -> throw IllegalArgumentException("$key did not have a value")
        1 -> it[0]
        else -> throw IllegalArgumentException("$key should have a single value: $it")
      }
    }

  private fun hasAll(keys: Array<String>): Boolean =
    keys.all { optional(it)?.isNotEmpty() ?: false }

  private fun mandatory(key: String): List<String> =
    optional(key)
      ?: throw IllegalArgumentException(
        "$key is not optional",
      )

  private fun optional(key: String): List<String>? = map[key]

  fun mandatorySingle(key: Flag) = mandatorySingle(key.flag)

  fun optionalSingle(key: Flag) = optionalSingle(key.flag)

  fun hasAll(vararg keys: Flag) = hasAll(keys.map(Flag::flag).toTypedArray())

  fun mandatory(key: Flag) = mandatory(key.flag)

  fun optional(key: Flag) = optional(key.flag)

  /** These arguments with each value of the [keys] replaced by its [transform]. */
  fun mapValues(
    keys: Iterable<Flag>,
    transform: (String) -> String,
  ): ArgMap {
    val flags = keys.map(Flag::flag).toSet()
    return ArgMap(
      map.mapValues { (key, values) -> if (key in flags) values.map(transform) else values },
    )
  }
}

interface Flag {
  val flag: String
}

object ArgMaps {
  @JvmStatic
  fun from(args: List<String>): ArgMap =
    mutableMapOf<String, MutableList<String>>()
      .also { argsToMap(args, it) }
      .let(::ArgMap)

  private fun argsToMap(
    args: List<String>,
    argMap: MutableMap<String, MutableList<String>>,
    isFlag: (String) -> Boolean = { it.startsWith("--") },
  ) {
    var currentKey: String =
      args.first().also { require(isFlag(it)) { "first arg must be a flag" } }
    val currentValue = mutableListOf<String>()
    val mergeCurrent = {
      argMap.computeIfAbsent(currentKey) { mutableListOf() }.addAll(currentValue)
      currentValue.clear()
    }
    args
      .drop(1)
      .forEach {
        if (it.startsWith("--")) {
          mergeCurrent()
          currentKey = it
        } else {
          currentValue.add(it)
        }
      }.also { mergeCurrent() }
  }
}
