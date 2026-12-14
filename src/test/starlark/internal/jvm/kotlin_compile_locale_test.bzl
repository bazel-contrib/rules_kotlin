"""Tests the locale of Kotlin compile actions."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//kotlin:jvm.bzl", "kt_jvm_library")

def _kotlin_compile_locale_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = [
        action
        for action in analysistest.target_actions(env)
        if action.mnemonic == "KotlinCompile"
    ]
    asserts.equals(env, expected = 1, actual = len(actions))
    asserts.equals(env, expected = "C.UTF-8", actual = actions[0].env.get("LC_CTYPE"))
    return analysistest.end(env)

_kotlin_compile_locale_test = analysistest.make(_kotlin_compile_locale_test_impl)

def kotlin_compile_locale_test_suite(name):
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

    _kotlin_compile_locale_test(
        name = "kotlin_compile_locale_test",
        target_under_test = ":utf8_locale_library",
    )

    native.test_suite(
        name = name,
        tests = [":kotlin_compile_locale_test"],
    )
