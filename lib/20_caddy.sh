# ==============================================================================
# Caddy 安装与卸载
# 安装使用官方发布二进制，自动创建运行用户、Caddyfile 与 systemd 服务
# 卸载清理服务、二进制、软件包、软件源与可选的配置/数据目录
# ==============================================================================

CADDY_BIN_PATH="/usr/local/bin/caddy"
CADDY_CONFIG_DIR="/etc/caddy"
CADDY_CONFIG_FILE="${CADDY_CONFIG_DIR}/Caddyfile"
CADDY_DATA_DIR="/var/lib/caddy"
CADDY_SERVICE_NAME="caddy.service"
CADDY_SERVICE_PATH="/etc/systemd/system/${CADDY_SERVICE_NAME}"
CADDY_RELEASE_API="https://api.github.com/repos/caddyserver/caddy/releases/latest"
CADDY_ADMIN_PROXY_PORT="2020"
CADDY_ADMIN_PROXY_FILE="${CADDY_CONFIG_DIR}/admin.Caddyfile"
CADDY_ADMIN_USER="admin"
CADDY_ADMIN_MARKER="# VPS Init Suite: caddy admin proxy"
CADDY_ADMIN_IMPORT_LINE="import ${CADDY_ADMIN_PROXY_FILE}"

# 将 uname -m 输出映射为 Caddy 发布包的 GOARCH 名称。
# 支持传入机器架构参数，便于测试。
caddy_arch_name() {
    local machine="${1:-$(uname -m 2>/dev/null || true)}"

    case "$machine" in
        x86_64|amd64) printf 'amd64\n' ;;
        aarch64|arm64) printf 'arm64\n' ;;
        armv7l|armv7) printf 'armv7\n' ;;
        armv6l|armv6) printf 'armv6\n' ;;
        i386|i486|i586|i686) printf '386\n' ;;
        riscv64) printf 'riscv64\n' ;;
        ppc64le) printf 'ppc64le\n' ;;
        s390x) printf 's390x\n' ;;
        *) return 1 ;;
    esac
}

# 查询 GitHub 最新发布版本号（不带 v 前缀），失败时返回非零。
caddy_latest_version() {
    local tag

    command -v curl >/dev/null 2>&1 || return 1
    tag=$(curl -fsSL --connect-timeout 10 --max-time 30 "$CADDY_RELEASE_API" 2>/dev/null \
        | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"v\{0,1\}\([^"]*\)".*/\1/p' \
        | head -n 1) || true

    [ -n "$tag" ] || return 1
    printf '%s\n' "$tag"
}

caddy_ensure_user() {
    local shell_bin="/usr/sbin/nologin"

    if ! getent group caddy >/dev/null 2>&1; then
        groupadd --system caddy >/dev/null 2>&1 || {
            msg_err "创建 caddy 运行组失败。"
            return 1
        }
    fi
    if ! id -u caddy >/dev/null 2>&1; then
        [ -x "$shell_bin" ] || shell_bin="/sbin/nologin"
        [ -x "$shell_bin" ] || shell_bin="/bin/false"
        useradd --system --gid caddy --home-dir "$CADDY_DATA_DIR" --no-create-home --shell "$shell_bin" caddy >/dev/null 2>&1 || {
            msg_err "创建 caddy 运行用户失败。"
            return 1
        }
    fi

    mkdir -p "$CADDY_DATA_DIR" || return 1
    chown -R caddy:caddy "$CADDY_DATA_DIR" >/dev/null 2>&1 || true
    chmod 0750 "$CADDY_DATA_DIR" >/dev/null 2>&1 || true
}

