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
"""Kotlin compiler plugin rules and implementations."""

load(
    "@rules_java//java:defs.bzl",
    "JavaInfo",
    "java_common",
)
load("@rules_java//java/common:java_plugin_info.bzl", "JavaPluginInfo")
load(
    "//kotlin/internal:defs.bzl",
    _KspPluginInfo = "KspPluginInfo",
    _KtCompilerPluginInfo = "KtCompilerPluginInfo",
    _TOOLCHAIN_TYPE = "TOOLCHAIN_TYPE",
)
load("//src/main/starlark/core/plugin:common.bzl", "plugin_common")
load("//third_party:jarjar.bzl", "jarjar_action")

_KtCompilerPluginClasspathInfo = provider(
    doc = "The reshaded copies of the runtime jars of a Kotlin compiler plugin library and of its dependencies.",
    fields = {
        "reshaded": "depset of struct(original, reshaded): a runtime jar of a visited library and its copy in the CLI-distribution compiler dialect",
        "reshaded_embeddable": "depset of struct(original, reshaded): a runtime jar of a visited library and its copy in the embeddable compiler dialect",
    },
)

def kt_compiler_deps_aspect_impl(target, ctx):
    """
    Declares the reshaded copies of the runtime jars of every library the aspect visits.

    Args:
        target: Target of the rule being inspected
        ctx: aspect ctx
    Returns:
        list of _KtCompilerPluginClasspathInfo
    """
    transitive_infos = [
        t[_KtCompilerPluginClasspathInfo]
        for d in ["deps", "runtime_deps", "exports", "associates"]
        for t in getattr(ctx.rule.attr, d, [])
        if _KtCompilerPluginClasspathInfo in t
    ]
    jars = target[JavaInfo].runtime_output_jars if JavaInfo in target else []
    return [
        _KtCompilerPluginClasspathInfo(
            reshaded = depset(
                _reshade_kotlinc_jars(target, ctx, ctx.file._kotlin_compiler_reshade_rules, "reshaded", jars),
                transitive = [t.reshaded for t in transitive_infos],
            ),
            reshaded_embeddable = depset(
                _reshade_kotlinc_jars(target, ctx, ctx.file._kotlin_compiler_embeddable_reshade_rules, "embeddable_reshaded", jars),
                transitive = [t.reshaded_embeddable for t in transitive_infos],
            ),
        ),
    ]

def _reshade_kotlinc_jars(target, ctx, rules_file, output_infix, jars):
    """Declares a jarjar action per jar and pairs each jar with its copy."""
    return [
        struct(
            original = jar,
            reshaded = jarjar_action(
                actions = ctx.actions,
                jarjar = ctx.executable._jarjar,
                rules = rules_file,
                input = jar,
                output = ctx.actions.declare_file(
                    "%s_%s_%s" % (target.label.name, output_infix, jar.basename),
                ),
            ),
        )
        for jar in jars
    ]

def _reshaded_classpath(classpath, infos, field):
    """The plugin classpath with every jar replaced by its copy in the dialect of the running compiler.

    A jar without a copy belongs to no library the aspect visited, and it stays as it is.

    Args:
        classpath: depset of the original jars
        infos: the _KtCompilerPluginClasspathInfo of the plugin deps
        field: the field of the info that holds the copies in the dialect of the running compiler
    Returns:
        depset of the copies, in the order of the classpath
    """
    copy_of = {}
    for pair in depset(transitive = [getattr(info, field) for info in infos]).to_list():
        copy_of.setdefault(pair.original, pair.reshaded)
    return depset([copy_of.get(jar, jar) for jar in classpath.to_list()])

def _expand_location_with_data_deps(ctx):
    files = {f.path: f for f in ctx.files.data}
    return lambda value, as_files = False: (
        _location_files(ctx, files, value) if as_files else ctx.expand_location(value, ctx.attr.data)
    )

def _location_files(ctx, files, expression):
    # Let Bazel select the outputs and undo its shell quoting before looking them up.
    locations = []
    for path in ctx.tokenize(ctx.expand_location(expression, ctx.attr.data)):
        path = path.removeprefix("./")
        locations.append(struct(file = files.get(path), path = path))
    return locations

def _data_files(ctx):
    """The files the data attribute names and the runfiles of the targets it names."""
    return depset(
        ctx.files.data,
        transitive = [d[DefaultInfo].default_runfiles.files for d in ctx.attr.data],
    )

