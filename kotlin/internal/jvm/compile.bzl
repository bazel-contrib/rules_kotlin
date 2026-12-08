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
"""Core Kotlin/JVM compilation helpers."""

load(
    "@bazel_skylib//lib:sets.bzl",
    _sets = "sets",
)
load(
    "@rules_java//java:defs.bzl",
    "JavaInfo",
    "JavaPluginInfo",
    "java_common",
)
load("//kotlin/internal:btapi_runtime.bzl", "btapi_runtime_classpath")
load(
    "//kotlin/internal:defs.bzl",
    _JAVA_RUNTIME_TOOLCHAIN_TYPE = "JAVA_RUNTIME_TOOLCHAIN_TYPE",
    _JAVA_TOOLCHAIN_TYPE = "JAVA_TOOLCHAIN_TYPE",
    _KtCompilerPluginInfo = "KtCompilerPluginInfo",
    _KtJvmInfo = "KtJvmInfo",
    _KtPluginConfiguration = "KtPluginConfiguration",
    _TOOLCHAIN_TYPE = "TOOLCHAIN_TYPE",
)
load(
    "//kotlin/internal:opts.bzl",
    "JavacOptions",
    "KotlincOptions",
    "javac_options_to_flags",
    "kotlinc_options_to_flags",
)
load(
    "//kotlin/internal/jvm:associates.bzl",
    _associate_utils = "associate_utils",
)
load(
    "//kotlin/internal/jvm:jvm_deps.bzl",
    _jvm_deps_utils = "jvm_deps_utils",
)
load(
    "//kotlin/internal/jvm:kover.bzl",
    _is_kover_enabled = "is_kover_enabled",
)
load(
    "//kotlin/internal/jvm:plugins.bzl",
    "is_ksp_processor_generating_java",
    _plugin_mappers = "mappers",
)
load(
    "//kotlin/internal/utils:utils.bzl",
    _utils = "utils",
)
load(
    "//src/main/starlark/core/plugin:payload.bzl",
    _plugin_payload = "plugin_payload",
)

# UTILITY ##############################################################################################################
def find_java_toolchain(ctx, target):
    if _JAVA_TOOLCHAIN_TYPE in ctx.toolchains:
        return ctx.toolchains[_JAVA_TOOLCHAIN_TYPE].java
    return target[java_common.JavaToolchainInfo]

def find_java_runtime_toolchain(ctx, target):
    if _JAVA_RUNTIME_TOOLCHAIN_TYPE in ctx.toolchains:
        return ctx.toolchains[_JAVA_RUNTIME_TOOLCHAIN_TYPE].java_runtime
    return target[java_common.JavaRuntimeInfo]

def _java_info(target):
    return target[JavaInfo] if JavaInfo in target else None

def _deps_artifacts(toolchains, targets):
    """Collect the deps' jdeps for the builder's KOTLINBUILDER_REDUCED classpath mode, the only consumer."""
    if toolchains.kt.experimental_reduce_classpath_mode != "KOTLINBUILDER_REDUCED" or toolchains.kt.experimental_report_unused_deps == "off":
        return depset()
    return depset([t[JavaInfo].outputs.jdeps for t in targets if JavaInfo in t and t[JavaInfo].outputs.jdeps])

def _partitioned_srcs(srcs):
    """Creates a struct of srcs sorted by extension. Fails if there are no sources."""
    kt_srcs = []
    java_srcs = []
    src_jars = []

    for f in srcs:
        if f.path.endswith(".kt"):
            kt_srcs.append(f)
        elif f.path.endswith(".java"):
            java_srcs.append(f)
        elif f.path.endswith(".srcjar"):
            src_jars.append(f)

    return struct(
        kt = kt_srcs,
        java = java_srcs,
        all_srcs = kt_srcs + java_srcs,
        src_jars = src_jars,
    )

def _compiler_toolchains(ctx):
    """Creates a struct of the relevant compilation toolchains"""
    return struct(
        kt = ctx.toolchains[_TOOLCHAIN_TYPE],
        java = find_java_toolchain(ctx, ctx.attr._java_toolchain),
        java_runtime = find_java_runtime_toolchain(ctx, ctx.attr._host_javabase),
    )

def _fail_if_invalid_associate_deps(associate_deps, deps):
    """Verifies associates not included in target deps."""
    diff = _sets.intersection(
        _sets.make([x.label for x in associate_deps]),
        _sets.make([x.label for x in deps]),
    )
    if _sets.length(diff) > 0:
        fail(
            "\n------\nTargets should only be put in associates= or deps=, not both:\n%s" %
            ",\n ".join(["    %s" % x for x in _sets.to_list(diff)]),
        )

def _java_infos_to_compile_jars(java_infos):
    return depset(transitive = [j.compile_jars for j in java_infos])

def _exported_plugins(deps):
    """Encapsulates compiler dependency metadata."""
    plugins = []
    for dep in deps:
        if _KtJvmInfo in dep and dep[_KtJvmInfo] != None:
            plugins.extend(dep[_KtJvmInfo].exported_compiler_plugins.to_list())
    return plugins

def _collect_plugins_for_export(local, exports):
    """Collects into a depset. """
    return depset(
        local,
        transitive = [
            e[_KtJvmInfo].exported_compiler_plugins
            for e in exports
            if _KtJvmInfo in e and e[_KtJvmInfo]
        ],
    )

_CONVENTIONAL_RESOURCE_PATHS = [
    "src/main/java",
    "src/main/resources",
    "src/test/java",
    "src/test/resources",
    "kotlin",
]

def _adjust_resources_path_by_strip_prefix(path, resource_strip_prefix):
    if not path.startswith(resource_strip_prefix):
        fail("Resource file %s is not under the specified prefix to strip %s" % (path, resource_strip_prefix))

    clean_path = path[len(resource_strip_prefix):]
    return clean_path

def _adjust_resources_path_by_default_prefixes(path):
    for cp in _CONVENTIONAL_RESOURCE_PATHS:
        _, _, rel_path = path.partition(cp)
        if rel_path:
            return rel_path
    return path

def _adjust_resources_path(path, resource_strip_prefix):
    if resource_strip_prefix:
        return _adjust_resources_path_by_strip_prefix(path, resource_strip_prefix)
    else:
        return _adjust_resources_path_by_default_prefixes(path)

def _resource_path_relative_to_root(resource):
    if not resource.root.path:
        return resource.path

    root_prefix = resource.root.path + "/"
    if resource.path.startswith(root_prefix):
        return resource.path[len(root_prefix):]

    return resource.path

