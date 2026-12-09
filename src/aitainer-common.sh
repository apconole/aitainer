# Shared helpers for aitainer commands. Sourced, not executed.

set -euo pipefail

AITAINER_LIB_DIR=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)

aitainer::die() { printf 'aitainer: %s\n' "$*" >&2; exit 1; }
aitainer::warn() { printf 'aitainer: warning: %s\n' "$*" >&2; }

AITAINER_CONFIG_DIR=${AITAINER_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/aitainer}
AITAINER_CONFIG_FILE=$AITAINER_CONFIG_DIR/config.json

# Config files are parsed as data only, never sourced. Keys may be omitted
# (defaults apply) or null (compute a default). Unknown keys are rejected.
AITAINER_CFG_VALIDATE='
def badkeys($allowed): keys_unsorted - $allowed as $u
  | if ($u | length) > 0 then error("unknown key(s): " + ($u | join(", "))) else . end;
def hasctrl: ((explode | map(select(. < 32)) | length) > 0);
def optstr($k): .[$k] as $v
  | if $v == null then .
    elif ($v | type) != "string" then error("\($k) must be a string or null")
    elif $v == "" then error("\($k) must not be empty")
    elif ($v | hasctrl) then error("\($k) contains control characters")
    else . end;
def oneof($k; $opts): .[$k] as $v
  | if $v == null or (($v | type) == "string" and ($v | IN($opts[]))) then .
    else error("\($k) must be one of: \($opts | join(", "))") end;
def checkseed:
  badkeys(["src", "mode", "dest", "comment"])
  | if ((.src | type) != "string") or .src == "" then error("seed src must be a non-empty string") else . end
  | if (.src | hasctrl) then error("seed src contains control characters") else . end
  | if ((.mode | IN("copy", "link", "bind", "bindro")) | not) then error("invalid seed mode for src \(.src)") else . end
  | if .dest == null then .
    elif ((.dest | type) != "string") or (.dest == "") or (.dest | startswith("/")) or (.dest | hasctrl)
    then error("seed dest must be a non-empty relative path for src \(.src)") else . end
  | if .comment == null then .
    elif ((.comment | type) != "string") then error("seed comment must be a string")
    elif (.comment | hasctrl) then error("seed comment contains control characters")
    else . end;
if type != "object" then error("config must be a JSON object") else . end
| badkeys(["runtime", "image", "container_name", "user", "home_dir",
           "container_home", "host_link_prefix", "tmpfs_size", "dockerfile",
           "skel_dir", "seeds"])
| optstr("runtime") | optstr("image") | optstr("container_name") | optstr("user")
| optstr("home_dir") | optstr("container_home") | optstr("host_link_prefix")
| optstr("tmpfs_size") | optstr("dockerfile") | optstr("skel_dir")
| oneof("runtime"; ["auto", "podman", "docker"])
| if has("seeds") and (.seeds != null) then
    (if (.seeds | type) != "array" then error("seeds must be an array") else . end)
    | (if (.seeds | all(type == "object")) then . else error("seed entries must be objects") end)
    | (if (.seeds | all(checkseed)) then . else error("invalid seed entry") end)
  else . end
'

# Seed manifest, parallel arrays filled by load_config.
AITAINER_SEED_SRC=() AITAINER_SEED_MODE=() AITAINER_SEED_DEST=() AITAINER_SEED_NOTE=()

aitainer::require_jq() {
  command -v jq >/dev/null 2>&1 || aitainer::die "jq is required; install it and retry"
}

# Expand only a leading ~ or $HOME. No other substitution, ever.
aitainer::expand_path() {
  case $1 in
    "~") printf '%s\n' "$HOME" ;;
    "~/"*) printf '%s/%s\n' "$HOME" "${1#\~/}" ;;
    '$HOME') printf '%s\n' "$HOME" ;;
    '$HOME/'*) printf '%s/%s\n' "$HOME" "${1#\$HOME/}" ;;
    *) printf '%s\n' "$1" ;;
  esac
}

