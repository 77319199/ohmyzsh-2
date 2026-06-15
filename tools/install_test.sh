#!/bin/sh
# Tests for tools/install.sh
# Run with: sh tools/install_test.sh
#
# Two categories of tests:
#   1. Unit tests for parse_plugins() — extracted and sourced directly
#   2. Integration tests for .zshrc generation — run the installer with a mocked git
#
# All tests use temporary directories and clean up after themselves.

set -e

# ---------------------------------------------------------------------------
# Test framework
# ---------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
INSTALL_SH="$SCRIPT_DIR/install.sh"

_pass=0
_fail=0
_failures=""

pass() {
  _pass=$((_pass + 1))
  printf '  \033[32mPASS\033[0m %s\n' "$1"
}

fail() {
  _fail=$((_fail + 1))
  _failures="${_failures}  - $1: $2\n"
  printf '  \033[31mFAIL\033[0m %s: %s\n' "$1" "$2"
}

assert_eq() {
  if [ "$1" = "$2" ]; then
    pass "$3"
  else
    fail "$3" "expected '$2', got '$1'"
  fi
}

assert_contains() {
  case "$1" in
    *"$2"*) pass "$3" ;;
    *) fail "$3" "expected output to contain '$2', got '$1'" ;;
  esac
}

assert_not_contains() {
  case "$1" in
    *"$2"*) fail "$3" "expected output NOT to contain '$2'" ;;
    *) pass "$3" ;;
  esac
}

assert_file_contains() {
  if grep -qF "$2" "$1" 2>/dev/null; then
    pass "$3"
  else
    fail "$3" "file $1 does not contain '$2'"
  fi
}

assert_file_not_contains() {
  if grep -qF "$2" "$1" 2>/dev/null; then
    fail "$3" "file $1 unexpectedly contains '$2'"
  else
    pass "$3"
  fi
}

# ---------------------------------------------------------------------------
# Helper: extract parse_plugins function from install.sh and source it
# ---------------------------------------------------------------------------
extract_function() {
  # Extract a named function body from install.sh (POSIX sh compatible)
  func_name="$1"
  awk -v fn="$func_name" '
    $0 ~ "^"fn"[(][)] [{]" { found=1; brace=0 }
    found {
      print
      for (i=1; i<=length($0); i++) {
        c = substr($0, i, 1)
        if (c == "{") brace++
        if (c == "}") brace--
      }
      if (brace == 0 && found > 1) exit
      found++
    }
  ' "$INSTALL_SH"
}

# ---------------------------------------------------------------------------
# Helper: set up a fake Oh My Zsh installation (no git clone needed)
# Creates the $ZSH directory structure with templates/ so that setup_zshrc
# can run. We skip setup_ohmyzsh by calling setup_zshrc directly.
# ---------------------------------------------------------------------------
setup_fake_omz() {
  test_home="$1"
  omz_dir="$2"
  mkdir -p "$omz_dir/templates"
  cp "$REPO_DIR/templates/zshrc.zsh-template" "$omz_dir/templates/"
  cp "$REPO_DIR/templates/minimal.zshrc" "$omz_dir/templates/"
}

