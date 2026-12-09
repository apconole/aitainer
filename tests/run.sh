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
# Default "SELinux off" so run-parity expectations hold on enforcing hosts.
printf '#!/usr/bin/env bash\nexit 1\n' >"$stub/selinuxenabled"
chmod +x "$stub/selinuxenabled"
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
           HOST_LINK_PREFIX TMPFS_SIZE DOCKERFILE SKEL_DIR; do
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

# --- SELinux relabeling ---------------------------------------------------------
new_env t4b; aitainer init >/dev/null
mkdir -p "$HOME/.config/opencode" "$HOME/.opencode"
stubon=$root/stub-on; mkdir -p "$stubon"
printf '#!/usr/bin/env bash\nexit 0\n' >"$stubon/selinuxenabled"
chmod +x "$stubon/selinuxenabled"
ch=/home/$(id -un)
out=$(PATH="$stubon:$PATH" aitainer run --dry-run)
case $out in *"-v $HOME/.cache/aitainer:$ch:rw\\,z "*|*"-v $HOME/.cache/aitainer:$ch:rw\\,z") ok "home mount relabels" ;;
              *) bad "home mount relabels ($out)" ;; esac
case $out in *"-v $HOME/.config/opencode:$ch/.config/opencode:rw\\,z "*|*"-v $HOME/.config/opencode:$ch/.config/opencode:rw\\,z") ok "bind seed relabels" ;;
              *) bad "bind seed relabels ($out)" ;; esac
aitainer config seed add .linkme link >/dev/null; touch "$HOME/.linkme"
out=$(PATH="$stubon:$PATH" aitainer run --dry-run)
case $out in *"$HOME:/host-home:ro\\,z"*) bad "link mount stays unlabeled" ;;
              *"$HOME:/host-home:ro "*|*"$HOME:/host-home:ro") ok "link mount stays unlabeled" ;;
              *) bad "link mount stays unlabeled ($out)" ;; esac
# SELinux off must still produce the plain mounts (stub default, t4 above).

# --- home provisioning -------------------------------------------------------
new_env t5; aitainer init >/dev/null
mkdir -p "$root/empty-skel"   # keep the default host /etc/skel out of this test
export AITAINER_SKEL_DIR=$root/empty-skel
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

# --- skeleton directory --------------------------------------------------------
new_env t5b; aitainer init >/dev/null
expect_eq "skel_dir default" /etc/skel "$(aitainer config get skel_dir)"
expect_ok "dump has skel_dir" "" jq -e '.skel_dir == "/etc/skel"' <<<"$(aitainer config dump)"
expect_ok "set skel_dir null" "" aitainer config set skel_dir null
expect_eq "skel_dir null disables" "" "$(aitainer config get skel_dir)"

skel=$root/skel-src; mkdir -p "$skel/.config" "$HOME/.config/opencode" "$HOME/.opencode"
# Sizes must differ from the seed counterpart: rsync's quick check is
# size+mtime, and coarse filesystem timestamps make mtime unreliable here.
echo 'skeleton bashrc' >"$skel/.bashrc"; echo skel-profile >"$skel/.profile"
echo skel-cfg >"$skel/.config/app.conf"
echo 'x' >"$HOME/.gitconfig"
export AITAINER_SKEL_DIR=$skel
hd=$HOME/.cache/aitainer
expect_ok "home create with skeleton" "provisioned" aitainer home create
[ "$(cat "$hd/.bashrc")" = 'skeleton bashrc' ] && ok "skeleton file copied" || bad "skeleton file copied"
[ -f "$hd/.config/app.conf" ] && ok "skeleton subdir copied" || bad "skeleton subdir copied"
# Seeds apply after the skeleton and win at the same destination.
echo 'host bashrc from seed' >"$HOME/.bashrc"
aitainer config seed add .bashrc copy >/dev/null
aitainer home update >/dev/null
[ "$(cat "$hd/.bashrc")" = 'host bashrc from seed' ] && ok "seed beats skeleton at same dest" \
  || bad "seed beats skeleton at same dest ($(cat "$hd/.bashrc"))"
