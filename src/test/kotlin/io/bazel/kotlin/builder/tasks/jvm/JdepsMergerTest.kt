package io.bazel.kotlin.builder.tasks.jvm

import com.google.common.truth.Truth.assertThat
import com.google.devtools.build.lib.view.proto.Deps
import com.google.devtools.build.lib.view.proto.Deps.Dependency
import io.bazel.kotlin.builder.tasks.MergeJdeps
import io.bazel.kotlin.builder.tasks.jvm.JdepsMerger.Companion.JdepsMergerFlags
import io.bazel.kotlin.builder.utils.Flag
import io.bazel.kotlin.builder.utils.jars.JarCreator
import io.bazel.worker.Status
import io.bazel.worker.Status.SUCCESS
import io.bazel.worker.WorkerContext
import org.junit.Test
import org.junit.runner.RunWith
import org.junit.runners.JUnit4
import java.io.*
import java.nio.file.Files
import java.nio.file.Path

@RunWith(JUnit4::class)
class JdepsMergerTest {

  private val wrkDir = Files.createTempDirectory("JdepsMergerEnvironmentTest")
  private val merger = JdepsMerger()

  private fun jdeps(
    path: String,
    buildDeps: (Deps.Dependencies.Builder.() -> Deps.Dependencies.Builder),
  ): Path {
    val jdepsPath = Files.createDirectories(wrkDir.resolve("jdeps")).resolve(path)

    BufferedOutputStream(Files.newOutputStream(jdepsPath)).use {
      Deps.Dependencies.newBuilder().buildDeps().build().writeTo(it)
    }

    return jdepsPath
  }

  private fun out(name: String): Path {
    return Files.createDirectories(wrkDir.resolve("out")).resolve(name)
  }

  fun ktJvmLibrary(label: String, suffix: String = ""): String {
    val path = Files.createDirectories(wrkDir.resolve("out")).resolve("lib${label}$suffix.jar")
    JarCreator(
      path = path,
      normalize = true,
      verbose = false,
    ).also {
      it.setJarOwner(label, "kt_jvm_library")
      it.execute()
    }
    return path.toString()
  }

  @Test
  fun `large unicode dependency output preserves ordering and strongest kinds`() {
    val dependencies = (0 until 5000).map { index ->
      Dependency.newBuilder()
        .setPath("/classpath/κotlin/模块/dependency-$index.jar")
        .setKind(Dependency.Kind.UNUSED)
        .build()
    }
    val explicit = dependencies.filterIndexed { index, _ -> index % 3 == 0 }
      .map { it.toBuilder().setKind(Dependency.Kind.EXPLICIT).build() }
    val first = jdeps("large-first.jdeps") { addAllDependency(dependencies) }
    val second = jdeps("large-second.jdeps") { addAllDependency(explicit) }
    val output = out("large-merged.jdeps")
    val result = WorkerContext.run {
      doTask("large merge") { taskCtx ->
        MergeJdeps(merger).invoke(
          taskCtx,
          args {
            flag(JdepsMergerFlags.TARGET_LABEL, "//large:unicode")
            input(first)
            input(second)
            flag(JdepsMergerFlags.OUTPUT, output)
            flag(JdepsMergerFlags.REPORT_UNUSED_DEPS, "off")
          },
        )
      }
    }
    val expected = Deps.Dependencies.newBuilder()
      .setRuleLabel("//large:unicode")
      .setSuccess(true)
      .addAllDependency(
        dependencies.mapIndexed { index, dependency ->
          if (index % 3 == 0) dependency.toBuilder().setKind(Dependency.Kind.EXPLICIT).build()
          else dependency
        }.sortedBy { it.path },
      )
      .build()
      .toByteArray()
    assertThat(result.status).isEqualTo(SUCCESS)
    assertThat(expected.size).isGreaterThan(8192)
    assertThat(Files.readAllBytes(output)).isEqualTo(expected)
  }