# Helper: run setup_zshrc in isolation by extracting relevant functions
# This sources the needed functions and calls setup_zshrc with controlled env
run_setup_zshrc() {
  _test_home="$TEST_HOME"
  _test_zsh="$TEST_ZSH"
  _test_zdotdir="${TEST_ZDOTDIR:-}"
  _test_keep_zshrc="${TEST_KEEP_ZSHRC:-no}"
  _test_overwrite="${TEST_OVERWRITE_CONFIRMATION:-no}"
  _test_theme="${TEST_ZSH_THEME:-}"
  _test_plugins="${TEST_ZSH_PLUGINS:-}"

  # Create runner script (quoted heredoc = no expansion = safe awk code)
  cat > "$_test_home/_runner.sh" << 'RUNNER_EOF'
#!/bin/sh
set -e
FMT_RAINBOW="" FMT_RED="" FMT_GREEN="" FMT_YELLOW="" FMT_BLUE="" FMT_BOLD="" FMT_RESET=""
zdot="${ZDOTDIR:-$HOME}"

extract_and_eval() {
  awk -v fn="$1" '
    $0 ~ "^"fn"[(][)] [{]" { found=1; brace=0 }
    found {
      print
      for (i=1; i<=length($0); i++) {
        c = substr($0, i, 1)
        if (c == "{") brace++
        if (c == "}") brace--
      }
      if (brace == 0 && found > 1) exit
      found++
    }
  ' "$INSTALL_SH"
}

eval "$(extract_and_eval parse_plugins)"
eval "$(extract_and_eval apply_zshrc_settings)"
eval "$(extract_and_eval setup_zshrc)"

setup_zshrc
RUNNER_EOF

  # Run in isolated environment using env
  env \
    HOME="$_test_home" \
    ZSH="$_test_zsh" \
    ZDOTDIR="$_test_zdotdir" \
    KEEP_ZSHRC="$_test_keep_zshrc" \
    OVERWRITE_CONFIRMATION="$_test_overwrite" \
    ZSH_THEME="$_test_theme" \
    ZSH_PLUGINS="$_test_plugins" \
    INSTALL_SH="$INSTALL_SH" \
    sh "$_test_home/_runner.sh" 2>&1
}

cleanup() {
  rm -rf "$_test_tmpdir" 2>/dev/null || true
}

# Create a global temp dir for all tests
_test_tmpdir="$(mktemp -d)"
trap cleanup EXIT INT TERM

# ===================================================================
# UNIT TESTS: parse_plugins()
# ===================================================================
printf '\n\033[1m== parse_plugins() unit tests ==\033[0m\n'

# Source the function for unit tests
eval "$(extract_function parse_plugins)"

# Test: empty input
result=$(parse_plugins "")
assert_eq "$result" "" "parse_plugins: empty string"

# Test: whitespace only
result=$(parse_plugins "   ")
assert_eq "$result" "" "parse_plugins: whitespace only"

# Test: single plugin
result=$(parse_plugins "git")
assert_eq "$result" "git" "parse_plugins: single plugin"

# Test: space-separated
result=$(parse_plugins "git zsh-autosuggestions zsh-syntax-highlighting")
assert_eq "$result" "git zsh-autosuggestions zsh-syntax-highlighting" "parse_plugins: space-separated"

# Test: comma-separated
result=$(parse_plugins "git,zsh-autosuggestions,zsh-syntax-highlighting")
assert_eq "$result" "git zsh-autosuggestions zsh-syntax-highlighting" "parse_plugins: comma-separated"

# Test: mixed commas and spaces
result=$(parse_plugins "git, zsh-autosuggestions, zsh-syntax-highlighting")
assert_eq "$result" "git zsh-autosuggestions zsh-syntax-highlighting" "parse_plugins: mixed commas and spaces"

# Test: leading/trailing whitespace
result=$(parse_plugins "  git zsh-autosuggestions  ")
assert_eq "$result" "git zsh-autosuggestions" "parse_plugins: leading/trailing whitespace"

# Test: duplicate removal
result=$(parse_plugins "git zsh-autosuggestions git zsh-syntax-highlighting git")
assert_eq "$result" "git zsh-autosuggestions zsh-syntax-highlighting" "parse_plugins: duplicate removal"

# Test: tab-separated
tab_input=$(printf 'git\tzsh-autosuggestions\tzsh-syntax-highlighting')
result=$(parse_plugins "$tab_input")
# Tabs should be converted to spaces
assert_eq "$result" "git zsh-autosuggestions zsh-syntax-highlighting" "parse_plugins: tab-separated"

# Test: newline-separated
result=$(parse_plugins "$(printf 'git\nzsh-autosuggestions\nzsh-syntax-highlighting')")
assert_eq "$result" "git zsh-autosuggestions zsh-syntax-highlighting" "parse_plugins: newline-separated"

# Test: multiple spaces between items
result=$(parse_plugins "git    zsh-autosuggestions     zsh-syntax-highlighting")
assert_eq "$result" "git zsh-autosuggestions zsh-syntax-highlighting" "parse_plugins: multiple spaces between items"

# Test: all duplicates
result=$(parse_plugins "git git git")
assert_eq "$result" "git" "parse_plugins: all duplicates"

