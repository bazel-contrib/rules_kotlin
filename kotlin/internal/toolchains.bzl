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
"""Kotlin Toolchains

This file contains macros for defining and registering specific toolchains.

### Examples

To override a tool chain use the appropriate macro in a `BUILD` file to declare the toolchain:

```bzl
load("@rules_kotlin//kotlin:toolchains.bzl", "define_kt_toolchain")

define_kt_toolchain(
    name= "custom_toolchain",
    api_version = "2.3",
    language_version = "2.3",
)
```
and then register it in the `WORKSPACE`:
```bzl
register_toolchains("//:custom_toolchain")
```
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("@rules_java//java:defs.bzl", "JavaInfo", "java_common")
load("//kotlin/internal:btapi_runtime.bzl", "BtapiRuntimeInfo")
load(
    "//kotlin/internal:defs.bzl",
    _KT_COMPILER_REPO = "KT_COMPILER_REPO",
    _TOOLCHAIN_TYPE = "TOOLCHAIN_TYPE",
)
load(
    "//kotlin/internal:opts.bzl",
    "JavacOptions",
    "KotlincOptions",
    "kt_javac_options",
    "kt_kotlinc_options",
)

def _stdlib_providers(target, neverlink):
    """One JavaInfo per Java output of a stdlib target.

    The full class jar is the compile jar, because the Kotlin compiler reads inline function bodies
    from the classpath. The source jar is kept, so it reaches the consumers of the compiled targets
    through JavaInfo. The target's own dependencies are not carried: the toolchain lists every jar
    it puts on the classpath.
    """
    providers = []
    for output in target[JavaInfo].java_outputs:
        source_jars = output.source_jars.to_list()
        if len(source_jars) > 1:
            fail("%s: a toolchain stdlib target has at most one source jar per output, got %s" % (target.label, source_jars))
        providers.append(JavaInfo(
            output_jar = output.class_jar,
            compile_jar = output.class_jar,
            source_jar = source_jars[0] if source_jars else None,
            neverlink = neverlink,
        ))
    return providers

def _kotlin_toolchain_impl(ctx):
    compile_time_providers = [
        provider
        for target in ctx.attr.jvm_stdlibs
        for provider in _stdlib_providers(target, neverlink = True)
    ]
    runtime_providers = [
        provider
        for target in ctx.attr.jvm_runtime
        for provider in _stdlib_providers(target, neverlink = False)
    ]

    build_tools_api = ctx.attr.experimental_build_tools_api or ctx.attr._experimental_build_tools_api_setting[BuildSettingInfo].value
    runtime = ctx.attr.btapi_runtime[BtapiRuntimeInfo] if ctx.attr.btapi_runtime else None
    if build_tools_api and runtime == None:
        fail("%s: the Build Tools API compilation is enabled, but the toolchain has no btapi_runtime" % ctx.label)

    toolchain = dict(
        language_version = ctx.attr.language_version,
        api_version = ctx.attr.api_version,
        debug = ctx.attr.debug,
        jvm_target = ctx.attr.jvm_target,
        kotlinbuilder = ctx.attr.kotlinbuilder,
        builder_args = ctx.attr.builder_args,
        jdeps_merger = ctx.attr.jdeps_merger,
        ksp2 = ctx.attr.ksp2,
        ksp2_invoker = ctx.attr.ksp2_invoker,
        kotlin_home = ctx.attr.kotlin_home,
        jvm_stdlibs = java_common.merge(compile_time_providers + runtime_providers),
        jvm_emit_jdeps = ctx.attr._jvm_emit_jdeps[BuildSettingInfo].value,
        execution_requirements = {
            "supports-multiplex-sandboxing": "1" if ctx.attr.experimental_multiplex_sandboxing else "0",
            "supports-multiplex-workers": "1" if ctx.attr.experimental_multiplex_workers else "0",
            "supports-path-mapping": "1" if ctx.attr.supports_path_mapping else "0",
            "supports-workers": "1",
        },
        supports_path_mapping = ctx.attr.supports_path_mapping,
        experimental_use_abi_jars = ctx.attr.experimental_use_abi_jars,
        experimental_treat_internal_as_private_in_abi_jars = ctx.attr.experimental_treat_internal_as_private_in_abi_jars,
        experimental_remove_private_classes_in_abi_jars = ctx.attr.experimental_remove_private_classes_in_abi_jars,
        experimental_remove_debug_info_in_abi_jars = ctx.attr.experimental_remove_debug_info_in_abi_jars,
        experimental_preserve_declaration_order = ctx.attr.experimental_preserve_declaration_order,
        experimental_remove_data_class_copy_if_constructor_is_private = ctx.attr.experimental_remove_data_class_copy_if_constructor_is_private,
        experimental_strict_kotlin_deps = ctx.attr.experimental_strict_kotlin_deps,
        experimental_report_unused_deps = ctx.attr.experimental_report_unused_deps,
        experimental_reduce_classpath_mode = ctx.attr.experimental_reduce_classpath_mode,
        experimental_build_tools_api = build_tools_api,
        btapi_runtime = runtime,
        javac_options = ctx.attr.javac_options[JavacOptions] if ctx.attr.javac_options else None,
        kotlinc_options = ctx.attr.kotlinc_options[KotlincOptions] if ctx.attr.kotlinc_options else None,
        empty_jar = ctx.file._empty_jar,
        empty_jdeps = ctx.file._empty_jdeps,
        jacocorunner = ctx.attr.jacocorunner,
        experimental_kover_enabled = ctx.attr.experimental_kover_enabled,
        experimental_kover_agent = ctx.file.experimental_kover_agent,
        experimental_kover_cli = ctx.file.experimental_kover_cli,
        kover_lcov_writer = ctx.file.kover_lcov_writer,
        experimental_kover_exclude = ctx.attr.experimental_kover_exclude,
        experimental_kover_exclude_annotation = ctx.attr.experimental_kover_exclude_annotation,
        experimental_kover_exclude_inherited_from = ctx.attr.experimental_kover_exclude_inherited_from,
        experimental_prune_transitive_deps = ctx.attr._experimental_prune_transitive_deps[BuildSettingInfo].value,
        experimental_prune_transitive_deps_keep_transitive_repositories = ctx.attr._experimental_prune_transitive_deps_keep_transitive_repositories[BuildSettingInfo].value,
        experimental_strict_associate_dependencies = ctx.attr._experimental_strict_associate_dependencies[BuildSettingInfo].value,
        experimental_ksp2_psi_resolution = ctx.attr._experimental_ksp2_psi_resolution[BuildSettingInfo].value,
    )

    return [
        platform_common.ToolchainInfo(**toolchain),
    ]

_kt_toolchain = rule(
    doc = """The kotlin toolchain. This should not be created directly `define_kt_toolchain` should be used. The
    rules themselves define the toolchain using that macro.""",
    attrs = {
        "api_version": attr.string(
            doc = "this is the -api_version flag [see](https://kotlinlang.org/docs/reference/compatibility.html).",
            default = "2.5",
            values = [
                "1.1",
                "1.2",
                "1.3",
                "1.4",
                "1.5",
                "1.6",
                "1.7",
                "1.8",
                "1.9",
                "2.0",
                "2.1",
                "2.2",
                "2.3",
                "2.4",
                "2.5",
            ],
        ),
        "btapi_runtime": attr.label(
            doc = """The Build Tools API compilation runtime (a kt_btapi_runtime): the classloader
            group and the internal compiler plugins, all in the embeddable compiler dialect. The
            legacy invocation does not read it. Required when the Build Tools API compilation is
            enabled; define_kt_toolchain supplies the default runtime of the configured Kotlin
            release.""",
            providers = [BtapiRuntimeInfo],
            cfg = "exec",
        ),
        "builder_args": attr.string_list(
            doc = """Arguments passed to the launchers of the worker binaries (the Kotlin builder, the
            jdeps merger and KSP2), ahead of the action arguments. `--jvm_flag=<flag>` passes `<flag>`
            to their JVM.""",
            default = [],
        ),
        "debug": attr.string_list(
            doc = """Debugging tags passed to the builder. Two tags are supported. `timings` will cause the builder to
            print timing information. `trace` will cause the builder to print tracing messages. These tags can be
            enabled via the defines `kt_timings=1` and `kt_trace=1`. These can also be enabled on a per target bases by
            using `tags` attribute defined directly on the rules.""",
            allow_empty = True,
        ),
        "experimental_build_tools_api": attr.bool(
            doc = "Enables experimental support for Build Tools API integration",
            default = False,
        ),
        "experimental_kover_agent": attr.label(
            doc = """Kover agent Jar target used for code coverage, only used if experimental_kover_enabled is true.""",
            allow_single_file = True,
        ),
        "experimental_kover_cli": attr.label(
            doc = "Kover CLI JAR matching the agent version for JVM LCOV reporting.",
            allow_single_file = True,
        ),
        "experimental_kover_enabled": attr.bool(
            doc = """Use kover for code coverage.""",
            default = False,
        ),
        "experimental_kover_exclude": attr.string_list(
            doc = """List of exclusions to use when generating kover reports.""",
        ),
        "experimental_kover_exclude_annotation": attr.string_list(
            doc = """List of annotation exclusions to use when generating kover reports.""",
        ),
        "experimental_kover_exclude_inherited_from": attr.string_list(
            doc = """List of annotation exclusions from inherited classes to use when generating kover reports.""",
        ),
        "experimental_multiplex_sandboxing": attr.bool(
            doc = """Run workers with multiplex sandboxing.""",
            default = False,
        ),
        "experimental_multiplex_workers": attr.bool(
            doc = """Run workers in multiplex mode.""",
            default = True,
        ),
        "experimental_preserve_declaration_order": attr.bool(
            doc = """This applies the following compiler plugin option:
              plugin:org.jetbrains.kotlin.jvm.abi:preserveDeclarationOrder=true
            Can be disabled for an individual target using the tag.
            `kt_experimental_preserve_declaration_order_in_abi_plugin_incompatible`""",
            default = False,
        ),
        "experimental_reduce_classpath_mode": attr.string(
            doc = "Removes unneeded dependencies from the classpath",
            default = "NONE",
            values = [
                "NONE",
                "KOTLINBUILDER_REDUCED",
            ],
        ),
        "experimental_remove_data_class_copy_if_constructor_is_private": attr.bool(
            doc = """This applies the following compiler plugin option:
              plugin:org.jetbrains.kotlin.jvm.abi:removeDataClassCopyIfConstructorIsPrivate=true
            Can be disabled for an individual target using the tag.
            `kt_experimental_remove_data_class_copy_if_constructor_is_private_in_abi_plugin_incompatible`""",
            default = False,
        ),
        "experimental_remove_debug_info_in_abi_jars": attr.bool(
            doc = """This applies the following compiler plugin option:
              plugin:org.jetbrains.kotlin.jvm.abi:removeDebugInfo=true
            Can be disabled for an individual target using the tag.
            `kt_remove_debug_info_in_abi_plugin_incompatible`""",
            default = False,
        ),
        "experimental_remove_private_classes_in_abi_jars": attr.bool(
            doc = """This applies the following compiler plugin option:
              plugin:org.jetbrains.kotlin.jvm.abi:removePrivateClasses=true
            Can be disabled for an individual target using the tag.
            `kt_remove_private_classes_in_abi_plugin_incompatible`""",
            default = False,
        ),
        "experimental_report_unused_deps": attr.string(
            doc = "Report unused dependencies",
            default = "off",
            values = [
                "off",
                "warn",
                "error",
            ],
        ),
        "experimental_strict_kotlin_deps": attr.string(
            doc = "Report strict deps violations",
            default = "off",
            values = [
                "off",
                "warn",
                "error",
            ],
        ),
        "experimental_treat_internal_as_private_in_abi_jars": attr.bool(
            doc = """This applies the following compiler plugin option:
              plugin:org.jetbrains.kotlin.jvm.abi:treatInternalAsPrivate=true
            Can be disabled for an individual target using the tag.
            `kt_treat_internal_as_private_in_abi_plugin_incompatible`""",
            default = False,
        ),
        "experimental_use_abi_jars": attr.bool(
            doc = """Compile using abi jars. Can be disabled for an individual target using the tag
            `kt_abi_plugin_incompatible`""",
            default = False,
        ),
        "jacocorunner": attr.label(
            default = Label("@remote_java_tools//:jacoco_coverage_runner"),
        ),
        "javac_options": attr.label(
            doc = "Compiler options for javac",
            providers = [JavacOptions],
        ),
        "jdeps_merger": attr.label(
            doc = "the jdeps merger executable",
            default = Label("//src/main/kotlin:jdeps_merger"),
            executable = True,
            allow_files = True,
            cfg = "exec",
        ),
        "jvm_runtime": attr.label_list(
            doc = "The implicit jvm runtime libraries. This is internal.",
            providers = [JavaInfo],
            cfg = "target",
        ),
        "jvm_stdlibs": attr.label_list(
            doc = "The jvm stdlibs. This is internal.",
            providers = [JavaInfo],
            cfg = "target",
        ),
        "jvm_target": attr.string(
            doc = "Default JVM bytecode target for Kotlin compilation (-jvm-target).",
            default = "1.8",
            values = [
                "1.6",
                "1.8",
                "9",
                "10",
                "11",
                "12",
                "13",
                "15",
                "16",
                "17",
                "18",
                "19",
                "20",
                "21",
                "22",
                "23",
                "24",
                "25",
                "26",
                "27",
                "28",
            ],
        ),
        "kotlin_home": attr.label(
            doc = "the filegroup defining the kotlin home",
            default = Label("@" + _KT_COMPILER_REPO + "//:home"),
            allow_files = True,
        ),
        "kotlinbuilder": attr.label(
            doc = "the kotlin builder executable",
            default = Label("//src/main/kotlin:build"),
            executable = True,
            allow_files = True,
            cfg = "exec",
        ),
        "kotlinc_options": attr.label(
            doc = "Compiler options for kotlinc",
            providers = [KotlincOptions],
        ),
        "kover_lcov_writer": attr.label(allow_single_file = True, cfg = "exec"),
        "ksp2": attr.label(
            doc = "the KSP2 worker executable",
            default = Label("//src/main/kotlin:ksp2"),
            executable = True,
            allow_files = True,
            cfg = "exec",
        ),
        "ksp2_invoker": attr.label(
            doc = "the KSP2 invoker library JAR (loaded at runtime in KSP2 classloader)",
            default = Label("//src/main/kotlin:ksp2_invoker"),
            allow_files = True,
            cfg = "exec",
        ),
        "language_version": attr.string(
            doc = "this is the -language_version flag [see](https://kotlinlang.org/docs/reference/compatibility.html)",
            default = "2.5",
            values = [
                "2.0",
                "2.1",
                "2.2",
                "2.3",
                "2.4",
                "2.5",
            ],
        ),
        "supports_path_mapping": attr.bool(
            doc = """Enable path mapping for Kotlin actions. Requires experimental_multiplex_sandboxing.""",
            default = False,
        ),
        "_empty_jar": attr.label(
            doc = """Empty jar for exporting JavaInfos.""",
            allow_single_file = True,
            cfg = "target",
            default = Label("//third_party:empty.jar"),
        ),
        "_empty_jdeps": attr.label(
            doc = """Empty jdeps for exporting JavaInfos.""",
            allow_single_file = True,
            cfg = "target",
            default = Label("//third_party:empty.jdeps"),
        ),
        "_experimental_build_tools_api_setting": attr.label(
            doc = """Build setting enabling compilation with the Build Tools API for every toolchain in
            the build. The effective toggle is this setting OR-ed with the per-toolchain
            experimental_build_tools_api attr; both default to False (legacy compilation).""",
            default = Label("//kotlin/settings:experimental_build_tools_api"),
        ),
        "_experimental_ksp2_psi_resolution": attr.label(
            doc = """If enabled, KSP2 uses its experimental PSI-based symbol resolution strategy
            (KSPJvmConfig.experimentalPsiResolution) instead of the default Analysis API strategy.""",
            default = Label("//kotlin/settings:experimental_ksp2_psi_resolution"),
        ),
        "_experimental_prune_transitive_deps": attr.label(
            doc = """If enabled, compilation is performed against only direct dependencies.
            Transitive deps required for compilation must be explicitly added. Using
            kt_experimental_prune_transitive_deps_incompatible tag allows to exclude specific targets""",
            default = Label("//kotlin/settings:experimental_prune_transitive_deps"),
        ),
        "_experimental_prune_transitive_deps_keep_transitive_repositories": attr.label(
            doc = """Canonical repository names whose transitive compile jars remain on the classpath when
            experimental_prune_transitive_deps is enabled.""",
            default = Label("//kotlin/settings:experimental_prune_transitive_deps_keep_transitive_repositories"),
        ),
        "_experimental_strict_associate_dependencies": attr.label(
            doc = """
            If enabled, only the direct compile jars will be collected for each listed associate target
            instead of the compelte transitive set of jars. This helps prevent Kotlin internals from leaking beyond
            their intended exposure by only exposing the direct java outputs. Using
            kt_experimental_prune_transitive_deps_incompatible tag allows to exclude specific targets""",
            default = Label("//kotlin/settings:experimental_strict_associate_dependencies"),
        ),
        "_jvm_emit_jdeps": attr.label(default = "//kotlin/settings:jvm_emit_jdeps"),
    },
    implementation = _kotlin_toolchain_impl,
    provides = [platform_common.ToolchainInfo],
)

# Evaluating the select in the context of bzl file to get its repository
_DEBUG_SELECT = select({
    str(Label("//kotlin/internal:builder_debug_trace")): ["trace"],
    "//conditions:default": [],
}) + select({
    str(Label("//kotlin/internal:builder_debug_timings")): ["timings"],
    "//conditions:default": [],
})

# Evaluating the labels in the context of bzl file to get its repository
_EXPERIMENTAL_USE_ABI_JARS = str(Label("//kotlin/internal:experimental_use_abi_jars"))
_NOEXPERIMENTAL_USE_ABI_JARS = str(Label("//kotlin/internal:noexperimental_use_abi_jars"))
_EXPERIMENTAL_BUILD_TOOLS_API_ENABLED = str(Label("//kotlin/settings:experimental_build_tools_api_enabled"))

# The Build Tools API compilation runtime of the configured Kotlin release.
_KT_DEFAULT_BTAPI_RUNTIME = Label("//kotlin/compiler:btapi_runtime")

def define_kt_toolchain(
        name,
        language_version = None,
        api_version = None,
        jvm_target = None,
        experimental_use_abi_jars = False,
        experimental_treat_internal_as_private_in_abi_jars = False,
        experimental_remove_private_classes_in_abi_jars = False,
        experimental_remove_debug_info_in_abi_jars = False,
        experimental_preserve_declaration_order = False,
        experimental_remove_data_class_copy_if_constructor_is_private = False,
        experimental_strict_kotlin_deps = None,
        experimental_report_unused_deps = None,
        experimental_reduce_classpath_mode = None,
        experimental_multiplex_workers = None,
        experimental_multiplex_sandboxing = None,
        supports_path_mapping = None,
        experimental_build_tools_api = None,
        btapi_runtime = None,
        experimental_kover_enabled = False,
        experimental_kover_agent = None,
        experimental_kover_exclude = None,
        experimental_kover_exclude_annotation = None,
        experimental_kover_exclude_inherited_from = None,
        javac_options = Label("//kotlin/internal:default_javac_options"),
        kotlinc_options = Label("//kotlin/internal:default_kotlinc_options"),
        jvm_stdlibs = None,
        jvm_runtime = None,
        jacocorunner = None,
        exec_compatible_with = None,
        target_compatible_with = None,
        target_settings = None,
        builder_args = None,
        experimental_kover_cli = None):
    """Define the Kotlin toolchain.

    The legacy invocation runs the compiler of the bundled CLI distribution. When the Build Tools
    API compilation is enabled, through `experimental_build_tools_api`, through `btapi_runtime`,
    or through the build setting `//kotlin/settings:experimental_build_tools_api`, the toolchain
    runs a Build Tools API runtime: the Build Tools implementation, the embeddable compiler, the
    libraries they need, and the internal compiler plugins in the embeddable dialect.

    Args:
        name: the toolchain name.
        experimental_kover_cli: Kover CLI JAR matching the agent. Enables LCOV line reporting for Unix JVM tests.
        experimental_build_tools_api: `True` enables the Build Tools API compilation for the
            toolchain. Unset, it is `True` when `btapi_runtime` is set and `False` otherwise.
            `False` keeps the legacy invocation until the build setting turns the Build Tools
            API on; a `btapi_runtime` then applies to that build only.
        btapi_runtime: a `kt_btapi_runtime` that replaces the default Build Tools API runtime,
            `//kotlin/compiler:btapi_runtime`, the runtime of the current Kotlin release. The
            runtime of another release is `@<name>//:runtime` of a repository the module
            extension tag `btapi_impl_version` declares. A runtime built on either with `base`
            replaces single artifacts. A runtime is an explicit choice of the Build Tools API
            compilation, see `experimental_build_tools_api`.
        builder_args: arguments passed to the launchers of the worker binaries, ahead of the
            action arguments. `--jvm_flag=<flag>` passes `<flag>` to the worker JVMs, for example
            `["--jvm_flag=-XX:-MaxFDLimit"]` on a macOS JDK without JDK-8324577.
        **kwargs: see the attributes of the toolchain rule.
    """
    impl_name = name + "_impl"
    experimental_kover_exclude = experimental_kover_exclude or []
    experimental_kover_exclude_annotation = experimental_kover_exclude_annotation or []
    experimental_kover_exclude_inherited_from = experimental_kover_exclude_inherited_from or []

    if btapi_runtime == None:
        btapi_runtime = _KT_DEFAULT_BTAPI_RUNTIME
    elif experimental_build_tools_api == None:
        experimental_build_tools_api = True
    if experimental_build_tools_api != True:
        # The runtime is fetched only when the build setting turns the Build Tools API on.
        btapi_runtime = select({
            _EXPERIMENTAL_BUILD_TOOLS_API_ENABLED: btapi_runtime,
            "//conditions:default": None,
        })

    _kt_toolchain(
        name = impl_name,
        language_version = language_version,
        api_version = api_version,
        jvm_target = jvm_target,
        builder_args = builder_args,
        debug = _DEBUG_SELECT,
        experimental_use_abi_jars = select({
            _EXPERIMENTAL_USE_ABI_JARS: True,
            _NOEXPERIMENTAL_USE_ABI_JARS: False,
            "//conditions:default": experimental_use_abi_jars,
        }),
        experimental_treat_internal_as_private_in_abi_jars = experimental_treat_internal_as_private_in_abi_jars,
        experimental_remove_private_classes_in_abi_jars = experimental_remove_private_classes_in_abi_jars,
        experimental_remove_debug_info_in_abi_jars = experimental_remove_debug_info_in_abi_jars,
        experimental_preserve_declaration_order = experimental_preserve_declaration_order,
        experimental_remove_data_class_copy_if_constructor_is_private = experimental_remove_data_class_copy_if_constructor_is_private,
        experimental_multiplex_workers = experimental_multiplex_workers,
        experimental_multiplex_sandboxing = experimental_multiplex_sandboxing,
        supports_path_mapping = supports_path_mapping,
        experimental_strict_kotlin_deps = experimental_strict_kotlin_deps,
        experimental_report_unused_deps = experimental_report_unused_deps,
        experimental_reduce_classpath_mode = experimental_reduce_classpath_mode,
        experimental_build_tools_api = experimental_build_tools_api,
        btapi_runtime = btapi_runtime,
        experimental_kover_enabled = experimental_kover_enabled,
        experimental_kover_agent = experimental_kover_agent,
        experimental_kover_cli = experimental_kover_cli,
        kover_lcov_writer = Label("//kotlin/internal/jvm:kover_lcov_writer") if experimental_kover_cli != None else None,
        experimental_kover_exclude = experimental_kover_exclude,
        experimental_kover_exclude_annotation = experimental_kover_exclude_annotation,
        experimental_kover_exclude_inherited_from = experimental_kover_exclude_inherited_from,
        javac_options = javac_options,
        kotlinc_options = kotlinc_options,
        visibility = ["//visibility:public"],
        jacocorunner = jacocorunner,
        jvm_stdlibs = jvm_stdlibs if jvm_stdlibs != None else [
            Label("//kotlin/compiler:annotations"),
            Label("//kotlin/compiler:kotlin-stdlib"),
            Label("//kotlin/compiler:kotlin-stdlib-jdk7"),
            Label("//kotlin/compiler:kotlin-stdlib-jdk8"),
        ],
        jvm_runtime = jvm_runtime if jvm_runtime != None else [
            Label("//kotlin/compiler:kotlin-stdlib"),
        ],
    )
    native.toolchain(
        name = name,
        toolchain_type = _TOOLCHAIN_TYPE,
        toolchain = impl_name,
        visibility = ["//visibility:public"],
        exec_compatible_with = exec_compatible_with or [],
        target_compatible_with = target_compatible_with or [],
        target_settings = target_settings or [],
    )

def _kt_toolchain_alias_impl(ctx):
    toolchain_info = ctx.toolchains[_TOOLCHAIN_TYPE]

    return [
        toolchain_info,
    ]

_kt_toolchain_alias = rule(
    implementation = _kt_toolchain_alias_impl,
    toolchains = [_TOOLCHAIN_TYPE],
)

# buildifier: disable=unnamed-macro
def kt_configure_toolchains():
    """
    Defines the toolchain_type and default toolchain for kotlin compilation.

    Must be called in kotlin/internal/BUILD.bazel
    """
    if native.package_name() != "kotlin/internal":
        fail("kt_configure_toolchains must be called in kotlin/internal not %s" % native.package_name())

    kt_kotlinc_options(
        name = "default_kotlinc_options",
        visibility = ["//visibility:public"],
    )

    kt_javac_options(
        name = "default_javac_options",
        visibility = ["//visibility:public"],
    )

    native.config_setting(
        name = "experimental_use_abi_jars",
        values = {"define": "experimental_use_abi_jars=1"},
        visibility = ["//visibility:public"],
    )
    native.config_setting(
        name = "noexperimental_use_abi_jars",
        values = {"define": "experimental_use_abi_jars=0"},
        visibility = ["//visibility:public"],
    )

    native.config_setting(
        name = "builder_debug_timings",
        values = {"define": "kt_timings=1"},
        visibility = ["//visibility:public"],
    )

    native.config_setting(
        name = "experimental_multiplex_workers",
        values = {"define": "kt_multiplex=1"},
        visibility = ["//visibility:public"],
    )

    native.config_setting(
        name = "builder_debug_trace",
        values = {"define": "kt_trace=1"},
        visibility = ["//visibility:public"],
    )

    # Preserve the public toolchain-type label for existing consumers.
    native.alias(
        name = "kt_toolchain_type",
        actual = _TOOLCHAIN_TYPE,
        visibility = ["//visibility:public"],
    )

    define_kt_toolchain(
        name = "default_toolchain",
    )

    _kt_toolchain_alias(
        name = "current_toolchain",
        visibility = ["//visibility:public"],
    )