def _new_plugins_from(targets):
    """Returns a struct containing the plugin metadata for the given targets.

    Args:
        targets: A list of targets.
    Returns:
        A struct containing merged plugins and aggregate classpath/data.
    """

    all_plugins = {}
    plugins_without_phase = []
    for t in targets:
        if _KtCompilerPluginInfo not in t:
            continue
        plugin = t[_KtCompilerPluginInfo]
        if not (plugin.stubs or plugin.compile):
            plugins_without_phase.append("%s: %s" % (t.label, plugin.id))
        if plugin.id in all_plugins and all_plugins[plugin.id] != plugin:
            # This need a more robust error messaging.
            fail("has multiple plugins with the same id: %s." % plugin.id)
        all_plugins[plugin.id] = plugin

    if plugins_without_phase:
        fail("has plugin without a phase defined: %s" % plugins_without_phase)

    all_plugin_cfgs = {}
    cfgs_without_plugin = []
    for t in targets:
        if _KtPluginConfiguration not in t:
            continue
        cfg = t[_KtPluginConfiguration]
        if cfg.id not in all_plugins:
            cfgs_without_plugin.append("%s: %s" % (t.label, cfg.id))
        all_plugin_cfgs.setdefault(cfg.id, []).append(cfg)

    if cfgs_without_plugin:
        fail("has plugin configurations without corresponding plugins: %s" % cfgs_without_plugin)

    classpath = []
    data = []
    plugins = []
    for p in all_plugins.values():
        plugin_classpath = [p.classpath]
        plugin_options = list(p.options)
        plugin_data = getattr(p, "data", None)
        if plugin_data:
            data.append(plugin_data)
        if p.id in all_plugin_cfgs:
            cfg = p.merge_cfgs(p, all_plugin_cfgs[p.id])
            plugin_classpath.append(cfg.classpath)
            data.append(cfg.data)
            plugin_options.extend(cfg.options)

        phases = []
        if p.compile:
            phases.append("compile")
        if p.stubs:
            phases.append("stubs")

        plugins.append(struct(
            id = p.id,
            phases = phases,
            classpath = depset(transitive = plugin_classpath),
            options = plugin_options,
        ))
        classpath.extend(plugin_classpath)

    return struct(
        classpath = depset(transitive = classpath),
        data = depset(transitive = data),
        plugins = plugins,
    )

# INTERNAL ACTIONS #####################################################################################################

# The manifest attributes singlejar writes itself (src/tools/singlejar/output_jar.cc). The JAR File Specification
# also requires Manifest-Version as the first attribute.
_JAR_TOOL_MANIFEST_ATTRIBUTES = ["Manifest-Version", "Created-By"]

def _rule_manifest_attributes(ctx, rule_kind):
    """The manifest attributes the rules write into every jar they fold, as (name, value) pairs in writing order."""
    return [
        ("Target-Label", str(ctx.label)),
        ("Injecting-Rule-Kind", rule_kind),
    ]

def _manifest_lines(ctx, rule_attributes):
    """The manifest_lines of the target, each checked to be one `Name: value` line the rules and singlejar do not write.

    A `Multi-Release` value is `true` or `false`, the two values singlejar reads; it drops any other value silently.
    """
    reserved = rule_attributes + _JAR_TOOL_MANIFEST_ATTRIBUTES
    lines = getattr(ctx.attr, "manifest_lines", [])
    for line in lines:
        name, separator, value = line.partition(": ")
        if not name or not separator or not value or "\n" in line or "\r" in line:
            fail("manifest_lines entry %r is not one `Name: value` line" % line, attr = "manifest_lines")
        if name in reserved:
            fail("manifest_lines entry %r repeats the attribute %s, which the rules or the jar tool write" % (line, name), attr = "manifest_lines")
        if name == "Multi-Release" and value not in ["true", "false"]:
            fail("manifest_lines entry %r: Multi-Release takes `true` or `false`; singlejar drops any other value" % line, attr = "manifest_lines")
    return lines

def _fold_jars_action(ctx, rule_kind, toolchains, output_jar, input_jars, action_type = ""):
    """Set up an action to Fold the input jars into a normalized output jar."""
    args = ctx.actions.args()
    args.add_all([
        "--normalize",
        "--compression",
        "--exclude_build_data",
        "--add_missing_directories",
    ])

    # singlejar ignores the manifest of every input jar and writes one from these lines. The runtime jar takes the
    # lines of the target after the two attributes the rules write; the compile jar takes the two attributes only.
    rule_attributes = _rule_manifest_attributes(ctx, rule_kind)
    manifest_lines = ["%s: %s" % (name, value) for name, value in rule_attributes]
    if action_type == "Runtime":
        manifest_lines = manifest_lines + _manifest_lines(ctx, [name for name, _ in rule_attributes])
    args.add_all(["--deploy_manifest_lines"] + manifest_lines)
    args.add("--output", output_jar)
    args.add_all(input_jars, before_each = "--sources")
    ctx.actions.run(
        mnemonic = "KotlinFoldJars" + action_type,
        inputs = input_jars,
        outputs = [output_jar],
        executable = toolchains.java.single_jar,
        arguments = [args],
        # Bazel path maps an action whenever the key is present, even as "0", so add it only when enabled.
        execution_requirements = {"supports-path-mapping": "1"} if toolchains.kt.supports_path_mapping else {},
        progress_message = "Merging Kotlin output jar %%{label}%s from %d inputs" % (
            "" if not action_type else " (%s)" % action_type,
            len(input_jars),
        ),
        toolchain = _JAVA_TOOLCHAIN_TYPE,
    )

def _resourcejar_resource_specs(ctx, extra_resources = {}):
    """Builds singlejar `--resources` descriptors (`<fs_path>:<jar_entry>`)."""
    res_specs = []

    # Get the strip prefix from the File object if provided
    strip_prefix = None
    if ctx.file.resource_strip_prefix:
        file = ctx.file.resource_strip_prefix
        file_path = file.path

        # Assume that strip_prefix has the same root as the resources
        if ctx.files.resources and file.root.path != ctx.files.resources[0].root.path:
            # Strip prefix root mismatch
            file_path = file_path[len(file.root.path):]

        # The attribute can be specified either as a workspace-root-relative path (the
        # rules_java convention) or as a label to a directory inside the package. Both parse as a
        # package-relative label, so the first candidate will be either in "pkg/pkg/path" form,
        # or in "pkg/path" form.
        candidates = [file_path]
        if file_path.startswith(ctx.label.package + "/"):
            candidates.append(file_path[len(ctx.label.package) + 1:])

        if ctx.files.resources and file.root.path != ctx.files.resources[0].root.path:
            # Align the candidates with the resources' root.
            candidates = [ctx.files.resources[0].root.path + "/" + c for c in candidates]

        strip_prefix = candidates[0]
        for candidate in candidates:
            if ctx.files.resources and ctx.files.resources[0].path.startswith(candidate):
                strip_prefix = candidate
                break

    for f in ctx.files.resources:
        resource_path = f.path if strip_prefix else _resource_path_relative_to_root(f)
        target_path = _adjust_resources_path(resource_path, strip_prefix)
        if target_path[0] == "/":
            target_path = target_path[1:]

        # singlejar resource descriptor: <fs_path>:<jar_entry_path>
        res_specs.append("{f_path}:{target_path}".format(
            target_path = target_path,
            f_path = f.path,
        ))

    for key, value in extra_resources.items():
        target_path = _adjust_resources_path(value.short_path, ctx.label.package)
        if target_path[0] == "/":
            target_path = target_path[1:]
        res_specs.append("{res_path}:{target_path}".format(
            res_path = value.path,
            target_path = key,
        ))

    return res_specs

