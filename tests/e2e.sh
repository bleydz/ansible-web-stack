#!/usr/bin/env bash
# Runs the whole story on the Docker lab: deploy, repeat, upgrade under load, refuse a broken
# release, roll back. Rebuilds the lab first and removes it at the end.
set -euo pipefail
cd "$(dirname "$0")/.."

# Always the Docker lab, even if the shell is set up for cloud hosts.
unset INVENTORY KEY RELEASE MAKEFLAGS

URL=http://127.0.0.1:8090/healthz
OUT=build/e2e
KEY=.keys/id_ed25519

step() { printf '\n==> %s\n' "$*"; }
die()  { echo "FAIL: $*" >&2; exit 1; }
live() { curl -fsS "$URL"; }

# What "current" points at on a host, and when that link was last changed.
link() {
  ansible "$1" --private-key "$KEY" -b -m ansible.builtin.command \
    -a "stat -c '%N %y' /srv/app/current" | sed -n 2p
}

load_pid=
cleanup() {
  [ -z "$load_pid" ] || kill "$load_pid" 2>/dev/null || true
  make down >/dev/null 2>&1 || true
}
trap cleanup EXIT

make down >/dev/null 2>&1
make up
mkdir -p "$OUT"

step "deploy 1.0.0 to bare hosts"
make deploy RELEASE=1.0.0
[ "$(live)" = 1.0.0 ] || die "expected 1.0.0"

step "deploy 1.0.0 again: nothing may change"
make deploy RELEASE=1.0.0 | tee "$OUT/second.log"
sed -n '/^PLAY RECAP/,$p' "$OUT/second.log" | grep -q 'changed=[1-9]' && die "second run changed something"

step "deploy 1.1.0 while clients keep asking"
(
  while true; do
    curl -s -o /dev/null -m 5 -w '%{http_code}\n' "$URL" || true
    sleep 0.02
  done
) > "$OUT/load.log" &
load_pid=$!
make deploy RELEASE=1.1.0
kill "$load_pid"; wait "$load_pid" 2>/dev/null || true
load_pid=
total=$(wc -l < "$OUT/load.log")
bad=$(grep -vc '^200$' "$OUT/load.log" || true)
echo "requests during the rollout: $total, failed: $bad"
[ "$total" -gt 50 ] || die "too few requests to mean anything"
[ "$bad" -eq 0 ] || die "$bad requests failed"
[ "$(live)" = 1.1.0 ] || die "expected 1.1.0"

step "deploy a broken release: it must stop at web1 and leave web2 alone"
web2_before=$(link web2)
if ansible-playbook site.yml --private-key "$KEY" -e release=broken -e releases_dir="$PWD/tests/releases"; then
  die "the broken release was accepted"
fi
link web1 | grep -q 'releases/1.1.0' || die "web1 was not switched back"
[ "$(link web2)" = "$web2_before" ] || die "web2 was touched"
[ "$(live)" = 1.1.0 ] || die "the service is not on 1.1.0"
echo "web1 is back on 1.1.0, web2 was not touched, the service still answers"

step "roll back to 1.0.0"
make deploy RELEASE=1.0.0
[ "$(live)" = 1.0.0 ] || die "expected 1.0.0"

step "PASS"