caddy_verify_archive() {
    local archive="$1"
    local asset_name="$2"
    local checksums="$3"
    local expected actual

    [ -s "$checksums" ] || {
        msg_warn "未获取到 Caddy 校验文件，跳过完整性校验。"
        return 0
    }

    expected=$(awk -v name="$asset_name" '$2 == name { print $1; exit }' "$checksums" 2>/dev/null || true)
    [ -n "$expected" ] || {
        msg_warn "校验文件中未找到 ${asset_name} 的摘要，跳过完整性校验。"
        return 0
    }

    command -v sha512sum >/dev/null 2>&1 || {
        msg_warn "系统缺少 sha512sum，跳过 Caddy 安装包校验。"
        return 0
    }

    actual=$(sha512sum "$archive" 2>/dev/null | awk '{ print $1 }')
    if [ "$actual" != "$expected" ]; then
        msg_err "Caddy 安装包 SHA-512 校验失败，已中止安装。"
        return 1
    fi

    msg_ok "Caddy 安装包 SHA-512 校验通过。"
}

# 下载并安装 Caddy 二进制到 /usr/local/bin。
caddy_install_binary() {
    local arch="$1"
    local tmp_dir archive version asset_name checksums raw api_arch api_extra

    tmp_dir=$(mktemp -d /tmp/caddy-install.XXXXXX) || {
        msg_err "创建 Caddy 临时目录失败。"
        return 1
    }
    archive="${tmp_dir}/caddy.tar.gz"
    checksums="${tmp_dir}/checksums.txt"

    version=$(caddy_latest_version || true)

    if [ -n "$version" ]; then
        asset_name="caddy_${version}_linux_${arch}.tar.gz"
        msg_info "正在下载 Caddy ${version} (linux/${arch})..."
        if curl -fsSL --connect-timeout 10 --max-time 300 -o "$archive" \
            "https://github.com/caddyserver/caddy/releases/download/v${version}/${asset_name}" 2>/dev/null; then
            curl -fsSL --connect-timeout 10 --max-time 60 -o "$checksums" \
                "https://github.com/caddyserver/caddy/releases/download/v${version}/caddy_${version}_checksums.txt" 2>/dev/null || true

            if ! caddy_verify_archive "$archive" "$asset_name" "$checksums"; then
                rm -rf "$tmp_dir"
                return 1
            fi

            if tar -xzf "$archive" -C "$tmp_dir" caddy >/dev/null 2>&1 \
                && install -m 0755 "${tmp_dir}/caddy" "$CADDY_BIN_PATH"; then
                rm -rf "$tmp_dir"
                return 0
            fi
            msg_warn "Caddy 发布包解压或安装失败，尝试官方下载接口。"
        else
            msg_warn "GitHub 发布包下载失败，尝试官方下载接口。"
        fi
    else
        msg_warn "未能获取 Caddy 最新版本号，尝试官方下载接口。"
    fi

    api_arch="$arch"
    api_extra=""
    case "$arch" in
        armv6) api_arch="arm"; api_extra="&arm=6" ;;
        armv7) api_arch="arm"; api_extra="&arm=7" ;;
    esac
    raw="${tmp_dir}/caddy"
    msg_info "正在从 caddyserver.com 下载 Caddy (linux/${arch})..."
    if ! curl -fsSL --connect-timeout 10 --max-time 300 -o "$raw" \
        "https://caddyserver.com/api/download?os=linux&arch=${api_arch}${api_extra}" 2>/dev/null \
        || [ ! -s "$raw" ]; then
        rm -rf "$tmp_dir"
        msg_err "Caddy 二进制下载失败，请检查网络。"
        return 1
    fi

    if ! install -m 0755 "$raw" "$CADDY_BIN_PATH"; then
        rm -rf "$tmp_dir"
        msg_err "Caddy 二进制安装失败。"
        return 1
    fi
    rm -rf "$tmp_dir"
    return 0
}

caddy_write_default_config() {
    [ -s "$CADDY_CONFIG_FILE" ] && return 0

    mkdir -p "$CADDY_CONFIG_DIR" || return 1
    cat > "$CADDY_CONFIG_FILE" <<'EOF'
# Caddy 默认配置（由 VPS Init Suite 生成）
# 默认不监听任何端口，避免与 Nginx 等服务冲突。
# 按需添加站点，例如：
# example.com {
#     root * /var/www/html
#     file_server
# }
EOF
    chmod 0644 "$CADDY_CONFIG_FILE"
    chown root:caddy "$CADDY_CONFIG_DIR" >/dev/null 2>&1 || true
    chown root:caddy "$CADDY_CONFIG_FILE" >/dev/null 2>&1 || true
}

