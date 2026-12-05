# hwprofile_common.sh - shared POSIX shell helpers for hwdetect/hwprofile.
#
# Sourced by hwdetect.sh and hwprofile.sh.  Requires:
#   HWPROFILES_LIB_DIR - directory containing this file, hwjson.awk,
#                        json_dump.awk and hwprofile_check.awk.
#
# No bashisms; works with toybox/mksh on Android and dash/busybox on Linux.
# All parsing goes through awk (hwjson.awk); python3/jq are not required.

if [ -z "${HWPROFILES_LIB_DIR:-}" ]; then
    echo "hwprofile_common: HWPROFILES_LIB_DIR is not set" >&2
    return 1 2>/dev/null || exit 1
fi

HWJSON_AWK="$HWPROFILES_LIB_DIR/hwjson.awk"
JSON_DUMP_AWK="$HWPROFILES_LIB_DIR/json_dump.awk"
PROFILE_CHECK_AWK="$HWPROFILES_LIB_DIR/hwprofile_check.awk"

if [ -z "${TMPDIR:-}" ]; then
    if [ -d /data/local/tmp ] && [ -w /data/local/tmp ]; then
        TMPDIR=/data/local/tmp
    else
        TMPDIR=/tmp
    fi
fi
export TMPDIR

# Temp files live in one directory created by tmpdir_init() in the main shell
# and exported.  This matters because make_tmpfile() is normally called via
# command substitution: counters and shell variables would not survive in the
# subshell, but the exported directory does.
HWPROFILES_TMPDIR="${HWPROFILES_TMPDIR:-}"

tmpdir_init() {
    if [ -n "${HWPROFILES_TMPDIR:-}" ] && [ -d "$HWPROFILES_TMPDIR" ]; then
        return 0
    fi
    if have mktemp; then
        HWPROFILES_TMPDIR=$(mktemp -d "$TMPDIR/hwprofiles.$$.XXXXXX" 2>/dev/null) || HWPROFILES_TMPDIR=""
    fi
    if [ -z "$HWPROFILES_TMPDIR" ]; then
        HWPROFILES_TMPDIR="$TMPDIR/hwprofiles.$$"
        mkdir -p "$HWPROFILES_TMPDIR" 2>/dev/null || return 1
    fi
    export HWPROFILES_TMPDIR
    return 0
}

make_tmpfile() {
    if [ -z "${HWPROFILES_TMPDIR:-}" ] || [ ! -d "$HWPROFILES_TMPDIR" ]; then
        tmpdir_init || return 1
    fi
    if have mktemp; then
        _mt=$(mktemp "$HWPROFILES_TMPDIR/f.XXXXXX" 2>/dev/null) || return 1
    else
        _mt=""
        _mtry=0
        while [ "$_mtry" -lt 1000 ]; do
            _mcand="$HWPROFILES_TMPDIR/f.$$.$_mtry"
            if (set -C; : > "$_mcand") 2>/dev/null; then
                _mt=$_mcand
                break
            fi
            _mtry=$((_mtry + 1))
        done
        [ -n "$_mt" ] || return 1
    fi
    printf '%s\n' "$_mt"
}

cleanup_tmpfiles() {
    if [ -n "${HWPROFILES_TMPDIR:-}" ] && [ -d "$HWPROFILES_TMPDIR" ]; then
        rm -rf "$HWPROFILES_TMPDIR" 2>/dev/null
    fi
    HWPROFILES_TMPDIR=""
}

have() {
    command -v "$1" >/dev/null 2>&1
}

json_escape() {
    printf '%s' "${1:-}" \
        | tr '\t\r\n' '   ' \
        | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
}

# dump_json FILE OUT ERR - flatten JSON into OUT (path<TAB>type<TAB>value).
dump_json() {
    _dj_file=$1
    _dj_out=$2
    _dj_err=$3
    if [ ! -r "$_dj_file" ]; then
        printf 'file not readable: %s\n' "$_dj_file" > "$_dj_err"
        return 1
    fi
    awk -f "$HWJSON_AWK" -f "$JSON_DUMP_AWK" "$_dj_file" > "$_dj_out" 2> "$_dj_err"
}

jd_type() {
    awk -F '\t' -v p="$2" '$1 == p { print $2; exit }' "$1"
}

jd_get() {
    awk -F '\t' -v p="$2" \
        '$1 == p && ($2 == "string" || $2 == "number" || $2 == "bool") { print $3; exit }' \
        "$1"
}

jd_count() {
    awk -F '\t' -v p="$2" \
        '$1 == p && ($2 == "array" || $2 == "object") { print $3; exit }' \
        "$1"
}

jd_has() {
    [ -n "$(jd_type "$1" "$2")" ]
}

