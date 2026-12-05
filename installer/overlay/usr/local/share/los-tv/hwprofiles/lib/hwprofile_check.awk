# hwprofile_check.awk - validate a los-tv.hwprofile/1 document.
#
# Usage: awk -f hwjson.awk -f hwprofile_check.awk FILE
#
# Output (TAB-separated), designed for POSIX sh consumers:
#   ERROR<TAB>message                one line per validation error
#   STATUS<TAB>ok|error
#   ID/VERSION/PRIORITY/KERNEL_ABI/BASE_MIN/BASE_MAX/ARCH<TAB>value
#   MATCH_ALL/MATCH_ANY/MATCH_NONE<TAB>capability
#   CAP<TAB>capability
#   HAL<TAB>key<TAB>value
#   DISPLAY_PREFERRED<TAB>mode
#   QUIRK<TAB>value
#   WARNING<TAB>value
#   CONFLICT<TAB>id
#   ACTION_COUNT<TAB>n
#   ACTION<TAB>index<TAB>type<TAB>phase<TAB>field1<TAB>value1[<TAB>field2<TAB>value2]
#
# Exit: 0 valid, 1 schema/semantic errors, 3 invalid JSON.

BEGIN {
    DUMP = 0
    ERRORS = 0
    ACTION_TYPES = "setprop start stop modprobe mount-pack set-display-mode"
    ACTION_PHASES = "early runtime"
    FORBIDDEN = "exec command script shell run argv system popen"
}

END {
    parse_document()
    if (ERR) {
        print "ERROR\tinvalid JSON: " ERRMSG
        print "STATUS\terror"
        exit 3
    }
    check()
    if (ERRORS == 0) {
        print "STATUS\tok"
        exit 0
    }
    print "STATUS\terror"
    exit 1
}

function err(msg) {
    ERRORS++
    print "ERROR\t" msg
}

function require_type(path, type, label) {
    if (!(path in TYP)) {
        err("missing required field: " label)
        return 0
    }
    if (TYP[path] != type) {
        err("field " label " must be " type " (got " TYP[path] ")")
        return 0
    }
    return 1
}

function require_string(path, label) {
    if (!require_type(path, "string", label)) {
        return 0
    }
    if (VAL[path] == "") {
        err("field " label " must not be empty")
        return 0
    }
    return 1
}

function check_pattern(path, re, label) {
    if (VAL[path] !~ re) {
        err("field " label " has invalid value: " VAL[path])
    }
}

function in_list(value, list) {
    return index(" " list " ", " " value " ") > 0
}

function check_string_array(path, label, re, required,   n, i, p) {
    if (required) {
        if (!require_type(path, "array", label)) {
            return
        }
    } else {
        if (!(path in TYP)) {
            return
        }
        if (TYP[path] != "array") {
            err("field " label " must be an array")
            return
        }
    }
    n = VAL[path] + 0
    for (i = 0; i < n; i++) {
        p = path "." i
        if (TYP[p] != "string") {
            err("field " label "[" i "] must be a string")
            continue
        }
        if (VAL[p] == "") {
            err("field " label "[" i "] must not be empty")
            continue
        }
        if (re != "" && VAL[p] !~ re) {
            err("field " label "[" i "] has invalid value: " VAL[p])
        }
    }
}

function check_object(path, label) {
    if (!require_type(path, "object", label)) {
        return 0
    }
    return 1
}

function check_direct_children(path, allowed, label, values_are_strings,   p, rest, key, forbidden) {
    for (p in TYP) {
        if (p == path || index(p, path ".") != 1) {
            continue
        }
        rest = substr(p, length(path) + 2)
        if (index(rest, ".") != 0) {
            continue
        }
        if (!in_list(rest, allowed)) {
            err("unknown field " label "." rest)
            continue
        }
        if (values_are_strings && TYP[p] != "string") {
            err("field " label "." rest " must be a string")
        }
    }
}

