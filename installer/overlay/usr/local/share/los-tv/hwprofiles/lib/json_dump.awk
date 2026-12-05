# json_dump.awk - companion to hwjson.awk: flatten and print.
#
# Usage: awk -f hwjson.awk -f json_dump.awk FILE
# Output: path<TAB>type<TAB>value  (one line per scalar/container)
# Exit:   0 ok, 3 invalid JSON.

END {
    parse_document()
    if (ERR) {
        print "hwjson: " ERRMSG > "/dev/stderr"
        exit 3
    }
}
