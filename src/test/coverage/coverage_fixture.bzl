"""Build a target with JaCoCo coverage during an ordinary bazel test."""

def _coverage_settings(_settings, _attr):
    return {
        "//command_line_option:collect_code_coverage": True,
        "//command_line_option:instrumentation_filter": "^//src/test/coverage[/:]",
    }

_coverage = transition(
    implementation = _coverage_settings,
    inputs = [],
    outputs = [
        "//command_line_option:collect_code_coverage",
        "//command_line_option:instrumentation_filter",
    ],
)

def _fixture_impl(ctx):
    return [DefaultInfo(files = depset(transitive = [
        target[DefaultInfo].files
        for target in ctx.attr.targets
    ]))]

coverage_fixture = rule(
    implementation = _fixture_impl,
    attrs = {
        "targets": attr.label_list(cfg = _coverage, mandatory = True),
        "_allowlist_function_transition": attr.label(default = "@bazel_tools//tools/allowlists/function_transition_allowlist"),
    },
)
