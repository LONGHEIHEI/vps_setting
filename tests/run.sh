#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/lib/14_system_base.sh"
source "$ROOT_DIR/lib/15_ssh_hardening.sh"
source "$ROOT_DIR/lib/03_network_report.sh"
source "$ROOT_DIR/lib/08_nginx.sh"
source "$ROOT_DIR/lib/16_perf_tuning.sh"
source "$ROOT_DIR/lib/18_fail2ban.sh"
source "$ROOT_DIR/lib/20_caddy.sh"

for shell_file in "$ROOT_DIR"/*.sh "$ROOT_DIR"/lib/*.sh; do
    bash -n "$shell_file"
done

passed=0
failed=0

assert_status() {
    local expected="$1" label="$2"
    shift 2
    local actual=0
    "$@" >/dev/null 2>&1 || actual=$?
    if [ "$actual" -eq "$expected" ]; then
        printf 'PASS %s\n' "$label"
        passed=$((passed + 1))
    else
        printf 'FAIL %s (期望退出码 %s，实际 %s)\n' "$label" "$expected" "$actual" >&2
        failed=$((failed + 1))
    fi
}

assert_output() {
    local expected="$1" label="$2" actual
    shift 2
    actual=$("$@") || {
        printf 'FAIL %s (命令执行失败)\n' "$label" >&2
        failed=$((failed + 1))
        return
    }
    if [ "$actual" = "$expected" ]; then
        printf 'PASS %s\n' "$label"
        passed=$((passed + 1))
    else
        printf 'FAIL %s (期望 [%s]，实际 [%s])\n' "$label" "$expected" "$actual" >&2
        failed=$((failed + 1))
    fi
}

get_fail2ban_test_matches() {
    fail2ban-regex --out ip "$1" "$2" 2>/dev/null
}

SUITE_BACKUP_DIR="/tmp/vps-suite-test-backups"

# 仪表盘状态采集在缺少 procps/hostname 的环境中仍可用。
assert_status 0 '负载采集不依赖 uptime' env PATH=/nonexistent /bin/bash -c "source '$ROOT_DIR/lib/01_core_ui.sh'; [ -n \"\$(system_load_1min)\" ]"
assert_status 0 '内存占用采集不依赖 free' env PATH=/nonexistent /bin/bash -c "source '$ROOT_DIR/lib/01_core_ui.sh'; [ -n \"\$(system_mem_percent)\" ]"
assert_status 0 '主机名采集不依赖 hostname' env PATH=/nonexistent /bin/bash -c "source '$ROOT_DIR/lib/01_core_ui.sh'; [ -n \"\$(system_hostname)\" ]"
assert_status 0 '主 IP 采集缺少网络工具时降级' env PATH=/nonexistent /bin/bash -c "source '$ROOT_DIR/lib/01_core_ui.sh'; [ -n \"\$(system_primary_ip)\" ]"

# Protocol and port validation.
assert_status 0 '协议 tcp 合法' validate_protocol tcp
assert_status 0 '协议 all 合法' validate_protocol all
assert_status 1 '协议 icmp 不合法' validate_protocol icmp
assert_status 0 '端口 1 合法' validate_port 1
assert_status 0 '端口 65535 合法' validate_port 65535
assert_status 1 '端口 0 不合法' validate_port 0
assert_status 1 '端口超出范围' validate_port 65536
assert_status 0 '端口区间合法' validate_port_or_range 80-443
assert_status 1 '端口区间逆序不合法' validate_port_or_range 443-80
assert_output 'udp:53-55' '端口规则标准化' normalize_port_spec udp:53-55
assert_status 1 '端口规则拒绝非法协议' normalize_port_spec icmp:80
assert_output '80:90' 'iptables 端口区间转换' port_spec_to_iptables_dport 80-90

# Hostname, domain, web path, and account validation.
assert_status 0 '主机名合法' validate_hostname_value node-1.example.com
assert_status 1 '主机名拒绝连续点号' validate_hostname_value node..example
assert_status 0 '域名合法' validate_domain_name panel.example.com
assert_status 1 '域名拒绝下划线' validate_domain_name bad_name.example
assert_output 'admin/path' 'Web 路径去除首尾斜杠' normalize_web_base_path /admin/path/
assert_status 0 'Web 路径合法' validate_web_base_path admin-panel
assert_status 1 'Web 路径拒绝短路径' validate_web_base_path abc
assert_status 0 '系统用户名合法' is_valid_system_username vps_admin
assert_status 1 '系统用户名拒绝空格' is_valid_system_username 'bad user'

# Backup allowlist and port-list normalization.
assert_status 0 '允许套件备份目录' suite_backup_is_safe_path /tmp/vps-suite-test-backups/item.tar
assert_status 1 '拒绝备份目录外路径' suite_backup_is_safe_path /etc/passwd
assert_output '80 443 8080' '端口列表去重' normalize_port_list '80,443 80,8080'
assert_status 1 '端口列表拒绝非法值' normalize_port_list '80,abc'

# Caddy architecture mapping.
assert_output 'amd64' 'Caddy 架构映射 x86_64' caddy_arch_name x86_64
assert_output 'arm64' 'Caddy 架构映射 aarch64' caddy_arch_name aarch64
assert_output 'armv7' 'Caddy 架构映射 armv7l' caddy_arch_name armv7l
assert_output '386' 'Caddy 架构映射 i686' caddy_arch_name i686
assert_status 1 'Caddy 拒绝未知架构' caddy_arch_name mips

# Caddy 默认配置采用 sites/snippets 目录拆分。
caddy_test_dir=$(mktemp -d)
CADDY_CONFIG_DIR="$caddy_test_dir"
CADDY_CONFIG_FILE="$caddy_test_dir/Caddyfile"
CADDY_SNIPPETS_DIR="$caddy_test_dir/snippets"
CADDY_SITES_DIR="$caddy_test_dir/sites"
assert_status 0 'Caddy 默认配置生成成功' caddy_write_default_config
assert_status 0 'Caddy 默认配置启用 snippets 导入' grep -q '^import snippets/\*\.caddy$' "$CADDY_CONFIG_FILE"
assert_status 0 'Caddy 默认配置启用 sites 导入' grep -q '^import sites/\*\.caddy$' "$CADDY_CONFIG_FILE"
assert_status 0 'Caddy 默认配置设置 admin' grep -q 'admin 0\.0\.0\.0:2019' "$CADDY_CONFIG_FILE"
assert_status 1 'Caddy 默认配置不禁用自动证书' grep -q 'auto_https disable_certs' "$CADDY_CONFIG_FILE"
assert_status 0 'Caddy 创建片段目录' test -d "$CADDY_SNIPPETS_DIR"
assert_status 0 'Caddy 创建站点目录' test -d "$CADDY_SITES_DIR"
rm -rf "$caddy_test_dir"

# Time sync backend mapping.
assert_output 'chronyd.service' 'chrony 服务单元名' time_sync_backend_unit chrony
assert_output 'systemd-timesyncd.service' 'systemd-timesyncd 服务单元名' time_sync_backend_unit systemd-timesyncd
assert_output '' '未知后端无服务单元名' time_sync_backend_unit none

# Deterministic tuning values.
assert_output '6' '亚洲区域 100Mbps 缓冲值' tcp_tune_calculate_buffer_mb 100 asia
assert_output '64' '海外区域 1000Mbps 缓冲值' tcp_tune_calculate_buffer_mb 1000 overseas
assert_output '16' '非法带宽使用默认值' tcp_tune_calculate_buffer_mb invalid asia

check_fail2ban_jail_block() {
    local dir
    dir=$(mktemp -d)
    FAIL2BAN_SSH_JAIL_FILE="$dir/jail.local" \
    FAIL2BAN_SSH_FILTER_FILE="$dir/filter.d/vps-init-suite-sshd.conf" \
    FAIL2BAN_LEGACY_JAILD_FILE="$dir/legacy/vps-init-suite-sshd.local" \
    SUITE_BACKUP_DIR="$dir/backups" \
    bash -c '
        source "$1"
        msg_err() { :; }
        msg_ok() { :; }
        msg_warn() { :; }
        get_fail2ban_sshd_backend() { echo "systemd"; }
        get_fail2ban_sshd_journalmatch() { echo "_SYSTEMD_UNIT=ssh.service"; }
        write_fail2ban_jail_local 22 systemd iptables-multiport
    ' _ "$ROOT_DIR/lib/18_fail2ban.sh" >/dev/null 2>&1 || { rm -rf "$dir"; return 1; }
    if ! grep -q '^journalmatch = _SYSTEMD_UNIT=ssh\.service$' "$dir/jail.local"; then
        rm -rf "$dir"
        return 1
    fi
    if grep -q '^logpath' "$dir/jail.local"; then
        rm -rf "$dir"
        return 1
    fi
    rm -rf "$dir"
    return 0
}

assert_status 0 'Fail2Ban jail 按 systemd 单元匹配且不带 logpath' check_fail2ban_jail_block
if command -v systemctl >/dev/null 2>&1 && systemctl cat ssh.service >/dev/null 2>&1; then
    assert_output '_SYSTEMD_UNIT=ssh.service' 'Fail2Ban 单元匹配取 ssh.service' get_fail2ban_sshd_journalmatch
fi

if command -v fail2ban-regex >/dev/null 2>&1; then
    f2b_test_dir=$(mktemp -d)
    FAIL2BAN_SSH_FILTER_FILE="$f2b_test_dir/filter.d/vps-init-suite-sshd.conf"
    SUITE_BACKUP_DIR="$f2b_test_dir/backups"
    write_fail2ban_sshd_filter >/dev/null
    f2b_test_log="$f2b_test_dir/sshd.log"
    cat > "$f2b_test_log" <<'EOF'
Sep 30 11:28:44 host sshd[123]: Timeout before authentication for connection from 116.228.141.62 to 10.0.0.215, pid = 1234
Sep 30 11:29:00 host sshd[124]: Failed password for invalid user admin from 203.0.113.9 port 22 ssh2
EOF
    assert_output $'116.228.141.62\n203.0.113.9' 'Fail2Ban过滤器识别超时及普通认证失败日志' get_fail2ban_test_matches "$f2b_test_log" "$FAIL2BAN_SSH_FILTER_FILE"
    rm -rf "$f2b_test_dir"
fi

printf '\n测试结果：%s 通过，%s 失败\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