def _build_resourcejar_action(ctx, toolchains, extra_resources = {}):
    """Sets up an action to build a resource jar for the target being compiled.

    Args:
        ctx: rule context providing resources, label, and zipper executable.
        toolchains: the toolchains providing the single_jar executable.
        extra_resources: a dict of additional resources to include.

    Returns:
        The file resource jar file.
    """
    resources_jar_output = ctx.actions.declare_file(ctx.label.name + "-resources.jar")
    res_specs = _resourcejar_resource_specs(ctx, extra_resources)

    args = ctx.actions.args()
    args.add_all([
        "--normalize",
        "--compression",
        "--exclude_build_data",
        "--add_missing_directories",
    ])
    args.add("--output", resources_jar_output)

    args.add("--resources")
    args.add_all(res_specs)
    args.use_param_file("@%s", use_always = True)

    # use `shell` format to quote args containing whitespace
    args.set_param_file_format("shell")

    ctx.actions.run(
        mnemonic = "KotlinResourceJar",
        executable = toolchains.java.single_jar,
        inputs = ctx.files.resources + extra_resources.values(),
        outputs = [resources_jar_output],
        arguments = [args],
        progress_message = "Creating intermediate resource jar %{label}",
        toolchain = _JAVA_TOOLCHAIN_TYPE,
    )
    return resources_jar_output

def _run_merge_jdeps_action(ctx, toolchains, jdeps, outputs, deps, classpath_jars, associate_jars = depset(), ignore_jars = depset()):
    """Creates a Jdeps merger action invocation.

    ignore_jars are dropped from the merged jdeps. They are passed as paths only, not as inputs.
    """
    args = ctx.actions.args()
    args.set_param_file_format("multiline")
    args.use_param_file("--flagfile=%s", use_always = True)

    args.add("--target_label", ctx.label)

    for f, path in outputs.items():
        args.add("--" + f, path)

    args.add_all("--inputs", jdeps, omit_if_empty = True)
    args.add_all("--ignore_jars", ignore_jars, omit_if_empty = True)
    args.add("--report_unused_deps", toolchains.kt.experimental_report_unused_deps)

    mnemonic = "JdepsMerge"
    progress_message = "%s %%{label} { jdeps: %d }" % (
        mnemonic,
        len(jdeps),
    )

    inputs = depset(jdeps)
    if not toolchains.kt.experimental_report_unused_deps == "off":
        # For sandboxing to work, and for this action to be deterministic, the jars named in the merged jdeps need to
        # be passed as inputs. They can come from either the compile classpath or the direct dependency list.
        inputs = depset(
            jdeps,
            transitive = [
                classpath_jars,
                _java_infos_to_compile_jars(deps),
                associate_jars,
            ],
        )

    ctx.actions.run(
        mnemonic = mnemonic,
        inputs = inputs,
        tools = [toolchains.kt.jdeps_merger.files_to_run, toolchains.kt.jvm_stdlibs.compile_jars],
        outputs = [f for f in outputs.values()],
        executable = toolchains.kt.jdeps_merger.files_to_run.executable,
        execution_requirements = toolchains.kt.execution_requirements,
        arguments = [
            ctx.actions.args().add_all(toolchains.kt.builder_args),
            args,
        ],
        progress_message = progress_message,
        toolchain = _TOOLCHAIN_TYPE,
    )

def _run_kapt_builder_actions(
        ctx,
        rule_kind,
        toolchains,
        srcs,
        compile_deps,
        deps_artifacts,
        annotation_processors,
        transitive_runtime_jars,
        plugins):
    """Runs KAPT using the KotlinBuilder tool.

    Args:
        ctx: rule context to declare outputs and run actiona.
        rule_kind: kind of rule invoking KAPT.
        toolchains: resolved toolchains providing KotlinBuilder configuration.
        srcs: Kotlin and Java sources fed to the annotation processors.
        compile_deps: compile-time dependencies passed to the builder.
        deps_artifacts: jdeps passed to the builder.
        annotation_processors: annotation processors to run.
        transitive_runtime_jars: transitive runtime jars available to processors.
        plugins: compiler plugins to enable.

    Returns:
        A struct containing KAPT outputs
    """
    ap_generated_src_jar = ctx.actions.declare_file(ctx.label.name + "-kapt-gensrc.jar")
    kapt_generated_stub_jar = ctx.actions.declare_file(ctx.label.name + "-kapt-generated-stub.jar")
    kapt_generated_class_jar = ctx.actions.declare_file(ctx.label.name + "-kapt-generated-class.jar")

    _run_kt_builder_action(
        ctx = ctx,
        rule_kind = rule_kind,
        toolchains = toolchains,
        srcs = srcs,
        generated_src_jars = [],
        compile_deps = compile_deps,
        deps_artifacts = deps_artifacts,
        annotation_processors = annotation_processors,
        transitive_runtime_jars = transitive_runtime_jars,
        plugins = plugins,
        outputs = {
            "generated_java_srcjar": ap_generated_src_jar,
            "kapt_generated_class_jar": kapt_generated_class_jar,
            "kapt_generated_stub_jar": kapt_generated_stub_jar,
        },
        build_kotlin = False,
        mnemonic = "KotlinKapt",
    )

    return struct(
        ap_generated_src_jar = ap_generated_src_jar,
        kapt_generated_stub_jar = kapt_generated_stub_jar,
        kapt_generated_class_jar = kapt_generated_class_jar,
    )

