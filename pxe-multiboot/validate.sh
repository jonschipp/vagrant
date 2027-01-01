#!/bin/bash
# Refuse a password, password hash, Wi-Fi key or private key in what the PXE server
# serves (the rendered preseed) or in this public repo's install configs.
#   validate.sh FILE...        check these files (provision.sh runs it on the preseed)
#   validate.sh --repo DIR     check every git-tracked install config under DIR
#   validate.sh --set DIR      check a fleet boot set (fleet-render.sh): also no
#                              address, internal host name or repository in its text
# A locked password (`password !`, `rootpw --lock`) and @@PLACEHOLDERS@@ are fine.
# Comment lines are skipped only for the loose "password <word>" check (prose like
# "set the password for root"); a hash, key or rootpw in a comment is still refused.
set -uo pipefail

PATS=('\$(1|2[abxy]|5|6|7|y|gy)\$[./A-Za-z0-9]'
      'password([[:space:]]+|[[:space:]]*=[[:space:]]*)[^!*@[:space:]]'
      '(^|[^a-z])rootpw([[:space:]]+--(plaintext|iscrypted))*[[:space:]]+[^-[:space:]]'
      'netcfg/wireless_wpa([[:space:]]+string)?[[:space:]]+[^@[:space:]]'
      '(^|[^a-z])psk[[:space:]]*[=:][[:space:]]*[^$[:space:]]'
      'wpa-psk|wpa_passphrase'
      'PRIVATE KEY-----')
WHY=('password hash' 'password with a value' 'root password' 'Wi-Fi key (d-i)' 'Wi-Fi key' 'Wi-Fi key setting' 'private key')
PROSE=1   # index of the pattern that ignores comment lines
# A fleet set is served as is and approved by one digest: nothing in it may say
# where it is served from. d-i/ and ipxe.efi are Debian's pinned binaries.
SET_PATS=('(^|[^0-9.])([0-9]{1,3}\.){3}[0-9]{1,3}($|[^0-9.])'
          '([0-9a-f]{2}:){5}[0-9a-f]{2}'
          'https?://[a-z0-9[]'
          '[a-z0-9-]\.(local|lan|home|internal|ts\.net)($|[^a-z0-9_-])'
          'github\.com|gitlab\.com|bitbucket\.org|git@[a-z0-9]|ssh://')
SET_WHY=('IPv4 address' 'MAC address' 'URL with a fixed host' 'internal host name' 'repository')

check() {   # file -> prints findings, returns 1 if any
  local f=$1 found=0 i line
  for i in "${!PATS[@]}"; do
    while IFS= read -r line; do
      if [ "$i" = "$PROSE" ] && [[ ${line#*:} =~ ^[[:space:]]*# ]]; then continue; fi
      printf '%s:%s  <- %s\n' "$f" "$line" "${WHY[$i]}"; found=1
    done < <(grep -nEi -- "${PATS[$i]}" "$f")
  done
  return $found
}

check_set() {   # file -> the extra findings for a fleet set (loopback is fine)
  local f=$1 found=0 i line
  for i in "${!SET_PATS[@]}"; do
    while IFS= read -r line; do
      printf '%s:%s  <- %s\n' "$f" "$line" "${SET_WHY[$i]}"; found=1
    done < <(sed 's/127\.[0-9]*\.[0-9]*\.[0-9]*/loopback/g' "$f" | grep -nEi -- "${SET_PATS[$i]}")
  done
  return $found
}

files=()
set_mode=0
if [ "${1:-}" = --set ]; then
  set_mode=1
  dir=${2:?--set DIR}
  while IFS= read -r f; do files+=("$f"); done < <(
    find "$dir" -type f ! -path "$dir/d-i/*" ! -path "$dir/ipxe.efi")
elif [ "${1:-}" = --repo ]; then
  dir=${2:-.}
  while IFS= read -r f; do files+=("$dir/$f"); done < <(
    git -C "$dir" ls-files | grep -Ei '(\.cfg|\.tpl|\.seed|\.ks|preseed[^/]*|kickstart[^/]*)$')
else
  files=("$@")
fi
[ ${#files[@]} -gt 0 ] || { echo "usage: validate.sh FILE... | --repo DIR | --set DIR" >&2; exit 2; }
rc=0
for f in "${files[@]}"; do
  [ -f "$f" ] || { echo "$f: missing" >&2; rc=1; continue; }
  check "$f" || rc=1
  [ "$set_mode" = 0 ] || check_set "$f" || rc=1
done
[ $rc = 0 ] && echo "validate: no password, hash, Wi-Fi key or private key in ${#files[@]} file(s)"
exit $rc
