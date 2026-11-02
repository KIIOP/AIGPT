#!/usr/bin/env bash

# ==========================================================
# Linux Server Security Scan 2.0 (security fixes)
# Debian / Ubuntu 通用的极轻量服务器安全快速检测
# ==========================================================

set -u
set -o pipefail

VERSION="2.0.1"
FULL=0
QUIET=0
WARNINGS=0
CRITICAL=0

for arg in "$@"; do
    case "$arg" in
        --full) FULL=1 ;;
        --quiet) QUIET=1 ;;
        --help|-h)
            cat <<EOF
Linux Server Security Scan $VERSION

Usage:
  sudo bash quick-security-scan.sh
  sudo bash quick-security-scan.sh --full
  sudo bash quick-security-scan.sh --quiet

Options:
  --full      执行额外深度检查（SUID、capabilities、RKHunter）
  --quiet     减少正常信息输出
  --help      显示帮助

Exit codes:
  0 = 未发现明显异常
  1 = 发现警告
  2 = 发现严重问题
EOF
            exit 0
            ;;
        *)
            echo "未知参数: $arg"
            echo "使用 --help 查看帮助"
            exit 1
            ;;
    esac
done

if [ "$(id -u)" -ne 0 ]; then
    echo "错误：必须使用 root 权限运行。"
    echo "示例：sudo bash quick-security-scan.sh"
    exit 1
fi

if [ -t 1 ]; then
    RED="\033[31m"; YELLOW="\033[33m"; GREEN="\033[32m"; RESET="\033[0m"
else
    RED=""; YELLOW=""; GREEN=""; RESET=""
fi

info() { [ "$QUIET" -eq 1 ] || echo "[INFO] $*"; }
warn() { WARNINGS=$((WARNINGS + 1)); echo -e "${YELLOW}[WARN]${RESET} $*"; }
critical() { CRITICAL=$((CRITICAL + 1)); echo -e "${RED}[CRITICAL]${RESET} $*"; }
ok() { [ "$QUIET" -eq 1 ] || echo -e "${GREEN}[OK]${RESET} $*"; }
section() { [ "$QUIET" -eq 1 ] || { echo; echo "===== $* ====="; }; }
command_exists() { command -v "$1" >/dev/null 2>&1; }

# 允许使用 ID_LIKE 中的 debian/ubuntu 识别衍生发行版。
# 保持为独立函数，以便无需 root 权限即可执行回归测试。
is_supported_os() {
    local os_id="$1" os_id_like="$2" family
    case "$os_id" in
        debian|ubuntu|linuxmint|pop|kali|raspbian) return 0 ;;
    esac
    for family in $os_id_like; do
        case "$family" in
            debian|ubuntu) return 0 ;;
        esac
    done
    return 1
}

