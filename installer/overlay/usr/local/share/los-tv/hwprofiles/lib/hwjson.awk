# hwjson.awk - minimal JSON parser for POSIX awk (mawk/gawk/busybox/toybox).
#
# This file only defines the parser and reads the input into S.  A companion
# file must provide END and call parse_document().  See json_dump.awk and
# hwprofile_check.awk.
#
# Parser output is stored in the global arrays:
#   VAL[path] - scalar value / child count
#   TYP[path] - string | number | bool | null | object | array
# During parsing emit() also prints records when DUMP=1:
#   path<TAB>type<TAB>value
#
# Strings are decoded (\" \\ \/ \b \f \n \r \t \uXXXX).  Control characters
# are replaced with a space, so one record always stays on one line.  Valid
# UTF-8 bytes are preserved; \uXXXX above U+007E becomes "?" (profiles and
# hwprobe report fields used by hwdetect are ASCII).
#
# On invalid JSON ERR=1 and ERRMSG is set; the companion END decides the
# exit status.

BEGIN {
    ERR = 0
    ERRMSG = ""
    I = 1
    N = 0
    S = ""
    DUMP = 1
}

{
    line = $0
    if (NR == 1 && substr(line, 1, 3) == "\357\273\277") {
        line = substr(line, 4)
    }
    S = S line "\n"
}

function parse_document() {
    N = length(S)
    I = 1
    skip_ws()
    if (I > N) {
        set_err("empty input")
        return
    }
    parse_value("")
    if (!ERR) {
        skip_ws()
        if (I <= N) {
            set_err("trailing data at offset " I)
        }
    }
}

function set_err(msg) {
    if (!ERR) {
        ERR = 1
        ERRMSG = msg
    }
}

function joinp(prefix, key) {
    if (prefix == "") {
        return key
    }
    return prefix "." key
}

function emit(path, type, value) {
    if (path == "") {
        return
    }
    TYP[path] = type
    VAL[path] = value
    if (DUMP) {
        printf "%s\t%s\t%s\n", path, type, value
    }
}

function skip_ws(   c) {
    while (I <= N) {
        c = substr(S, I, 1)
        if (c == " " || c == "\t" || c == "\n" || c == "\r") {
            I++
        } else {
            break
        }
    }
}

function expect(ch) {
    if (I > N || substr(S, I, 1) != ch) {
        set_err("expected '" ch "' at offset " I)
        return 0
    }
    I++
    return 1
}

function parse_value(prefix,   c) {
    skip_ws()
    if (I > N) {
        set_err("unexpected end of input")
        return
    }
    c = substr(S, I, 1)
    if (c == "{") {
        parse_object(prefix)
    } else if (c == "[") {
        parse_array(prefix)
    } else if (c == "\"") {
        emit(prefix, "string", parse_string())
    } else if (c == "t") {
        parse_literal(prefix, "true", "bool")
    } else if (c == "f") {
        parse_literal(prefix, "false", "bool")
    } else if (c == "n") {
        parse_literal(prefix, "null", "null")
    } else if (c == "-" || c ~ /[0-9]/) {
        parse_number(prefix)
    } else {
        set_err("unexpected character '" c "' at offset " I)
    }
}

function parse_literal(prefix, lit, type) {
    if (substr(S, I, length(lit)) == lit) {
        I += length(lit)
        emit(prefix, type, lit)
    } else {
        set_err("invalid literal at offset " I)
    }
}

function parse_object(prefix,   count, key, child, c) {
    if (!expect("{")) {
        return
    }
    count = 0
    skip_ws()
    if (I <= N && substr(S, I, 1) == "}") {
        I++
        if (prefix != "") {
            emit(prefix, "object", 0)
        }
        return
    }
    while (!ERR) {
        skip_ws()
        if (I > N || substr(S, I, 1) != "\"") {
            set_err("expected object key at offset " I)
            return
        }
        key = parse_string()
        if (ERR) {
            return
        }
        skip_ws()
        if (!expect(":")) {
            return
        }
        child = joinp(prefix, key)
        parse_value(child)
        if (ERR) {
            return
        }
        count++
        skip_ws()
        if (I > N) {
            set_err("unexpected end of object")
            return
        }
        c = substr(S, I, 1)
        if (c == ",") {
            I++
            continue
        }
        if (c == "}") {
            I++
            break
        }
        set_err("expected ',' or '}' at offset " I)
        return
    }
    if (prefix != "") {
        emit(prefix, "object", count)
    }
}