def _run_ksp_builder_actions(
        ctx,
        toolchains,
        srcs,
        compile_deps,
        transitive_runtime_jars,
        ksp_options = {}):
    """Runs KSP2 via a dedicated KSP2 worker.

    The worker handles all staging, KSP2 execution, and output packaging internally.
    This eliminates tree artifacts and reduces the action count to a single action.

    Returns:
        A struct containing KSP outputs (two JAR files: sources and classes)
    """

    # Output JARs - the worker creates these directly
    ksp_generated_java_srcjar = ctx.actions.declare_file(ctx.label.name + "-ksp-gensrc.jar")
    ksp_generated_classes_jar = ctx.actions.declare_file(ctx.label.name + "-ksp-genclasses.jar")

    # Build arguments for KSP2 worker (flagfile format)
    args = ctx.actions.args()
    args.set_param_file_format("multiline")
    args.use_param_file("--flagfile=%s", use_always = True)

    args.add("--module_name", compile_deps.module_name)

    # Pass source files directly - worker will stage them internally
    all_source_files = srcs.kt + srcs.java
    if all_source_files:
        args.add_all("--sources", all_source_files)

    # Pass srcjars - worker will unpack them internally
    if srcs.src_jars:
        args.add_all("--source_jars", srcs.src_jars)

    # Output JAR paths
    args.add("--generated_sources_output", ksp_generated_java_srcjar.path)
    args.add("--generated_classes_output", ksp_generated_classes_jar.path)

    # Compiler settings
    args.add("--jvm_target", toolchains.kt.jvm_target)
    args.add("--language_version", toolchains.kt.language_version)
    args.add("--api_version", toolchains.kt.api_version)
    args.add("--jdk_home", toolchains.java_runtime.java_home)

    # Add libraries (classpath)
    if compile_deps.compile_jars:
        args.add_all("--libraries", compile_deps.compile_jars)

    # Collect KSP2 API JARs (needed by the worker to load KSP2 classes via reflection)
    ksp2_api_jars = depset(
        ctx.attr._ksp2_symbol_processing_api[JavaInfo].runtime_output_jars +
        ctx.attr._ksp2_symbol_processing_aa[JavaInfo].runtime_output_jars +
        ctx.attr._ksp2_symbol_processing_common_deps[JavaInfo].runtime_output_jars +
        ctx.attr._ksp2_kotlinx_coroutines[JavaInfo].runtime_output_jars,
    )

    # Get the KSP2 invoker JAR (contains Ksp2Invoker class loaded via reflection)
    ksp2_invoker_jars = toolchains.kt.ksp2_invoker[JavaInfo].runtime_output_jars

    # Add processor JARs - includes KSP2 API JARs, invoker JAR, and user processor JARs
    args.add_all("--processor_classpath", ksp2_invoker_jars)
    args.add_all("--processor_classpath", ksp2_api_jars)
    if transitive_runtime_jars:
        args.add_all("--processor_classpath", transitive_runtime_jars)

    # Pass KSP processor options as key=value pairs
    for key, value in ksp_options.items():
        args.add("--ksp_options", "%s=%s" % (key, value))

    # Toolchain-level KSP2 configuration
    if toolchains.kt.experimental_ksp2_psi_resolution:
        args.add("--experimental_psi_resolution", "true")

    # Run KSP2 via dedicated worker (separate from kotlinc worker)
    # Single action: staging + KSP2 + packaging all happen in the worker
    ctx.actions.run(
        mnemonic = "KotlinKsp2",
        inputs = depset(
            direct = all_source_files + srcs.src_jars + ksp2_invoker_jars,
            transitive = [
                compile_deps.compile_jars,
                transitive_runtime_jars,
                toolchains.java_runtime.files,
                ksp2_api_jars,
            ],
        ),
        tools = [
            toolchains.kt.ksp2.files_to_run,
            toolchains.kt.jvm_stdlibs.compile_jars,
        ],
        outputs = [ksp_generated_java_srcjar, ksp_generated_classes_jar],
        executable = toolchains.kt.ksp2.files_to_run.executable,
        execution_requirements = _utils.add_dicts(
            toolchains.kt.execution_requirements,
            {"worker-key-mnemonic": "KotlinKsp2"},
        ),
        arguments = [
            ctx.actions.args().add_all(toolchains.kt.builder_args),
            args,
        ],
        progress_message = "Running KSP2 for %{label}",
        toolchain = _TOOLCHAIN_TYPE,
    )

    return struct(
        ksp_generated_class_jar = ksp_generated_classes_jar,
        ksp_generated_src_jar = ksp_generated_java_srcjar,
    )

def btapi_runtime_worker_args(runtime):
    """The worker flags that carry a runtime to a Build Tools API compilation.

    Args:
        runtime: a BtapiRuntimeInfo.
    Returns:
        list of (flag, list of File) pairs: the classloader group and the internal compiler plugins,
        in the order the worker documents them.
    """
    return [
        ("--btapi_impl_classpath", btapi_runtime_classpath(runtime)),
        ("--internal_jvm_abi_gen_classpath", runtime.jvm_abi_gen),
        ("--internal_kapt_classpath", runtime.kapt),
        ("--internal_jdeps_gen_classpath", runtime.jdeps_gen),
    ]

# payload: the single args.add_all item, a struct(plugins = ...) carrying the list of compiler plugins
def _plugins_payload_to_json(payload):
    return _plugin_payload.plugins_payload_json(payload.plugins)