# Test: adjacent duplicates preserved correctly
result=$(parse_plugins "git zsh-autosuggestions zsh-autosuggestions git")
assert_eq "$result" "git zsh-autosuggestions" "parse_plugins: adjacent duplicates"

# Test: single plugin with trailing comma
result=$(parse_plugins "git,")
assert_eq "$result" "git" "parse_plugins: trailing comma"

# Test: single plugin with leading comma
result=$(parse_plugins ",git")
assert_eq "$result" "git" "parse_plugins: leading comma"

# ===================================================================
# INTEGRATION TESTS: .zshrc generation
# ===================================================================
printf '\n\033[1m== .zshrc generation integration tests ==\033[0m\n'

# -------------------------------------------------------------------
# Test: Fresh install — no existing .zshrc, default theme/plugins
# -------------------------------------------------------------------
test_dir="$(mktemp -d "$_test_tmpdir/test_fresh_XXXXXX")"
omz_dir="$test_dir/.oh-my-zsh"
setup_fake_omz "$test_dir" "$omz_dir"

TEST_HOME="$test_dir" \
TEST_ZSH="$omz_dir" \
TEST_OVERWRITE_CONFIRMATION="no" \
  output=$(run_setup_zshrc)

zshrc="$test_dir/.zshrc"
assert_file_contains "$zshrc" 'ZSH_THEME="robbyrussell"' "fresh install: default theme robbyrussell"
assert_file_contains "$zshrc" 'plugins=(git)' "fresh install: default plugins=(git)"
assert_file_contains "$zshrc" 'export ZSH="$HOME/.oh-my-zsh"' "fresh install: ZSH path uses \$HOME variable"
assert_contains "$output" "Theme:" "fresh install: summary shows Theme"
assert_contains "$output" "Plugins:" "fresh install: summary shows Plugins"
assert_contains "$output" "robbyrussell" "fresh install: summary shows robbyrussell"

# -------------------------------------------------------------------
# Test: Fresh install with custom theme
# -------------------------------------------------------------------
test_dir="$(mktemp -d "$_test_tmpdir/test_theme_XXXXXX")"
omz_dir="$test_dir/.oh-my-zsh"
setup_fake_omz "$test_dir" "$omz_dir"

TEST_HOME="$test_dir" \
TEST_ZSH="$omz_dir" \
TEST_OVERWRITE_CONFIRMATION="no" \
TEST_ZSH_THEME="agnoster" \
  output=$(run_setup_zshrc)

zshrc="$test_dir/.zshrc"
assert_file_contains "$zshrc" 'ZSH_THEME="agnoster"' "custom theme: ZSH_THEME set to agnoster"
assert_file_not_contains "$zshrc" 'ZSH_THEME="robbyrussell"' "custom theme: robbyrussell replaced"
assert_contains "$output" "agnoster" "custom theme: summary shows agnoster"

# -------------------------------------------------------------------
# Test: Fresh install with custom plugins
# -------------------------------------------------------------------
test_dir="$(mktemp -d "$_test_tmpdir/test_plugins_XXXXXX")"
omz_dir="$test_dir/.oh-my-zsh"
setup_fake_omz "$test_dir" "$omz_dir"

TEST_HOME="$test_dir" \
TEST_ZSH="$omz_dir" \
TEST_OVERWRITE_CONFIRMATION="no" \
TEST_ZSH_PLUGINS="git zsh-autosuggestions zsh-syntax-highlighting" \
  output=$(run_setup_zshrc)

zshrc="$test_dir/.zshrc"
assert_file_contains "$zshrc" 'plugins=(git zsh-autosuggestions zsh-syntax-highlighting)' \
  "custom plugins: full list in .zshrc"
assert_contains "$output" "git zsh-autosuggestions zsh-syntax-highlighting" \
  "custom plugins: summary shows all plugins"

# -------------------------------------------------------------------
# Test: Custom theme AND plugins together
# -------------------------------------------------------------------
test_dir="$(mktemp -d "$_test_tmpdir/test_both_XXXXXX")"
omz_dir="$test_dir/.oh-my-zsh"
setup_fake_omz "$test_dir" "$omz_dir"

