"""Tests for kt_jvm_binary and kt_jvm_test with and without coverage."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("@rules_testing//lib:util.bzl", "TestingAspectInfo", "util")
load("//kotlin:jvm.bzl", "kt_jvm_binary", "kt_jvm_test")

_WINDOWS = Label("//src/test/starlark/internal/jvm:windows_x86_64")
_STUB_WINDOWS_CC = Label("//src/test/starlark/internal/jvm:stub_windows_cc_toolchain")
_WINDOWS_TEST = Label("//src/test/starlark/internal/jvm:windows_test_toolchain")

def _kt_jvm_coverage_runfiles_test_impl(env, targets):
    runner = targets.kt_toolchain[platform_common.ToolchainInfo].jacocorunner
    for launcher in targets.launchers:
        env.expect.that_target(launcher).runfiles().contains_at_least(runner[DefaultInfo].default_runfiles)

def _kt_jvm_coverage_runfiles_test(name):
    kt_jvm_binary(
        name = name + "_binary",
        srcs = [util.empty_file(name + "_Main.kt")],
        main_class = "test.Main",
        tags = ["manual"],
    )
    kt_jvm_test(
        name = name + "_test",
        srcs = [util.empty_file(name + "_Test.kt")],
        test_class = "test.SubjectTest",
        tags = ["manual"],
    )

    analysis_test(
        name = name,
        impl = _kt_jvm_coverage_runfiles_test_impl,
        targets = {
            "kt_toolchain": "//kotlin/internal:current_toolchain",
            "launchers": [name + "_binary", name + "_test"],
        },
        config_settings = {"//command_line_option:collect_code_coverage": True},
    )

def _windows_coverage_test_suite_flag_impl(env, target):
    action = env.expect.that_target(target).action_named("JavaLauncherMaker")
    argv = action.actual.argv
    env.expect.that_collection(argv).contains("jacoco_main_class=com.google.testing.junit.runner.BazelTestRunner")
    jvm_flags = [arg for arg in argv if arg.startswith("jvm_flags=")]
    env.expect.that_collection(jvm_flags).has_size(1)
    flags = jvm_flags[0].removeprefix("jvm_flags=").split("\t")
    env.expect.that_collection(flags).contains("-Dbazel.test_suite=test.SubjectTest")
    env.expect.that_collection(flags).not_contains("-Dbazel.test_suite=com.google.testing.junit.runner.BazelTestRunner")

def _windows_coverage_test_suite_flag_test(name):
    kt_jvm_test(
        name = name + "_subject",
        srcs = [util.empty_file(name + "_Test.kt")],
        test_class = "test.SubjectTest",
        tags = ["manual"],
    )

    analysis_test(
        name = name,
        impl = _windows_coverage_test_suite_flag_impl,
        target = name + "_subject",
        config_settings = {
            "//command_line_option:collect_code_coverage": True,
            "//command_line_option:extra_toolchains": [str(_STUB_WINDOWS_CC), str(_WINDOWS_TEST)],
            "//command_line_option:platforms": [str(_WINDOWS)],
        },
    )

def _no_lcov_merger_without_coverage_impl(env, target):
    env.expect.that_bool(target[TestingAspectInfo].attrs._lcov_merger == None).equals(True)

def _no_lcov_merger_without_coverage_test(name):
    kt_jvm_test(
        name = name + "_subject",
        srcs = [util.empty_file(name + "_Test.kt")],
        test_class = "test.SubjectTest",
        tags = ["manual"],
    )

    analysis_test(
        name = name,
        impl = _no_lcov_merger_without_coverage_impl,
        target = name + "_subject",
        config_settings = {
            "//command_line_option:collect_code_coverage": False,
        },
    )

def kt_jvm_test_coverage_test_suite(name):
    test_suite(
        name = name,
        tests = [
            _kt_jvm_coverage_runfiles_test,
            _no_lcov_merger_without_coverage_test,
            _windows_coverage_test_suite_flag_test,
        ],
    )
