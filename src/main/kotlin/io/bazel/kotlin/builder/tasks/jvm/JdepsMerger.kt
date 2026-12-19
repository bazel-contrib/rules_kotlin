package io.bazel.kotlin.builder.tasks.jvm

import com.google.devtools.build.lib.view.proto.Deps
import io.bazel.kotlin.builder.utils.ArgMap
import io.bazel.kotlin.builder.utils.ArgMaps
import io.bazel.kotlin.builder.utils.Flag
import io.bazel.kotlin.builder.utils.jars.JarOwner.Companion.readJarOwnerFromManifest
import io.bazel.worker.WorkerContext
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.nio.charset.StandardCharsets
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.Paths

/**
 * Persistent worker capable command line program for merging multiple Jdeps files into a single
 * file.
 */
class JdepsMerger {
  companion object {
    @JvmStatic
    private val FLAGFILE_RE = Regex("""^--flagfile=((.*)-(\d+).params)$""")

    /**
     * Declares the flags used by the java builder.
     */
    enum class JdepsMergerFlags(
      override val flag: String,
    ) : Flag {
      INPUTS("--inputs"),
      OUTPUT("--output"),
      TARGET_LABEL("--target_label"),
      REPORT_UNUSED_DEPS("--report_unused_deps"),
      IGNORE_JARS("--ignore_jars"),
    }

    /**
     * Returns a key under which every spelling of one jar's path compares equal. The jdeps
     * written by another action and the arguments of this one can name the same jar relative to
     * the execroot or absolutely under a sandbox, with redundant segments, and with or without
     * path mapping, which replaces the configuration segment of an output path with "cfg".
     */
    private fun jarKey(path: String): String {
      val normalized = Paths.get(path).normalize()
      // Look for bazel-out in the path as given: the working directory can itself lie below one.
      val segments = normalized.map(Path::toString)
      val outputRoot = segments.indexOf("bazel-out")
      if (outputRoot < 0) {
        return normalized.toAbsolutePath().toString()
      }
      // Drop the execroot, which differs between sandboxes, and the configuration segment, which
      // precedes "bin" both in bazel-out/<cfg>/bin and in the sibling repository layout's
      // bazel-out/<repo>/<cfg>/bin.
      val output = segments.subList(outputRoot, segments.size).toMutableList()
      val bin = output.indexOf("bin")
      if (bin >= 2) {
        output[bin - 1] = "*"
      }
      return output.joinToString("/")
    }

    fun merge(
      ctx: WorkerContext.TaskContext,
      label: String,
      inputs: List<String>,
      output: String,
      reportUnusedDeps: String,
      ignoreJars: Set<String> = emptySet(),
    ): Int {
      val rootBuilder = Deps.Dependencies.newBuilder()
      rootBuilder.success = false
      rootBuilder.ruleLabel = label

      // A jar missed here because of a different spelling would be read below although it is not
      // an input of the action.
      val ignoredKeys = ignoreJars.mapTo(mutableSetOf(), ::jarKey)
      // The jdeps name the jars as the request does; the files are read where they resolve to.
      val dependencyMap = sortedMapOf<String, Deps.Dependency>()
      inputs.forEach { input ->
        BufferedInputStream(Files.newInputStream(ctx.sandboxDir.resolve(input))).use {
          val deps: Deps.Dependencies = Deps.Dependencies.parseFrom(it)
          // Jars of the target being compiled, such as the -kt.jar or kapt stub jar, are not
          // dependencies, whichever input jdeps names them.
          deps
            .getDependencyList()
            .filterNot { ignoredKeys.isNotEmpty() && jarKey(it.path) in ignoredKeys }
            .forEach {
              val dependency = dependencyMap.get(it.path)
              // Replace dependency if it has a stronger kind than one we encountered before.
              if (dependency == null || dependency.kind > it.kind) {
                dependencyMap.put(it.path, it)
              }
            }
        }
      }

      rootBuilder.addAllDependency(dependencyMap.values)

      rootBuilder.success = true

      BufferedOutputStream(Files.newOutputStream(ctx.sandboxDir.resolve(output))).use {
        it.write(rootBuilder.build().toByteArray())
      }

      if (reportUnusedDeps != "off") {
        val kindMap = mutableMapOf<String, Deps.Dependency.Kind>()

        // A target might produce multiple jars (Android produces _resources.jar)
        // so we need to make sure wedon't mart the dependency as unused
        // unless all of the jars are unused.
        dependencyMap.values.forEach {
          var label = readJarOwnerFromManifest(ctx.sandboxDir.resolve(it.path)).label
          if (label != null) {
            if (label.startsWith("@@") || label.startsWith("@/")) {
              label = label.substring(1)
            }
            if (kindMap.getOrDefault(label, Deps.Dependency.Kind.UNUSED) >= it.kind) {
              kindMap.put(label, it.kind)
            }
          }
        }

        val unusedLabels =
          kindMap.entries
            .filter { it.value == Deps.Dependency.Kind.UNUSED }
            .map { it.key }
            .filter { it != label }

        if (unusedLabels.isNotEmpty()) {
          ctx.info {
            val open = "\u001b[35m\u001b[1m"
            val close = "\u001b[0m"
            return@info """
            |$open ** Please remove the following dependencies:$close ${unusedLabels.joinToString(
              " ",
            )} from $label 
            |$open ** You can use the following buildozer command:$close buildozer 'remove deps ${
              unusedLabels.joinToString(" ")
            }' $label
            """.trimMargin()
          }
          return if (reportUnusedDeps == "error") 1 else 0
        }
      }
      return 0
    }
  }

  private fun getArgs(
    ctx: WorkerContext.TaskContext,
    args: List<String>,
  ): ArgMap {
    check(args.isNotEmpty()) { "expected at least a single arg got: ${args.joinToString(" ")}" }
    val lines =
      FLAGFILE_RE.matchEntire(args[0])?.groups?.get(1)?.let {
        Files.readAllLines(ctx.sandboxDir.resolve(it.value), StandardCharsets.UTF_8)
      } ?: args

    return ArgMaps.from(lines)
  }

  fun execute(
    ctx: WorkerContext.TaskContext,
    args: List<String>,
  ): Int {
    val argMap = getArgs(ctx, args)
    val inputs = argMap.mandatory(JdepsMergerFlags.INPUTS)
    val output = argMap.mandatorySingle(JdepsMergerFlags.OUTPUT)
    val label = argMap.mandatorySingle(JdepsMergerFlags.TARGET_LABEL)
    val reportUnusedDeps = argMap.mandatorySingle(JdepsMergerFlags.REPORT_UNUSED_DEPS)

    val ignoreJars = argMap.optional(JdepsMergerFlags.IGNORE_JARS).orEmpty().toSet()

    return merge(ctx, label, inputs, output, reportUnusedDeps, ignoreJars)
  }
}
