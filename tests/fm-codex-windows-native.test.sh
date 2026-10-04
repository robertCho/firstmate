#!/usr/bin/env bash
# Windows Herdr Codex workers must launch the native codex.exe that a bare
# `codex` would run, not npm's POSIX shim: Herdr recognizes an agent from the
# pane's foreground process, and the shim -> node -> codex.exe chain hides it.
# These cases pin bin/fm-codex-lib.sh's resolution through its printed shell
# words on any host by emulating only the architecture and cygpath boundary.
# The live Windows Herdr check is recorded in docs/verification/runtime-backends.md.
set -eu
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=bin/fm-codex-lib.sh
. "$ROOT/bin/fm-codex-lib.sh"
TMP_ROOT=$(fm_test_tmproot fm-codex-windows-native)
trap 'rm -rf "$TMP_ROOT"' EXIT

BASE_PATH=/usr/bin:/bin
FAKE_ARCH=x86_64
uname() {
  case "${1:-}" in
    -m) printf '%s\n' "$FAKE_ARCH" ;;
    *) command uname "$@" ;;
  esac
}
if ! command -v cygpath >/dev/null 2>&1; then
  cygpath() { printf '%s\n' "$2"; }
fi

# new_layout <name>: an npm global prefix whose path has a space and a quote.
new_layout() {
  local base="$TMP_ROOT/$1/npm o'prefix"
  mkdir -p "$base/node_modules/@openai/codex/bin"
  cat > "$base/codex" <<'EOF'
#!/bin/sh
exec node "$basedir/node_modules/@openai/codex/bin/codex.js" "$@"
EOF
  chmod +x "$base/codex"
  printf '// launcher\n' > "$base/node_modules/@openai/codex/bin/codex.js"
  printf '%s' "$base"
}

native() {  # <path>: a stand-in for a native executable, carrying the PE header
  mkdir -p "$(dirname "$1")"
  printf 'MZ\220\0' > "$1"
  chmod +x "$1"
}

# words <PATH>: parse the resolver's shell words back into one per line.
words() {
  local out
  out=$(PATH="$1:$BASE_PATH" fm_codex_windows_native_command) || return 1
  eval "set -- $out"
  printf '%s\n' "$@"
}

expect_npm() {  # <prefix-dir> <exe> <label>
  local pkg expected actual
  pkg=$(cd -P -- "$1/node_modules/@openai/codex" && pwd)
  expected=$(printf '%s\n' CODEX_MANAGED_BY_NPM=1 "CODEX_MANAGED_PACKAGE_ROOT=$(cygpath -w "$pkg")" "$2")
  actual=$(words "$1") || fail "$3: resolver found no native codex.exe"
  [ "$actual" = "$expected" ] || fail "$3: got [$actual], want [$expected]"
}

test_nested_platform_package() {
  local base exe
  base=$(new_layout nested)
  exe="$(cd -P -- "$base" && pwd)/node_modules/@openai/codex/node_modules/@openai/codex-win32-x64/vendor/x86_64-pc-windows-msvc/bin/codex.exe"
  native "$exe"
  native "$base/node_modules/@openai/codex/vendor/x86_64-pc-windows-msvc/bin/codex.exe"
  expect_npm "$base" "$exe" "nested platform package"
  pass "npm shim resolves to its nested vendored codex.exe with the launcher's managed-install environment"
}

test_hoisted_and_vendor_fallbacks() {
  local base real exe
  base=$(new_layout hoisted)
  real=$(cd -P -- "$base" && pwd)
  exe="$real/node_modules/@openai/codex-win32-x64/vendor/x86_64-pc-windows-msvc/bin/codex.exe"
  native "$exe"
  expect_npm "$base" "$exe" "hoisted platform package"
  rm -rf "$real/node_modules/@openai/codex-win32-x64"
  exe="$real/node_modules/@openai/codex/vendor/x86_64-pc-windows-msvc/bin/codex.exe"
  native "$exe"
  expect_npm "$base" "$exe" "package vendor fallback"
  pass "hoisted and package-vendor layouts resolve in the npm launcher's order"
}

test_architecture_selection() {
  local base real arm x64
  base=$(new_layout arch)
  real=$(cd -P -- "$base" && pwd)
  arm="$real/node_modules/@openai/codex/node_modules/@openai/codex-win32-arm64/vendor/aarch64-pc-windows-msvc/bin/codex.exe"
  x64="$real/node_modules/@openai/codex/node_modules/@openai/codex-win32-x64/vendor/x86_64-pc-windows-msvc/bin/codex.exe"
  native "$arm"
  ! words "$base" >/dev/null || fail "an x64 host must never select an ARM64-only build"
  native "$x64"
  FAKE_ARCH=aarch64 expect_npm "$base" "$arm" "ARM64 host"
  rm -f "$arm"
  FAKE_ARCH=aarch64 expect_npm "$base" "$x64" "ARM64 host x64 fallback"
  pass "ARM64 hosts prefer the ARM64 build and fall back to x64; x64 hosts never pick ARM64"
}

test_only_the_codex_bare_launch_runs() {
  local base dir actual
  base=$(new_layout precedence)
  native "$base/node_modules/@openai/codex/node_modules/@openai/codex-win32-x64/vendor/x86_64-pc-windows-msvc/bin/codex.exe"
  dir="$TMP_ROOT/precedence/native bin"
  native "$dir/codex"
  actual=$(words "$dir:$base") || fail "a native codex first on PATH must resolve"
  [ "$actual" = "$dir/codex" ] || fail "the native codex a bare launch runs must be used as-is: $actual"
  actual=$(words "$base:$dir") || fail "the npm shim first on PATH must resolve"
  case "$actual" in
    CODEX_MANAGED_BY_NPM=1*) ;;
    *) fail "a native codex later on PATH than the shim must not replace it: $actual" ;;
  esac
  pass "resolution follows the codex a bare launch runs, never another install later on PATH"
}

test_refusals() {
  local base
  base=$(new_layout missing)
  ! words "$base" >/dev/null || fail "a shim without any vendored codex.exe must not resolve"
  native "$base/node_modules/@openai/codex/node_modules/@openai/codex-win32-x64/vendor/x86_64-pc-windows-msvc/bin/codex.exe"
  rm -f "$base/node_modules/@openai/codex/bin/codex.js"
  ! words "$base" >/dev/null || fail "a codex script outside an npm package must not resolve"
  ! words "$TMP_ROOT/missing/empty" >/dev/null || fail "an absent codex must not resolve"
  pass "a non-npm script, a missing vendored build, or no codex leaves the bare launch unchanged"
}

test_nested_platform_package
test_hoisted_and_vendor_fallbacks
test_architecture_selection
test_only_the_codex_bare_launch_runs
test_refusals