def _run_kt_builder_action(
        ctx,
        mnemonic,
        rule_kind,
        toolchains,
        srcs,
        generated_src_jars,
        compile_deps,
        deps_artifacts,
        annotation_processors,
        transitive_runtime_jars,
        plugins,
        outputs,
        build_kotlin = True):
    """Creates a KotlinBuilder action invocation."""
    if not mnemonic:
        fail("Error: A `mnemonic` must be provided for every invocation of `_run_kt_builder_action`!")

    kotlinc_options = ctx.attr.kotlinc_opts[KotlincOptions] if ctx.attr.kotlinc_opts else toolchains.kt.kotlinc_options
    javac_options = ctx.attr.javac_opts[JavacOptions] if ctx.attr.javac_opts else toolchains.kt.javac_options

    args = _utils.init_args(ctx, rule_kind, compile_deps.module_name, kotlinc_options)

    for f, path in outputs.items():
        args.add("--" + f, path)

    experimental_preserve_declaration_order = toolchains.kt.experimental_preserve_declaration_order
    if "kt_experimental_preserve_declaration_order_in_abi_plugin_incompatible" in ctx.attr.tags:
        experimental_preserve_declaration_order = False

    experimental_remove_data_class_copy_if_constructor_is_private = toolchains.kt.experimental_remove_data_class_copy_if_constructor_is_private
    if "kt_experimental_remove_data_class_copy_if_constructor_is_private_in_abi_plugin_incompatible" in ctx.attr.tags:
        experimental_remove_data_class_copy_if_constructor_is_private = False

    # treat_internal_as_private only takes effect when private classes are removed from the abi
    # jar: internals are reclassified as private and then stripped by the private-removal pass.
    # A toolchain that enables the former without the latter is misconfigured, so fail loudly.
    # The per-target tag case (a target opting out of remove_private) is handled gracefully below
    # by disabling treat_internal for that target instead of breaking the build.
    if toolchains.kt.experimental_treat_internal_as_private_in_abi_jars and not toolchains.kt.experimental_remove_private_classes_in_abi_jars:
        fail(
            "experimental_treat_internal_as_private_in_abi_jars without experimental_remove_private_classes_in_abi_jars is invalid." +
            "\nTo remove internal symbols from kotlin abi jars ensure experimental_remove_private_classes_in_abi_jars " +
            "and experimental_treat_internal_as_private_in_abi_jars are both enabled in define_kt_toolchain.",
        )

    experimental_remove_private_classes_in_abi_jars = toolchains.kt.experimental_remove_private_classes_in_abi_jars
    if "kt_remove_private_classes_in_abi_plugin_incompatible" in ctx.attr.tags:
        experimental_remove_private_classes_in_abi_jars = False

    experimental_treat_internal_as_private_in_abi_jars = toolchains.kt.experimental_treat_internal_as_private_in_abi_jars
    if "kt_treat_internal_as_private_in_abi_plugin_incompatible" in ctx.attr.tags or not experimental_remove_private_classes_in_abi_jars:
        experimental_treat_internal_as_private_in_abi_jars = False

    # Unwrap kotlinc_options/javac_options options or default to the ones being provided by the toolchain
    args.add_all("--kotlin_passthrough_flags", kotlinc_options_to_flags(kotlinc_options))
    args.add_all("--javacopts", javac_options_to_flags(javac_options))

    # Associates contribute their own jars to the classpath, and which flavor (compile jar or class
    # jar) depends on the toolchain, see associates.bzl. Declare exactly the jars that ended up on
    # the classpath, otherwise strict deps reports the associate as an undeclared direct dependency
    # and it cannot be fixed by the user: an associate is not allowed to also be in deps.
    args.add_all(
        "--direct_dependencies",
        depset(transitive = [
            _java_infos_to_compile_jars(compile_deps.deps),
            compile_deps.associate_jars,
        ]),
    )
    args.add("--strict_kotlin_deps", toolchains.kt.experimental_strict_kotlin_deps)
    args.add_all("--classpath", compile_deps.compile_jars)
    args.add("--reduced_classpath_mode", toolchains.kt.experimental_reduce_classpath_mode)

    # These jvm-abi-gen plugin options all default to false, so only pass them when enabled to
    # avoid emitting args that don't change the underlying behavior. See the option defaults in:
    # https://github.com/JetBrains/kotlin/blob/v2.4.0/plugins/jvm-abi-gen/src/org/jetbrains/kotlin/jvm/abi/JvmAbiCommandLineProcessor.kt
    if experimental_treat_internal_as_private_in_abi_jars:
        args.add("--treat_internal_as_private_in_abi_jar", "true")
    if experimental_remove_private_classes_in_abi_jars:
        args.add("--remove_private_classes_in_abi_jar", "true")
    if experimental_preserve_declaration_order:
        args.add("--preserve_declaration_order", "true")
    if experimental_remove_data_class_copy_if_constructor_is_private:
        args.add("--remove_data_class_copy_if_constructor_is_private", "true")

    # Pass Build Tools API compilation runtime flags: the worker builds an isolated compiler classloader
    # from these toolchain-supplied jars (cached per distinct jar set), plus the internal compiler
    # plugins matching that runtime's dialect. Relevant to Build Tools API actions only, legacy invocation's action inputs are unchanged.
    btapi_runtime_inputs = []
    if toolchains.kt.experimental_build_tools_api:
        for flag, runtime_files in btapi_runtime_worker_args(toolchains.kt.btapi_runtime):
            args.add_all(flag, runtime_files)
            btapi_runtime_inputs.extend(runtime_files)

    args.add_all("--sources", srcs.all_srcs, omit_if_empty = True)
    args.add_all("--source_jars", srcs.src_jars + generated_src_jars, omit_if_empty = True)
    args.add_all("--deps_artifacts", deps_artifacts, omit_if_empty = True)
    args.add_all("--kotlin_friend_paths", compile_deps.associate_jars, omit_if_empty = True)
    args.add("--instrument_coverage", ctx.coverage_instrumented() and not _is_kover_enabled(ctx))

    # Collect and prepare plugin descriptor for the worker.
    args.add_all(
        "--processors",
        annotation_processors,
        map_each = _plugin_mappers.kt_plugin_to_processor,
        omit_if_empty = True,
        uniquify = True,
    )

    args.add_all(
        "--processorpath",
        annotation_processors,
        map_each = _plugin_mappers.kt_plugin_to_processorpath,
        omit_if_empty = True,
        uniquify = True,
    )

    # Using 'args.add_all' with a map_each callback instead of 'args.add' allows the json payload
    # to be computed lazily during command line expansion, when the PathMapper, if any, is
    # installed (e.g. with --experimental_output_paths=strip). This ensures the computed payload
    # contains correctly mapped paths.
    args.add_all(
        "--plugins_payload",
        [struct(plugins = plugins.plugins)],
        map_each = _plugins_payload_to_json,
    )

    if not "kt_remove_debug_info_in_abi_plugin_incompatible" in ctx.attr.tags and toolchains.kt.experimental_remove_debug_info_in_abi_jars == True:
        args.add("--remove_debug_info_in_abi_jar", "true")

    args.add("--build_kotlin", build_kotlin)

    progress_message = "%s %%{label} { kt: %d, java: %d, srcjars: %d } for %s" % (
        mnemonic,
        len(srcs.kt),
        len(srcs.java),
        len(srcs.src_jars),
        ctx.var.get("TARGET_CPU", "UNKNOWN CPU"),
    )

    ctx.actions.run(
        mnemonic = mnemonic,
        inputs = depset(
            srcs.all_srcs + srcs.src_jars + generated_src_jars + btapi_runtime_inputs,
            transitive = [
                compile_deps.associate_jars,
                compile_deps.compile_jars,
                transitive_runtime_jars,
                deps_artifacts,
                plugins.classpath,
                plugins.data,
            ],
        ),
        tools = [
            toolchains.kt.kotlinbuilder.files_to_run,
            toolchains.kt.kotlin_home.files_to_run,
        ],
        outputs = [f for f in outputs.values()],
        executable = toolchains.kt.kotlinbuilder.files_to_run.executable,
        execution_requirements = _utils.add_dicts(
            toolchains.kt.execution_requirements,
            {"worker-key-mnemonic": mnemonic},
        ),
        arguments = [ctx.actions.args().add_all(toolchains.kt.builder_args), args],
        progress_message = progress_message,
        env = {
            "LC_CTYPE": "en_US.UTF-8",  # For Java source files
        },
        toolchain = _TOOLCHAIN_TYPE,
    )

# MAIN ACTIONS #########################################################################################################

def _kt_jvm_produce_output_jar_actions(
        ctx,
        rule_kind,
        compile_deps,
        outputs,
        extra_resources = {}):
    """Runs the prepare->kapt->ksp->remaining-compile pipeline once; returns struct(java, kt) for the caller to transform."""
    prep = _prepare_compile_inputs(
        ctx,
        rule_kind,
        compile_deps = compile_deps,
        outputs = outputs,
        extra_resources = extra_resources,
    )
    kapt_result = _phase_kapt(prep)
    ksp_result = _phase_ksp(prep)
    return _run_remaining_compile(prep, kapt_result, ksp_result)

def _is_active(srcs, ctx, extra_resources = {}):
    """True iff the rule has any compile-worthy inputs (srcs, resources, resource_jars, extra_resources)."""
    return bool(srcs.all_srcs or srcs.src_jars or ctx.files.resources or extra_resources or ctx.files.resource_jars)

def _is_export_only_inactive(ctx):
    """True iff an export-only rule_kind has no srcs/resources/resource_jars; shared by the prep and compile gates so they can't disagree."""
    return not _is_active(_partitioned_srcs(ctx.files.srcs), ctx)

def _export_only_empty_prep():
    """Stub `prep` for an inactive export-only rule; sets every field phases read unconditionally."""
    return struct(has_kt_sources = False, annotation_processors = [], ksp_annotation_processors = [])

