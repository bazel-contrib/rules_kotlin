"""Tests for path mapping: under strip, a path mapped action writes its --output under bazel-out/cfg/."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//kotlin:jvm.bzl", "kt_jvm_library")

_MAPPED_ROOT = "bazel-out/cfg/"

def _fold_outputs(env):
    outputs = {}
    for action in analysistest.target_actions(env):
        if action.mnemonic.startswith("KotlinFoldJars"):
            outputs[action.mnemonic] = action.argv[action.argv.index("--output") + 1]
    asserts.equals(env, expected = 2, actual = len(outputs), msg = "expected the Abi and Runtime folds")
    return outputs

def _fold_jars_not_path_mapped_by_default_test_impl(ctx):
    env = analysistest.begin(ctx)
    for mnemonic, output in _fold_outputs(env).items():
        asserts.false(env, output.startswith(_MAPPED_ROOT), msg = "%s is path mapped: %s" % (mnemonic, output))
    return analysistest.end(env)

_fold_jars_not_path_mapped_by_default_test = analysistest.make(
    _fold_jars_not_path_mapped_by_default_test_impl,
    config_settings = {
        "//command_line_option:experimental_output_paths": "strip",
    },
)

def _fold_jars_path_mapped_test_impl(ctx):
    env = analysistest.begin(ctx)
    for mnemonic, output in _fold_outputs(env).items():
        asserts.true(env, output.startswith(_MAPPED_ROOT), msg = "%s is not path mapped: %s" % (mnemonic, output))
    return analysistest.end(env)

_fold_jars_path_mapped_test = analysistest.make(
    _fold_jars_path_mapped_test_impl,
    config_settings = {
        "//command_line_option:experimental_output_paths": "strip",
        "//command_line_option:extra_toolchains": [str(Label(":path_mapping_toolchain"))],
    },
)

def path_mapping_test_suite(name):
    write_file(
        name = "path_mapping_kt_source",
        out = "PathMapping.kt",
        content = ["class PathMapping"],
        tags = ["manual"],
    )

    write_file(
        name = "path_mapping_java_source",
        out = "PathMappingJava.java",
        content = ["class PathMappingJava {}"],
        tags = ["manual"],
    )

    # Kotlin and Java sources, so the jars are folded.
    kt_jvm_library(
        name = "path_mapping_library",
        srcs = [
            "path_mapping_kt_source",
            "path_mapping_java_source",
        ],
        tags = ["manual"],
    )

    _fold_jars_not_path_mapped_by_default_test(
        name = "fold_jars_not_path_mapped_by_default_test",
        target_under_test = ":path_mapping_library",
    )

    _fold_jars_path_mapped_test(
        name = "fold_jars_path_mapped_test",
        target_under_test = ":path_mapping_library",
    )

    native.test_suite(
        name = name,
        tests = [
            ":fold_jars_not_path_mapped_by_default_test",
            ":fold_jars_path_mapped_test",
        ],
    )
