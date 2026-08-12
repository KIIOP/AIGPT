#!/usr/bin/env bash

# ==========================================================
# Quick Security Scan 1.1
#
# 极轻量 Ubuntu 服务器安全快速检测
#
# 特点：
#   - 单文件
#   - 无第三方依赖
#   - 不修改系统
#   - 不删除文件
#   - 默认快速扫描
#   - --full 扩展扫描
#
# 用法：
#   sudo bash quick-security-scan.sh
#   sudo bash quick-security-scan.sh --full
#   sudo bash quick-security-scan.sh --quiet
# ==========================================================

set -u
set -o pipefail

VERSION="1.1"

FULL=0
QUIET=0

WARNINGS=0
CRITICAL=0

for arg in "$@"; do
    case "$arg" in
        --full)
            FULL=1
            ;;
        --quiet)
            QUIET=1
            ;;
        --help|-h)
            cat <<EOF

Quick Security Scan $VERSION

Usage:
    sudo bash quick-security-scan.sh
    sudo bash quick-security-scan.sh --full
    sudo bash quick-security-scan.sh --quiet

Options:
    --full      执行额外深度检查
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
    echo
    echo "示例："
    echo "  sudo bash quick-security-scan.sh"
    exit 1
fi

if [ -t 1 ]; then
    RED="\033[31m"
    YELLOW="\033[33m"
    GREEN="\033[32m"
    CYAN="\033[36m"
    RESET="\033[0m"
else
    RED=""
    YELLOW=""
    GREEN=""
    CYAN=""
    RESET=""
fi

info() {
    if [ "$QUIET" -eq 0 ]; then
        echo "[INFO] $*"
    fi
}

warn() {
    WARNINGS=$((WARNINGS + 1))
    echo -e "${YELLOW}[WARN]${RESET} $*"
}

critical() {
    CRITICAL=$((CRITICAL + 1))
    echo -e "${RED}[CRITICAL]${RESET} $*"
}

ok() {
    if [ "$QUIET" -eq 0 ]; then
        echo -e "${GREEN}[OK]${RESET} $*"
    fi
}

section() {
    if [ "$QUIET" -eq 0 ]; then
        echo
        echo "===== $* ====="
    fi
}

command_exists() {
    command -v "$1" >/dev/null 2>&1
}

echo
echo "=============================================="
echo " Quick Security Scan $VERSION"
echo "=============================================="

START_TIME="$(date '+%Y-%m-%d %H:%M:%S')"

section "SYSTEM"

HOSTNAME_NOW="$(hostname 2>/dev/null || echo unknown)"
KERNEL="$(uname -r 2>/dev/null || echo unknown)"
UPTIME="$(uptime -p 2>/dev/null || echo unknown)"

info "Host   : $HOSTNAME_NOW"
info "Kernel : $KERNEL"
info "Uptime : $UPTIME"
info "Start  : $START_TIME"

if [ -f /etc/os-release ]; then
    . /etc/os-release
    info "OS     : ${PRETTY_NAME:-unknown}"
fi

section "UID 0 ACCOUNTS"

UID0_FOUND=0

while IFS=: read -r user _ uid _ _ _ _; do
    if [ "$uid" = "0" ]; then
        if [ "$user" != "root" ]; then
            critical "发现额外 UID 0 用户: $user"
        fi
        UID0_FOUND=$((UID0_FOUND + 1))
    fi
done < /etc/passwd

if [ "$UID0_FOUND" -eq 1 ]; then
    ok "UID 0 账户正常"
fi

section "SENSITIVE FILE PERMISSIONS"

check_mode() {
    local file="$1"
    local expected="$2"

    if [ ! -e "$file" ]; then
        return
    fi

    local mode
    mode="$(stat -c '%a' "$file" 2>/dev/null || echo unknown)"

    if [ "$mode" != "$expected" ]; then
        warn "$file 权限异常: $mode (建议 $expected)"
    else
        info "$file : $mode"
    fi
}

check_mode "/etc/passwd" "644"
check_mode "/etc/group" "644"
check_mode "/etc/shadow" "640"
check_mode "/etc/gshadow" "640"