def _prepare_compile_inputs(
        ctx,
        rule_kind,
        compile_deps = None,
        outputs = None,
        extra_resources = {}):
    """Resolves shared compile inputs once into the immutable `prep` struct consumed by the KAPT/KSP/remaining-compile phases."""
    toolchains = _compiler_toolchains(ctx)
    srcs = _partitioned_srcs(ctx.files.srcs)

    if compile_deps == None:
        deps = getattr(ctx.attr, "deps", [])
        associates = getattr(ctx.attr, "associates", [])
        _fail_if_invalid_associate_deps(associates, deps)
        compile_deps = _jvm_deps_utils.jvm_deps(
            ctx,
            toolchains = toolchains,
            associate_deps = associates,
            deps = deps,
            exports = getattr(ctx.attr, "exports", []),
            runtime_deps = getattr(ctx.attr, "runtime_deps", []),
        )

    if outputs == None:
        outputs = struct(jar = ctx.outputs.jar, srcjar = ctx.outputs.srcjar)

    annotation_processors = _plugin_mappers.targets_to_annotation_processors(ctx.attr.plugins + ctx.attr.deps)
    ksp_annotation_processors = _plugin_mappers.targets_to_ksp_annotation_processors(ctx.attr.plugins + ctx.attr.deps)
    ksp_options = _plugin_mappers.targets_to_ksp_options(ctx.attr.plugins + ctx.attr.deps)
    transitive_runtime_jars = _plugin_mappers.targets_to_transitive_runtime_jars(ctx.attr.plugins + ctx.attr.deps)
    ksp_transitive_runtime_jars = _plugin_mappers.targets_to_ksp_transitive_runtime_jars(ctx.attr.plugins + ctx.attr.deps)
    plugins = _new_plugins_from(ctx.attr.plugins + _exported_plugins(deps = ctx.attr.deps))

    deps_artifacts = _deps_artifacts(toolchains, ctx.attr.deps + ctx.attr.associates)

    has_kt_sources = bool(srcs.kt or srcs.src_jars)

    return struct(
        ctx = ctx,
        rule_kind = rule_kind,
        toolchains = toolchains,
        srcs = srcs,
        compile_deps = compile_deps,
        deps_artifacts = deps_artifacts,
        annotation_processors = annotation_processors,
        ksp_annotation_processors = ksp_annotation_processors,
        ksp_options = ksp_options,
        transitive_runtime_jars = transitive_runtime_jars,
        ksp_transitive_runtime_jars = ksp_transitive_runtime_jars,
        plugins = plugins,
        outputs = outputs,
        extra_resources = extra_resources,
        has_kt_sources = has_kt_sources,
    )

def _phase_ksp(prep):
    """Runs the KSP compile phase; returns struct(ksp_generated_src_jar, ksp_generated_class_jar), fields None (not omitted) when inactive."""
    if not (prep.has_kt_sources and prep.ksp_annotation_processors):
        return struct(
            ksp_generated_src_jar = None,
            ksp_generated_class_jar = None,
        )
    ksp_outputs = _run_ksp_builder_actions(
        prep.ctx,
        toolchains = prep.toolchains,
        srcs = prep.srcs,
        compile_deps = prep.compile_deps,
        transitive_runtime_jars = prep.ksp_transitive_runtime_jars,
        ksp_options = prep.ksp_options,
    )
    return struct(
        ksp_generated_src_jar = ksp_outputs.ksp_generated_src_jar,
        ksp_generated_class_jar = ksp_outputs.ksp_generated_class_jar,
    )

def _phase_kapt(prep):
    """Runs the KAPT compile phase; returns struct(ap_generated_src_jar, kapt_generated_stub_jar, kapt_generated_class_jar), fields None when inactive."""
    if not (prep.has_kt_sources and prep.annotation_processors):
        return struct(
            ap_generated_src_jar = None,
            kapt_generated_stub_jar = None,
            kapt_generated_class_jar = None,
        )
    kapt_outputs = _run_kapt_builder_actions(
        prep.ctx,
        rule_kind = prep.rule_kind,
        toolchains = prep.toolchains,
        srcs = prep.srcs,
        compile_deps = prep.compile_deps,
        deps_artifacts = prep.deps_artifacts,
        annotation_processors = prep.annotation_processors,
        transitive_runtime_jars = prep.transitive_runtime_jars,
        plugins = prep.plugins,
    )
    return struct(
        ap_generated_src_jar = kapt_outputs.ap_generated_src_jar,
        kapt_generated_stub_jar = kapt_outputs.kapt_generated_stub_jar,
        kapt_generated_class_jar = kapt_outputs.kapt_generated_class_jar,
    )

