#!/bin/bash
#===============================================================================
# Ubuntu 软件安装脚本
# 安装: Docker, Node.js, Python(uv), Cloudflare Tunnel, Komari 探针,
#        Tailscale, 1Panel
# 用法: chmod +x pioneering-install.sh && sudo ./pioneering-install.sh
#===============================================================================

set -euo pipefail

# ========================= 配置区 =========================
NODEJS_VERSION=22                    # Node.js 主版本 (18/20/22)
CF_TUNNEL_TOKEN=""                   # Cloudflare Tunnel Token (留空则跳过注册)
KOMARI_SERVER=""                     # Komari 主控地址，如 https://probe.example.com
KOMARI_TOKEN=""                      # Komari 客户端 Token
TAILSCALE_AUTHKEY=""                 # Tailscale Auth Key (留空则手动登录)
# ==========================================================

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log()  { echo -e "${GREEN}[✔] $1${NC}"; }
warn() { echo -e "${YELLOW}[!] $1${NC}"; }
err()  { echo -e "${RED}[✘] $1${NC}"; exit 1; }

[[ $EUID -ne 0 ]] && err "请使用 root 权限运行此脚本"

export DEBIAN_FRONTEND=noninteractive

echo "============================================"
echo "       Ubuntu 软件安装脚本"
echo "============================================"
echo ""

# -------------------- 基础依赖 --------------------
log "安装基础依赖..."
apt-get update -qq
apt-get install -y -qq curl wget gnupg lsb-release ca-certificates \
    apt-transport-https software-properties-common

# ==================== 1. Docker ====================
echo ""
log ">>> 安装 Docker..."

if command -v docker &>/dev/null; then
    warn "Docker 已安装: $(docker --version)"
else
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg | \
        gpg --dearmor -o /etc/apt/keyrings/docker.gpg
    chmod a+r /etc/apt/keyrings/docker.gpg

    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] \
https://download.docker.com/linux/ubuntu $(lsb_release -cs) stable" > \
        /etc/apt/sources.list.d/docker.list

    apt-get update -qq
    apt-get install -y -qq docker-ce docker-ce-cli containerd.io \
        docker-buildx-plugin docker-compose-plugin

    systemctl enable docker
    systemctl start docker

    REAL_USER="${SUDO_USER:-}"
    if [[ -n "${REAL_USER}" ]]; then
        usermod -aG docker "${REAL_USER}"
        log "已将用户 ${REAL_USER} 加入 docker 组"
    fi

    log "Docker 安装完成: $(docker --version)"
fi

# ==================== 2. Node.js ====================
echo ""
log ">>> 安装 Node.js ${NODEJS_VERSION}.x..."

if command -v node &>/dev/null; then
    warn "Node.js 已安装: $(node --version)"
else
    curl -fsSL https://deb.nodesource.com/setup_${NODEJS_VERSION}.x | bash -
    apt-get install -y -qq nodejs

    npm install -g npm@latest
    npm install -g pnpm yarn pm2

    log "Node.js 安装完成: $(node --version)"
    log "npm: $(npm --version) | pnpm: $(pnpm --version) | yarn: $(yarn --version)"
fi

# ==================== 3. Python (uv) ====================
echo ""
log ">>> 安装 uv (Python 工具链)..."

if command -v uv &>/dev/null; then
    warn "uv 已安装: $(uv --version)"
else
    REAL_USER="${SUDO_USER:-}"
    if [[ -n "${REAL_USER}" ]]; then
        REAL_HOME=$(eval echo "~${REAL_USER}")

        su - "${REAL_USER}" -c 'curl -LsSf https://astral.sh/uv/install.sh | sh'

        UV_BIN="${REAL_HOME}/.local/bin"
        if ! grep -q '.local/bin' "${REAL_HOME}/.bashrc" 2>/dev/null; then
            echo 'export PATH="$HOME/.local/bin:$PATH"' >> "${REAL_HOME}/.bashrc"
            chown "${REAL_USER}:${REAL_USER}" "${REAL_HOME}/.bashrc"
        fi

        log "uv 已为用户 ${REAL_USER} 安装"
        log "版本: $(su - "${REAL_USER}" -c 'uv --version')"
    else
        curl -LsSf https://astral.sh/uv/install.sh | sh
        export PATH="$HOME/.local/bin:$PATH"
        log "uv 已安装: $(uv --version)"
    fi
fi

echo ""
log "uv 常用命令提示："
echo "    uv python install 3.12      # 安装 Python 版本"
echo "    uv python list               # 查看可用版本"
echo "    uv init myproject            # 创建项目"
echo "    uv add requests              # 添加依赖"
echo "    uv run script.py             # 运行脚本"
echo "    uv tool install ruff         # 安装全局 CLI 工具"

# ==================== 4. Cloudflare Tunnel ====================
echo ""
log ">>> 安装 Cloudflare Tunnel (cloudflared)..."

if command -v cloudflared &>/dev/null; then
    warn "cloudflared 已安装: $(cloudflared --version)"
