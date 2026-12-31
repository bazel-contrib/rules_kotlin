"""Tests that ktlint_test and ktlint_fix ship the sh toolchain's shell file on Windows."""

load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//kotlin:lint.bzl", "ktlint_fix", "ktlint_test")

_WINDOWS = Label("//src/test/starlark/internal/jvm:windows_x86_64")
_WINDOWS_TEST = Label("//src/test/starlark/internal/jvm:windows_test_toolchain")
_STUB_WINDOWS_CC = Label("//src/test/starlark/internal/jvm:stub_windows_cc_toolchain")
_STUB_WINDOWS_JAVA_RUNTIME = Label("//src/test/starlark/internal/lint:stub_windows_java_runtime_toolchain")
_SHELL_FILE = Label("//src/test/starlark/internal/lint:shell_file_toolchain")
_FAKE_BASH = "src/test/starlark/internal/lint/fake_bash.exe"

def _shell_file_toolchain_impl(ctx):
    return [platform_common.ToolchainInfo(
        path = ctx.file.shell.path,
        launcher = ctx.executable.launcher,
        launcher_maker = ctx.executable.launcher_maker,
        shell = ctx.file.shell,
        shell_runfiles = ctx.runfiles(ctx.files.shell),
    )]

# Mirrors an sh_toolchain that names its shell as a file target instead of an absolute path,
# see bazel-contrib/rules_shell#83. It also carries what rules_shell's Windows sh_binary needs
# (a path and both launchers): on a Windows host, it builds
# @bazel_tools//tools/test:collect_coverage, an implicit dependency of ktlint_test, with this
# toolchain.
shell_file_toolchain = rule(
    implementation = _shell_file_toolchain_impl,
    attrs = {
        "launcher": attr.label(
            default = "@bazel_tools//tools/launcher",
            cfg = "target",
            allow_single_file = True,
            executable = True,
        ),
        "launcher_maker": attr.label(
            default = "@bazel_tools//tools/launcher:launcher_maker",
            cfg = "exec",
            allow_single_file = True,
            executable = True,
        ),
        "shell": attr.label(allow_single_file = True, mandatory = True),
    },
)

def _shell_runfiles_impl(env, target):
    env.expect.that_str(target[DefaultInfo].files_to_run.executable.extension).equals("bat")
    env.expect.that_collection([
        f.short_path
        for f in target[DefaultInfo].default_runfiles.files.to_list()
    ]).contains(_FAKE_BASH)

def _shell_runfiles_test(name, target):
    analysis_test(
        name = name,
        impl = _shell_runfiles_impl,
        target = target,
        config_settings = {
            "//command_line_option:extra_toolchains": [
                str(_SHELL_FILE),
                str(_STUB_WINDOWS_CC),
                str(_STUB_WINDOWS_JAVA_RUNTIME),
                str(_WINDOWS_TEST),
            ],
            "//command_line_option:platforms": [str(_WINDOWS)],
        },
    )

def _ktlint_test_shell_runfiles_test(name):
    write_file(
        name = name + "_src",
        out = name + "_Subject.kt",
        content = ["class Subject"],
        tags = ["manual"],
    )
    ktlint_test(
        name = name + "_subject",
        srcs = [name + "_src"],
        tags = ["manual"],
    )
    _shell_runfiles_test(name, name + "_subject")

def _ktlint_fix_shell_runfiles_test(name):
    write_file(
        name = name + "_src",
        out = name + "_Subject.kt",
        content = ["class Subject"],
        tags = ["manual"],
    )
    ktlint_fix(
        name = name + "_subject",
        srcs = [name + "_src"],
        tags = ["manual"],
    )
    _shell_runfiles_test(name, name + "_subject")

def ktlint_windows_shell_test_suite(name):
    test_suite(
        name = name,
        tests = [
            _ktlint_fix_shell_runfiles_test,
            _ktlint_test_shell_runfiles_test,
        ],
    )