# update must not re-copy the skeleton.
echo changed >"$skel/.profile"
aitainer home update >/dev/null
[ "$(cat "$hd/.profile")" = skel-profile ] && ok "update skips skeleton" || bad "update skips skeleton"
unset AITAINER_SKEL_DIR

new_env t5c; aitainer init >/dev/null
expect_ok "missing skeleton warns, still creates" "skeleton dir missing" \
  env AITAINER_SKEL_DIR=$root/no-such-skel aitainer home create

# --- status -------------------------------------------------------------------
new_env t6; aitainer init >/dev/null
# Stateful stub: canned inspect/ps answers from files under $HOME/stubstate.
cat >"$stub/podman" <<'EOF'
#!/usr/bin/env bash
s=$HOME/stubstate
case $1 in
  image)   [ -f "$s/image" ] && cat "$s/image" && exit 0; exit 1 ;;
  inspect) f="$s/i_${*: -1}"
           [ -f "$f" ] && cat "$f" && exit 0; exit 1 ;;
  ps)      cat "$s/ids" 2>/dev/null; exit 0 ;;
esac
exit 0
EOF
chmod +x "$stub/podman"
mkdir -p "$HOME/stubstate"

expect_ok "status absent image" "not built" aitainer status
expect_ok "status absent container" "not running" aitainer status
expect_fail "status unknown option" "" aitainer status --nope

# Rebuild heuristic: Dockerfile mtime vs image build time.
printf 'sha256:aaa|2026-06-01T00:00:00Z|1073741824\n' >"$HOME/stubstate/image"
: >"$HOME/df"; aitainer config set dockerfile "$HOME/df" >/dev/null
touch -d '2026-01-01' "$HOME/df"
expect_ok "status rebuild up to date" "up to date" aitainer status
touch -d '2099-01-01' "$HOME/df"
expect_ok "status rebuild stale" "Dockerfile changed" aitainer status

# Container running, and --all matching by name, image ID, or neither.
printf '/aitainer|aitainer:latest|sha256:aaa|2026-06-02T00:00:00Z|running|0|2026-12-07T08:00:00Z|x\n' \
  >"$HOME/stubstate/i_aitainer"
expect_ok "status running" "running (started" aitainer status
printf 'c1\nc2\nc3\n' >"$HOME/stubstate/ids"
printf '/aitainer|aitainer:latest|sha256:aaa|2026-06-02T00:00:00Z|running|0|t|x\n' \
  >"$HOME/stubstate/i_c1"
printf '/sidebox|other:tag|sha256:aaa|2026-06-01T00:00:00Z|exited|1|x|2026-06-01T10:00:00Z\n' \
  >"$HOME/stubstate/i_c2"
printf '/nope|busybox:latest|sha256:bbb|2026-06-01T00:00:00Z|running|0|x|x\n' \
  >"$HOME/stubstate/i_c3"
out=$(aitainer status --all)
case $out in *sidebox*) ok "--all lists image-id match" ;;
              *) bad "--all lists image-id match ($out)" ;; esac
case $out in *nope*) bad "--all skips unrelated container" ;;
              *) ok "--all skips unrelated container" ;; esac
case $out in *'*aitainer'*) ok "--all marks configured container" ;;
              *) bad "--all marks configured container ($out)" ;; esac

out=$(aitainer status --json)
jq -e '.image.built and .rebuild_needed == true
       and .container.state == "running"' <<<"$out" >/dev/null \
  && ok "status json fields" || bad "status json fields ($out)"
out=$(aitainer status --all --json)
jq -e '.containers | length == 2' <<<"$out" >/dev/null \
  && ok "status json --all containers" || bad "status json --all containers ($out)"

echo
echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
