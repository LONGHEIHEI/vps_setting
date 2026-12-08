# ==============================================================================
# Tailscale 安装与卸载
# 安装使用官方脚本，卸载清理软件包、systemd 服务、软件源与可选的本地状态
# ==============================================================================

install_tailscale() {
    local version_output

    if command -v tailscale >/dev/null 2>&1; then
        version_output=$(tailscale version 2>/dev/null | sed -n '1p' || true)
        msg_info "检测到 Tailscale 已安装${version_output:+：${version_output}}。"
        confirm "是否重新运行官方安装脚本来升级或修复?" || return 0
    fi

    msg_info "将下载并执行 Tailscale 官方安装脚本："
    msg_text 'https://tailscale.com/install.sh'
    if ! run_remote_script "https://tailscale.com/install.sh" "/tmp/tailscale-install.XXXXXX.sh" "Tailscale 安装脚本"; then
        msg_err "Tailscale 安装失败，请检查网络或安装脚本输出。"
        return 1
    fi

    if ! command -v tailscale >/dev/null 2>&1; then
        msg_err "安装脚本执行完成，但未检测到 tailscale 命令。"
        return 1
    fi

    if command -v systemctl >/dev/null 2>&1; then
        systemctl enable tailscaled >/dev/null 2>&1 || true
        systemctl restart tailscaled >/dev/null 2>&1 || systemctl start tailscaled >/dev/null 2>&1 || true
    fi

    version_output=$(tailscale version 2>/dev/null | sed -n '1p' || true)
    msg_ok "Tailscale 安装完成。"
    draw_line
    status_pair "版本" "${version_output:-未知}"
    if command -v systemctl >/dev/null 2>&1; then
        status_pair "服务状态" "$(systemctl is-active tailscaled 2>/dev/null || true)"
    fi
    status_pair "网络接口" "tailscale0（登录后创建）"
    draw_line
    msg_info "登录并加入 Tailscale 网络: tailscale up"
    msg_info "查看状态与 IP: tailscale status / tailscale ip -4"
    if command -v systemctl >/dev/null 2>&1; then
        msg_info "服务管理: systemctl status|restart|stop tailscaled"
    fi
}

uninstall_tailscale() {
    local pkg_mgr
    local installed_pkgs=()
    local pkg_list=(tailscale tailscale-archive-keyring)
    local repo_files=(
        /etc/apt/sources.list.d/tailscale.list
        /etc/yum.repos.d/tailscale.repo
        /etc/zypp/repos.d/tailscale.repo
    )
    local state_paths=(
        /var/lib/tailscale
        /etc/default/tailscaled
        /etc/sysconfig/tailscaled
    )
    local removed_any=0
    local path

    if command -v tailscale >/dev/null 2>&1; then
        msg_info "正在断开 Tailscale 网络..."
        tailscale down >/dev/null 2>&1 || true
    fi

    if command -v systemctl >/dev/null 2>&1; then
        systemctl stop tailscaled.service tailscaled.socket >/dev/null 2>&1 || true
        systemctl disable tailscaled.service tailscaled.socket >/dev/null 2>&1 || true
    else
        service tailscaled stop >/dev/null 2>&1 || true
    fi

    pkg_mgr=$(get_pkg_manager)
    if [ -n "$pkg_mgr" ]; then
        mapfile -t installed_pkgs < <(filter_installed_packages "${pkg_list[@]}" | awk 'NF')
        if [ "${#installed_pkgs[@]}" -gt 0 ]; then
            msg_info "准备卸载 Tailscale 相关软件包：${installed_pkgs[*]}"
            pkg_remove "${installed_pkgs[@]}" || {
                msg_err "Tailscale 软件包卸载失败。"
                return 1
            }
            [ "$pkg_mgr" = "apt" ] && apt-get autoremove --purge -y >/dev/null 2>&1 || true
            removed_any=1
        else
            msg_info "未检测到已安装的 Tailscale 软件包。"
        fi
    else
        msg_warn "未识别到受支持的包管理器，跳过软件包卸载。"
    fi

    for path in "${repo_files[@]}"; do
        if [ -e "$path" ]; then
            rm -f -- "$path"
            removed_any=1
        fi
    done

    if confirm "是否同时删除 Tailscale 登录状态与本地配置? (/var/lib/tailscale /etc/default/tailscaled)"; then
        for path in "${state_paths[@]}"; do
            if [ -e "$path" ]; then
                rm -rf -- "$path"
                removed_any=1
            fi
        done
        msg_ok "Tailscale 登录状态与本地配置已删除。"
    else
        msg_warn "已保留 Tailscale 登录状态与本地配置。"
    fi

    if command -v systemctl >/dev/null 2>&1; then
        systemctl daemon-reload >/dev/null 2>&1 || true
        systemctl reset-failed >/dev/null 2>&1 || true
    fi

    if command -v tailscale >/dev/null 2>&1; then
        msg_warn "软件包卸载后仍检测到 tailscale 命令，可能是非软件包安装，请手动确认残留文件。"
    fi

    if [ "$removed_any" -eq 1 ]; then
        msg_ok "Tailscale 卸载完成。"
    else
        msg_info "未检测到 Tailscale 软件包、软件源或状态目录。"
    fi
}
