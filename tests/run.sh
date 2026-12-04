#!/usr/bin/env bash
# Smoke tests. Uses a throwaway HOME and stub runtimes; touches neither.
set -uo pipefail

repo=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)
root=$(mktemp -d /tmp/opencode/aitainer-tests.XXXXXX)
stub=$root/stub
mkdir -p "$stub"
for rt in podman docker; do
  printf '#!/usr/bin/env bash\nexit 0\n' >"$stub/$rt"
  chmod +x "$stub/$rt"
done
trap 'rm -rf "$root"' EXIT

pass=0 fail=0
ok()  { pass=$((pass+1)); echo "ok   $1"; }
bad() { fail=$((fail+1)); echo "FAIL $1"; }

# Fresh fake home named $1 with src and stubs on PATH, env allowlist cleared.
new_env() {
  export HOME=$root/$1
  mkdir -p "$HOME"
  export PATH="$stub:$repo/src:$PATH"
  unset AITAINER_CONFIG_DIR XDG_CONFIG_HOME XDG_DATA_HOME
  local v
  for v in RUNTIME IMAGE CONTAINER_NAME USER HOME_DIR CONTAINER_HOME \
           HOST_LINK_PREFIX TMPFS_SIZE DOCKERFILE; do
    unset "AITAINER_$v"
  done
}

expect_ok() { # name, pattern, cmd...
  local name=$1 pat=$2 out rc
  shift 2
  if ! out=$("$@" 2>&1); then bad "$name (exit: $out)"; return; fi
  if [ -n "$pat" ] && ! grep -q -- "$pat" <<<"$out"; then bad "$name (no '$pat' in: $out)"; return; fi
  ok "$name"
}

expect_fail() { # name, pattern, cmd...
  local name=$1 pat=$2 out rc
  shift 2
  if out=$("$@" 2>&1); then bad "$name (expected failure, got: $out)"; return; fi
  if [ -n "$pat" ] && ! grep -q -- "$pat" <<<"$out"; then bad "$name (msg: $out)"; return; fi
  ok "$name"
}

expect_eq() { # name, expected, actual
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want [$2] got [$3])"; fi
}

# --- init and validation -----------------------------------------------
new_env t0
expect_fail "config before init" "aitainer init" aitainer config get runtime
expect_ok "init" "wrote:.*config\.json" aitainer init
expect_eq "config path" "$HOME/.config/aitainer/config.json" "$(aitainer config path)"
expect_ok "init idempotent" "already exists" aitainer init
expect_ok "init --force backup" "" aitainer init --force
[ -f "$HOME/.config/aitainer/config.json.bak" ] && ok "backup created" || bad "backup created"

for badcfg in '{' '{"bogus": 1}' \
              '{"runtime": "containerd"}' \
              '{"image": ""}' \
              '{"seeds": [{"src": ".a", "mode": "nope"}]}' \
              '{"seeds": [{"src": ".a", "mode": "copy", "dest": "/abs"}]}' \
              '{"seeds": [{"src": ".a", "mode": "copy", "extra": 1}]}' \
              '{"user": 5}'; do
  printf '%s\n' "$badcfg" >"$HOME/.config/aitainer/config.json"
  expect_fail "reject: $badcfg" "" aitainer config get runtime
done
printf '{"image": "a\\u0001b"}\n' >"$HOME/.config/aitainer/config.json"
expect_fail "reject control char" "control characters" aitainer config get runtime

# --- path expansion and injection ---------------------------------------
new_env t1; aitainer init >/dev/null
expect_ok "config set home_dir" "" aitainer config set home_dir '~/work/ahome'
expect_eq "tilde expanded" "$HOME/work/ahome" "$(aitainer config get home_dir)"
aitainer config set home_dir '$(touch pwned)/x'
out=$(aitainer config get home_dir)
case $out in *'$(touch pwned)/x'*) ok "command substitution stays literal" ;;
             *) bad "command substitution stays literal ($out)" ;; esac
[ ! -e "$HOME/touch pwned" ] && [ ! -e "$(pwd)/pwned" ] && ok "no command executed" || bad "no command executed"

# --- precedence ------------------------------------------------------------
new_env t2; aitainer init >/dev/null
expect_eq "default runtime" auto "$(aitainer config get runtime)"
aitainer config set runtime docker
expect_eq "config beats default" docker "$(aitainer config get runtime)"
AITAINER_RUNTIME=podman; export AITAINER_RUNTIME
expect_eq "env beats config" podman "$(aitainer config get runtime)"
unset AITAINER_RUNTIME