# 检查文件属主及不安全权限位。第二个参数是八进制禁止位掩码：
# /etc/passwd、/etc/group: 禁止特殊位、所有执行位、组写、其他用户写 (7133)。
# /etc/shadow、/etc/gshadow: 允许受限组读，禁止所有执行位、组写、其他用户访问及特殊位 (7137)。
check_sensitive_file() {
    local file="$1" forbidden="$2" group_policy="${3:-}" metadata mode owner group
    if [ ! -e "$file" ]; then
        warn "$file 不存在，未能完成权限检查"
        return 0
    fi
    if ! metadata="$(stat -Lc '%a %u %G' -- "$file" 2>/dev/null)"; then
        warn "$file 元数据读取失败，未能完成权限检查"
        return 0
    fi
    read -r mode owner group <<< "$metadata"
    if [[ ! "$mode" =~ ^[0-7]{3,4}$ ]] || [[ ! "$owner" =~ ^[0-9]+$ ]]; then
        warn "$file 元数据格式异常: $metadata"
        return 0
    fi
    if [ "$owner" != "0" ]; then
        critical "$file 文件属主不是 root (UID=$owner)"
    fi
    if (( (8#$mode & 8#$forbidden) != 0 )); then
        warn "$file 权限不安全: $mode (禁止权限位掩码: $forbidden)"
    else
        ok "$file 权限符合基本策略: $mode"
    fi
    # shadow/gshadow 使用组读权限时，只接受 root 或 shadow 组。
    if [ "$group_policy" = "shadow" ] && (( (8#$mode & 8#40) != 0 )); then
        case "$group" in
            root|shadow) ;;
            *) warn "$file 允许组读取，但所属组为 $group（应为 root 或 shadow）" ;;
        esac
    fi
}

# root 的 authorized_keys 始终告警，以保留审计信号；同时报告当前 SSH 策略供人工判断。
# 不输出任何密钥正文，忽略空行和纯注释行。
check_root_authorized_keys() {
    local file="$1" root_login="$2" count
    if [ ! -f "$file" ]; then
        return 0
    fi
    count="$(grep -cEv '^[[:space:]]*(#|$)' "$file" 2>/dev/null || true)"
    count="${count:-0}"
    if [ "$count" -gt 0 ]; then
        info "root : $count authorized key(s)"
        warn "root 存在 $count 个 SSH authorized key(s)，PermitRootLogin=${root_login}，请核查"
    fi
}

echo
echo "=============================================="
echo " Linux Server Security Scan $VERSION"
echo "=============================================="

START_TIME="$(date '+%Y-%m-%d %H:%M:%S')"
OS_ID="unknown"
OS_NAME="unknown"
OS_VERSION="unknown"
OS_ID_LIKE=""

if [ -r /etc/os-release ]; then
    . /etc/os-release
    OS_ID="${ID:-unknown}"
    OS_ID_LIKE="${ID_LIKE:-}"
    OS_NAME="${PRETTY_NAME:-${NAME:-unknown}}"
    OS_VERSION="${VERSION_ID:-unknown}"
fi

if is_supported_os "$OS_ID" "$OS_ID_LIKE"; then
    info "支持的 Debian/Ubuntu 系统: $OS_NAME"
else
    warn "未识别为 Debian/Ubuntu 系统: $OS_NAME"
fi

section "SYSTEM"
info "OS     : $OS_NAME"
info "Version: $OS_VERSION"
info "Host   : $(hostname 2>/dev/null || echo unknown)"
info "Kernel : $(uname -r 2>/dev/null || echo unknown)"
info "Uptime : $(uptime -p 2>/dev/null || echo unknown)"
info "Start  : $START_TIME"

section "UID 0 ACCOUNTS"
UID0_FOUND=0
while IFS=: read -r user _ uid _ _ _ _; do
    if [ "$uid" = "0" ]; then
        [ "$user" = "root" ] || critical "发现额外 UID 0 用户: $user"
        UID0_FOUND=$((UID0_FOUND + 1))
    fi
done < /etc/passwd
[ "$UID0_FOUND" -eq 1 ] && ok "UID 0 账户正常"

section "SENSITIVE FILE PERMISSIONS"
check_sensitive_file /etc/passwd 7133
check_sensitive_file /etc/group 7133
check_sensitive_file /etc/shadow 7137 shadow
check_sensitive_file /etc/gshadow 7137 shadow

section "SSH"
ROOT_LOGIN="unknown"
if command_exists sshd; then
    SSHD_CONFIG="$(sshd -T 2>/dev/null || true)"
    if [ -n "$SSHD_CONFIG" ]; then
        ROOT_LOGIN="$(awk '$1=="permitrootlogin"{print $2; exit}' <<< "$SSHD_CONFIG")"
        ROOT_LOGIN="${ROOT_LOGIN:-unknown}"
        PASSWORD_AUTH="$(awk '$1=="passwordauthentication"{print $2; exit}' <<< "$SSHD_CONFIG")"
        PUBKEY_AUTH="$(awk '$1=="pubkeyauthentication"{print $2; exit}' <<< "$SSHD_CONFIG")"
        info "PermitRootLogin       : ${ROOT_LOGIN:-unknown}"
        info "PasswordAuthentication: ${PASSWORD_AUTH:-unknown}"
        info "PubkeyAuthentication  : ${PUBKEY_AUTH:-unknown}"
        case "$ROOT_LOGIN" in
            yes) warn "SSH 允许 root 直接登录" ;;
            prohibit-password) warn "SSH 允许 root 使用密钥登录" ;;
            no) ok "SSH root 登录已禁用" ;;
        esac
        [ "$PASSWORD_AUTH" = "yes" ] && warn "SSH 密码认证已开启"
    else
        warn "无法读取 sshd 最终配置"
    fi
else
    info "未检测到 sshd"
fi

section "SSH FAILED LOGINS"
FAILED=0
if command_exists journalctl; then
    FAILED="$(journalctl --since "1 hour ago" -q --no-pager 2>/dev/null | grep -Eic 'sshd.*(failed password|authentication failure|invalid user)' || true)"
    if [ "$FAILED" -ge 30 ]; then
        critical "过去 1 小时 SSH 失败登录: $FAILED 次"
    elif [ "$FAILED" -ge 10 ]; then
        warn "过去 1 小时 SSH 失败登录: $FAILED 次"
    else
        ok "过去 1 小时 SSH 失败登录: $FAILED 次"
    fi
else
    info "journalctl 不可用，跳过 SSH 日志检查"
fi

section "RECENT LOGINS"
if command_exists last; then
    last -n 8 2>/dev/null | grep -vE '^wtmp|^$' | head -8
else
    info "last 不可用"
fi

section "LISTENING PORTS"
if command_exists ss; then
    ss -lntup 2>/dev/null | head -31
else
    info "ss 不可用"
fi

section "EXPOSED SERVICES"
if command_exists ss; then
    for port in 21 23 3306 5432 6379 9200 11211 27017 2375; do
        if ss -lnt 2>/dev/null | grep -Eq "0\.0\.0\.0:${port}[[:space:]]|:::${port}[[:space:]]"; then
            case "$port" in
                21) SERVICE="FTP" ;; 23) SERVICE="Telnet" ;; 3306) SERVICE="MySQL" ;;
                5432) SERVICE="PostgreSQL" ;; 6379) SERVICE="Redis" ;; 9200) SERVICE="Elasticsearch" ;;
                11211) SERVICE="Memcached" ;; 27017) SERVICE="MongoDB" ;; 2375) SERVICE="Docker API" ;;
                *) SERVICE="Unknown" ;;
            esac
            if [ "$port" = "2375" ] || [ "$port" = "23" ]; then
                critical "$SERVICE 监听公网地址 TCP/$port"
            else
                warn "$SERVICE 监听公网地址 TCP/$port"
            fi
        fi
    done
