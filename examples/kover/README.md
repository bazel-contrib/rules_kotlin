# Kover Code Coverage Example

This example demonstrates how to use [Kover](https://kotlin.github.io/kotlinx-kover/) as an
alternative to JaCoCo for Kotlin code coverage in rules_kotlin.

Unlike JaCoCo, Kover uses a JVM agent for runtime instrumentation, so application code does not
need to be recompiled with coverage flags.

## Setup

Enable Kover in your toolchain definition:

```starlark
load("@rules_kotlin//kotlin:core.bzl", "define_kt_toolchain")

define_kt_toolchain(
    name = "kotlin_toolchain",
    experimental_kover_enabled = True,
    experimental_kover_agent = "@maven//:org_jetbrains_kotlinx_kover_jvm_agent",
    experimental_kover_cli = "@maven//:org_jetbrains_kotlinx_kover_cli",
)
```

Use the same version of the agent and CLI in your toolchain:

```starlark
maven.install(
    artifacts = [
        "org.jetbrains.kotlinx:kover-jvm-agent:0.8.3",
        "org.jetbrains.kotlinx:kover-cli:0.8.3",
        ...
    ],
)
```

Register the toolchain in `MODULE.bazel`:

```starlark
register_toolchains("//:kotlin_toolchain")
```

## Running coverage

From `examples/kover` on Linux or macOS, the example's `.bazelrc` selects the Kover-aware
merger for coverage. To use this setup in another workspace, add
`coverage --coverage_output_generator=@rules_kotlin//src/main/kotlin:kover_lcov_merger`
to its `.bazelrc`.

```sh
bazel coverage --instrument_test_targets --combined_report=lcov //app:all
cat bazel-testlogs/app/greeter_test/coverage.dat
diff expected_coverage.dat bazel-out/_coverage/_coverage_report.dat
```

The two tests exercise different returns in `Greeter.greet`. Each per-test report
records an executable line as covered (1) or missed (0). Bazel sums those counts
in the combined report. `--instrument_test_targets` adds the test sources. The
integration suite checks the combined report against `expected_coverage.dat`.

The Unix JVM test launcher points the Kover agent at `$COVERAGE_DIR`. Bazel's
LCOV merger step for `kt_jvm_test` runs the matching Kover CLI in-process,
converts its report to `kover.dat`, then merges as usual, so Kover adds no JVM
launches per test. The test target only depends on its application code and
test libraries.

This prototype reports line coverage. Android local tests and the Windows JVM
launcher do not implement this conversion. Omitting `experimental_kover_cli`
retains the existing agent-only behavior.

Report generation and validation live in `//src/test/kover:report_test`. From the
rules_kotlin repository root, run:

```sh
bazel test //src/test/kover:report_test
```

This test invokes the Kover CLI with Bazel-generated metadata and checks covered,
missed, and excluded code. It saves `report.xml` and `exercise_test-kover_report.ic`
under `bazel-testlogs/src/test/kover/report_test/test.outputs/`.

Reports include Kotlin target JARs selected by `--instrumentation_filter`. The default
filter for this example covers `//app`; widen it to report on other packages.
Standalone `java_library` dependencies do not contribute report JARs. Java sources
compiled as part of a Kotlin target are included with that target.