caddy_ensure_admin_import() {
    mkdir -p "$CADDY_CONFIG_DIR" || return 1
    [ -f "$CADDY_CONFIG_FILE" ] || : > "$CADDY_CONFIG_FILE" || return 1

    if grep -qF "$CADDY_ADMIN_IMPORT_LINE" "$CADDY_CONFIG_FILE" 2>/dev/null; then
        return 0
    fi

    if [ -s "$CADDY_CONFIG_FILE" ] && [ -n "$(tail -c 1 "$CADDY_CONFIG_FILE" 2>/dev/null)" ]; then
        printf '\n' >> "$CADDY_CONFIG_FILE" || return 1
    fi
    {
        printf '%s\n' "$CADDY_ADMIN_MARKER"
        printf '%s\n' "$CADDY_ADMIN_IMPORT_LINE"
    } >> "$CADDY_CONFIG_FILE" || return 1
}

# 在 0.0.0.0 上提供带 Basic Auth 的 Admin API 反向代理。
caddy_configure_admin_proxy() {
    local password hash

    msg_info "配置 Caddy Admin API 密码保护：监听 0.0.0.0:${CADDY_ADMIN_PROXY_PORT}，转发到 127.0.0.1:2019"
    prompt_password_twice "Caddy Admin (${CADDY_ADMIN_USER})" password || return 1

    hash=$("$CADDY_BIN_PATH" hash-password --plaintext "$password" 2>/dev/null | sed -n '1p') || true
    if [ -z "$hash" ]; then
        msg_err "生成 Caddy Admin 密码哈希失败。"
        return 1
    fi

    mkdir -p "$CADDY_CONFIG_DIR" || return 1
    cat > "$CADDY_ADMIN_PROXY_FILE" <<EOF
# Caddy Admin API 密码保护（由 VPS Init Suite 生成）
# 对外监听 0.0.0.0:${CADDY_ADMIN_PROXY_PORT}，转发到本机 Admin API 127.0.0.1:2019。
# 注意：Basic Auth 使用明文 HTTP 传输，请通过防火墙限制来源或使用 SSH 隧道访问。
:${CADDY_ADMIN_PROXY_PORT} {
	basic_auth {
		${CADDY_ADMIN_USER} ${hash}
	}
	reverse_proxy 127.0.0.1:2019 {
		header_up Host 127.0.0.1:2019
	}
}
EOF
    chmod 0640 "$CADDY_ADMIN_PROXY_FILE"
    chown root:caddy "$CADDY_ADMIN_PROXY_FILE" >/dev/null 2>&1 || true

    caddy_ensure_admin_import || {
        msg_err "写入 Caddy Admin 代理配置引用失败。"
        return 1
    }
}

caddy_remove_admin_import() {
    local tmp_file

    [ -f "$CADDY_CONFIG_FILE" ] || return 0
    tmp_file=$(mktemp "${CADDY_CONFIG_FILE}.XXXXXX") || return 1

    if awk -v marker="$CADDY_ADMIN_MARKER" -v import_line="$CADDY_ADMIN_IMPORT_LINE" '
        $0 == marker || $0 == import_line { next }
        { print }
    ' "$CADDY_CONFIG_FILE" > "$tmp_file" && cat "$tmp_file" > "$CADDY_CONFIG_FILE"; then
        rm -f "$tmp_file"
    else
        rm -f "$tmp_file"
        return 1
    fi
}