fi

section "TEMP DIRECTORY PROCESSES"
FOUND=0
if command_exists ps; then
    while IFS= read -r line; do
        [ -z "$line" ] && continue
        FOUND=1
        warn "临时目录执行进程: $line"
    done < <(ps -eo user,pid,ppid,args --no-headers 2>/dev/null | grep -E '(^|[[:space:]])(/tmp/|/var/tmp/|/dev/shm/)' | grep -vE 'grep|quick-security-scan' | head -20)
fi
[ "$FOUND" -eq 0 ] && ok "没有发现明显的临时目录执行进程"

section "TEMP EXECUTABLE FILES"
for dir in /tmp /var/tmp /dev/shm; do
    [ -d "$dir" ] || continue
    FOUND_FILES="$(find "$dir" -xdev -type f -perm /111 -size +1k -size -100M -print 2>/dev/null | head -20)"
    if [ -n "$FOUND_FILES" ]; then
        warn "发现 $dir 中的可执行文件："
        echo "$FOUND_FILES"
    fi
done

section "SSH AUTHORIZED KEYS"
while IFS=: read -r user _ uid _ _ home _; do
    [ -d "$home" ] || continue
    [ -f "$home/.ssh/authorized_keys" ] || continue
    if [ "$user" = "root" ]; then
        check_root_authorized_keys "$home/.ssh/authorized_keys" "$ROOT_LOGIN"
        continue
    fi
    KEY_COUNT="$(grep -cEv '^[[:space:]]*(#|$)' "$home/.ssh/authorized_keys" 2>/dev/null || true)"
    KEY_COUNT="${KEY_COUNT:-0}"
    [ "$KEY_COUNT" -gt 0 ] && info "$user : $KEY_COUNT authorized key(s)"