  @Test
  fun `merge all deps`() {

    val kotlinJdeps = jdeps("kt.jdeps") {
      addDependency(
        with(Dependency.newBuilder()) {
          kind = Dependency.Kind.EXPLICIT
          path = "/path/to/kt_dep.jar"
          build()
        },
      )
    }

    val javaJdeps = jdeps("java.jdeps") {
      addDependency(
        with(Dependency.newBuilder()) {
          kind = Dependency.Kind.EXPLICIT
          path = "/path/to/java_dep.jar"
          build()
        },
      )
    }

    val mergedJdeps = out("merged.jdeps")

    val result = WorkerContext.run {
      doTask("jdepsmerge") { taskCtx ->
        MergeJdeps(merger = merger).invoke(
          taskCtx,
          args {
            flag(JdepsMergerFlags.TARGET_LABEL, "//foo/bar:baz")
            input(kotlinJdeps)
            input(javaJdeps)
            flag(JdepsMergerFlags.OUTPUT, mergedJdeps)
            flag(JdepsMergerFlags.REPORT_UNUSED_DEPS, "off")
          },
        )
      }
    }

    assertThat(result.status).isEqualTo(SUCCESS)

    val depsProto = depsProto(mergedJdeps)
    assertThat(depsProto.ruleLabel).isEqualTo("//foo/bar:baz")
    assertThat(depsProto.dependencyList.map { it.path }).containsExactly(
      "/path/to/kt_dep.jar",
      "/path/to/java_dep.jar",
    )
  }

  @Test
  fun `merge conflicting deps`() {

    val kotlinJdeps = jdeps("kt.jdeps") {
      addDependency(
        with(Dependency.newBuilder()) {
          kind = Dependency.Kind.UNUSED
          path = "/path/to/shared_dep.jar"
          build()
        },
      )
    }

    val javaJdeps = jdeps("java.jdeps") {
      addDependency(
        with(Dependency.newBuilder()) {
          kind = Dependency.Kind.EXPLICIT
          path = "/path/to/shared_dep.jar"
          build()
        },
      )
    }

    val mergedJdeps = out("merged.jdeps")

    val result = WorkerContext.run {
      doTask("jdepsmerge") { taskCtx ->
        MergeJdeps(merger = merger).invoke(
          taskCtx,
          args {
            flag(JdepsMergerFlags.TARGET_LABEL, "//foo/bar:baz")
            input(kotlinJdeps)
            input(javaJdeps)
            flag(JdepsMergerFlags.OUTPUT, mergedJdeps)
            flag(JdepsMergerFlags.REPORT_UNUSED_DEPS, "off")
          },
        )
      }
    }

    assertThat(result.status).isEqualTo(SUCCESS)

    val depsProto = depsProto(mergedJdeps)
    assertThat(depsProto.dependencyList.map { it.path }).containsExactly("/path/to/shared_dep.jar")
    assertThat(depsProto.dependencyList.map { it.kind }).containsExactly(Dependency.Kind.EXPLICIT)
  }

  @Test
  fun `unused deps report warning`() {

    val unusedKotlinDep = ktJvmLibrary("kotlin_dep")
    val kotlinJdeps = jdeps("kt.jdeps") {
      addDependency(
        with(Dependency.newBuilder()) {
          kind = Dependency.Kind.UNUSED
          path = unusedKotlinDep
          build()
        },
      )
    }

    val javaJdeps = jdeps("java.jdeps") {
      addDependency(
        with(Dependency.newBuilder()) {
          kind = Dependency.Kind.EXPLICIT
          path = ktJvmLibrary("java_dep")
          build()
        },
      )
    }

    val mergedJdeps = out("merged.jdeps")

    val result = WorkerContext.run {
      doTask("jdepsmerge") { taskCtx ->
        MergeJdeps(merger = merger).invoke(
          taskCtx,
          args {
            input(kotlinJdeps)
            input(javaJdeps)
            flag(JdepsMergerFlags.TARGET_LABEL, "//foo/bar:baz")
            flag(JdepsMergerFlags.OUTPUT, mergedJdeps)
            flag(JdepsMergerFlags.REPORT_UNUSED_DEPS, "warn")
          },
        )
      }
    }
    assertThat(result.status).isEqualTo(SUCCESS)
    assertThat(result.log.out.toString()).contains("'remove deps kotlin_dep' //foo/bar:baz")

    val depsProto = depsProto(mergedJdeps)
    assertThat(
      depsProto.dependencyList
        .filter { it.kind == Dependency.Kind.UNUSED }
        .map { it.path },
    ).containsExactly(unusedKotlinDep)
  }