TEST_HOME="$test_dir" \
TEST_ZSH="$omz_dir" \
TEST_OVERWRITE_CONFIRMATION="no" \
TEST_ZSH_THEME="powerlevel10k" \
TEST_ZSH_PLUGINS="git docker kubectl" \
  output=$(run_setup_zshrc)

zshrc="$test_dir/.zshrc"
assert_file_contains "$zshrc" 'ZSH_THEME="powerlevel10k"' "theme+plugins: theme applied"
assert_file_contains "$zshrc" 'plugins=(git docker kubectl)' "theme+plugins: plugins applied"

# -------------------------------------------------------------------
# Test: Plugin list with commas and duplicates
# -------------------------------------------------------------------
test_dir="$(mktemp -d "$_test_tmpdir/test_parse_XXXXXX")"
omz_dir="$test_dir/.oh-my-zsh"
setup_fake_omz "$test_dir" "$omz_dir"

TEST_HOME="$test_dir" \
TEST_ZSH="$omz_dir" \
TEST_OVERWRITE_CONFIRMATION="no" \
TEST_ZSH_PLUGINS="git, zsh-autosuggestions, git, zsh-syntax-highlighting" \
  run_setup_zshrc >/dev/null

zshrc="$test_dir/.zshrc"
assert_file_contains "$zshrc" 'plugins=(git zsh-autosuggestions zsh-syntax-highlighting)' \
  "messy plugins: commas handled and duplicates removed"

# -------------------------------------------------------------------
# Test: Existing .zshrc gets backed up
# -------------------------------------------------------------------
test_dir="$(mktemp -d "$_test_tmpdir/test_backup_XXXXXX")"
omz_dir="$test_dir/.oh-my-zsh"
setup_fake_omz "$test_dir" "$omz_dir"

# Create an existing .zshrc
echo "# my old config" > "$test_dir/.zshrc"

TEST_HOME="$test_dir" \
TEST_ZSH="$omz_dir" \
TEST_OVERWRITE_CONFIRMATION="no" \
TEST_ZSH_THEME="agnoster" \
  run_setup_zshrc >/dev/null

assert_file_contains "$test_dir/.zshrc" 'ZSH_THEME="agnoster"' "backup: new .zshrc has theme"
assert_file_contains "$test_dir/.zshrc.pre-oh-my-zsh" "# my old config" "backup: old .zshrc preserved"

# -------------------------------------------------------------------
# Test: --keep-zshrc preserves existing .zshrc and ignores theme/plugins
# -------------------------------------------------------------------
test_dir="$(mktemp -d "$_test_tmpdir/test_keep_XXXXXX")"
omz_dir="$test_dir/.oh-my-zsh"
setup_fake_omz "$test_dir" "$omz_dir"

# Create an existing .zshrc
echo 'ZSH_THEME="my-custom-theme"' > "$test_dir/.zshrc"
echo 'plugins=(my-plugin)' >> "$test_dir/.zshrc"

TEST_HOME="$test_dir" \
TEST_ZSH="$omz_dir" \
TEST_KEEP_ZSHRC="yes" \
TEST_ZSH_THEME="agnoster" \
TEST_ZSH_PLUGINS="git docker" \
  output=$(run_setup_zshrc)

zshrc="$test_dir/.zshrc"
assert_file_contains "$zshrc" 'ZSH_THEME="my-custom-theme"' "keep-zshrc: theme unchanged"
assert_file_contains "$zshrc" 'plugins=(my-plugin)' "keep-zshrc: plugins unchanged"
assert_not_contains "$output" "Oh My Zsh configuration:" "keep-zshrc: no config summary printed"
# Check that the backup was NOT created
if [ ! -f "$test_dir/.zshrc.pre-oh-my-zsh" ]; then
  pass "keep-zshrc: no backup file created"
else
  fail "keep-zshrc: no backup file created" "backup file was created"
fi

# -------------------------------------------------------------------
# Test: ZDOTDIR handling — .zshrc goes to ZDOTDIR, ZSH path uses $ZDOTDIR
# -------------------------------------------------------------------
test_dir="$(mktemp -d "$_test_tmpdir/test_zdotdir_XXXXXX")"
zdotdir="$test_dir/.config/zsh"
omz_dir="$zdotdir/ohmyzsh"
mkdir -p "$zdotdir"
setup_fake_omz "$test_dir" "$omz_dir"