def _runs_embedded_compiler(ctx):
    """Tells whether the compilation actions run the embeddable compiler dialect.

    The legacy invocation runs the CLI distribution; the Build Tools API invocation runs the
    embeddable compiler. Without a resolved toolchain the selection keeps the CLI-distribution
    dialect.
    """
    toolchain = ctx.toolchains[_TOOLCHAIN_TYPE]
    return toolchain != None and toolchain.experimental_build_tools_api

def kt_compiler_plugin_impl(ctx):
    """Implements the kt_compiler_plugin rule.

    Args:
        ctx: the rule context providing the plugin id, options, and deps.

    Returns:
        The list of providers exposing the compiler plugin configuration.
    """
    plugin_id = ctx.attr.id

    # The plugin classpath is the runtime classpath of the deps, as Bazel defines it. The dialect of
    # the plugin can differ from the dialect of the compiler that runs it. The rule then replaces
    # every jar with its copy in the compiler dialect.
    deps = ctx.attr.deps
    classpath = depset(transitive = [d[JavaInfo].transitive_runtime_jars for d in deps])
    if ctx.attr.target_embedded_compiler:
        copies = None if _runs_embedded_compiler(ctx) else "reshaded"
    else:
        copies = "reshaded_embeddable" if _runs_embedded_compiler(ctx) else None
    if copies:
        classpath = _reshaded_classpath(classpath, [d[_KtCompilerPluginClasspathInfo] for d in deps], copies)

    options = plugin_common.resolve_plugin_options(ctx.attr.options, _expand_location_with_data_deps(ctx))

    return [
        DefaultInfo(files = classpath),
        _KtCompilerPluginInfo(
            id = plugin_id,
            classpath = classpath,
            options = options,
            data = _data_files(ctx),
            stubs = ctx.attr.stubs_phase,
            compile = ctx.attr.compile_phase,
            resolve_cfg = plugin_common.resolve_cfg,
            merge_cfgs = plugin_common.merge_cfgs,
        ),
    ]

def kt_plugin_cfg_impl(ctx):
    plugin = ctx.attr.plugin[_KtCompilerPluginInfo]
    return [
        plugin,
    ] + plugin.resolve_cfg(
        plugin,
        ctx.attr.options,
        ctx.attr.deps,
        _expand_location_with_data_deps(ctx),
        _data_files(ctx),
    )

def kt_ksp_plugin_impl(ctx):
    """Implements the kt_ksp_plugin rule.

    Args:
        ctx: the rule context providing the KSP processor deps and options.

    Returns:
        The list of providers exposing the KSP plugin configuration.
    """
    deps = ctx.attr.deps
    classpath = depset(transitive = [d[JavaInfo].transitive_runtime_jars for d in deps])
    if ctx.attr.target_embedded_compiler:
        # The rule assumes the CLI-distribution compiler: a plugin of the embeddable dialect takes
        # the copies in the CLI-distribution dialect.
        classpath = _reshaded_classpath(classpath, [d[_KtCompilerPluginClasspathInfo] for d in deps], "reshaded")
        info = java_common.merge([JavaInfo(output_jar = jar, compile_jar = jar) for jar in classpath.to_list()])
    else:
        info = java_common.merge([dep[JavaInfo] for dep in deps])

    return [
        DefaultInfo(files = classpath),
        _KspPluginInfo(
            api_jars = depset(
                ctx.attr._ksp2_symbol_processing_api[JavaInfo].runtime_output_jars +
                ctx.attr._ksp2_symbol_processing_aa[JavaInfo].runtime_output_jars +
                ctx.attr._ksp2_symbol_processing_common_deps[JavaInfo].runtime_output_jars +
                ctx.attr._ksp2_kotlinx_coroutines[JavaInfo].runtime_output_jars,
            ),
            plugins = [
                JavaPluginInfo(
                    runtime_deps = [
                        info,
                    ],
                    processor_class = ctx.attr.processor_class,
                    # rules_kotlin doesn't support stripping non-api generating annotation
                    # processors out of the public ABI.
                    generates_api = True,
                ),
            ],
            generates_java = ctx.attr.generates_java,
            options = ctx.attr.options,
        ),
    ]