# jd_array DUMP PATH - print indexed scalar values, one per line.
jd_array() {
    _ja_n=$(jd_count "$1" "$2")
    [ -n "$_ja_n" ] || return 0
    _ja_i=0
    while [ "$_ja_i" -lt "$_ja_n" ]; do
        jd_get "$1" "$2.$_ja_i"
        _ja_i=$((_ja_i + 1))
    done
}

# profile_check FILE OUT - validate schema/semantics.
# Returns 0 valid, 1 invalid, 3 malformed JSON.
profile_check() {
    _pc_file=$1
    _pc_out=$2
    awk -f "$HWJSON_AWK" -f "$PROFILE_CHECK_AWK" "$_pc_file" \
        > "$_pc_out" 2> "$_pc_out.err"
    return $?
}

profile_field() {
    awk -F '\t' -v t="$2" '$1 == t { print $2; exit }' "$1"
}

profile_values() {
    awk -F '\t' -v t="$2" '$1 == t { print $2 }' "$1"
}

profile_error_summary() {
    awk -F '\t' '
        $1 == "ERROR" {
            msg = $0
            sub(/^ERROR\t/, "", msg)
            if (s != "") s = s "; "
            s = s msg
        }
        END { print s }
    ' "$1"
}

# version_cmp A B - print -1/0/1.  Missing components are 0; no qualifier
# (release) is newer than rcN/betaN; rcN is compared numerically.
version_cmp() {
    awk -v a="$1" -v b="$2" '
        function parse(s, out,   core, qual, p, n, parts, i) {
            qual = ""
            p = index(s, "-")
            if (p > 0) {
                core = substr(s, 1, p - 1)
                qual = substr(s, p + 1)
            } else {
                core = s
            }
            n = split(core, parts, ".")
            for (i = 1; i <= 3; i++) {
                out[i] = (i <= n && parts[i] ~ /^[0-9]+$/) ? parts[i] + 0 : 0
            }
            out[4] = qual
        }
        function qualnum(q) {
            if (q ~ /^rc[0-9]+$/) {
                sub(/^rc/, "", q)
                return q + 0
            }
            return -1
        }
        BEGIN {
            parse(a, A)
            parse(b, B)
            for (i = 1; i <= 3; i++) {
                if (A[i] < B[i]) { print -1; exit }
                if (A[i] > B[i]) { print 1; exit }
            }
            if (A[4] == B[4]) { print 0; exit }
            if (A[4] == "") { print 1; exit }
            if (B[4] == "") { print -1; exit }
            if (A[4] ~ /^rc[0-9]+$/ && B[4] ~ /^rc[0-9]+$/) {
                if (qualnum(A[4]) < qualnum(B[4])) { print -1; exit }
                if (qualnum(A[4]) > qualnum(B[4])) { print 1; exit }
                print 0; exit
            }
            print (A[4] < B[4]) ? -1 : 1
        }
    '
}

# wild_prefix MAX - number of leading numeric components before x/X/*.
# Prints -1 if there is no wildcard.
wild_prefix() {
    awk -v s="$1" '
        BEGIN {
            n = split(s, a, ".")
            for (i = 1; i <= n; i++) {
                if (a[i] == "x" || a[i] == "X" || a[i] == "*") {
                    print i - 1
                    exit
                }
            }
            print -1
        }
    '
}

# version_prefix_cmp A B N - compare first N numeric components.
version_prefix_cmp() {
    awk -v a="$1" -v b="$2" -v n="$3" '
        function comp(s, i,   parts, v) {
            split(s, parts, ".")
            v = (i in parts) ? parts[i] : "0"
            sub(/-.*$/, "", v)
            return (v ~ /^[0-9]+$/) ? v + 0 : 0
        }
        BEGIN {
            for (i = 1; i <= n; i++) {
                x = comp(a, i)
                y = comp(b, i)
                if (x < y) { print -1; exit }
                if (x > y) { print 1; exit }
            }
            print 0
        }
    '
}

# base_in_range BASE MIN MAX - 0 if compatible, 1 otherwise.
base_in_range() {
    _br_base=$1
    _br_min=$2
    _br_max=$3
    _br_cmp=$(version_cmp "$_br_base" "$_br_min")
    [ "$_br_cmp" -lt 0 ] && return 1
    _br_wild=$(wild_prefix "$_br_max")
    if [ "$_br_wild" -ge 0 ]; then
        _br_cmp=$(version_prefix_cmp "$_br_base" "$_br_max" "$_br_wild")
        [ "$_br_cmp" -le 0 ] || return 1
    else
        _br_cmp=$(version_cmp "$_br_base" "$_br_max")
        [ "$_br_cmp" -le 0 ] || return 1
    fi
    return 0
}

kernel_mm() {
    awk -v s="$1" 'BEGIN {
        if (match(s, /^[0-9]+\.[0-9]+/)) print substr(s, 1, RLENGTH)
    }'
}

