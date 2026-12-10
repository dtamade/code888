#!/usr/bin/env sh
# Exercise the shipped protocol dependency predicate without running other guards.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
policy=$(sed -n '/^proto_denied() {/,/^}/p' "$ROOT/scripts/check-modules.sh")
[ -n "$policy" ] || { echo 'FAIL: protocol dependency predicate missing'; exit 1; }
eval "$policy"
count=0
for owner in types filechanges validate codec fold facade; do
  case "$owner" in facade) from=code888.protocol;; *) from=code888.protocol.$owner;; esac
  for target in types filechanges validate codec fold facade runtime session; do
    case "$target" in
      facade) to=code888.protocol ;;
      runtime|session) to=code888.$target ;;
      *) to=code888.protocol.$target ;;
    esac
    expected=deny
    case "$owner:$target" in
      filechanges:types|validate:types|validate:filechanges|codec:types|codec:filechanges|fold:types|fold:validate|facade:types|facade:validate|facade:codec|facade:fold) expected=allow ;;
    esac
    if proto_denied "$from" "$to"; then actual=deny; else actual=allow; fi
    if [ "$actual" != "$expected" ]; then
      echo "FAIL: $from -> $to expected=$expected actual=$actual"
      exit 1
    fi
    count=$((count + 1))
  done
done
if ! proto_denied code888.protocol.unregistered code888.protocol.types; then
  echo 'FAIL: unregistered protocol leaf accepted a domain dependency'
  exit 1
fi
count=$((count + 1))
echo "PASS: protocol dependency matrix ($count cases; reverse/outer/unregistered edges denied)"