caddy_install_service() {
    if ! command -v systemctl >/dev/null 2>&1; then
        msg_warn "未检测到 systemd，未自动注册 Caddy 服务。可手动运行: $CADDY_BIN_PATH run --config $CADDY_CONFIG_FILE"
        return 0
    fi

    cat > "$CADDY_SERVICE_PATH" <<'EOF'
[Unit]
Description=Caddy
Documentation=https://caddyserver.com/docs/
After=network.target network-online.target
Requires=network-online.target

[Service]
Type=notify
User=caddy
Group=caddy
ExecStart=/usr/local/bin/caddy run --environ --config /etc/caddy/Caddyfile
ExecReload=/usr/local/bin/caddy reload --config /etc/caddy/Caddyfile --force
TimeoutStopSec=5s
LimitNOFILE=1048576
PrivateTmp=true
ProtectSystem=full
AmbientCapabilities=CAP_NET_BIND_SERVICE

[Install]
WantedBy=multi-user.target
EOF
    chmod 0644 "$CADDY_SERVICE_PATH"

    if ! "$CADDY_BIN_PATH" validate --config "$CADDY_CONFIG_FILE" --adapter caddyfile >/dev/null 2>&1; then
        msg_err "Caddy 配置校验失败: ${CADDY_CONFIG_FILE}"
        return 1
    fi

    systemctl daemon-reload >/dev/null 2>&1 || true
    systemctl enable "$CADDY_SERVICE_NAME" >/dev/null 2>&1 || true
    systemctl restart "$CADDY_SERVICE_NAME" >/dev/null 2>&1 || {
        msg_err "Caddy 服务启动失败，请检查: systemctl status caddy"
        return 1
    }
}

install_caddy() {
    local version_output arch

    if command -v caddy >/dev/null 2>&1; then
        version_output=$(caddy version 2>/dev/null | sed -n '1p' || true)
        msg_info "检测到 Caddy 已安装${version_output:+：${version_output}}。"
        confirm "是否重新下载并安装最新 Caddy 二进制?" || return 0
    fi

    ensure_basic_tool_installed curl curl || {
        msg_err "curl 安装失败，无法下载 Caddy。"
        return 1
    }
    ensure_basic_tool_installed tar tar || {
        msg_err "tar 安装失败，无法解压 Caddy 安装包。"
        return 1
    }

    arch=$(caddy_arch_name) || {
        msg_err "无法识别当前 CPU 架构: $(uname -m 2>/dev/null || echo unknown)"
        return 1
    }

    if ! caddy_ensure_user; then
        return 1
    fi

    if ! caddy_install_binary "$arch"; then
        return 1
    fi

    if ! "$CADDY_BIN_PATH" version >/dev/null 2>&1; then
        msg_err "安装后的 Caddy 二进制无法执行，请确认系统架构与依赖。"
        return 1
    fi

    caddy_write_default_config || {
        msg_err "写入 Caddy 默认配置失败。"
        return 1
    }

    caddy_configure_admin_proxy || return 1

    caddy_install_service || return 1

    version_output=$("$CADDY_BIN_PATH" version 2>/dev/null | sed -n '1p' || true)
    msg_ok "Caddy 安装完成。"
    draw_line
    status_pair "版本" "${version_output:-未知}"
    status_pair "二进制" "$CADDY_BIN_PATH"
    status_pair "配置" "$CADDY_CONFIG_FILE"
    status_pair "数据目录" "$CADDY_DATA_DIR"
    status_pair "Admin 入口" "0.0.0.0:${CADDY_ADMIN_PROXY_PORT} (Basic Auth)"
    if command -v systemctl >/dev/null 2>&1; then
        status_pair "服务状态" "$(systemctl is-active "$CADDY_SERVICE_NAME" 2>/dev/null || true)"
    fi
    draw_line
    msg_info "Admin API: http://<服务器IP>:${CADDY_ADMIN_PROXY_PORT}/config/  用户名: ${CADDY_ADMIN_USER}"
    msg_info "如启用了防火墙，请放行 TCP ${CADDY_ADMIN_PROXY_PORT}。"
    msg_warn "Admin 入口使用 HTTP Basic Auth，请用防火墙限制来源或改用 SSH 隧道访问。"
    msg_info "默认未启用站点，编辑 ${CADDY_CONFIG_FILE} 添加站点后执行: systemctl reload caddy"
    msg_info "服务管理: systemctl status|restart|stop caddy"
}