_kt_compiler_deps_aspect = aspect(
    implementation = kt_compiler_deps_aspect_impl,
    attr_aspects = ["deps", "runtime_deps", "exports", "associates"],
    attrs = {
        "_jarjar": attr.label(
            executable = True,
            cfg = "exec",
            default = Label("//third_party:jarjar_runner"),
        ),
        "_kotlin_compiler_embeddable_reshade_rules": attr.label(
            default = Label("//kotlin/internal/jvm:kotlin-compiler-embeddable-reshade.jarjar"),
            allow_single_file = True,
        ),
        "_kotlin_compiler_reshade_rules": attr.label(
            default = Label("//kotlin/internal/jvm:kotlin-compiler-reshade.jarjar"),
            allow_single_file = True,
        ),
    },
)

kt_compiler_plugin = rule(
    doc = """\
Define a plugin for the Kotlin compiler to run. The plugin can then be referenced in the `plugins` attribute
of the `kt_jvm_*` rules.

An example can be found under `//examples/plugin`:

```bzl
kt_compiler_plugin(
    name = "open_for_testing_plugin",
    id = "org.jetbrains.kotlin.allopen",
    options = {
        "annotation": ["plugin.OpenForTesting"],
    },
    deps = [
        "//kotlin/compiler:allopen-compiler-plugin",
    ],
)

kt_jvm_library(
    name = "open_for_testing",
    srcs = ["OpenForTesting.kt"],
)

kt_jvm_library(
    name = "user",
    srcs = ["User.kt"],
    plugins = [":open_for_testing_plugin"],
    deps = [
        ":open_for_testing",
    ],
)
```
""",
    attrs = {
        "compile_phase": attr.bool(
            doc = "Runs the compiler plugin during kotlin compilation. Known examples: `allopen`, `sam_with_reciever`",
            default = True,
        ),
        "data": attr.label_list(
            doc = """The files the plugin reads at compile time. An option value names one of them as
            `$(location <file>)`. The files and the runfiles of each listed target are inputs of the
            compilation.""",
            allow_files = True,
            providers = [DefaultInfo],
            cfg = "exec",
        ),
        "deps": attr.label_list(
            doc = """The list of libraries to be added to the compiler's plugin classpath. The plugin classpath
            is the transitive runtime classpath of these libraries. A neverlink library therefore contributes
            nothing to it, and neither does a library reachable only through a neverlink library.""",
            providers = [JavaInfo],
            cfg = "exec",
            aspects = [_kt_compiler_deps_aspect],
        ),
        "id": attr.string(
            doc = "The ID of the plugin",
            mandatory = True,
        ),
        "options": attr.string_list_dict(
            doc = """\
Dictionary of options to be passed to the plugin.
Each option key can have multiple values.
Supports the following template values:

- `{generatedClasses}`: directory for generated class output
- `{temp}`: temporary directory, discarded between invocations
- `{generatedSources}`:  directory for generated source output
- `{classpath}` : replaced with a list of jars separated by the filesystem appropriate separator.
""",
            default = {},
        ),
        "stubs_phase": attr.bool(
            doc = "Runs the compiler plugin in kapt stub generation.",
            default = True,
        ),
        "target_embedded_compiler": attr.bool(
            doc = """Plugin was compiled against the embeddable kotlin compiler. The plugin classpath is
            reshaded when this dialect differs from the dialect of the compiler that the toolchain runs. The
            aspect declares the reshaded copies for the libraries that deps, runtime_deps, exports or
            associates reach. A jar without a copy stays as it is.""",
            default = False,
        ),
        "_jarjar": attr.label(
            executable = True,
            cfg = "exec",
            default = Label("//third_party:jarjar_runner"),
        ),
        "_kotlin_compiler_reshade_rules": attr.label(
            default = Label("//kotlin/internal/jvm:kotlin-compiler-reshade.jarjar"),
            allow_single_file = True,
        ),
    },
    implementation = kt_compiler_plugin_impl,
    provides = [_KtCompilerPluginInfo],
    # Optional: the toolchain tells which compiler dialect runs the plugin. Without a resolved
    # toolchain the selection keeps the CLI-distribution dialect.
    toolchains = [config_common.toolchain_type(_TOOLCHAIN_TYPE, mandatory = False)],
)