function print_array(path, tag,   n, i) {
    n = VAL[path] + 0
    for (i = 0; i < n; i++) {
        printf "%s\t%s\n", tag, VAL[path "." i]
    }
}

function action_fields(type) {
    if (type == "setprop") {
        return "key value"
    }
    if (type == "start" || type == "stop") {
        return "service"
    }
    if (type == "modprobe") {
        return "module"
    }
    if (type == "mount-pack") {
        return "pack"
    }
    if (type == "set-display-mode") {
        return "mode"
    }
    return ""
}

function check_actions(   n, i, p, type, phase, fields, nf, f, j, key, direct) {
    if (!require_type("actions", "array", "actions")) {
        return
    }
    n = VAL["actions"] + 0
    printf "ACTION_COUNT\t%d\n", n
    for (i = 0; i < n; i++) {
        p = "actions." i
        if (!(p in TYP) || TYP[p] != "object") {
            err("actions[" i "] must be an object")
            continue
        }
        if (!(p ".type" in TYP) || TYP[p ".type"] != "string" || VAL[p ".type"] == "") {
            err("actions[" i "].type is missing or not a string")
            continue
        }
        type = VAL[p ".type"]
        if (!in_list(type, ACTION_TYPES)) {
            err("actions[" i "] has type not in allowlist: " type)
            continue
        }
        if (!((p ".phase") in TYP) || TYP[p ".phase"] != "string" || VAL[p ".phase"] == "") {
            err("actions[" i "] (" type ") requires phase early|runtime")
            phase = ""
        } else {
            phase = VAL[p ".phase"]
            if (!in_list(phase, ACTION_PHASES)) {
                err("actions[" i "] has phase not in allowlist: " phase)
            }
        }
        if ((p ".exec" in TYP) || (p ".command" in TYP) || (p ".script" in TYP) ||
            (p ".shell" in TYP) || (p ".run" in TYP) || (p ".argv" in TYP) ||
            (p ".system" in TYP) || (p ".popen" in TYP)) {
            err("actions[" i "] contains a forbidden exec/command field")
        }
        # Case-insensitive scan for any forbidden field.
        for (key in TYP) {
            if (index(key, p ".") != 1) {
                continue
            }
            direct = substr(key, length(p) + 2)
            if (index(direct, ".") != 0) {
                continue
            }
            if (in_list(tolower(direct), FORBIDDEN)) {
                err("actions[" i "] contains forbidden field: " direct)
            }
        }
        if (type == "setprop" && phase == "runtime" && VAL[p ".key"] ~ /^ro\./) {
            err("actions[" i "] (setprop " VAL[p ".key"] "): ro.* properties cannot be applied in runtime phase; use early")
        }
        fields = action_fields(type)
        nf = split(fields, f, " ")
        printf "ACTION\t%d\t%s\t%s", i, type, phase
        for (j = 1; j <= nf; j++) {
            if (!((p "." f[j]) in TYP) || TYP[p "." f[j]] != "string" || VAL[p "." f[j]] == "") {
                err("actions[" i "] (" type ") requires non-empty " f[j])
                printf "\t"
            } else {
                printf "\t%s", VAL[p "." f[j]]
            }
        }
        printf "\n"
    }
}