uninstall_caddy() {
    local pkg_mgr
    local installed_pkgs=()
    local repo_files=(
        /etc/apt/sources.list.d/caddy-stable.list
        /etc/yum.repos.d/caddy.repo
        /etc/zypp/repos.d/caddy.repo
    )
    local key_files=(
        /usr/share/keyrings/caddy-stable-archive-keyring.gpg
        /etc/apt/keyrings/caddy-stable-archive-keyring.gpg
    )
    local bin_paths=(
        "$CADDY_BIN_PATH"
        /usr/bin/caddy
        /usr/sbin/caddy
    )
    local state_paths=(
        "$CADDY_CONFIG_DIR"
        "$CADDY_DATA_DIR"
    )
    local removed_any=0
    local path

    if command -v systemctl >/dev/null 2>&1; then
        systemctl stop "$CADDY_SERVICE_NAME" >/dev/null 2>&1 || true
        systemctl disable "$CADDY_SERVICE_NAME" >/dev/null 2>&1 || true
    fi
    pkill -f "${CADDY_BIN_PATH} run" >/dev/null 2>&1 || true

    caddy_remove_admin_import >/dev/null 2>&1 || {
        msg_warn "移除 Caddyfile 中的 Admin 代理引用失败，请手动检查 ${CADDY_CONFIG_FILE}。"
    }
    if [ -e "$CADDY_ADMIN_PROXY_FILE" ]; then
        rm -f -- "$CADDY_ADMIN_PROXY_FILE"
        removed_any=1
    fi

    if [ -e "$CADDY_SERVICE_PATH" ] || [ -d "${CADDY_SERVICE_PATH}.d" ]; then
        removed_any=1
    fi
    rm -f "$CADDY_SERVICE_PATH"
    rm -rf "${CADDY_SERVICE_PATH}.d"

    pkg_mgr=$(get_pkg_manager)
    if [ -n "$pkg_mgr" ]; then
        mapfile -t installed_pkgs < <(filter_installed_packages caddy | awk 'NF')
        if [ "${#installed_pkgs[@]}" -gt 0 ]; then
            msg_info "准备卸载 Caddy 软件包：${installed_pkgs[*]}"
            pkg_remove "${installed_pkgs[@]}" || {
                msg_err "Caddy 软件包卸载失败。"
                return 1
            }
            [ "$pkg_mgr" = "apt" ] && apt-get autoremove --purge -y >/dev/null 2>&1 || true
            removed_any=1
        fi
    else
        msg_warn "未识别到受支持的包管理器，跳过软件包卸载。"
    fi

    for path in "${bin_paths[@]}"; do
        if [ -e "$path" ]; then
            rm -f -- "$path"
            removed_any=1
        fi
    done

    for path in "${repo_files[@]}" "${key_files[@]}"; do
        if [ -e "$path" ]; then
            rm -f -- "$path"
            removed_any=1
        fi
    done

    if confirm "是否同时删除 Caddy 配置、证书与数据目录? (${CADDY_CONFIG_DIR} ${CADDY_DATA_DIR})"; then
        for path in "${state_paths[@]}"; do
            if [ -e "$path" ]; then
                rm -rf -- "$path"
                removed_any=1
            fi
        done
        if id -u caddy >/dev/null 2>&1; then
            userdel caddy >/dev/null 2>&1 || true
        fi
        if getent group caddy >/dev/null 2>&1; then
            groupdel caddy >/dev/null 2>&1 || true
        fi
        msg_ok "Caddy 配置、证书与数据目录已删除。"
    else
        msg_warn "已保留 Caddy 配置、证书与数据目录。"
    fi

    if command -v systemctl >/dev/null 2>&1; then
        systemctl daemon-reload >/dev/null 2>&1 || true
        systemctl reset-failed >/dev/null 2>&1 || true
    fi

    if command -v caddy >/dev/null 2>&1; then
        msg_warn "卸载后仍检测到 caddy 命令，请手动确认是否存在其他安装来源。"
    fi

    if [ "$removed_any" -eq 1 ]; then
        msg_ok "Caddy 卸载完成。"
    else
        msg_info "未检测到 Caddy 服务、二进制、软件包或配置目录。"
    fi
}
