# Copyright 2018 The Bazel Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#    http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# This file contains logic to integrate with Kover for code coverage, using
# Kover JVM agent and disabling JaCoCo instrumentation, which avoid having to
# re-compile application code. It used from both JVM and Android kotlin tests.
#
#
# How to use?
#
# Supply the version of Kover agent via toolchain (typically from jvm_rules_extrenal),
# and enable Kover. The agent writes its report in the test's runfiles workspace.
#
#
# Notes :
#
# 1. With the CLI configured, the test wrapper writes the raw report to $COVERAGE_DIR, and the
#    test's LCOV merger converts it to LCOV in-process. See src/test/kover for agent-only reports.
#
# 2. For mixed sourceset, disabling JaCoCo instrumenation is required. To do this properly,
#    one should add an extra parameter to java_common.compile() API, which require modifying both
#    rules_java and Bazel core. For now, we disabled JaCoCo instrumentation accross the board,
#    you will need to cherry-pick this PR https://github.com/uber-common/bazel/commit/cb9f6f042c64af96bbd77e21fe6fb75936c74f47
#

load(
    "@bazel_skylib//lib:paths.bzl",
    _paths = "paths",
)
load("@bazel_skylib//lib:shell.bzl", "shell")
load(
    "//kotlin/internal:defs.bzl",
    _TOOLCHAIN_TYPE = "TOOLCHAIN_TYPE",
)

def is_kover_enabled(ctx):
    return ctx.toolchains[_TOOLCHAIN_TYPE].experimental_kover_enabled

def get_kover_agent_file(ctx):
    """Get the Kover agent runtime file from the toolchain.

    Args:
        ctx: The rule context.

    Returns:
        The Kover agent runtime file.
    """
    kover_agent = ctx.toolchains[_TOOLCHAIN_TYPE].experimental_kover_agent
    if not kover_agent:
        fail("Kover agent wasn't specified in toolchain.")

    return kover_agent

def get_kover_jvm_flags(kover_agent_file, kover_args_file):
    """Compute the jvm flags used to setup Kover agent.

    Args:
        kover_agent_file: The Kover agent file.
        kover_args_file: The Kover arguments file.

    Returns:
        The flags to be passed separately to the test runner JVM.
    """
    jvm_args = [
        "-Xbootclasspath/a:%s" % (kover_agent_file.short_path),
        "-javaagent:%s=file:%s" % (kover_agent_file.short_path, kover_args_file.short_path),
    ]
    return jvm_args

def _source_dir(src):
    return _paths.dirname(src.short_path) or "."

def _exec_source_dir(src):
    return _paths.dirname(src.path) or "."

def _jar_runfiles_path(file):
    if file.extension == "jar" and not file.is_directory:
        return file.short_path
    return None

def _exec_jar_path(file):
    if file.extension == "jar" and not file.is_directory:
        return file.path
    return None

def create_kover_agent_actions(ctx, name):
    """Generate the actions needed to emit Kover code coverage metadata file.

    Creates the properly populated arguments input file needed by Kover agent.

    Args:
        ctx: The rule context.
        name: The name of the target.

    Returns:
        A tuple of (kover_output_file, kover_args_file).
    """

    # declare code coverage raw data binary output file
    binary_output_name = "%s-kover_report.ic" % name
    kover_output_file = ctx.actions.declare_file(binary_output_name)

    # The agent writes this relative name in the test sandbox during execution.
    ctx.actions.write(kover_output_file, "")

    # declare args file - https://kotlin.github.io/kotlinx-kover/jvm-agent/#kover-jvm-arguments-file
    kover_args_file = ctx.actions.declare_file(
        "%s-kover.args.txt" % name,
    )
    ctx.actions.write(
        kover_args_file,
        "report.file=%s" % kover_output_file.short_path,
    )

    return kover_output_file, kover_args_file

def create_kover_metadata_action(
        ctx,
        name,
        deps,
        kover_output_file):
    """Generate kover metadata file needed for invoking kover CLI to generate report.

    More info at: https://kotlin.github.io/kotlinx-kover/cli/

    Args:
        ctx: The rule context.
        name: The name of the target.
        deps: The dependencies to collect coverage for.
        kover_output_file: The Kover output file.

    Returns:
        A depset containing the CLI argument file, instrumented sources, and coverage metadata for runfiles.
    """
    instrumented_files = depset(transitive = [
        dep[InstrumentedFilesInfo].instrumented_files
        for dep in deps
        if InstrumentedFilesInfo in dep
    ])
    metadata_files = depset(transitive = [
        dep[InstrumentedFilesInfo].metadata_files
        for dep in deps
        if InstrumentedFilesInfo in dep
    ])

    metadata = _write_metadata(ctx, name, instrumented_files, metadata_files, kover_output_file.short_path)
    return depset([metadata], transitive = [instrumented_files, metadata_files])