function check(   n, i, p) {
    if (require_string("schema", "schema")) {
        if (VAL["schema"] != "los-tv.hwprofile/1") {
            err("schema must be los-tv.hwprofile/1 (got " VAL["schema"] ")")
        }
    }
    if (require_string("id", "id")) {
        check_pattern("id", "^[a-z0-9][a-z0-9-]*$", "id")
    }
    require_string("name", "name")
    if (require_string("version", "version")) {
        check_pattern("version", "^[0-9]+\\.[0-9]+\\.[0-9]+([.-][0-9A-Za-z.-]+)?$", "version")
    }
    if (require_type("priority", "number", "priority")) {
        if (VAL["priority"] !~ /^[0-9]+$/) {
            err("priority must be an integer")
        } else if (VAL["priority"] + 0 > 1000) {
            err("priority must be <= 1000")
        }
    }
    require_string("base_min", "base_min")
    require_string("base_max", "base_max")
    if ("kernel_abi" in TYP) {
        if (TYP["kernel_abi"] != "string" || VAL["kernel_abi"] == "") {
            err("kernel_abi must be a non-empty string")
        } else {
            check_pattern("kernel_abi", "^[0-9]+\\.[0-9]+(-[A-Za-z0-9_+.-]+)?$", "kernel_abi")
        }
    }
    if (require_string("arch", "arch")) {
        if (VAL["arch"] != "x86_64") {
            err("arch must be x86_64 (got " VAL["arch"] ")")
        }
    }

    if (check_object("match", "match")) {
        check_direct_children("match", "capabilities_all capabilities_any capabilities_none", "match", 0)
        check_string_array("match.capabilities_all", "match.capabilities_all", "^[a-z0-9][a-z0-9._-]*$", 1)
        check_string_array("match.capabilities_any", "match.capabilities_any", "^[a-z0-9][a-z0-9._-]*$", 1)
        check_string_array("match.capabilities_none", "match.capabilities_none", "^[a-z0-9][a-z0-9._-]*$", 1)
    }

    check_string_array("capabilities", "capabilities", "^[a-z0-9][a-z0-9._-]*$", 1)

    if (check_object("hal", "hal")) {
        for (p in TYP) {
            if (index(p, "hal.") == 1 && index(substr(p, 5), ".") == 0) {
                if (TYP[p] != "string") {
                    err("hal." substr(p, 5) " must be a string")
                }
            }
        }
    }

    if ("backend" in TYP) {
        if (check_object("backend", "backend")) {
            check_direct_children("backend", "GRALLOC HWC HWC_HIDL HWACCEL", "backend", 1)
        }
    }

    if (check_object("display", "display")) {
        if (require_string("display.preferred", "display.preferred")) {
            check_pattern("display.preferred", "^[0-9]+x[0-9]+(@[0-9]+)?$", "display.preferred")
        }
        if ("display.density" in TYP) {
            if (TYP["display.density"] != "number" || VAL["display.density"] !~ /^[0-9]+$/ || VAL["display.density"] + 0 < 1) {
                err("display.density must be a positive integer")
            }
        }
    }

    check_string_array("quirks", "quirks", "", 0)
    check_string_array("warnings", "warnings", "", 0)
    check_string_array("conflicts", "conflicts", "^[a-z0-9][a-z0-9-]*$", 0)
    if (("comments" in TYP) && TYP["comments"] != "string") {
        err("comments must be a string")
    }

    check_actions()

    # Emit normalized fields for the shell caller.
    printf "ID\t%s\n", VAL["id"]
    printf "VERSION\t%s\n", VAL["version"]
    printf "PRIORITY\t%s\n", VAL["priority"]
    printf "KERNEL_ABI\t%s\n", VAL["kernel_abi"]
    printf "BASE_MIN\t%s\n", VAL["base_min"]
    printf "BASE_MAX\t%s\n", VAL["base_max"]
    printf "ARCH\t%s\n", VAL["arch"]
    print_array("match.capabilities_all", "MATCH_ALL")
    print_array("match.capabilities_any", "MATCH_ANY")
    print_array("match.capabilities_none", "MATCH_NONE")
    print_array("capabilities", "CAP")
    print_array("quirks", "QUIRK")
    print_array("warnings", "WARNING")
    print_array("conflicts", "CONFLICT")
    for (p in TYP) {
        if (index(p, "hal.") == 1 && index(substr(p, 5), ".") == 0 && TYP[p] == "string") {
            printf "HAL\t%s\t%s\n", substr(p, 5), VAL[p]
        }
    }
    printf "DISPLAY_PREFERRED\t%s\n", VAL["display.preferred"]
}
