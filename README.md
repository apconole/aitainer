# aitainer

Scripts to build and run an isolated opencode environment in a container for
any user on any Linux host. The image is Fedora plus a development toolchain.
Per-user state lives in two places:

- `~/.config/aitainer/config.json`: settings and a seeding manifest that
  decides which host files are copied, symlinked, or bind mounted into the
  container. Parsed as data only (never sourced by a shell); see
  `man 5 aitainer-config.json`.
- `~/.cache/aitainer`: the isolated home directory on the host, bind mounted
  as `/home/<user>` inside the container.

## Requirements

Linux, bash, jq, podman (preferred) or docker, rsync, git, ssh-keygen.

## Install

    make install PREFIX=~/.local   # binds to ~/.local/bin by default

Or run directly from the repo: `src/aitainer`.

## Quickstart

    aitainer init          # writes the config, creates the isolated home
    $EDITOR ~/.config/aitainer/config.json
    aitainer build         # builds aitainer:latest
    aitainer credentials   # git identity, ssh key, opencode auth
    aitainer run           # interactive shell in the container

## Commands

    aitainer init [--force]              create config and isolated home
    aitainer config get|set|dump|seed    inspect and edit the config
    aitainer build [-t image] [--base]   build the image
    aitainer home [create|update|status] provision the isolated home
    aitainer credentials                 set up git identity, ssh key, auth
    aitainer run [--dry-run] [command]   start the container
    aitainer enter                       shell into the running container
    aitainer exec [--start] command      run a command in the container
    aitainer copy [-i] src dst           copy files with the container
    aitainer clean [--home] [--image]    remove container, home, image
    aitainer status [--all] [--json]     show container/image/rebuild state

See `man 1 aitainer` for an overview and one man page per command.

## Notes

- podman uses `--userns=keep-id` so file ownership matches the host user.
  docker has no equivalent; there we run as the host uid/gid and pin HOME,
  which works rootful but not with rootless docker userns remapping.
- The image creates no user account; the runtime injects the passwd entry.
