# Copyright 2026 The Bazel Authors. All rights reserved.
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
"""Selects the UTF-8 locale for the Kotlin compiler's execution platform."""

Utf8EnvironmentInfo = provider(fields = {"environment": "Environment for UTF-8 JVM paths."})

def _utf8_environment_impl(ctx):
    macos = ctx.target_platform_has_constraint(ctx.attr._macos[platform_common.ConstraintValueInfo])
    return [Utf8EnvironmentInfo(environment = {
        "LC_CTYPE": "en_US.UTF-8" if macos else "C.UTF-8",
    })]

utf8_environment = rule(
    implementation = _utf8_environment_impl,
    attrs = {
        "_macos": attr.label(default = "@platforms//os:macos"),
    },
)
