/*
 * Copyright 2025 The Bazel Authors. All rights reserved.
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

package io.bazel.kotlin.builder.tasks.jvm

import io.bazel.kotlin.builder.utils.ArgMap
import io.bazel.kotlin.builder.utils.ArgMaps
import io.bazel.kotlin.builder.utils.Flag
import io.bazel.kotlin.builder.utils.fingerprintOf
import io.bazel.kotlin.builder.utils.realPathOf
import io.bazel.worker.Status
import io.bazel.worker.Work
import io.bazel.worker.WorkerContext
import io.bazel.worker.resolveRequestPath
import java.io.File
import java.io.FileOutputStream
import java.net.URLClassLoader
import java.nio.charset.StandardCharsets
import java.nio.file.FileSystems
import java.nio.file.Files
import java.nio.file.Path
import java.util.GregorianCalendar
import java.util.concurrent.ConcurrentHashMap
import java.util.jar.JarEntry
import java.util.jar.JarOutputStream
import java.util.jar.Manifest
import java.util.regex.Pattern
import java.util.stream.Collectors
import java.util.zip.ZipFile

/**
 * KSP2 worker task.
 *
 * Executes KSP2 symbol processing entirely within the worker:
 * 1. Stages source files to a temporary directory (for worker isolation)
 * 2. Unpacks srcjars to a temporary directory
 * 3. Runs KSP2 via the cached Ksp2Invoker
 * 4. Packages generated sources/classes into output JARs
 *
 * This is a separate command from the main Build command for cleaner separation.
 */
class Ksp2Task : Work {
  companion object {
    private val FLAGFILE_RE = Pattern.compile("""^--flagfile=((.*)-(\d+).params)$""").toRegex()

    private data class CacheEntry(
      val classLoader: URLClassLoader,
      val fingerprint: String,
    )

    // Work around https://github.com/google/ksp/issues/2959: KSP2 creates a large
    // processor classloader, and persistent multiplex workers otherwise retain one
    // per work request until the worker JVM exits. Cache one loader per processor classpath.
    private val classLoaderCache = ConcurrentHashMap<String, CacheEntry>()

    enum class Ksp2Flags(
      override val flag: String,
    ) : Flag {
      MODULE_NAME("--module_name"),
      SOURCES("--sources"),
      SOURCE_JARS("--source_jars"),
      LIBRARIES("--libraries"),
      PROCESSOR_CLASSPATH("--processor_classpath"),
      GENERATED_SOURCES_OUTPUT("--generated_sources_output"),
      GENERATED_CLASSES_OUTPUT("--generated_classes_output"),
      LANGUAGE_VERSION("--language_version"),
      API_VERSION("--api_version"),
      JVM_TARGET("--jvm_target"),
      JDK_HOME("--jdk_home"),
      KSP_OPTIONS("--ksp_options"),
      EXPERIMENTAL_PSI_RESOLUTION("--experimental_psi_resolution"),
    }

    fun parseKspOptions(entries: List<String>): Map<String, String> =
      entries.associate { entry ->
        val eqIdx = entry.indexOf('=')
        if (eqIdx >= 0) entry.substring(0, eqIdx) to entry.substring(eqIdx + 1) else entry to ""
      }

    /**
     * The classloader of the [processorClasspath] jars, cached across requests until their
     * [inputDigests] change. The jars are identified by the paths the request names, which are the
     * same in every sandbox, and loaded from the files they resolve to in [sandboxDir], which
     * outlive the request's sandbox.
     */
    fun getKspClassLoader(
      processorClasspath: List<String>,
      inputDigests: Map<String, String> = emptyMap(),
      sandboxDir: Path = FileSystems.getDefault().getPath(""),
    ): URLClassLoader {
      val sortedClasspath = processorClasspath.sorted()
      val cacheKey = sortedClasspath.joinToString(File.pathSeparator)
      val fingerprint = fingerprintOf(sortedClasspath, inputDigests)
      return classLoaderCache
        .compute(cacheKey) { _, existing ->
          if (existing != null && existing.fingerprint == fingerprint) {
            return@compute existing
          }
          if (existing != null) {
            runCatching { existing.classLoader.close() }
          }
          CacheEntry(
            URLClassLoader(
              processorClasspath
                .map { File(realPathOf(sandboxDir.resolveRequestPath(it))).toURI().toURL() }
                .toTypedArray(),
              object : ClassLoader(ClassLoader.getSystemClassLoader()) {
                override fun loadClass(
                  name: String,
                  resolve: Boolean,
                ): Class<*> {
                  // The child classloader must load Ksp2Invoker so it can resolve the KSP runtime jars
                  // supplied as action inputs. Its entry point stays shared with the worker.
                  if (name.startsWith("io.bazel.kotlin.ksp2.")) throw ClassNotFoundException(name)
                  return super.loadClass(name, resolve)
                }
              },
            ),
            fingerprint,
          )
        }!!
        .classLoader
    }

    fun clearKspClassLoaderCacheForTesting() {
      classLoaderCache.values.forEach { runCatching { it.classLoader.close() } }
      classLoaderCache.clear()
    }

    // Fixed epoch (1980-01-01 00:00:00 UTC) for reproducible jar timestamps.
    // Matches Bazel's JarHelper.DEFAULT_TIMESTAMP convention.
    private val FIXED_JAR_TIMESTAMP = GregorianCalendar(1980, 0, 1, 0, 0, 0).timeInMillis

    private fun jarEntry(name: String) = JarEntry(name).also { it.time = FIXED_JAR_TIMESTAMP }
  }