  @Test
  fun `ignored jars are dropped before reading jar owners`() {
    // The Java half's jdeps names the target's own -kt.jar. It is not a dependency and is not an
    // input of the action, so the merger must not open it.
    val ownKotlinJar = "/not/an/input/libfoo-kt.jar"
    val javaDep = ktJvmLibrary("java_dep")
    val javaJdeps = jdeps("java.jdeps") {
      addDependency(
        with(Dependency.newBuilder()) {
          kind = Dependency.Kind.EXPLICIT
          path = ownKotlinJar
          build()
        },
      )
      addDependency(
        with(Dependency.newBuilder()) {
          kind = Dependency.Kind.EXPLICIT
          path = javaDep
          build()
        },
      )
    }

    val mergedJdeps = out("merged.jdeps")

    val result = WorkerContext.run {
      doTask("jdepsmerge") { taskCtx ->
        MergeJdeps(merger = merger).invoke(
          taskCtx,
          args {
            input(javaJdeps)
            flag(JdepsMergerFlags.IGNORE_JARS, ownKotlinJar)
            flag(JdepsMergerFlags.TARGET_LABEL, "//foo/bar:baz")
            flag(JdepsMergerFlags.OUTPUT, mergedJdeps)
            flag(JdepsMergerFlags.REPORT_UNUSED_DEPS, "error")
          },
        )
      }
    }
    assertThat(result.status).isEqualTo(SUCCESS)
    assertThat(depsProto(mergedJdeps).dependencyList.map { it.path }).containsExactly(javaDep)
  }

  private fun explicitDependency(depPath: String) =
    with(Dependency.newBuilder()) {
      kind = Dependency.Kind.EXPLICIT
      path = depPath
      build()
    }

  private fun mergeIgnoring(
    inputs: List<Path>,
    ignoreJars: List<String>,
  ): Pair<Status, List<String>> {
    val mergedJdeps = out("merged.jdeps")
    val result = WorkerContext.run {
      doTask("jdepsmerge") { taskCtx ->
        MergeJdeps(merger = merger).invoke(
          taskCtx,
          args {
            inputs.forEach { input(it) }
            ignoreJars.forEach { flag(JdepsMergerFlags.IGNORE_JARS, it) }
            flag(JdepsMergerFlags.TARGET_LABEL, "//foo/bar:baz")
            flag(JdepsMergerFlags.OUTPUT, mergedJdeps)
            flag(JdepsMergerFlags.REPORT_UNUSED_DEPS, "error")
          },
        )
      }
    }
    return result.status to depsProto(mergedJdeps).dependencyList.map { it.path }
  }

  @Test
  fun `without ignore_jars every dependency is kept`() {
    val kotlinDep = ktJvmLibrary("kotlin_dep")
    val javaDep = ktJvmLibrary("java_dep")
    val javaJdeps = jdeps("java.jdeps") {
      addDependency(explicitDependency(kotlinDep))
      addDependency(explicitDependency(javaDep))
    }

    val (status, paths) = mergeIgnoring(listOf(javaJdeps), ignoreJars = emptyList())

    assertThat(status).isEqualTo(SUCCESS)
    assertThat(paths).containsExactly(kotlinDep, javaDep)
  }