else
    curl -fsSL https://pkg.cloudflare.com/cloudflare-main.gpg | \
        gpg --dearmor -o /usr/share/keyrings/cloudflare-main.gpg

    echo "deb [signed-by=/usr/share/keyrings/cloudflare-main.gpg] \
https://pkg.cloudflare.com/cloudflared $(lsb_release -cs) main" > \
        /etc/apt/sources.list.d/cloudflared.list

    apt-get update -qq
    apt-get install -y -qq cloudflared

    log "cloudflared 安装完成: $(cloudflared --version)"
fi

if [[ -n "${CF_TUNNEL_TOKEN}" ]]; then
    log "注册 Cloudflare Tunnel 服务..."
    cloudflared service install "${CF_TUNNEL_TOKEN}"
    systemctl enable cloudflared
    systemctl start cloudflared
    log "Cloudflare Tunnel 服务已启动"
else
    warn "CF_TUNNEL_TOKEN 为空，跳过注册。手动注册:"
    warn "  cloudflared service install <YOUR_TOKEN>"
fi

# ==================== 5. Komari 探针 ====================
echo ""
log ">>> 安装 Komari 探针 (Agent)..."

if command -v komari-agent &>/dev/null || [[ -f /usr/local/bin/komari-agent ]]; then
    warn "Komari Agent 已安装"
else
    if [[ -n "${KOMARI_SERVER}" && -n "${KOMARI_TOKEN}" ]]; then
        curl -fsSL https://raw.githubusercontent.com/komari-monitor/komari-agent/main/install.sh | \
            bash -s -- --server "${KOMARI_SERVER}" --token "${KOMARI_TOKEN}"
        log "Komari 探针安装完成并已连接到 ${KOMARI_SERVER}"
    else
        warn "KOMARI_SERVER 或 KOMARI_TOKEN 为空，跳过安装"
        warn "手动安装:"
        warn "  curl -fsSL https://raw.githubusercontent.com/komari-monitor/komari-agent/main/install.sh | bash -s -- --server <URL> --token <TOKEN>"
    fi
fi

# ==================== 6. Tailscale ====================
echo ""
log ">>> 安装 Tailscale..."

if command -v tailscale &>/dev/null; then
    warn "Tailscale 已安装: $(tailscale version | head -1)"
else
    curl -fsSL https://tailscale.com/install.sh | bash

    systemctl enable tailscaled
    systemctl start tailscaled

    log "Tailscale 安装完成"
fi

if [[ -n "${TAILSCALE_AUTHKEY}" ]]; then
    log "使用 Auth Key 登录 Tailscale..."
    tailscale up --authkey="${TAILSCALE_AUTHKEY}" --accept-routes --accept-dns
    log "Tailscale 已登录"
else
    warn "TAILSCALE_AUTHKEY 为空，请手动登录:"
    warn "  tailscale up"
fi

# ==================== 7. 1Panel ====================
echo ""
log ">>> 安装 1Panel..."

if command -v 1pctl &>/dev/null || [[ -f /usr/local/bin/1pctl ]]; then
    warn "1Panel 已安装"
else
    # 1Panel 官方一键安装脚本（交互式，会让你设置端口/用户名/密码）
    curl -sSL https://resource.fit2cloud.com/1panel/package/quick_start.sh -o /tmp/1panel_install.sh
    bash /tmp/1panel_install.sh
    rm -f /tmp/1panel_install.sh
    log "1Panel 安装完成"
fi

# ==================== 汇总 ====================
echo ""
echo "============================================"
echo -e "${GREEN}  安装完成！${NC}"
echo "============================================"
echo ""
echo "  已安装软件："
echo "  ─────────────────────────────"
command -v docker      &>/dev/null && echo "  Docker:       $(docker --version 2>/dev/null | awk '{print $3}' | tr -d ',')"
command -v node        &>/dev/null && echo "  Node.js:      $(node --version)"
echo "  Python:       uv 管理 (uv python install <版本>)"
command -v cloudflared &>/dev/null && echo "  cloudflared:  $(cloudflared --version 2>&1 | awk '{print $3}')"
command -v tailscale   &>/dev/null && echo "  Tailscale:    $(tailscale version 2>/dev/null | head -1)"
command -v 1pctl       &>/dev/null && echo "  1Panel:       $(1pctl version 2>/dev/null)"
echo ""

TODOS=()
[[ -z "${CF_TUNNEL_TOKEN}" ]] && TODOS+=("cloudflared service install <TOKEN>")
[[ -z "${KOMARI_SERVER}" ]]   && TODOS+=("安装 Komari Agent（见上方命令）")
[[ -z "${TAILSCALE_AUTHKEY}" ]] && TODOS+=("tailscale up")

if [[ ${#TODOS[@]} -gt 0 ]]; then
    echo -e "${YELLOW}  待手动完成：${NC}"
    for todo in "${TODOS[@]}"; do
        echo -e "${YELLOW}    → ${todo}${NC}"
    done
    echo ""
fi

echo "  如有非 root 用户使用 Docker，请重新登录使 docker 组生效。"
echo ""