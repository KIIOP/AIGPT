#!/usr/bin/env bash
# 无第三方依赖的回归测试：只加载纯函数，不执行实际服务器扫描。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCANNER="$ROOT/quick-security-scan.sh"

bash -n "$SCANNER"

load_function() {
    local name="$1" definition
    definition="$(awk -v header="$name() {" '
        $0 == header { active=1 }
        active { print }
        active && $0 == "}" { exit }
    ' "$SCANNER")"
    if [ -z "$definition" ]; then
        printf 'FAIL: 无法找到函数 %s\n' "$name" >&2
        exit 1
    fi
    eval "$definition"
}

load_function is_supported_os
load_function check_sensitive_file
load_function check_root_authorized_keys

QUIET=1
WARNINGS=0
CRITICAL=0
LOG_MESSAGES=""
info() { :; }
ok() { :; }
warn() { WARNINGS=$((WARNINGS + 1)); LOG_MESSAGES+="WARN:$*"$'\n'; }
critical() { CRITICAL=$((CRITICAL + 1)); LOG_MESSAGES+="CRITICAL:$*"$'\n'; }

PASSED=0
assert_eq() {
    local expected="$1" actual="$2" title="$3"
    if [ "$expected" != "$actual" ]; then
        printf 'FAIL: %s (expected=%s actual=%s)\n' "$title" "$expected" "$actual" >&2
        exit 1
    fi
    PASSED=$((PASSED + 1))
    printf 'PASS: %s\n' "$title"
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
TEST_FILE="$TMP/test-file"
printf 'fixture\n' > "$TEST_FILE"

perm_case() {
    local label="$1" mode="$2" mask="$3" expected="$4" group_policy="${5:-}"
    chmod "$mode" "$TEST_FILE"
    WARNINGS=0
    CRITICAL=0
    LOG_MESSAGES=""
    check_sensitive_file "$TEST_FILE" "$mask" "$group_policy"
    assert_eq "$expected" "$WARNINGS" "$label"
}

perm_case 'passwd: 644 允许' 644 7133 0
perm_case 'passwd: 600 允许' 600 7133 0
perm_case 'passwd: 664 禁止组写' 664 7133 1
perm_case 'passwd: 666 禁止其他用户写' 666 7133 1
perm_case 'passwd: 744 禁止执行位' 744 7133 1
perm_case 'shadow: 640 允许' 640 7137 0
perm_case 'shadow: 600 允许' 600 7137 0
perm_case 'shadow: 644 禁止其他用户读' 644 7137 1
perm_case 'shadow: 660 禁止组写' 660 7137 1
perm_case 'shadow: 641 禁止其他用户执行' 641 7137 1
perm_case 'shadow: 4640 禁止特殊位' 4640 7137 1

WARNINGS=0
check_sensitive_file "$TMP/nonexistent" 7137
assert_eq 1 "$WARNINGS" '缺失敏感文件必须有告警'

# 伪造 stat 的属主 UID，不需要执行 chown，也不修改系统文件。
stat() {
    if [ "${MOCK_STAT_UID:-}" != "" ]; then
        printf '%s %s %s\n' "${MOCK_STAT_MODE:-600}" "$MOCK_STAT_UID" "${MOCK_STAT_GROUP:-root}"
    elif [ "${MOCK_STAT_FAIL:-0}" = 1 ]; then
        return 1
    else
        command stat "$@"
    fi
}

WARNINGS=0
CRITICAL=0
MOCK_STAT_UID=12345
check_sensitive_file "$TEST_FILE" 7137
assert_eq 1 "$CRITICAL" '非 root 属主必须是严重告警'
unset MOCK_STAT_UID

WARNINGS=0
MOCK_STAT_FAIL=1
check_sensitive_file "$TEST_FILE" 7137
assert_eq 1 "$WARNINGS" 'stat 失败必须告警'
unset MOCK_STAT_FAIL

WARNINGS=0
CRITICAL=0
MOCK_STAT_UID=0
MOCK_STAT_MODE=640
MOCK_STAT_GROUP=users
check_sensitive_file "$TEST_FILE" 7137 shadow
assert_eq 1 "$WARNINGS" 'shadow 组读不能泄露给普通组'
WARNINGS=0
MOCK_STAT_GROUP=shadow
check_sensitive_file "$TEST_FILE" 7137 shadow
assert_eq 0 "$WARNINGS" 'shadow 组读授予 shadow 组时允许'
unset MOCK_STAT_UID MOCK_STAT_MODE MOCK_STAT_GROUP

for os in debian ubuntu linuxmint pop kali raspbian; do
    is_supported_os "$os" ""
    assert_eq 0 "$?" "原生支持 $os"
done

is_supported_os zorin 'ubuntu debian'
assert_eq 0 "$?" 'ID_LIKE 含 ubuntu/debian 的衍生发行版'
is_supported_os custom 'arch debian'
assert_eq 0 "$?" 'ID_LIKE 多单词匹配'
if is_supported_os fedora 'rhel'; then status=0; else status=$?; fi
assert_eq 1 "$status" '不支持的发行版保留警告'

KEYS="$TMP/authorized_keys"
cat > "$KEYS" <<'EOF'
# comment

   # indented comment
ssh-ed25519 AAAAEXAMPLE key@example
EOF
WARNINGS=0
check_root_authorized_keys "$KEYS" yes
assert_eq 1 "$WARNINGS" 'root authorized_keys 存在时告警'
WARNINGS=0
check_root_authorized_keys "$KEYS" no
assert_eq 1 "$WARNINGS" 'PermitRootLogin=no 时仍保留审计信号'
WARNINGS=0
printf '# comment only\n\n' > "$KEYS"
check_root_authorized_keys "$KEYS" yes
assert_eq 0 "$WARNINGS" '纯注释 authorized_keys 不告警'

printf '\n全部 %s 项回归测试通过。\n' "$PASSED"