done < /etc/passwd

section "USER ACCOUNTS"
awk -F: '$3 >= 1000 && $3 < 60000 {print $1 ":" $3 ":" $6}' /etc/passwd

section "RECENT USER DATABASE CHANGES"
for file in /etc/passwd /etc/shadow /etc/group; do
    if [ -f "$file" ]; then
        info "$file modified: $(stat -c '%y' "$file" 2>/dev/null)"
    fi
done

section "CRON"
for file in /etc/crontab /etc/cron.d/* /var/spool/cron/crontabs/*; do
    [ -f "$file" ] || continue
    SUSPICIOUS="$(grep -E '(^|[[:space:];])(/tmp/|/var/tmp/|/dev/shm/)|curl[^|;&]*\|[^|;&]*sh|wget[^|;&]*\|[^|;&]*sh|base64[[:space:]].*(decode|d)|bash[[:space:]]+-c' "$file" 2>/dev/null || true)"
    if [ -n "$SUSPICIOUS" ]; then
        warn "Cron 中发现需要检查的命令: $file"
        echo "$SUSPICIOUS"
    fi
done

section "SYSTEMD"
if command_exists systemctl && [ -d /etc/systemd/system ]; then
    while IFS= read -r file; do
        [ -z "$file" ] && continue
        if grep -Eq '(/tmp/|/var/tmp/|/dev/shm/|curl|wget|base64)' "$file" 2>/dev/null; then
            warn "systemd 服务中发现需要检查的内容: $file"
        fi
    done < <(find /etc/systemd/system -maxdepth 2 -type f \( -name '*.service' -o -name '*.timer' \) -print 2>/dev/null)
fi

section "SUID"
if [ "$FULL" -eq 1 ]; then
    info "扫描 SUID 文件..."
    find / -xdev -type f -perm -4000 -print 2>/dev/null | head -100
else
    info "快速模式跳过全盘 SUID 扫描，使用 --full 执行"
fi

section "CAPABILITIES"
if [ "$FULL" -eq 1 ] && command_exists getcap; then
    getcap -r / 2>/dev/null | head -100
elif [ "$FULL" -eq 1 ]; then
    info "getcap 不可用"
fi

section "RECENT SECURITY LOGS"
if command_exists journalctl; then
    journalctl --since "30 min ago" -p warning -q --no-pager 2>/dev/null | tail -30
fi

section "MALWARE"
if command_exists clamscan; then
    info "检测到 ClamAV，扫描临时目录"
    if clamscan -r -i --quiet /tmp /var/tmp /dev/shm 2>/dev/null; then
        ok "ClamAV 临时目录扫描完成"
    else
        warn "ClamAV 扫描返回异常状态，请手动检查"
    fi
else
    info "ClamAV 未安装，跳过病毒扫描"
fi

if [ "$FULL" -eq 1 ] && command_exists rkhunter; then
    section "RKHUNTER"
    rkhunter --check --skip-keypress --report-warnings-only 2>/dev/null || warn "RKHunter 返回非零状态，请检查其日志"
fi

END_TIME="$(date '+%Y-%m-%d %H:%M:%S')"
echo
echo "=============================================="
echo " Scan Result"
echo "=============================================="
echo "Version  : $VERSION"
echo "OS       : $OS_NAME"
echo "Critical : $CRITICAL"
echo "Warnings : $WARNINGS"
echo "Finished : $END_TIME"
echo

if [ "$CRITICAL" -gt 0 ]; then
    echo -e "${RED}⚠ 发现严重安全问题。${RESET}"
    echo "建议立即进行人工调查。"
    exit 2
elif [ "$WARNINGS" -gt 0 ]; then
    echo -e "${YELLOW}⚠ 发现需要人工检查的问题。${RESET}"
    exit 1
else
    echo -e "${GREEN}✓ 未发现明显异常。${RESET}"
    exit 0
fi
