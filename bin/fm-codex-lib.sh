#!/usr/bin/env bash
# Native Codex executable resolution for Windows Herdr worker launches.
# Sourced by bin/fm-spawn.sh. This file is sourced by scripts and has no side
# effects on source.
#
# Why this exists: Herdr on native Windows recognizes an agent pane from the
# pane's foreground process. A bare `codex` in Git Bash resolves to npm's POSIX
# shim, which execs `node codex.js`, which spawns the vendored codex.exe; with
# that chain Herdr reports only the pane's PowerShell host as foreground, so
# `agent list` stays empty, `agent_status` stays unknown, and control reads a
# live worker as already stopped. Launching the same vendored codex.exe
# directly makes it the foreground process, so Herdr recognizes `codex` and
# derives its status from its own screen rules, while the worker keeps its
# `--disable hooks` protection against the hook-trust modal. Codex's hook layer
# plays no part in this: Herdr's Codex hook only reports a session identity.
# docs/verification/runtime-backends.md records the live evidence.
#
# Only what a bare `codex` would run is resolved, never another install found
# later on PATH, so the rewrite changes the process shape and nothing else:
#   - a native executable is already what bare `codex` runs and is used as-is;
#   - npm's shim maps to its own package's vendored codex.exe, searched in the
#     npm launcher's order: the platform package nested under @openai/codex,
#     then hoisted beside it, then the package's own vendor directory. The
#     launcher marks its child CODEX_MANAGED_BY_NPM=1 with
#     CODEX_MANAGED_PACKAGE_ROOT, and the same two variables are set here so
#     Codex's install-management behavior is unchanged.
# The x64 build is the fallback on an ARM64 host because it runs emulated
# there; an ARM64 build never runs on an x64 host, so it is never tried there.
# The caller owns the Windows gate: the paths are Windows-only by construction.

# POSIX single-quoted shell word for $1.
fm_codex_shell_word() {  # <text>
  local q="'\\''"
  printf "'%s'" "${1//\'/$q}"
}

# Platform package and target triple pairs to try, best first, one per line.
fm_codex_windows_targets() {
  case "$(uname -m)" in
    aarch64|arm64)
      printf '%s\n' 'codex-win32-arm64 aarch64-pc-windows-msvc' 'codex-win32-x64 x86_64-pc-windows-msvc'
      ;;
    *) printf '%s\n' 'codex-win32-x64 x86_64-pc-windows-msvc' ;;
  esac
}

# Prints the shell words that start native Codex in place of a bare `codex`,
# or returns 1 when the `codex` on PATH maps to no native executable.
fm_codex_windows_native_command() {
  local codex pkg platform triple candidate
  codex=$(type -P codex 2>/dev/null || true)
  [ -n "$codex" ] && [ -f "$codex" ] && [ -s "$codex" ] || return 1
  # Git Bash reports a PATH codex.exe without its suffix, so identify a native
  # executable by its PE "MZ" header rather than by name.
  if [ "$(head -c 2 -- "$codex" 2>/dev/null)" = MZ ]; then
    fm_codex_shell_word "$codex"
    return 0
  fi
  pkg="$(dirname -- "$codex")/node_modules/@openai/codex"
  [ -f "$pkg/bin/codex.js" ] || return 1
  pkg=$(cd -P -- "$pkg" && pwd) || return 1
  while read -r platform triple; do
    for candidate in \
      "$pkg/node_modules/@openai/$platform/vendor/$triple/bin/codex.exe" \
      "$(dirname -- "$pkg")/$platform/vendor/$triple/bin/codex.exe" \
      "$pkg/vendor/$triple/bin/codex.exe"; do
      [ -f "$candidate" ] && [ -s "$candidate" ] || continue
      printf 'CODEX_MANAGED_BY_NPM=1 CODEX_MANAGED_PACKAGE_ROOT=%s %s' \
        "$(fm_codex_shell_word "$(cygpath -w "$pkg")")" "$(fm_codex_shell_word "$candidate")"
      return 0
    done
  done < <(fm_codex_windows_targets)
  return 1
}