  @Test
  fun `ignored jars are dropped from every input however often they are named`() {
    val ownKotlinJar = "/not/an/input/libfoo-kt.jar"
    val javaDep = ktJvmLibrary("java_dep")
    val kotlinJdeps = jdeps("kt.jdeps") {
      addDependency(explicitDependency(ownKotlinJar))
    }
    val javaJdeps = jdeps("java.jdeps") {
      addDependency(explicitDependency(ownKotlinJar))
      addDependency(explicitDependency(javaDep))
      addDependency(explicitDependency(ownKotlinJar))
    }

    val (status, paths) = mergeIgnoring(
      listOf(kotlinJdeps, javaJdeps),
      ignoreJars = listOf(ownKotlinJar, ownKotlinJar),
    )

    assertThat(status).isEqualTo(SUCCESS)
    assertThat(paths).containsExactly(javaDep)
  }

  @Test
  fun `ignored jars match however the path is spelled`() {
    // The jdeps names the jar relative to the working directory, the argument names it through a
    // redundant segment. Both resolve to the same file.
    val ownKotlinJar = "not/an/input/libfoo-kt.jar"
    val javaDep = ktJvmLibrary("java_dep")
    val javaJdeps = jdeps("java.jdeps") {
      addDependency(explicitDependency(ownKotlinJar))
      addDependency(explicitDependency(javaDep))
    }

    val (status, paths) = mergeIgnoring(
      listOf(javaJdeps),
      ignoreJars = listOf("./not/an/other/../input/libfoo-kt.jar"),
    )

    assertThat(status).isEqualTo(SUCCESS)
    assertThat(paths).containsExactly(javaDep)
  }

  @Test
  fun `the own jars of mixed and kapt targets are dropped as bazel spells them`() {
    // Bazel passes the Java half's classpath, and so the paths in its jdeps, and the --ignore_jars
    // values as the same execroot-relative output paths. The merger runs in a sandbox that holds
    // only its inputs, so none of these jars exists for it and reading one fails the action.
    val javaDep = ktJvmLibrary("java_dep")
    val javaJdeps = jdeps("java.jdeps") {
      addDependency(explicitDependency("bazel-out/k8-fastbuild/bin/examples/mixed-kt.jar"))
      addDependency(
        explicitDependency("bazel-out/k8-fastbuild/bin/examples/kapt-kapt-generated-stub.jar"),
      )
      addDependency(explicitDependency(javaDep))
    }

    val (status, paths) = mergeIgnoring(
      listOf(javaJdeps),
      ignoreJars = listOf(
        "bazel-out/k8-fastbuild/bin/examples/mixed-kt.jar",
        "bazel-out/k8-fastbuild/bin/examples/kapt-kapt-generated-stub.jar",
      ),
    )

    assertThat(status).isEqualTo(SUCCESS)
    assertThat(paths).containsExactly(javaDep)
  }

  @Test
  fun `ignored output jars match across execroots and path mapping`() {
    val javaDep = ktJvmLibrary("java_dep")
    // Same file name in another package: a real dependency, kept and read.
    val otherJar = Files.createDirectories(wrkDir.resolve("execroot/bazel-out/cfg/bin/other"))
      .resolve("libfoo-kt.jar")
    JarCreator(path = otherJar, normalize = true, verbose = false).also {
      it.setJarOwner("//other:foo", "kt_jvm_library")
      it.execute()
    }
    // The Java half saw its classpath path mapped and relative to its execroot; the merger gets
    // the unmapped paths, absolute under its sandbox.
    val javaJdeps = jdeps("java.jdeps") {
      addDependency(explicitDependency("bazel-out/cfg/bin/foo/libfoo-kt.jar"))
      addDependency(explicitDependency("bazel-out/repo/cfg/bin/foo/libfoo-kt.jar"))
      addDependency(explicitDependency(javaDep))
      addDependency(explicitDependency(otherJar.toString()))
    }

    val (status, paths) = mergeIgnoring(
      listOf(javaJdeps),
      ignoreJars = listOf(
        "/sandbox/1/execroot/_main/bazel-out/k8-fastbuild/bin/foo/libfoo-kt.jar",
        "/sandbox/1/execroot/_main/bazel-out/repo/k8-fastbuild/bin/foo/libfoo-kt.jar",
      ),
    )

    assertThat(status).isEqualTo(SUCCESS)
    assertThat(paths).containsExactly(javaDep, otherJar.toString())
  }