function parse_array(prefix,   count, child, c) {
    if (!expect("[")) {
        return
    }
    count = 0
    skip_ws()
    if (I <= N && substr(S, I, 1) == "]") {
        I++
        if (prefix != "") {
            emit(prefix, "array", 0)
        }
        return
    }
    while (!ERR) {
        child = joinp(prefix, count)
        parse_value(child)
        if (ERR) {
            return
        }
        count++
        skip_ws()
        if (I > N) {
            set_err("unexpected end of array")
            return
        }
        c = substr(S, I, 1)
        if (c == ",") {
            I++
            continue
        }
        if (c == "]") {
            I++
            break
        }
        set_err("expected ',' or ']' at offset " I)
        return
    }
    if (prefix != "") {
        emit(prefix, "array", count)
    }
}

function parse_string(   out, c, e, hex, code) {
    if (!expect("\"")) {
        return ""
    }
    out = ""
    while (I <= N) {
        c = substr(S, I, 1)
        if (c == "\"") {
            I++
            return out
        }
        if (c == "\\") {
            I++
            if (I > N) {
                set_err("unterminated escape")
                return ""
            }
            e = substr(S, I, 1)
            if (e == "\"" || e == "\\" || e == "/") {
                out = out e
            } else if (e == "b" || e == "f" || e == "n" || e == "r" || e == "t") {
                out = out " "
            } else if (e == "u") {
                hex = substr(S, I + 1, 4)
                code = hexval(hex)
                if (code < 0) {
                    set_err("invalid \\u escape at offset " I)
                    return ""
                }
                out = out unichar(code)
                I += 4
            } else {
                set_err("invalid escape \\" e " at offset " I)
                return ""
            }
            I++
        } else {
            if (c == "\n" || c == "\r" || c == "\t") {
                set_err("unescaped control character in string at offset " I)
                return ""
            }
            out = out c
            I++
        }
    }
    set_err("unterminated string")
    return ""
}

function hexval(h,   i, d, v) {
    if (length(h) != 4) {
        return -1
    }
    v = 0
    for (i = 1; i <= 4; i++) {
        d = index("0123456789abcdef", tolower(substr(h, i, 1)))
        if (d == 0) {
            return -1
        }
        v = v * 16 + d - 1
    }
    return v
}

function unichar(code) {
    if (code < 32) {
        return " "
    }
    if (code < 127) {
        return sprintf("%c", code)
    }
    return "?"
}

function parse_number(prefix,   start, digits) {
    start = I
    if (substr(S, I, 1) == "-") {
        I++
    }
    digits = 0
    while (I <= N && substr(S, I, 1) ~ /[0-9]/) {
        I++
        digits++
    }
    if (digits == 0) {
        set_err("invalid number at offset " start)
        return
    }
    if (I <= N && substr(S, I, 1) == ".") {
        I++
        digits = 0
        while (I <= N && substr(S, I, 1) ~ /[0-9]/) {
            I++
            digits++
        }
        if (digits == 0) {
            set_err("invalid fraction at offset " start)
            return
        }
    }
    if (I <= N && (substr(S, I, 1) == "e" || substr(S, I, 1) == "E")) {
        I++
        if (I <= N && (substr(S, I, 1) == "+" || substr(S, I, 1) == "-")) {
            I++
        }
        digits = 0
        while (I <= N && substr(S, I, 1) ~ /[0-9]/) {
            I++
            digits++
        }
        if (digits == 0) {
            set_err("invalid exponent at offset " start)
            return
        }
    }
    emit(prefix, "number", substr(S, start, I - start))
}