# kernel_matches PROFILE_ABI RUNNING_KERNEL - 0 match, 1 mismatch.
kernel_matches() {
    _km_p=$(kernel_mm "$1")
    _km_k=$(kernel_mm "$2")
    [ -n "$_km_p" ] || return 0
    [ -n "$_km_k" ] || return 1
    [ "$_km_p" = "$_km_k" ] && return 0
    return 1
}

# hardware_fingerprint - same shape as hwprobe/hwdetect:
#   dmi:<board_vendor>:<board_name>;pci:<class:vendor:device,...>;cpu:<hash>
# Reads /sys only; no serials/MACs.  Used by the boot-guard state prototype.
hwfp_read() {
    if [ -r "$1" ]; then
        head -n 1 "$1" 2>/dev/null | tr -d '\r\n'
    fi
}

hardware_fingerprint() {
    _hfp_v=$(hwfp_read /sys/class/dmi/id/board_vendor)
    _hfp_n=$(hwfp_read /sys/class/dmi/id/board_name)
    [ -n "$_hfp_v" ] || _hfp_v=unknown
    [ -n "$_hfp_n" ] || _hfp_n=unknown
    _hfp_v=$(printf '%s' "$_hfp_v" | tr ' ;:' '___')
    _hfp_n=$(printf '%s' "$_hfp_n" | tr ' ;:' '___')

    _hfp_pci_list="$HWPROFILES_TMPDIR/.hfp-pci.$$"
    : > "$_hfp_pci_list" 2>/dev/null
    for _hfp_d in /sys/bus/pci/devices/*; do
        [ -e "$_hfp_d" ] || continue
        _hfp_c=$(hwfp_read "$_hfp_d/class")
        case "$_hfp_c" in
            0x03*|0x04*|0x02*)
                _hfp_vv=$(hwfp_read "$_hfp_d/vendor")
                _hfp_dd=$(hwfp_read "$_hfp_d/device")
                printf '%s:%s:%s\n' "$_hfp_c" "${_hfp_vv#0x}" "${_hfp_dd#0x}" >> "$_hfp_pci_list"
                ;;
        esac
    done
    _hfp_pci=$(sort -u "$_hfp_pci_list" 2>/dev/null | tr '\n' ',' | sed 's/,$//')
    rm -f "$_hfp_pci_list" 2>/dev/null
    [ -n "$_hfp_pci" ] || _hfp_pci="none"

    _hfp_flags="$HWPROFILES_TMPDIR/.hfp-flags.$$"
    if [ -r /proc/cpuinfo ]; then
        _hfp_f=$(sed -n 's/^flags[[:space:]]*:[[:space:]]*//p' /proc/cpuinfo 2>/dev/null | head -n 1)
        [ -n "$_hfp_f" ] || _hfp_f=$(sed -n 's/^Features[[:space:]]*:[[:space:]]*//p' /proc/cpuinfo 2>/dev/null | head -n 1)
        printf '%s\n' "$_hfp_f" | tr ' ' '\n' | sed '/^$/d' | sort -u > "$_hfp_flags" 2>/dev/null
    else
        : > "$_hfp_flags" 2>/dev/null
    fi
    _hfp_fh=""
    if have sha256sum; then
        _hfp_fh=$(sha256sum "$_hfp_flags" 2>/dev/null | cut -c1-8)
    fi
    [ -n "$_hfp_fh" ] || _hfp_fh=$(cksum "$_hfp_flags" 2>/dev/null | awk '{print $1}')
    [ -n "$_hfp_fh" ] || _hfp_fh="none"
    rm -f "$_hfp_flags" 2>/dev/null

    printf 'dmi:%s:%s;pci:%s;cpu:%s' "$_hfp_v" "$_hfp_n" "$_hfp_pci" "$_hfp_fh"
}

# hash_file FILE - print "sha256:<hex>" / "md5:<hex>" / "cksum:<n>".
hash_file() {
    _hf_file=$1
    if have sha256sum; then
        _hf=$(sha256sum "$_hf_file" 2>/dev/null | awk '{print $1}')
        [ -n "$_hf" ] && { printf 'sha256:%s\n' "$_hf"; return 0; }
    fi
    if have md5sum; then
        _hf=$(md5sum "$_hf_file" 2>/dev/null | awk '{print $1}')
        [ -n "$_hf" ] && { printf 'md5:%s\n' "$_hf"; return 0; }
    fi
    _hf=$(cksum "$_hf_file" 2>/dev/null | awk '{print $1 "-" $2}')
    [ -n "$_hf" ] && { printf 'cksum:%s\n' "$_hf"; return 0; }
    return 1
}

# add_cap_file CAPS_FILE CAP - add if missing.
add_cap_file() {
    _acf_cap=$2
    [ -n "$_acf_cap" ] || return 0
    grep -qxF "$_acf_cap" "$1" 2>/dev/null || printf '%s\n' "$_acf_cap" >> "$1"
}