  override fun invoke(
    ctx: WorkerContext.TaskContext,
    args: Iterable<String>,
  ): Status {
    val argsList = args.toList()
    check(argsList.isNotEmpty()) { "expected at least a single arg" }

    val lines =
      FLAGFILE_RE.matchEntire(argsList[0])?.groups?.get(1)?.let {
        Files.readAllLines(ctx.sandboxDir.resolve(it.value), StandardCharsets.UTF_8)
      } ?: argsList

    val argMap = ArgMaps.from(lines)

    return if (execute(ctx, argMap) == 0) Status.SUCCESS else Status.ERROR
  }

  private fun execute(
    taskContext: WorkerContext.TaskContext,
    argMap: ArgMap,
  ): Int {
    val workingDir = taskContext.directory

    // The arguments name the request's files; the task reads and writes them where they resolve to.
    fun resolve(path: String): String = taskContext.sandboxDir.resolveRequestPath(path)

    val moduleName = argMap.mandatorySingle(Ksp2Flags.MODULE_NAME)

    // Create temporary directories for KSP2 processing
    val kspWorkDir = workingDir.resolve("_ksp2").resolve(moduleName)
    val stagedSourcesDir = kspWorkDir.resolve("staged_sources")
    val kotlinOutputDir = kspWorkDir.resolve("kotlin_out")
    val javaOutputDir = kspWorkDir.resolve("java_out")
    val classOutputDir = kspWorkDir.resolve("class_out")
    val resourceOutputDir = kspWorkDir.resolve("resource_out")
    val cachesDir = kspWorkDir.resolve("caches")

    listOf(
      stagedSourcesDir,
      kotlinOutputDir,
      javaOutputDir,
      classOutputDir,
      resourceOutputDir,
      cachesDir,
    ).forEach {
      Files.createDirectories(it)
    }

    try {
      // Stage source files to isolated directory
      val sourceRoots = mutableSetOf<String>()
      val javaSourceRoots = mutableSetOf<String>()

      // Stage individual source files, at the paths the request names
      val sources = argMap.optional(Ksp2Flags.SOURCES) ?: emptyList()
      for (source in sources) {
        val sourceFile = File(source)
        val targetFile = stagedSourcesDir.resolve(source).toFile()
        targetFile.parentFile?.mkdirs()
        File(resolve(source)).copyTo(targetFile, overwrite = true)

        // Track source roots (directories containing sources)
        val sourceRoot =
          if (sourceFile.parentFile != null) {
            stagedSourcesDir.resolve(sourceFile.parentFile.path).toString()
          } else {
            stagedSourcesDir.toString()
          }
        sourceRoots.add(sourceRoot)
        if (source.endsWith(".java")) {
          javaSourceRoots.add(sourceRoot)
        }
      }

      // Unpack srcjars directly
      val srcjars = argMap.optional(Ksp2Flags.SOURCE_JARS) ?: emptyList()
      for (srcjar in srcjars) {
        ZipFile(resolve(srcjar)).use { zip ->
          zip.entries().asSequence().forEach { entry ->
            if (!entry.isDirectory) {
              val targetFile = stagedSourcesDir.resolve(entry.name).toFile()
              targetFile.parentFile?.mkdirs()
              zip.getInputStream(entry).use { input ->
                targetFile.outputStream().use { output ->
                  input.copyTo(output)
                }
              }
              // Track source root for srcjar contents
              val parentDir = targetFile.parentFile?.path ?: stagedSourcesDir.toString()
              sourceRoots.add(parentDir)
              if (entry.name.endsWith(".java")) {
                javaSourceRoots.add(parentDir)
              }
            }
          }
        }
      }

      // If no sources, add a placeholder source root
      if (sourceRoots.isEmpty()) {
        sourceRoots.add(stagedSourcesDir.toString())
      }

      // Create classloader with KSP2 jars and processor jars
      val processorClasspath = argMap.optional(Ksp2Flags.PROCESSOR_CLASSPATH) ?: emptyList()
      val kspClassLoader =
        getKspClassLoader(processorClasspath, taskContext.inputDigests, taskContext.sandboxDir)

      val processorOptions = parseKspOptions(argMap.optional(Ksp2Flags.KSP_OPTIONS) ?: emptyList())
      val experimentalPsiResolution =
        argMap.optionalSingle(Ksp2Flags.EXPERIMENTAL_PSI_RESOLUTION)?.toBoolean() ?: false

      // Load Ksp2Invoker via reflection (it's compiled against KSP2 classes)
      val invoker =
        kspClassLoader
          .loadClass("io.bazel.kotlin.ksp2.Ksp2Invoker")
          .getDeclaredConstructor()
          .newInstance() as Ksp2EntryPoint

      // Execute KSP2
      val code =
        invoker.execute(
          moduleName = moduleName,
          sourceRoots = sourceRoots.map { File(it) },
          javaSourceRoots = javaSourceRoots.map { File(it) },
          libraries =
            argMap.optional(Ksp2Flags.LIBRARIES)?.map { File(resolve(it)) } ?: emptyList(),
          kotlinOutputDir = kotlinOutputDir.toFile(),
          javaOutputDir = javaOutputDir.toFile(),
          classOutputDir = classOutputDir.toFile(),
          resourceOutputDir = resourceOutputDir.toFile(),
          cachesDir = cachesDir.toFile(),
          projectBaseDir = kspWorkDir.toFile(),
          outputBaseDir = kspWorkDir.toFile(),
          jvmTarget = argMap.optionalSingle(Ksp2Flags.JVM_TARGET),
          languageVersion = argMap.optionalSingle(Ksp2Flags.LANGUAGE_VERSION),
          apiVersion = argMap.optionalSingle(Ksp2Flags.API_VERSION),
          jdkHome = argMap.optionalSingle(Ksp2Flags.JDK_HOME)?.let { File(resolve(it)) },
          processorOptions = processorOptions,
          experimentalPsiResolution = experimentalPsiResolution,
        )

      if (code != 0) {
        taskContext.error { "KSP2 failed with exit code: $code" }
        return code
      }

      // Package generated sources into srcjar
      val generatedSourcesOutput = argMap.mandatorySingle(Ksp2Flags.GENERATED_SOURCES_OUTPUT)
      packageDirectoriesToJar(
        outputPath = resolve(generatedSourcesOutput),
        directories = listOf(kotlinOutputDir, javaOutputDir),
      )

      // Package generated classes/resources into jar
      val generatedClassesOutput = argMap.mandatorySingle(Ksp2Flags.GENERATED_CLASSES_OUTPUT)
      packageDirectoriesToJar(
        outputPath = resolve(generatedClassesOutput),
        directories = listOf(classOutputDir, resourceOutputDir),
      )
      return 0
    } catch (e: Exception) {
      taskContext.error(e) { "KSP2 execution failed" }
      return 1
    } finally {
      // Clean up temporary directories
      try {
        kspWorkDir.toFile().deleteRecursively()
      } catch (_: Exception) {
        // Ignore cleanup errors
      }
    }
  }

