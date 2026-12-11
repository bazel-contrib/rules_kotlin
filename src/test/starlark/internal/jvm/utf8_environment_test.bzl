"""Tests the locale of Kotlin compile actions."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//kotlin:jvm.bzl", "kt_jvm_library")
load("//kotlin/internal/jvm:utf8_environment.bzl", "Utf8EnvironmentInfo")

_MACOS = Label("//src/test/starlark/internal/jvm:macos_arm64")
_LINUX = Label("//src/test/starlark/internal/jvm:linux_x86_64")

def _utf8_environment_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(
        env,
        expected = ctx.attr.expected_locale,
        actual = target[Utf8EnvironmentInfo].environment["LC_CTYPE"],
    )
    return analysistest.end(env)

_macos_locale_test = analysistest.make(
    _utf8_environment_test_impl,
    attrs = {"expected_locale": attr.string()},
    config_settings = {"//command_line_option:platforms": [str(_MACOS)]},
)

_linux_locale_test = analysistest.make(
    _utf8_environment_test_impl,
    attrs = {"expected_locale": attr.string()},
    config_settings = {"//command_line_option:platforms": [str(_LINUX)]},
)

def _kotlin_compile_locale_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = [
        action
        for action in analysistest.target_actions(env)
        if action.mnemonic == "KotlinCompile"
    ]
    asserts.equals(env, expected = 1, actual = len(actions))
    expected = "en_US.UTF-8" if ctx.target_platform_has_constraint(ctx.attr._macos[platform_common.ConstraintValueInfo]) else "C.UTF-8"
    asserts.equals(env, expected = expected, actual = actions[0].env.get("LC_CTYPE"))
    return analysistest.end(env)

_kotlin_compile_locale_test = analysistest.make(
    _kotlin_compile_locale_test_impl,
    attrs = {"_macos": attr.label(default = "@platforms//os:macos")},
)

def utf8_environment_test_suite(name):
    write_file(
        name = "utf8_locale_source",
        out = "Utf8LocaleSource.kt",
        content = ["class Utf8LocaleSource"],
        tags = ["manual"],
    )

    kt_jvm_library(
        name = "utf8_locale_library",
        srcs = [":utf8_locale_source"],
        tags = ["manual"],
    )

    _macos_locale_test(
        name = "macos_utf8_environment_test",
        target_under_test = "//kotlin/internal/jvm:utf8_environment",
        expected_locale = "en_US.UTF-8",
    )

    _linux_locale_test(
        name = "linux_utf8_environment_test",
        target_under_test = "//kotlin/internal/jvm:utf8_environment",
        expected_locale = "C.UTF-8",
    )

    _kotlin_compile_locale_test(
        name = "kotlin_compile_locale_test",
        target_under_test = ":utf8_locale_library",
    )

    native.test_suite(
        name = name,
        tests = [
            ":kotlin_compile_locale_test",
            ":linux_utf8_environment_test",
            ":macos_utf8_environment_test",
        ],
    )