section "SSH"

if command_exists sshd; then
    SSHD_CONFIG="$(sshd -T 2>/dev/null || true)"

    if [ -n "$SSHD_CONFIG" ]; then
        ROOT_LOGIN="$(echo "$SSHD_CONFIG" | awk '$1=="permitrootlogin"{print $2}')"
        PASSWORD_AUTH="$(echo "$SSHD_CONFIG" | awk '$1=="passwordauthentication"{print $2}')"
        PUBKEY_AUTH="$(echo "$SSHD_CONFIG" | awk '$1=="pubkeyauthentication"{print $2}')"

        info "PermitRootLogin       : ${ROOT_LOGIN:-unknown}"
        info "PasswordAuthentication: ${PASSWORD_AUTH:-unknown}"
        info "PubkeyAuthentication  : ${PUBKEY_AUTH:-unknown}"

        case "$ROOT_LOGIN" in
            yes)
                warn "SSH 允许 root 直接登录"
                ;;
            prohibit-password)
                warn "SSH 允许 root 使用密钥登录"
                ;;
            no)
                ok "SSH root 登录已禁用"
                ;;
        esac

        if [ "$PASSWORD_AUTH" = "yes" ]; then
            warn "SSH 密码认证已开启"
        fi
    else
        warn "无法读取 sshd 最终配置"
    fi
else
    info "未检测到 sshd"
fi

section "SSH FAILED LOGINS"

FAILED=0

if command_exists journalctl; then
    FAILED="$(
        journalctl \
            --since "1 hour ago" \
            -q \
            --no-pager \
            2>/dev/null |
        grep -Eic \
        'sshd.*(failed password|authentication failure|invalid user)' \
        || true
    )"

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
    last -n 8 2>/dev/null |
    grep -vE '^wtmp|^$' |
    head -8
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
    DANGEROUS_PORTS="
        21
        23
        3306
        5432
        6379
        9200
        11211
        27017
        2375
    "

    for port in $DANGEROUS_PORTS; do
        if ss -lnt 2>/dev/null |
            grep -Eq "0\.0\.0\.0:${port}[[:space:]]|:::${port}[[:space:]]"; then

            case "$port" in
                21) SERVICE="FTP" ;;
                23) SERVICE="Telnet" ;;
                3306) SERVICE="MySQL" ;;
                5432) SERVICE="PostgreSQL" ;;
                6379) SERVICE="Redis" ;;
                9200) SERVICE="Elasticsearch" ;;
                11211) SERVICE="Memcached" ;;
                27017) SERVICE="MongoDB" ;;
                2375) SERVICE="Docker API" ;;
                *) SERVICE="Unknown" ;;
            esac

            if [ "$port" = "2375" ]; then
                critical "$SERVICE 监听公网地址 TCP/$port"
            elif [ "$port" = "23" ]; then
                critical "$SERVICE 暴露在公网 TCP/$port"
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
    done < <(
        ps -eo user,pid,ppid,args --no-headers 2>/dev/null |
        grep -E '(^|[[:space:]])(/tmp/|/var/tmp/|/dev/shm/)' |
        grep -vE 'grep|quick-security-scan' |
        head -20
    )
fi

if [ "$FOUND" -eq 0 ]; then
    ok "没有发现明显的临时目录执行进程"
fi

section "TEMP EXECUTABLE FILES"

for dir in /tmp /var/tmp /dev/shm; do
    [ -d "$dir" ] || continue

    FOUND_FILES="$(
        find "$dir" \
            -xdev \
            -type f \
            -perm /111 \
            -size +1k \
            -size -100M \
            -print \
            2>/dev/null |
        head -20
    )"

    if [ -n "$FOUND_FILES" ]; then
        warn "发现 $dir 中的可执行文件："
        echo "$FOUND_FILES"
    fi
done

section "SSH AUTHORIZED KEYS"