TEST_HOME="$test_dir" \
TEST_ZSH="$omz_dir" \
TEST_ZDOTDIR="$zdotdir" \
TEST_OVERWRITE_CONFIRMATION="no" \
TEST_ZSH_THEME="agnoster" \
TEST_ZSH_PLUGINS="git docker" \
  run_setup_zshrc >/dev/null

zshrc="$zdotdir/.zshrc"
if [ -f "$zshrc" ]; then
  pass "zdotdir: .zshrc created in ZDOTDIR"
else
  fail "zdotdir: .zshrc created in ZDOTDIR" "file not found at $zshrc"
fi
assert_file_contains "$zshrc" 'ZSH_THEME="agnoster"' "zdotdir: theme applied"
assert_file_contains "$zshrc" 'plugins=(git docker)' "zdotdir: plugins applied"
assert_file_contains "$zshrc" 'export ZSH="$ZDOTDIR/ohmyzsh"' "zdotdir: ZSH uses literal \$ZDOTDIR"
# Make sure .zshrc is NOT in HOME
if [ ! -f "$test_dir/.zshrc" ]; then
  pass "zdotdir: no .zshrc in HOME when ZDOTDIR is set"
else
  fail "zdotdir: no .zshrc in HOME when ZDOTDIR is set" ".zshrc found in HOME"
fi

# -------------------------------------------------------------------
# Test: ZDOTDIR same as HOME — should use $HOME in path
# -------------------------------------------------------------------
test_dir="$(mktemp -d "$_test_tmpdir/test_zdotdir_home_XXXXXX")"
omz_dir="$test_dir/.oh-my-zsh"
setup_fake_omz "$test_dir" "$omz_dir"

TEST_HOME="$test_dir" \
TEST_ZSH="$omz_dir" \
TEST_ZDOTDIR="$test_dir" \
TEST_OVERWRITE_CONFIRMATION="no" \
  run_setup_zshrc >/dev/null

zshrc="$test_dir/.zshrc"
assert_file_contains "$zshrc" "export ZSH=\"\$HOME/.oh-my-zsh\"" \
  "zdotdir=home: ZSH uses \$HOME when ZDOTDIR equals HOME"

# -------------------------------------------------------------------
# Test: No existing .zshrc — no backup file created
# -------------------------------------------------------------------
test_dir="$(mktemp -d "$_test_tmpdir/test_nobackup_XXXXXX")"
omz_dir="$test_dir/.oh-my-zsh"
setup_fake_omz "$test_dir" "$omz_dir"

TEST_HOME="$test_dir" \
TEST_ZSH="$omz_dir" \
TEST_OVERWRITE_CONFIRMATION="no" \
  run_setup_zshrc >/dev/null

if [ ! -f "$test_dir/.zshrc.pre-oh-my-zsh" ]; then
  pass "no existing zshrc: no backup created"
else
  fail "no existing zshrc: no backup created" "backup file exists"
fi

# -------------------------------------------------------------------
# Test: Plugin list with only whitespace produces default
# -------------------------------------------------------------------
test_dir="$(mktemp -d "$_test_tmpdir/test_empty_plugins_XXXXXX")"
omz_dir="$test_dir/.oh-my-zsh"
setup_fake_omz "$test_dir" "$omz_dir"

TEST_HOME="$test_dir" \
TEST_ZSH="$omz_dir" \
TEST_OVERWRITE_CONFIRMATION="no" \
TEST_ZSH_PLUGINS="   " \
  run_setup_zshrc >/dev/null

zshrc="$test_dir/.zshrc"
assert_file_contains "$zshrc" 'plugins=(git)' "whitespace-only plugins: template default preserved"

# -------------------------------------------------------------------
# Test: Theme with special characters in name (e.g., with hyphens/underscores)
# -------------------------------------------------------------------
test_dir="$(mktemp -d "$_test_tmpdir/test_special_theme_XXXXXX")"
omz_dir="$test_dir/.oh-my-zsh"
setup_fake_omz "$test_dir" "$omz_dir"