def _run_remaining_compile(prep, kapt_result, ksp_result):
    """Runs builder actions, jar folds, and provider assembly after KAPT/KSP (KAPT output ordered before KSP); returns struct(java, instrumented_files, kt)."""
    ctx = prep.ctx
    rule_kind = prep.rule_kind
    toolchains = prep.toolchains
    srcs = prep.srcs
    compile_deps = prep.compile_deps
    deps_artifacts = prep.deps_artifacts
    annotation_processors = prep.annotation_processors
    ksp_annotation_processors = prep.ksp_annotation_processors
    transitive_runtime_jars = prep.transitive_runtime_jars
    plugins = prep.plugins
    compile_jar = ctx.actions.declare_file(ctx.label.name + ".abi.jar")
    output_jdeps = None
    if toolchains.kt.jvm_emit_jdeps:
        output_jdeps = ctx.actions.declare_file(ctx.label.name + ".jdeps")
    outputs = prep.outputs
    extra_resources = prep.extra_resources
    has_kt_sources = prep.has_kt_sources

    # Fresh, stage-owned lists -- never append to a caller-owned list; kapt's class jar precedes ksp's.
    generated_kapt_src_jars = [kapt_result.ap_generated_src_jar] if kapt_result.ap_generated_src_jar else []
    kt_stubs_for_java = [JavaInfo(
        compile_jar = kapt_result.kapt_generated_stub_jar,
        output_jar = kapt_result.kapt_generated_stub_jar,
        neverlink = True,
    )] if kapt_result.kapt_generated_stub_jar else []
    kapt_out = [kapt_result.kapt_generated_class_jar] if kapt_result.kapt_generated_class_jar else []

    generated_ksp_src_jars = [ksp_result.ksp_generated_src_jar] if ksp_result.ksp_generated_src_jar else []
    ksp_out = [ksp_result.ksp_generated_class_jar] if ksp_result.ksp_generated_class_jar else []
    ksp_generated_src_jar = ksp_result.ksp_generated_src_jar

    compile_jars = []
    output_jars = kapt_out + ksp_out

    compilation_outputs = []
    ap_generated_src_jar = None

    # Build Kotlin
    kt_runtime_jar = None
    if has_kt_sources:
        kt_runtime_jar = ctx.actions.declare_file(ctx.label.name + "-kt.jar")
        if not "kt_abi_plugin_incompatible" in ctx.attr.tags and toolchains.kt.experimental_use_abi_jars == True:
            kt_compile_jar = ctx.actions.declare_file(ctx.label.name + "-kt.abi.jar")
            kt_action_outputs = {
                "abi_jar": kt_compile_jar,
                "output": kt_runtime_jar,
            }
        else:
            kt_compile_jar = kt_runtime_jar
            kt_action_outputs = {
                "output": kt_runtime_jar,
            }

        kt_jdeps = None
        if toolchains.kt.jvm_emit_jdeps:
            kt_jdeps = ctx.actions.declare_file(ctx.label.name + "-kt.jdeps")
            kt_action_outputs["kotlin_output_jdeps"] = kt_jdeps

        _run_kt_builder_action(
            ctx = ctx,
            rule_kind = rule_kind,
            toolchains = toolchains,
            srcs = srcs,
            generated_src_jars = generated_kapt_src_jars + generated_ksp_src_jars,
            compile_deps = compile_deps,
            deps_artifacts = deps_artifacts,
            annotation_processors = [],
            transitive_runtime_jars = transitive_runtime_jars,
            plugins = plugins,
            outputs = kt_action_outputs,
            build_kotlin = True,
            mnemonic = "KotlinCompile",
        )

        compile_jars.append(kt_compile_jar)
        output_jars.append(kt_runtime_jar)

        # Only output metadata is consumed below. The public JavaInfo, including
        # all transitive dependencies, is assembled around the final merged jar.
        compilation_outputs.append(struct(
            jdeps = kt_jdeps,
            class_jar = kt_runtime_jar,
        ))

    # Build Java
    # If there is Java source or KAPT/KSP generated Java source compile that Java and fold it into
    # the final ABI jar. Otherwise just use the KT ABI jar as final ABI jar.
    ksp_generated_java_src_jars = generated_ksp_src_jars and is_ksp_processor_generating_java(ctx.attr.plugins)
    if srcs.java or generated_kapt_src_jars or srcs.src_jars or ksp_generated_java_src_jars:
        if has_kt_sources and (not annotation_processors or not srcs.kt):
            # The Java half needs the full Kotlin output. Kotlin-only targets
            # have no consumer for this JavaInfo.
            kt_stubs_for_java.append(JavaInfo(compile_jar = kt_runtime_jar, output_jar = kt_runtime_jar, neverlink = True))

        javac_options = ctx.attr.javac_opts[JavacOptions] if ctx.attr.javac_opts else toolchains.kt.javac_options
        javac_opts = []

        # Kotlin takes care of annotation processing. Note that JavaBuilder "discovers"
        # annotation processors in `deps` also.
        if len(srcs.kt) > 0 and not javac_options.no_proc:
            javac_opts.append("-proc:none")

        # The Kotlin compiler reads .kt sources as hard-coded UTF-8
        # Compile java half of a mixed target accordingly.
        javac_opts.extend(["-encoding", "UTF-8"])

        # Compile the Java half for the same effective jvm_target, the kotlin part is compiled for.
        kotlinc_options = ctx.attr.kotlinc_opts[KotlincOptions] if ctx.attr.kotlinc_opts else toolchains.kt.kotlinc_options
        jvm_target = kotlinc_options.jvm_target if (kotlinc_options and kotlinc_options.jvm_target) else toolchains.kt.jvm_target
        if jvm_target:
            if toolchains.kt.experimental_build_tools_api:
                # For BTA compiler, when linking against a platform different from the compiler's own JVM,
                # use --release flag to ensure the JDK API version corresponds to selected jvmTarget.
                javac_opts.extend(_utils.javac_jvm_target_flags(jvm_target, toolchains.java.java_runtime.version))
            else:
                javac_opts.extend(_utils.javac_jvm_target_flags(jvm_target))

        # JavaBuilder gives later --release/-source/-target flags precedence. Keep explicit javac
        # options after the flags derived from the Kotlin target so an explicit release is honored.
        javac_opts.extend(javac_options_to_flags(javac_options))
        javac_opts.extend([
            flag
            for plugin in ctx.attr.plugins
            if JavacOptions in plugin
            for flag in javac_options_to_flags(plugin[JavacOptions])
        ])

        # Compile the Java half with the same warning mode as the kotlin part, unless the javac
        # options (or a plugin's) already set one: a single `warn` value governs the whole target.
        # A per-diagnostic level in `x_warning_level` limits the derivation, because javac has no
        # equivalent of `-Xwarning-level`. A diagnostic kept at `warning` or `disabled` under
        # `warn = "error"` must not turn every javac warning into an error, and a diagnostic raised
        # to `warning` or `error` under `warn = "off"` must not silence every javac warning.
        if "-nowarn" not in javac_opts and "-Werror" not in javac_opts:
            kotlinc_warn = getattr(kotlinc_options, "warn", None) if kotlinc_options else None
            warning_levels = (getattr(kotlinc_options, "x_warning_level", None) if kotlinc_options else None) or {}
            levels = warning_levels.values()
            if kotlinc_warn == "off" and "error" not in levels and "warning" not in levels:
                javac_opts.append("-nowarn")
            elif kotlinc_warn == "error" and "warning" not in levels and "disabled" not in levels:
                javac_opts.append("-Werror")

        java_info = java_common.compile(
            ctx,
            source_files = srcs.java,
            source_jars = generated_kapt_src_jars + srcs.src_jars + (generated_ksp_src_jars if ksp_generated_java_src_jars else []),
            output = ctx.actions.declare_file(ctx.label.name + "-java.jar"),
            deps = compile_deps.java_deps + kt_stubs_for_java + [p[JavaInfo] for p in ctx.attr.plugins if JavaInfo in p],
            java_toolchain = toolchains.java,
            plugins = _plugin_mappers.targets_to_annotation_processors_java_plugin_info(ctx.attr.plugins) + [ctx.attr._java_plugins[JavaPluginInfo]],
            javac_opts = javac_opts,
            neverlink = getattr(ctx.attr, "neverlink", False),
            strict_deps = toolchains.kt.experimental_strict_kotlin_deps,
        )
        ap_generated_src_jar = java_info.annotation_processing.source_jar
        java_outputs = java_info.java_outputs if hasattr(java_info, "java_outputs") else java_info.outputs.jars
        compile_jars = compile_jars + [
            jars.ijar
            for jars in java_outputs
        ]
        output_jars = output_jars + [
            jars.class_jar
            for jars in java_outputs
        ]
        compilation_outputs.extend([
            struct(jdeps = output.jdeps, class_jar = output.class_jar)
            for output in java_outputs
        ])

    # Merge ABI jars into final compile jar.
    _fold_jars_action(
        ctx,
        rule_kind = rule_kind,
        toolchains = toolchains,
        output_jar = compile_jar,
        action_type = "Abi",
        input_jars = compile_jars,
    )

    if toolchains.kt.jvm_emit_jdeps:
        jdeps = []
        for output in compilation_outputs:
            if output.jdeps:
                jdeps.append(output.jdeps)

        if jdeps:
            _run_merge_jdeps_action(
                ctx = ctx,
                toolchains = toolchains,
                jdeps = jdeps,
                deps = compile_deps.deps,
                associate_jars = compile_deps.associate_jars,
                outputs = {"output": output_jdeps},
                classpath_jars = compile_deps.compile_jars,
                # The Java half compiles against the kapt stub jar or the Kotlin output jar, so its
                # jdeps names them. They hold this target's own classes, not dependencies.
                ignore_jars = _java_infos_to_compile_jars(kt_stubs_for_java),
            )
        else:
            ctx.actions.symlink(
                output = output_jdeps,
                target_file = toolchains.kt.empty_jdeps,
            )

    # A target without sources has no compilation output, and no annotation processor runs for it.
    annotation_processing = None
    if compilation_outputs and (annotation_processors or ksp_annotation_processors):
        is_ksp = (ksp_annotation_processors != None)
        processor = ksp_annotation_processors if is_ksp else annotation_processors
        gen_jar = ksp_generated_src_jar if is_ksp else ap_generated_src_jar
        annotation_processing = _create_annotation_processing(
            annotation_processors = processor,
            ap_class_jar = compilation_outputs[0].class_jar,
            ap_source_jar = gen_jar,
        )

    generated_src_jars = generated_kapt_src_jars + generated_ksp_src_jars

    # If this rule has any resources declared setup a singlejar action to turn them into a jar.
    if len(ctx.files.resources) + len(extra_resources) > 0:
        output_jars.append(_build_resourcejar_action(ctx, toolchains, extra_resources))
    output_jars.extend(ctx.files.resource_jars)

    # Merge outputs into final runtime jar.
    output_jar = outputs.jar
    _fold_jars_action(
        ctx,
        rule_kind = rule_kind,
        toolchains = toolchains,
        output_jar = output_jar,
        action_type = "Runtime",
        input_jars = output_jars,
    )

    source_jar = java_common.pack_sources(
        ctx.actions,
        output_source_jar = outputs.srcjar,
        sources = srcs.kt + srcs.java,
        source_jars = srcs.src_jars + generated_src_jars,
        java_toolchain = toolchains.java,
    )

    generated_source_jar = java_common.pack_sources(
        ctx.actions,
        output_source_jar = ctx.actions.declare_file(ctx.label.name + "-gensrc.jar"),
        source_jars = generated_src_jars,
        java_toolchain = toolchains.java,
    ) if generated_src_jars else None

    generated_class_jar = None
    if annotation_processing:
        generated_class_jar = annotation_processing.class_jar

    java_info = JavaInfo(
        output_jar = output_jar,
        compile_jar = compile_jar,
        source_jar = source_jar,
        jdeps = output_jdeps,
        deps = compile_deps.deps,
        runtime_deps = compile_deps.runtime_deps,
        exports = compile_deps.exports,
        neverlink = getattr(ctx.attr, "neverlink", False),
        generated_source_jar = generated_source_jar,
        generated_class_jar = generated_class_jar,
    )

    instrumented_files = coverage_common.instrumented_files_info(
        ctx,
        source_attributes = ["srcs"],
        dependency_attributes = ["associates", "deps", "exports", "runtime_deps", "data"],
        extensions = ["kt", "java"],
        metadata_files = [output_jar] if ctx.coverage_instrumented() and _is_kover_enabled(ctx) else [],
    )

    return struct(
        java = java_info,
        instrumented_files = instrumented_files,
        kt = _KtJvmInfo(
            srcs = ctx.files.srcs,
            module_name = compile_deps.module_name,
            module_jars = compile_deps.associate_jars,
            language_version = toolchains.kt.api_version,
            exported_compiler_plugins = _collect_plugins_for_export(
                getattr(ctx.attr, "exported_compiler_plugins", []),
                getattr(ctx.attr, "exports", []),
            ),
            # intellij aspect needs this.
            outputs = struct(
                jdeps = output_jdeps,
                jars = [struct(
                    class_jar = output_jar,
                    ijar = compile_jar,
                    source_jars = [source_jar],
                )],
            ),
            transitive_compile_time_jars = java_info.transitive_compile_time_jars,
            transitive_source_jars = java_info.transitive_source_jars,
            annotation_processing = annotation_processing,
            additional_generated_source_jars = generated_src_jars,
            all_output_jars = output_jars,
        ),
    )

