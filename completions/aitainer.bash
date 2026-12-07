# bash completion for aitainer. Install to a bash-completion completions dir.

_aitainer() {
  local cur cmds keys
  COMPREPLY=()
  cur=${COMP_WORDS[COMP_CWORD]}
  if [ "$COMP_CWORD" -eq 1 ]; then
    cmds="help build clean config copy credentials enter exec home init run status"
    COMPREPLY=($(compgen -W "$cmds" -- "$cur"))
    return
  fi
  case ${COMP_WORDS[1]} in
    config)
      if [ "$COMP_CWORD" -eq 2 ]; then
        COMPREPLY=($(compgen -W "get set dump seed path" -- "$cur"))
        return
      fi
      keys="runtime image container_name user home_dir container_home \
            host_link_prefix tmpfs_size dockerfile seeds"
      case ${COMP_WORDS[2]} in
        get)   COMPREPLY=($(compgen -W "$keys" -- "$cur")) ;;
        set)   [ "$COMP_CWORD" -eq 3 ] && COMPREPLY=($(compgen -W "$keys" -- "$cur")) ;;
        seed)  [ "$COMP_CWORD" -eq 3 ] && COMPREPLY=($(compgen -W "add rm" -- "$cur")) ;;
      esac ;;
    init)      COMPREPLY=($(compgen -W "--force" -- "$cur")) ;;
    build)     COMPREPLY=($(compgen -W "-t --base" -- "$cur")) ;;
    home)      COMPREPLY=($(compgen -W "create update status" -- "$cur")) ;;
    credentials) COMPREPLY=($(compgen -W "--name --email" -- "$cur")) ;;
    run)       COMPREPLY=($(compgen -W "--dry-run" -- "$cur")) ;;
    exec)      COMPREPLY=($(compgen -W "--start" -- "$cur")) ;;
    copy)      COMPREPLY=($(compgen -W "-i" -- "$cur")) ;;
    clean)     COMPREPLY=($(compgen -W "--home --image -y --yes" -- "$cur")) ;;
    status)    COMPREPLY=($(compgen -W "--all --json" -- "$cur")) ;;
  esac
}
complete -F _aitainer aitainer