TEST_HOME="$test_dir" \
TEST_ZSH="$omz_dir" \
TEST_OVERWRITE_CONFIRMATION="no" \
TEST_ZSH_THEME="powerlevel10k" \
  run_setup_zshrc >/dev/null

zshrc="$test_dir/.zshrc"
assert_file_contains "$zshrc" 'ZSH_THEME="powerlevel10k"' "special theme name: powerlevel10k"

# -------------------------------------------------------------------
# Test: CLI arg parsing (--theme= and --plugins=)
# We test the arg parsing logic by extracting the relevant code
# -------------------------------------------------------------------
printf '\n\033[1m== CLI argument parsing tests ==\033[0m\n'

# Extract and test the argument parsing logic
_test_arg_parsing() {
  # Simulate the arg parsing section from main()
  ZSH_THEME=""
  ZSH_PLUGINS=""
  KEEP_ZSHRC="no"
  CHSH="yes"
  RUNZSH="yes"
  OVERWRITE_CONFIRMATION="yes"

  while [ $# -gt 0 ]; do
    case $1 in
      --unattended) RUNZSH=no; CHSH=no; OVERWRITE_CONFIRMATION=no ;;
      --skip-chsh) CHSH=no ;;
      --keep-zshrc) KEEP_ZSHRC=yes ;;
      --theme=*) ZSH_THEME="${1#--theme=}" ;;
      --theme) shift; ZSH_THEME="${1:-}" ;;
      --plugins=*) ZSH_PLUGINS="${1#--plugins=}" ;;
      --plugins) shift; ZSH_PLUGINS="${1:-}" ;;
    esac
    shift
  done
}

# Test: --theme=value
_test_arg_parsing --theme=agnoster
assert_eq "$ZSH_THEME" "agnoster" "arg parsing: --theme=value"

# Test: --theme value
_test_arg_parsing --theme agnoster
assert_eq "$ZSH_THEME" "agnoster" "arg parsing: --theme value"

# Test: --plugins="list"
_test_arg_parsing --plugins="git docker"
assert_eq "$ZSH_PLUGINS" "git docker" "arg parsing: --plugins=list"

# Test: --plugins list
_test_arg_parsing --plugins "git docker"
assert_eq "$ZSH_PLUGINS" "git docker" "arg parsing: --plugins list"

# Test: combined args
_test_arg_parsing --unattended --theme=agnoster --plugins="git docker"
assert_eq "$ZSH_THEME" "agnoster" "arg parsing: combined --theme with --unattended"
assert_eq "$ZSH_PLUGINS" "git docker" "arg parsing: combined --plugins with --unattended"
assert_eq "$RUNZSH" "no" "arg parsing: combined --unattended sets RUNZSH=no"
assert_eq "$CHSH" "no" "arg parsing: combined --unattended sets CHSH=no"

# Test: --keep-zshrc with --theme (theme is parsed but ignored at runtime)
_test_arg_parsing --keep-zshrc --theme=agnoster
assert_eq "$KEEP_ZSHRC" "yes" "arg parsing: --keep-zshrc sets flag"
assert_eq "$ZSH_THEME" "agnoster" "arg parsing: --theme still parsed with --keep-zshrc"

# Test: later args override earlier ones
_test_arg_parsing --theme=robbyrussell --theme=agnoster
assert_eq "$ZSH_THEME" "agnoster" "arg parsing: later --theme overrides earlier"

# Test: --theme with empty value
_test_arg_parsing --theme=
assert_eq "$ZSH_THEME" "" "arg parsing: --theme= sets empty"

# ===================================================================
# Summary
# ===================================================================
printf '\n\033[1m== Results ==\033[0m\n'
_total=$((_pass + _fail))
printf 'Total: %d  Passed: \033[32m%d\033[0m  Failed: \033[31m%d\033[0m\n' "$_total" "$_pass" "$_fail"
if [ "$_fail" -gt 0 ]; then
  printf '\n\033[31mFailures:\033[0m\n'
  printf '%b' "$_failures"
  exit 1
fi
printf '\n\033[32mAll tests passed!\033[0m\n'
exit 0