  /**
   * Package files from directories into a JAR file.
   * Includes directory entries for compatibility with tools that expect them.
   *
   * Entries are emitted in sorted order. [Files.walk] yields filesystem iteration order, which is
   * not guaranteed to be stable between runs, so without this the jar's bytes can differ even when
   * its contents are identical -- and a jar's bytes are its action's output digest, so every
   * consumer of the generated code is invalidated on the next build even though nothing it depends
   * on changed.
   */
  fun packageDirectoriesToJar(
    outputPath: String,
    directories: List<Path>,
  ) {
    val manifest =
      Manifest().apply {
        mainAttributes.putValue("Manifest-Version", "1.0")
        mainAttributes.putValue("Created-By", "rules_kotlin KSP2")
      }

    JarOutputStream(FileOutputStream(outputPath)).use { jar ->
      // Write META-INF/MANIFEST.MF manually so we control the timestamp.
      // The JarOutputStream(stream, manifest) constructor stamps it with
      // System.currentTimeMillis(), breaking build determinism.
      jar.putNextEntry(jarEntry("META-INF/"))
      jar.closeEntry()
      jar.putNextEntry(jarEntry("META-INF/MANIFEST.MF"))
      manifest.write(jar)
      jar.closeEntry()

      val addedEntries = mutableSetOf("META-INF/", "META-INF/MANIFEST.MF")

      for (dir in directories) {
        if (!Files.exists(dir)) continue

        // Sorted by entry name, not Path: Path.compareTo is case-insensitive on Windows.
        // A directory's name is a prefix of its descendants', so it sorts ahead of them.
        val entries =
          Files
            .walk(dir)
            .use { stream -> stream.collect(Collectors.toList()) }
            .map { path -> dir.relativize(path).toString().replace('\\', '/') to path }
            .filter { (relativePath, _) -> relativePath.isNotEmpty() }
            .sortedBy { (relativePath, _) -> relativePath }

        for ((relativePath, path) in entries) {
          if (Files.isDirectory(path)) {
            // Add directory entry (must end with /)
            val dirEntry = "$relativePath/"
            if (dirEntry !in addedEntries) {
              addedEntries.add(dirEntry)
              jar.putNextEntry(jarEntry(dirEntry))
              jar.closeEntry()
            }
          } else if (Files.isRegularFile(path)) {
            // Ensure parent directories are added first
            val parts = relativePath.split("/")
            var parentPath = ""
            for (i in 0 until parts.size - 1) {
              parentPath += parts[i] + "/"
              if (parentPath !in addedEntries) {
                addedEntries.add(parentPath)
                jar.putNextEntry(jarEntry(parentPath))
                jar.closeEntry()
              }
            }

            // Add file entry
            if (relativePath !in addedEntries) {
              addedEntries.add(relativePath)
              jar.putNextEntry(jarEntry(relativePath))
              Files.copy(path, jar)
              jar.closeEntry()
            }
          }
        }
      }
    }
  }
}
