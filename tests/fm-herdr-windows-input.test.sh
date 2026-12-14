#!/usr/bin/env bash
# Literal terminal input must survive the native Herdr boundary on Windows.
# The live Windows Cursor check proves /exit reaches the real harness.
set -eu
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
TMP_ROOT=$(fm_test_tmproot fm-herdr-windows-input)
trap 'rm -rf "$TMP_ROOT"' EXIT
mkdir -p "$TMP_ROOT/bin"
cat > "$TMP_ROOT/bin/herdr" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "${MSYS_NO_PATHCONV:-}" "$@"
EOF
chmod +x "$TMP_ROOT/bin/herdr"
export PATH="$TMP_ROOT/bin:$PATH"
# shellcheck source=bin/backends/herdr.sh
. "$ROOT/bin/backends/herdr.sh"
# shellcheck disable=SC2016 # The input must stay literal across the transport.
for text in /exit /quit 'C:/some path/file' 'literal $HOME and $(command)'; do
  output=$(fm_backend_herdr_cli fm-lab-input pane send-text w1:p2 "$text")
  expected=$(printf '1\npane\nsend-text\nw1:p2\n%s\n--session\nfm-lab-input' "$text")
  [ "$output" = "$expected" ] || fail "literal Herdr input changed: $text"
done
output=$(MSYS_NO_PATHCONV='' fm_backend_herdr_cli fm-lab-input workspace create --cwd /tmp/project)
[ "${output%%$'\n'*}" = '' ] || fail 'filesystem operations must retain ordinary path conversion'
pass 'Herdr terminal input disables MSYS path conversion without changing filesystem operations'