# Locate shipped Dockerfile and config default. Sets AITAINER_DATA_DIR and
# AITAINER_DEFAULT_CONFIG. The repo layout (src/ next to Dockerfile) works
# without installing.
aitainer::locate_data() {
  local d cfg
  for d in "$AITAINER_LIB_DIR/.." \
           "${XDG_DATA_HOME:-$HOME/.local/share}/aitainer" \
           /usr/local/share/aitainer /usr/share/aitainer; do
    [ -f "$d/Dockerfile" ] || continue
    cfg=$d/config.json
    [ -f "$cfg" ] || cfg=$d/defaults/config.json
    if [ -f "$cfg" ]; then
      AITAINER_DATA_DIR=$d
      AITAINER_DEFAULT_CONFIG=$cfg
      return 0
    fi
  done
  aitainer::die "cannot locate aitainer data files; run 'make install' or set AITAINER_DOCKERFILE"
}

aitainer::load_config() {
  aitainer::require_jq
  [ -f "$AITAINER_CONFIG_FILE" ] || aitainer::die "no config at $AITAINER_CONFIG_FILE; run 'aitainer init'"
  local err
  if ! err=$(jq -e "$AITAINER_CFG_VALIDATE" "$AITAINER_CONFIG_FILE" 2>&1 >/dev/null); then
    aitainer::die "invalid config $AITAINER_CONFIG_FILE: ${err#*\) }"
  fi

  # Capture env overrides before assignments clobber them.
  local keys=(RUNTIME IMAGE CONTAINER_NAME USER HOME_DIR CONTAINER_HOME HOST_LINK_PREFIX TMPFS_SIZE DOCKERFILE SKEL_DIR)
  local envvals=() k
  for k in "${keys[@]}"; do
    eval "envvals+=(\"\${AITAINER_$k:-}\")"
  done

  local rt img name usr hdir chome lpfx tsz dfile skdir
  # Unit separator, not tab: IFS whitespace would collapse empty fields.
  # skel_dir is special: key omitted means /etc/skel, explicit null ("") disables.
  IFS=$'\x1f' read -r rt img name usr hdir chome lpfx tsz dfile skdir < <(
    jq -r '[.runtime, .image, .container_name, .user, .home_dir, .container_home,
            .host_link_prefix, .tmpfs_size, .dockerfile,
            (if has("skel_dir") then (.skel_dir // "") else "/etc/skel" end)]
           | map(if . == null then "" else . end) | join("\u001f")' "$AITAINER_CONFIG_FILE")

  AITAINER_RUNTIME=${rt:-auto}
  AITAINER_IMAGE=${img:-aitainer:latest}
  AITAINER_CONTAINER_NAME=${name:-aitainer}
  AITAINER_USER=${usr:-$(id -un)}
  AITAINER_HOST_LINK_PREFIX=${lpfx:-/host-home}
  AITAINER_TMPFS_SIZE=${tsz:-512m}
  # Empty means disabled (explicit null in config); see extraction above.
  AITAINER_SKEL_DIR=$skdir
  AITAINER_HOME_DIR=$(aitainer::expand_path "${hdir:-$HOME/.cache/aitainer}")
  AITAINER_CONTAINER_HOME=${chome:-/home/$AITAINER_USER}
  if [ -n "$dfile" ]; then
    AITAINER_DOCKERFILE=$(aitainer::expand_path "$dfile")
  else
    aitainer::locate_data
    AITAINER_DOCKERFILE=$AITAINER_DATA_DIR/Dockerfile
  fi

  # Explicit env override allowlist: env > config.json > built-in defaults.
  local i v
  for i in "${!keys[@]}"; do
    v=AITAINER_${keys[$i]}
    [ -n "${envvals[$i]}" ] && printf -v "$v" '%s' "${envvals[$i]}"
  done
  AITAINER_HOME_DIR=$(aitainer::expand_path "$AITAINER_HOME_DIR")
  AITAINER_DOCKERFILE=$(aitainer::expand_path "$AITAINER_DOCKERFILE")
  AITAINER_SKEL_DIR=$(aitainer::expand_path "$AITAINER_SKEL_DIR")

  AITAINER_SEED_SRC=() AITAINER_SEED_MODE=() AITAINER_SEED_DEST=() AITAINER_SEED_NOTE=()
  local s m d c
  while IFS=$'\x1f' read -r s m d c; do
    AITAINER_SEED_SRC+=("$s") AITAINER_SEED_MODE+=("$m")
    AITAINER_SEED_DEST+=("$d") AITAINER_SEED_NOTE+=("$c")
  done < <(jq -r '(.seeds // [])[] | [.src, .mode, (.dest // .src), (.comment // "")]
                 | join("\u001f")' "$AITAINER_CONFIG_FILE")
}

aitainer::detect_runtime() {
  case $AITAINER_RUNTIME in
    auto)
      if command -v podman >/dev/null 2>&1; then printf 'podman\n'
      elif command -v docker >/dev/null 2>&1; then printf 'docker\n'
      else aitainer::die "neither podman nor docker found"; fi ;;
    podman|docker) printf '%s\n' "$AITAINER_RUNTIME" ;;
    *) aitainer::die "invalid AITAINER_RUNTIME: $AITAINER_RUNTIME" ;;
  esac
}

aitainer::has_links() {
  local i
  for i in "${!AITAINER_SEED_MODE[@]}"; do
    [ "${AITAINER_SEED_MODE[$i]}" = link ] && return 0
  done
  return 1
}

# Host path of seed $1 (index).
aitainer::seed_host_src() {
  case ${AITAINER_SEED_SRC[$1]} in
    /*) printf '%s\n' "${AITAINER_SEED_SRC[$1]}" ;;
    *)  printf '%s\n' "$HOME/${AITAINER_SEED_SRC[$1]}" ;;
  esac
}

aitainer::container_running() {
  local rt=$1 state
  state=$("$rt" inspect -f '{{.State.Running}}' "$AITAINER_CONTAINER_NAME" 2>/dev/null) || return 1
  [ "$state" = true ]
}

# Assemble runtime arguments for 'run' into AITAINER_RUN_ARGS. The list ends
# with the image and a bare 'bash'; callers append entrypoint args.
# $1: tty (default) or detach.
aitainer::build_run_args() {
  local mode=${1:-tty} rt i src dest smode ro line selinux_opt=
  rt=$(aitainer::detect_runtime)
  # Under SELinux the container domain can only reach container_file_t files,
  # so ask the runtime to relabel bind sources (",z", shared). Never applied
  # to the read-only $HOME link mount: that would relabel the user's entire
  # home directory and break the host session.
  if command -v selinuxenabled >/dev/null 2>&1 && selinuxenabled 2>/dev/null; then
    selinux_opt=,z
  fi
  AITAINER_RUN_ARGS=(run --rm --name "$AITAINER_CONTAINER_NAME"
    --security-opt=no-new-privileges --cap-drop=ALL
    --tmpfs "/tmp:rw,nosuid,size=$AITAINER_TMPFS_SIZE")
  if [ "$mode" = tty ]; then
    AITAINER_RUN_ARGS+=(-it)
  else
    AITAINER_RUN_ARGS+=(-d)
  fi
  if [ "$rt" = podman ]; then
    AITAINER_RUN_ARGS+=(--userns=keep-id)
  else
    # docker has no keep-id; run as the host uid/gid and pin HOME.
    AITAINER_RUN_ARGS+=(-u "$(id -u):$(id -g)" -e "HOME=$AITAINER_CONTAINER_HOME")
  fi
  AITAINER_RUN_ARGS+=(-v "$AITAINER_HOME_DIR:$AITAINER_CONTAINER_HOME:rw$selinux_opt")

  # Bind mounts sorted by container path so parents mount before children.
  local lines=()
  for i in "${!AITAINER_SEED_SRC[@]}"; do
    src=$(aitainer::seed_host_src "$i")
    case ${AITAINER_SEED_MODE[$i]} in
      bind|bindro)
        [ -e "$src" ] || aitainer::die "bind source missing: $src (create it or fix the manifest)"
        lines+=("$AITAINER_CONTAINER_HOME/${AITAINER_SEED_DEST[$i]}|$src|${AITAINER_SEED_MODE[$i]}") ;;
      link)
        case $src in
          "$HOME"/*) ;;
          *) aitainer::die "link source must be under \$HOME: $src" ;;
        esac ;;
    esac
  done
  if [ "${#lines[@]}" -gt 0 ]; then
    while IFS='|' read -r dest src smode; do
      ro=rw
      [ "$smode" = bindro ] && ro=ro
      AITAINER_RUN_ARGS+=(-v "$src:$dest:$ro$selinux_opt")
    done < <(printf '%s\n' "${lines[@]}" | sort)
  fi

  if aitainer::has_links; then
    AITAINER_RUN_ARGS+=(-v "$HOME:$AITAINER_HOST_LINK_PREFIX:ro")
  fi
  AITAINER_RUN_ARGS+=(-w "$AITAINER_CONTAINER_HOME" "$AITAINER_IMAGE" bash)
}