def _write_metadata(ctx, name, instrumented_files, metadata_files, report_path = None, cli = None):
    # The .kover metadata starts with the CLI JAR's exec path.
    metadata = ctx.actions.declare_file(name + (".kover" if cli else "-kover_metadata.txt"))

    # The CLI reads one literal argument per line.
    args = ctx.actions.args()
    args.set_param_file_format("multiline")
    if cli:
        args.add(cli)
    args.add("report")
    if report_path:
        args.add(report_path)
    args.add("--title")
    args.add("Code-Coverage Analysis: %s" % ctx.label)
    args.add_all(
        instrumented_files,
        before_each = "--src",
        map_each = _exec_source_dir if cli else _source_dir,
        uniquify = True,
    )
    args.add_all(
        metadata_files,
        before_each = "--classfiles",
        map_each = _exec_jar_path if cli else _jar_runfiles_path,
        uniquify = True,
        expand_directories = False,
    )
    args.add_all(
        ctx.toolchains[_TOOLCHAIN_TYPE].experimental_kover_exclude,
        before_each = "--exclude",
    )
    args.add_all(
        ctx.toolchains[_TOOLCHAIN_TYPE].experimental_kover_exclude_annotation,
        before_each = "--excludeAnnotation",
    )
    args.add_all(
        ctx.toolchains[_TOOLCHAIN_TYPE].experimental_kover_exclude_inherited_from,
        before_each = "--excludeInheritedFrom",
    )

    ctx.actions.write(metadata, args)
    return metadata

def create_kover_runtime(ctx):
    """Creates the agent flags and files used by Kotlin test launchers.

    Args:
        ctx: The test rule context.

    Returns:
        The agent jar, JVM flags, and runfiles needed to generate a report.
    """
    agent = get_kover_agent_file(ctx)
    report, args = create_kover_agent_actions(ctx, ctx.label.name)
    report_runfiles = create_kover_metadata_action(ctx, ctx.label.name, ctx.attr.deps + ctx.attr.associates, report)
    return struct(
        agent = agent,
        report_runfiles = depset([args], transitive = [report_runfiles]),
        jvm_flags = get_kover_jvm_flags(agent, args),
    )

def create_kover_lcov_launcher(ctx, providers):
    """Write the Unix test wrapper that runs the test under the Kover agent.

    The agent writes its raw report to $COVERAGE_DIR. The test's LCOV merger converts it, finding
    the `.kover` report arguments (Kover CLI JAR first) through the coverage manifest.

    Args:
        ctx: The test rule context.
        providers: The JVM compilation providers for the test.

    Returns:
        The child JVM launcher file, the runfiles required by the wrapper, and the test's
        InstrumentedFilesInfo.
    """
    agent = get_kover_agent_file(ctx)
    cli = ctx.toolchains[_TOOLCHAIN_TYPE].experimental_kover_cli

    # Libraries publish their class JARs as coverage metadata, so the CLI only reads instrumented code.
    report_args = _write_metadata(
        ctx,
        ctx.label.name,
        providers.instrumented_files.instrumented_files,
        providers.instrumented_files.metadata_files,
        cli = cli,
    )

    child = ctx.actions.declare_file(ctx.label.name + ".kover-jvm")
    ctx.actions.expand_template(
        template = ctx.file._kover_lcov_template,
        output = ctx.outputs.executable,
        substitutions = {
            "%agent%": shell.quote(agent.short_path),
            "%child%": shell.quote(child.basename),
        },
        is_executable = True,
    )

    # This replaces the compile's InstrumentedFilesInfo, so keep the test's own class JAR for the CLI.
    own_jar = [ctx.outputs.jar] if ctx.coverage_instrumented() else []
    instrumented_files = coverage_common.instrumented_files_info(
        ctx,
        source_attributes = ["srcs"],
        dependency_attributes = ["associates", "deps", "exports", "runtime_deps", "data"],
        extensions = ["kt", "java"],
        metadata_files = [cli, report_args] + own_jar,
    )
    return child, depset([child, agent]), instrumented_files
