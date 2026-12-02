#!/bin/bash
# Refuse a password, password hash, Wi-Fi key or private key in what the PXE server
# serves (the rendered preseed) or in this public repo's install configs.
#   validate.sh FILE...        check these files (provision.sh runs it on the preseed)
#   validate.sh --repo DIR     check every git-tracked install config under DIR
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

files=()
if [ "${1:-}" = --repo ]; then
  dir=${2:-.}
  while IFS= read -r f; do files+=("$dir/$f"); done < <(
    git -C "$dir" ls-files | grep -Ei '(\.cfg|\.tpl|\.seed|\.ks|preseed[^/]*|kickstart[^/]*)$')
else
  files=("$@")
fi
[ ${#files[@]} -gt 0 ] || { echo "usage: validate.sh FILE... | --repo DIR" >&2; exit 2; }
rc=0
for f in "${files[@]}"; do
  [ -f "$f" ] || { echo "$f: missing" >&2; rc=1; continue; }
  check "$f" || rc=1
done
[ $rc = 0 ] && echo "validate: no password, hash, Wi-Fi key or private key in ${#files[@]} file(s)"
exit $rc