  @Test
  fun `unused deps report error`() {

    val unusedKotlinDep = ktJvmLibrary("kotlin_dep")
    val kotlinJdeps = jdeps("kt.jdeps") {
      addDependency(
        with(Dependency.newBuilder()) {
          kind = Dependency.Kind.UNUSED
          path = unusedKotlinDep
          build()
        },
      )
    }

    val javaJdeps = jdeps("java.jdeps") {
      addDependency(
        with(Dependency.newBuilder()) {
          kind = Dependency.Kind.EXPLICIT
          path = ktJvmLibrary("java_dep")
          build()
        },
      )
    }

    val mergedJdeps = out("merged.jdeps")

    val worker = MergeJdeps(merger)
    val result = WorkerContext.run {
      doTask("jdepsmerge") { taskCtx ->
        worker.invoke(
          taskCtx,
          args {
            input(kotlinJdeps)
            input(javaJdeps)
            flag(JdepsMergerFlags.TARGET_LABEL, "//foo/bar:baz")
            flag(JdepsMergerFlags.OUTPUT, mergedJdeps)
            flag(JdepsMergerFlags.REPORT_UNUSED_DEPS, "error")
          },
        )
      }
    }
    assertThat(result.status).isEqualTo(Status.ERROR)
    assertThat(result.log.out.toString()).contains("'remove deps kotlin_dep' //foo/bar:baz")

    val depsProto = depsProto(mergedJdeps)
    assertThat(
      depsProto.dependencyList
        .filter { it.kind == Dependency.Kind.UNUSED }
        .map { it.path },
    ).containsExactly(unusedKotlinDep)
  }

  @Test
  fun `unused deps multiple jars for label`() {

    val unusedKotlinDepA = ktJvmLibrary("kotlin_dep", "_a")
    val unusedKotlinDepB = ktJvmLibrary("kotlin_dep", "_b")
    val kotlinJdeps = jdeps("kt.jdeps") {
      addDependency(
        with(Dependency.newBuilder()) {
          kind = Dependency.Kind.UNUSED
          path = unusedKotlinDepA
          build()
        },
      )
      addDependency(
        with(Dependency.newBuilder()) {
          kind = Dependency.Kind.UNUSED
          path = unusedKotlinDepB
          build()
        },
      )
    }

    val mergedJdeps = out("merged.jdeps")

    val result = WorkerContext.run {
      doTask("jdepsmerge") { taskCtx ->
        MergeJdeps(merger = merger).invoke(
          taskCtx,
          args {
            input(kotlinJdeps)
            flag(JdepsMergerFlags.TARGET_LABEL, "//foo/bar:baz")
            flag(JdepsMergerFlags.OUTPUT, mergedJdeps)
            flag(JdepsMergerFlags.REPORT_UNUSED_DEPS, "warn")
          },
        )
      }
    }
    assertThat(result.status).isEqualTo(SUCCESS)
    assertThat(result.log.out.toString()).contains("'remove deps kotlin_dep' //foo/bar:baz")
  }