# --- config get/set/seed/dump ---------------------------------------------
new_env t3; aitainer init >/dev/null
expect_ok "set image" "" aitainer config set image myrepo/a:dev
expect_eq "get image" myrepo/a:dev "$(aitainer config get image)"
expect_fail "set empty rejected" "" aitainer config set image ''
expect_eq "file unchanged after reject" myrepo/a:dev "$(jq -r .image "$HOME/.config/aitainer/config.json")"
expect_ok "set null restores default" "" aitainer config set image null
expect_eq "null gives built-in default" aitainer:latest "$(aitainer config get image)"
expect_fail "set unknown key" "unknown key" aitainer config set nope x
expect_ok "seed add" "" aitainer config seed add .vimrc copy
expect_ok "seed add dest" "" aitainer config seed add .ssh bindro keys
expect_fail "seed add duplicate" "already seeded" aitainer config seed add .vimrc copy
expect_fail "seed add bad mode" "invalid mode" aitainer config seed add .x sideways
expect_ok "seeds TSV" "^\.vimrc	copy	\.vimrc	$" aitainer config get seeds
expect_ok "seed rm" "" aitainer config seed rm .ssh
! grep -q '.ssh' "$HOME/.config/aitainer/config.json" && ok "seed rm removed entry" || bad "seed rm removed entry"
dump=$(aitainer config dump)
expect_eq "dump user" "$(id -un)" "$(jq -r .user <<<"$dump")"
expect_eq "dump container_home" "/home/$(id -un)" "$(jq -r .container_home <<<"$dump")"
expect_ok "dump home_dir expanded" "" jq -e '.home_dir | startswith("/")' <<<"$dump"

# --- run assembly parity ----------------------------------------------------
# Match the shell's own %q quoting used by 'run --dry-run'.
qjoin() { local s= a; for a in "$@"; do s+=" $(printf '%q' "$a")"; done; printf '%s\n' "${s# }"; }
mk_expected() { # $1 = runtime, remaining args = identity args replacing userns flags
  local rt=$1; shift
  local hd=$HOME/.cache/aitainer ch=/home/$(id -un)
  qjoin "$rt" run --rm --name aitainer --security-opt=no-new-privileges \
    --cap-drop=ALL --tmpfs "/tmp:rw,nosuid,size=512m" -it "$@" \
    -v "$hd:$ch:rw" -v "$HOME/.config/opencode:$ch/.config/opencode:rw" \
    -v "$HOME/.opencode:$ch/.opencode:rw" -w "$ch" aitainer:latest bash
}
new_env t4; aitainer init >/dev/null
mkdir -p "$HOME/.config/opencode" "$HOME/.opencode"
expect_eq "run parity podman" "$(mk_expected podman --userns=keep-id)" "$(aitainer run --dry-run)"
AITAINER_RUNTIME=docker; export AITAINER_RUNTIME
expect_eq "run parity docker" \
  "$(mk_expected docker -u "$(id -u):$(id -g)" -e "HOME=/home/$(id -un)")" \
  "$(aitainer run --dry-run)"
unset AITAINER_RUNTIME
out=$(aitainer run --dry-run echo hi)
case $out in *'-c echo\ hi'*) ok "run trailing command" ;; *) bad "run trailing command ($out)" ;; esac
mkdir -p "$HOME/.cache/aitainer"
aitainer config seed add .linkme link >/dev/null; touch "$HOME/.linkme"
expect_ok "host-home mount for links" "/host-home:ro" aitainer run --dry-run

# --- home provisioning -------------------------------------------------------
new_env t5; aitainer init >/dev/null
echo 'x' >"$HOME/.gitconfig"; mkdir -p "$HOME/.config/opencode" "$HOME/.opencode"
expect_ok "home create" "provisioned" aitainer home create
expect_ok "status ok" "copy  .gitconfig: ok" aitainer home status
sleep 1.1; echo 'y' >"$HOME/.gitconfig"
expect_fail "status stale" "stale" aitainer home status
expect_ok "home update" "updated" aitainer home update
expect_ok "status ok after update" "" aitainer home status
aitainer config seed add .linkme link >/dev/null; echo 'z' >"$HOME/.linkme"
aitainer home update >/dev/null
lh=$HOME/.cache/aitainer/.linkme
[ -L "$lh" ] && [ "$(readlink "$lh")" = "/host-home/.linkme" ] \
  && ok "link seed symlinked" || bad "link seed symlinked"
[ -d "$HOME/.cache/aitainer/.opencode" ] && ok "bind mount point created" || bad "bind mount point created"

echo
echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