def _create_annotation_processing(annotation_processors, ap_class_jar, ap_source_jar):
    """Creates the annotation_processing field for Kt to match what JavaInfo

    The Bazel Plugin IDE logic is based on this assumption in order to locate the Annotation
    Processor generated source code.

    See https://docs.bazel.build/versions/master/skylark/lib/JavaInfo.html#annotation_processing
    """
    if annotation_processors:
        return struct(
            enabled = True,
            class_jar = ap_class_jar,
            source_jar = ap_source_jar,
        )
    return None

def _export_only_providers(ctx, actions, attr, outputs):
    """_export_only_providers creates a series of forwarding providers without compilation overhead.

    Args:
        ctx: kt_compiler_ctx
        actions: invoking rule actions,
        attr: kt_compiler_attributes,
        outputs: kt_compiler_outputs

    Returns:
        kt_compiler_result
    """
    toolchains = _compiler_toolchains(ctx)

    # satisfy the outputs requirement. should never execute during normal compilation.
    actions.symlink(
        output = outputs.jar,
        target_file = toolchains.kt.empty_jar,
    )

    actions.symlink(
        output = outputs.srcjar,
        target_file = toolchains.kt.empty_jar,
    )

    output_jdeps = None
    if toolchains.kt.jvm_emit_jdeps:
        output_jdeps = ctx.actions.declare_file(ctx.label.name + ".jdeps")
        actions.symlink(
            output = output_jdeps,
            target_file = toolchains.kt.empty_jdeps,
        )

    java = JavaInfo(
        output_jar = toolchains.kt.empty_jar,
        compile_jar = toolchains.kt.empty_jar,
        deps = [_java_info(d) for d in attr.deps],
        exports = [_java_info(d) for d in getattr(attr, "exports", [])],
        runtime_deps = [_java_info(d) for d in getattr(attr, "runtime_deps", [])],
        neverlink = getattr(attr, "neverlink", False),
        jdeps = output_jdeps,
    )

    return struct(
        java = java,
        kt = _KtJvmInfo(
            # Inherit module_name from associates, so an srcs-less target with `associates` shares their module
            # instead of label-deriving a different name. Falls back to the label-derived name when there are no associates.
            module_name = _associate_utils.get_associates(
                ctx,
                toolchains = toolchains,
                associates = getattr(attr, "associates", []),
            ).module_name,
            module_jars = [],
            language_version = toolchains.kt.api_version,
            exported_compiler_plugins = _collect_plugins_for_export(
                getattr(attr, "exported_compiler_plugins", []),
                getattr(attr, "exports", []),
            ),
        ),
        instrumented_files = coverage_common.instrumented_files_info(
            ctx,
            source_attributes = ["srcs"],
            dependency_attributes = ["associates", "deps", "exports", "runtime_deps", "data"],
            extensions = ["kt", "java"],
        ),
    )

compile = struct(
    compiler_toolchains = _compiler_toolchains,
    verify_associates_not_duplicated_in_deps = _fail_if_invalid_associate_deps,
    export_only_providers = _export_only_providers,
    kt_jvm_produce_output_jar_actions = _kt_jvm_produce_output_jar_actions,
    prepare_compile_inputs = _prepare_compile_inputs,
    is_export_only_inactive = _is_export_only_inactive,
    export_only_empty_prep = _export_only_empty_prep,
    phase_kapt = _phase_kapt,
    phase_ksp = _phase_ksp,
    run_remaining_compile = _run_remaining_compile,
)
