def _phase_to_proto_enum_name(phase):
    if phase == "compile":
        return "PLUGIN_PHASE_COMPILE"
    if phase == "stubs":
        return "PLUGIN_PHASE_STUBS"
    fail("Unknown compiler plugin phase: %s" % phase)

def _option_to_json(option):
    parts = getattr(option, "segments", [])
    result = {"key": option.key, "value": option.value}
    if parts:
        segments = []
        mapped = False
        for part in parts:
            if type(part) == "string":
                segments.append({"literal": part})
            else:
                path = part.file.path if part.file else part.path
                segments.append({"path": path})
                mapped = mapped or path != part.path
        result["segments"] = segments

        # Keep Bazel's original spelling unless Args mapped a generated file.
        if mapped:
            result["value"] = "".join([s.get("literal", s.get("path")) for s in segments])
    return result

def _plugin_to_json(plugin):
    return {
        "classpath": [entry.path for entry in plugin.classpath.to_list()],
        "id": plugin.id,
        "options": [_option_to_json(option) for option in plugin.options],
        "phases": [_phase_to_proto_enum_name(phase) for phase in plugin.phases],
    }

def _plugins_payload_json(plugins):
    return json.encode({
        "plugins": [_plugin_to_json(plugin) for plugin in plugins],
    })

plugin_payload = struct(
    plugins_payload_json = _plugins_payload_json,
)