while IFS=: read -r user _ uid _ _ home _; do
    [ -d "$home" ] || continue
    [ -f "$home/.ssh/authorized_keys" ] || continue

    KEY_COUNT="$(
        grep -cve '^[[:space:]]*$' \
        "$home/.ssh/authorized_keys" \
        2>/dev/null || true
    )"

    KEY_COUNT="${KEY_COUNT:-0}"

    if [ "$KEY_COUNT" -gt 0 ]; then
        info "$user : $KEY_COUNT authorized key(s)"

        if [ "$user" = "root" ]; then
            warn "root 存在 SSH authorized_keys"
        fi
    fi
done < /etc/passwd

section "USER ACCOUNTS"

awk -F: '
    $3 >= 1000 && $3 < 60000 {
        print $1 ":" $3 ":" $6
    }
' /etc/passwd

section "RECENT USER DATABASE CHANGES"

for file in /etc/passwd /etc/shadow /etc/group; do
    if [ -f "$file" ]; then
        info "$file modified: $(stat -c '%y' "$file" 2>/dev/null)"
    fi
done

section "CRON"

for file in \
    /etc/crontab \
    /etc/cron.d/* \
    /var/spool/cron/crontabs/*; do

    [ -f "$file" ] || continue

    SUSPICIOUS="$(
        grep -E \
        '(^|[[:space:];])(/tmp/|/var/tmp/|/dev/shm/)|curl[^|;&]*\|[^|;&]*sh|wget[^|;&]*\|[^|;&]*sh|base64[[:space:]].*(decode|d)|bash[[:space:]]+-c' \
        "$file" \
        2>/dev/null || true
    )"

    if [ -n "$SUSPICIOUS" ]; then
        warn "Cron 中发现可疑命令: $file"
        echo "$SUSPICIOUS"
    fi
done

section "SYSTEMD"

if command_exists systemctl; then
    SYSTEMD_DIR="/etc/systemd/system"

    if [ -d "$SYSTEMD_DIR" ]; then
        while IFS= read -r file; do
            [ -z "$file" ] && continue

            if grep -Eq \
                '(/tmp/|/var/tmp/|/dev/shm/|curl|wget|base64)' \
                "$file" 2>/dev/null; then

                warn "systemd 服务中发现可疑内容: $file"
            fi
        done < <(
            find "$SYSTEMD_DIR" \
                -maxdepth 2 \
                -type f \
                \( -name '*.service' -o -name '*.timer' \) \
                -print \
                2>/dev/null
        )
    fi
fi

section "SUID"

if [ "$FULL" -eq 1 ]; then
    info "扫描 SUID 文件..."

    find / \
        -xdev \
        -type f \
        -perm -4000 \
        -print \
        2>/dev/null |
    head -100
else
    info "快速模式跳过全盘 SUID 扫描"
    info "使用 --full 执行"
fi

section "CAPABILITIES"

if [ "$FULL" -eq 1 ] && command_exists getcap; then
    getcap -r / 2>/dev/null | head -100
elif [ "$FULL" -eq 1 ]; then
    info "getcap 不可用"
fi

section "RECENT SECURITY LOGS"

if command_exists journalctl; then
    journalctl \
        --since "30 min ago" \
        -p warning \
        -q \
        --no-pager \
        2>/dev/null |
    tail -30
fi

section "MALWARE"

if command_exists clamscan; then
    info "检测到 ClamAV"

    if clamscan \
        -r \
        -i \
        --quiet \
        /tmp \
        /var/tmp \
        /dev/shm \
        2>/dev/null; then

        ok "ClamAV 临时目录扫描完成"
    else
        warn "ClamAV 扫描返回异常状态，请手动检查"
    fi
else
    info "ClamAV 未安装，跳过病毒扫描"
fi

if [ "$FULL" -eq 1 ] && command_exists rkhunter; then
    section "RKHUNTER"

    rkhunter \
        --check \
        --skip-keypress \
        --report-warnings-only \
        2>/dev/null || {

        warn "RKHunter 返回非零状态，请检查其日志"
    }
fi

END_TIME="$(date '+%Y-%m-%d %H:%M:%S')"

echo
echo "=============================================="
echo " Scan Result"
echo "=============================================="

echo "Version  : $VERSION"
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
