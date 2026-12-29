# Sourced by one-shot zsh callers. Only this invocation's mktemp child
# is disposable. Never remove a caller-supplied root or a developer build.
temporary_output=""
cleanup_output() {
  [[ -n "$temporary_output" && -d "$temporary_output" ]] || return 0
  if [[ ${WINDSIFY_KEEP_BUILD:-0} == 1 ]]; then
    print -u2 "Kept build output: $temporary_output"
  else
    /bin/rm -R "$temporary_output"
  fi
}

start_output() {
  local parent=${WINDSIFY_BUILD_ROOT:-$1}
  [[ $parent == /* ]] || { print -u2 "Build output root must be absolute"; return 64; }
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
  mkdir -p "$parent"
  temporary_output=$(mktemp -d "$parent/windsify-build.XXXXXX")
  export WINDSIFY_BUILD_ROOT="$temporary_output"
}