kt_ksp_plugin = rule(
    doc = """\
Define a KSP plugin for the Kotlin compiler to run. The plugin can then be referenced in the `plugins` attribute
of the `kt_jvm_*` and `kt_android_*` rules.

An example can be found under `//examples/ksp`:

```bzl
kt_ksp_plugin(
    name = "moshi-kotlin-codegen",
    processor_class = "com.squareup.moshi.kotlin.codegen.ksp.JsonClassSymbolProcessorProvider",
    deps = [
        "@maven//:com_squareup_moshi_moshi",
        "@maven//:com_squareup_moshi_moshi_kotlin",
        "@maven//:com_squareup_moshi_moshi_kotlin_codegen",
    ],
)

kt_jvm_library(
    name = "lib",
    srcs = glob(["*.kt"]),
    plugins = ["//:moshi-kotlin-codegen"],
)
```
""",
    attrs = {
        "deps": attr.label_list(
            doc = """The list of libraries to be added to the compiler's plugin classpath. The plugin classpath
            is the transitive runtime classpath of these libraries. A neverlink library therefore contributes
            nothing to it, and neither does a library reachable only through a neverlink library.""",
            providers = [JavaInfo],
            cfg = "exec",
            aspects = [_kt_compiler_deps_aspect],
        ),
        "generates_java": attr.bool(
            doc = """Runs Java compilation action for plugin generating Java output.""",
            default = False,
        ),
        "options": attr.string_dict(
            doc = """Processor options passed to the KSP processor via SymbolProcessorEnvironment.options.
            Each entry is a key-value pair available to the processor at processing time.""",
            default = {},
        ),
        "processor_class": attr.string(
            doc = " The fully qualified class name that the Java compiler uses as an entry point to the annotation processor.",
            mandatory = True,
        ),
        "target_embedded_compiler": attr.bool(
            doc = """Plugin was compiled against the embeddable kotlin compiler. The rule reshades the plugin classpath
            into the CLI-distribution dialect, which it assumes runs the plugin. The aspect declares the reshaded
            copies for the libraries that deps, runtime_deps, exports or associates reach. A jar without a copy
            stays as it is.""",
            default = False,
        ),
        "_kotlin_compiler_reshade_rules": attr.label(
            default = Label("//kotlin/internal/jvm:kotlin-compiler-reshade.jarjar"),
            allow_single_file = True,
        ),
        "_ksp2_kotlinx_coroutines": attr.label(
            doc = "kotlinx-coroutines-core-jvm JAR required by KSP2",
            default = Label("//kotlin/compiler:ksp-intellij-kotlinx-coroutines-core-jvm"),
            cfg = "exec",
        ),
        "_ksp2_symbol_processing_aa": attr.label(
            doc = "KSP2 symbol-processing-aa JAR for processor classpath",
            default = Label("//kotlin/compiler:symbol-processing-aa"),
            cfg = "exec",
        ),
        "_ksp2_symbol_processing_api": attr.label(
            doc = "KSP2 symbol-processing-api JAR for processor classpath",
            default = Label("//kotlin/compiler:symbol-processing-api"),
            cfg = "exec",
        ),
        "_ksp2_symbol_processing_common_deps": attr.label(
            doc = "KSP2 symbol-processing-common-deps JAR for processor classpath",
            default = Label("//kotlin/compiler:symbol-processing-common-deps"),
            cfg = "exec",
        ),
    },
    implementation = kt_ksp_plugin_impl,
    provides = [_KspPluginInfo],
)

kt_plugin_cfg = rule(
    implementation = kt_plugin_cfg_impl,
    doc = """
    Configurations for kt_compiler_plugin, ksp_plugin, and java_plugin.

    This allows setting options and dependencies independently from the initial plugin definition.
    """,
    attrs = {
        "data": attr.label_list(
            doc = """The files the plugin reads at compile time. An option value names one of them as
            `$(location <file>)`. The files and the runfiles of each listed target are inputs of the
            compilation.""",
            allow_files = True,
            providers = [DefaultInfo],
            cfg = "exec",
        ),
        "deps": attr.label_list(
            doc = "Dependencies for this configuration.",
            providers = [
                [_KspPluginInfo],
                [JavaInfo],
                [JavaPluginInfo],
            ],
            cfg = "exec",
        ),
        "options": attr.string_list_dict(
            doc = "A dictionary of flag to values to be used as plugin configuration options.",
        ),
        "plugin": attr.label(
            doc = "The plugin to associate with this configuration",
            providers = [_KtCompilerPluginInfo],
            mandatory = True,
        ),
    },
)