  @Test
  fun `used deps multiple jars for label`() {

    val unusedKotlinDep = ktJvmLibrary("kotlin_dep", "_a")
    val usedKotlinDep = ktJvmLibrary("kotlin_dep", "_b")
    val kotlinJdeps = jdeps("kt.jdeps") {
      addDependency(
        with(Dependency.newBuilder()) {
          kind = Dependency.Kind.UNUSED
          path = unusedKotlinDep
          build()
        },
      )
      addDependency(
        with(Dependency.newBuilder()) {
          kind = Dependency.Kind.EXPLICIT
          path = usedKotlinDep
          build()
        },
      )
    }

    val mergedJdeps = out("merged.jdeps")

    val result = WorkerContext.run {
      doTask("jdepsmerge") { taskCtx ->
        MergeJdeps(merger = merger).invoke(
          taskCtx,
          args {
            input(kotlinJdeps)
            flag(JdepsMergerFlags.TARGET_LABEL, "//foo/bar:baz")
            flag(JdepsMergerFlags.OUTPUT, mergedJdeps)
            flag(JdepsMergerFlags.REPORT_UNUSED_DEPS, "warn")
          },
        )
      }
    }
    assertThat(result.status).isEqualTo(SUCCESS)

    val depsProto = depsProto(mergedJdeps)
    assertThat(
      depsProto.dependencyList
        .filter { it.kind == Dependency.Kind.EXPLICIT }
        .map { it.path },
    ).containsExactly(usedKotlinDep)
  }

  @Test
  fun `merge in a sandbox`() {
    // Under multiplex sandboxing, Bazel names the files relative to the execution root and stages
    // them in the request's sandbox.
    val sandbox = Files.createTempDirectory(wrkDir, "sandbox")
    val unusedDep = "bazel-out/bin/libkotlin_dep.jar"
    Files.createDirectories(sandbox.resolve(unusedDep).parent)
    JarCreator(path = sandbox.resolve(unusedDep), normalize = true, verbose = false).also {
      it.setJarOwner("//foo:kotlin_dep", "kt_jvm_library")
      it.execute()
    }
    val kotlinJdeps = "bazel-out/bin/kt.jdeps"
    BufferedOutputStream(Files.newOutputStream(sandbox.resolve(kotlinJdeps))).use {
      Deps.Dependencies.newBuilder()
        .addDependency(Dependency.newBuilder().setKind(Dependency.Kind.UNUSED).setPath(unusedDep))
        .build()
        .writeTo(it)
    }
    val mergedJdeps = "bazel-out/bin/merged.jdeps"

    val result = WorkerContext.run {
      doTask("jdepsmerge", sandboxDir = sandbox) { taskCtx ->
        MergeJdeps(merger = merger).invoke(
          taskCtx,
          listOf(
            JdepsMergerFlags.INPUTS.flag, kotlinJdeps,
            JdepsMergerFlags.TARGET_LABEL.flag, "//foo/bar:baz",
            JdepsMergerFlags.OUTPUT.flag, mergedJdeps,
            JdepsMergerFlags.REPORT_UNUSED_DEPS.flag, "warn",
          ),
        )
      }
    }

    assertThat(result.status).isEqualTo(SUCCESS)
    assertThat(result.log.out.toString()).contains("'remove deps //foo:kotlin_dep' //foo/bar:baz")
    assertThat(depsProto(sandbox.resolve(mergedJdeps)).dependencyList.map { it.path })
      .containsExactly(unusedDep)
  }

  private fun depsProto(mergedJdeps: Path) =
    Deps.Dependencies.parseFrom(BufferedInputStream(Files.newInputStream(mergedJdeps)))

  private fun args(init: ArgsBuilder.() -> Unit) = with(ArgsBuilder()) {
    init()
    list()
  }

  class ArgsBuilder(val args: MutableMap<Flag, MutableList<String>> = mutableMapOf()) {
    fun flag(flag: Flag, value: String) {
      args[flag] = (args[flag] ?: mutableListOf()).also {
        it.add(value)
      }
    }

    fun flag(flag: Flag, p: Path) {
      flag(flag, p.toString())
    }

    fun input(src: Path) {
      flag(JdepsMergerFlags.INPUTS, src.toString())
    }

    fun list(): List<String> {
      return args.flatMap { entry ->
        entry.value.flatMap { value ->
          listOf(entry.key.flag, value)
        }
      }
    }
  }
}
