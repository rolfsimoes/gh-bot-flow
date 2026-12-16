#!/usr/bin/env bash
# prumo R07: no site data in files. Copied from prumo; do not edit here.
# No site IP address, no provider token and no user home path in any file.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=/dev/null
source "$here/files.sh"
prumo_git_top R07

# The patterns are built in parts, so this file does not match itself.
# A quad right after a letter and a slash is a version (Chrome/126.0.0.0), not an address.
ipv4='(?<![\w.])(?<![A-Za-z]/)(\d{1,3}(?:\.\d{1,3}){3})(?![\w.])'
secret='gh[pousr]_[A-Za-z0-9]{20,}|github_pat_\w{20,}|pypi-[A-Za-z0-9_-]{20,}'
# A name that starts with <, $ or { is a placeholder, not a user.
# shellcheck disable=SC2016  # the $ is for grep, not for the shell
home='/(?:'"home|Users"')/(?![<${])[^/\s]+/'

# Not site data: loopback (127/8), the unspecified address, the documentation ranges (RFC 5737),
# link-local (169.254/16), five public DNS resolvers and a netmask (first octet 255).
is_site_address() {
  local a=$((10#$1)) b=$((10#$2)) c=$((10#$3)) d=$((10#$4))
  ((a <= 255 && b <= 255 && c <= 255 && d <= 255)) || return 1
  ((a != 127 && a != 255)) || return 1
  ((a == 0 && b == 0 && c == 0 && d == 0)) && return 1
  ((a == 192 && b == 0 && c == 2)) && return 1
  ((a == 198 && b == 51 && c == 100)) && return 1
  ((a == 203 && b == 0 && c == 113)) && return 1
  ((a == 169 && b == 254)) && return 1
  case "$a.$b.$c.$d" in
    1.1.1.1 | 1.0.0.1 | 8.8.8.8 | 8.8.4.4 | 9.9.9.9) return 1 ;;
  esac
  return 0
}

bad=0
fail() {
  echo "R07: $1" >&2
  bad=1
}

while IFS= read -r -d '' rel; do
  file="$PRUMO_ROOT/$rel"
  found=$(LC_ALL=C grep -aoP -n -e "$ipv4" -- "$file" || true)
  while IFS=: read -r number match; do
    [[ -n $number ]] || continue
    IFS=. read -r a b c d <<<"$match"
    if is_site_address "$a" "$b" "$c" "$d"; then
      fail "$rel:$number: site IP address"
    fi
  done <<<"$found"
  found=$(LC_ALL=C grep -anP -e "$secret" -- "$file" || true)
  while IFS=: read -r number _; do
    [[ -n $number ]] && fail "$rel:$number: provider token"
  done <<<"$found"
  found=$(LC_ALL=C grep -anP -e "$home" -- "$file" || true)
  while IFS=: read -r number _; do
    [[ -n $number ]] && fail "$rel:$number: absolute home path"
  done <<<"$found"
done < <(prumo_text_files)

exit "$bad"
