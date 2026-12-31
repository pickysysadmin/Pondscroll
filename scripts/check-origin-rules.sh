#!/bin/zsh
#
# Fails when app code reads a port, or compares a host, outside `WebOrigin`
# (#135, docs/notes/08-hostile-servers.md). Pondping's audits kept finding one
# more spelling that one of several separate comparisons missed, because `URL`'s parts are nil both
# when they're absent and when they can't be read.
#
# It's a grep, not a parser, on purpose, like check-network-rules.sh: no
# dependencies, well under a second, and `scripts/run-tests.sh` calls it before
# every unit run. Outside Pondscroll/Networking/WebOrigin.swift it looks for:
#
#   - `.port`, `.host`, `.host(`, `.encodedHost`, `.percentEncodedHost`,
#     `.rangeOfPort` and `.rangeOfHost`. Use `WebOrigin(url)`;
#   - `==` or `!=` beside something named host, and `hasPrefix`,
#     `hasSuffix` or `contains` on a host. Use `WebOrigin.isSame(as:)`.
#
# A line with a reason to do one of these says so, on it or on the line above:
#
#     // origin-rule: <why it decides nothing>
#
# "sidebar.host" is an accessibility identifier, so it needs no reason.
#
# What a grep can't see: a host kept under another name. Comment lines and test
# targets aren't checked.
#
# Usage: scripts/check-origin-rules.sh [folder ...]   (default: the app's code)
#
# THREAT-MODEL I37
set -u
cd "$(dirname "$0")/.."

DIRS=("$@")
(( ${#DIRS} )) || DIRS=(Pondscroll)

find "${DIRS[@]}" -name '*.swift' ! -path 'Pondscroll/Networking/WebOrigin.swift' -print0 | xargs -0 awk '
  FNR == 1 { above = "" }
  {
    line = $0
    marked = (line ~ /\/\/ origin-rule: [^[:space:]]/) || (above ~ /^[[:space:]]*\/\/ origin-rule: [^[:space:]]/)
    above = line
    if (marked || line ~ /^[[:space:]]*\/\//) next
    compared = line ~ /([hH]ost|[hH]ost\(\))[?!]? *(==|!=)/ \
      || line ~ /(==|!=) *[A-Za-z_.?!$0-9]*[hH]ost([^A-Za-z0-9_]|$)/ \
      || line ~ /[hH]ost(\(\))?[?!]?\.(hasPrefix|hasSuffix|contains|caseInsensitiveCompare)\(/
    rest = line
    gsub(/"sidebar\.host"/, "", rest)
    gsub(/Self\.host\(/, "", rest)
    read_ = rest ~ /\.(port|host|encodedHost|percentEncodedHost|rangeOfPort|rangeOfHost)([^A-Za-z0-9_]|$)/
    if (!compared && !read_) next
    sub(/^[[:space:]]+/, "", line)
    print FILENAME ":" FNR ": a host or port read or compared outside WebOrigin:\n    " line
    failures++
  }
  END {
    if (!failures) exit 0
    print "\n" failures " line(s) that work out an origin by themselves (docs/notes/08-hostile-servers.md). Use WebOrigin, or say"
    print "why it decides nothing: // origin-rule: <why>"
    exit 1
  }
' >&2 || exit 1
print "origin rules: ok"
