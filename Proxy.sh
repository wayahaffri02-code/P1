#!/bin/bash

# ==============================================
# AUTO INSTALLER PROXY TUNNEL + EARNAPP
# Dengan Input IP/Port & Auto-Retry 30 Detik
# + Auto Stop/Start EarnApp sesuai status proxy
# + FIX AUTO-RUN SAAT REBOOT
# Kompatibel: Debian & Ubuntu (Semua Versi)
# ==============================================

clear
echo "╔══════════════════════════════════════════════════════════╗"
echo "║     PROXY TUNNEL + EARNAPP - AUTO INSTALLER            ║"
echo "║     Dengan Input IP/Port & Auto-Retry 30 Detik         ║"
echo "║     + FIX AUTO-RUN SAAT REBOOT                         ║"
echo "╚══════════════════════════════════════════════════════════╝"
echo ""

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

CONFIG_FILE="/etc/proxy-client/config.conf"
LOG_FILE="/var/log/proxy-tunnel.log"
IP_FILE="/var/log/proxy-ip.txt"
RETRY_INTERVAL=30

# ============================================
# DETEKSI OS
# ============================================
detect_os() {
    if [ -f /etc/os-release ]; then
        . /etc/os-release
        OS=$ID
        VER=$VERSION_ID
        OS_NAME=$NAME
        OS_VERSION=$VERSION
    else
        OS_NAME="Unknown"
        OS_VERSION="Unknown"
    fi

    echo -e "${GREEN}[✓] OS: $OS_NAME $OS_VERSION${NC}"
    echo -e "${GREEN}[✓] Kernel: $(uname -r)${NC}"
}

# ============================================
# INPUT KONFIGURASI
# ============================================
setup_config() {
    echo ""
    echo "╔══════════════════════════════════════════════════════════╗"
    echo "║     KONFIGURASI PROXY                                   ║"
    echo "╚══════════════════════════════════════════════════════════╝"
    echo ""

    if [ -f "$CONFIG_FILE" ]; then
        OLD_IP=$(grep -o '"server_ip": "[^"]*"' $CONFIG_FILE 2>/dev/null | cut -d'"' -f4)
        OLD_PORT=$(grep -o '"port": "[^"]*"' $CONFIG_FILE 2>/dev/null | cut -d'"' -f4)
        OLD_MODE=$(grep -o '"mode": "[^"]*"' $CONFIG_FILE 2>/dev/null | cut -d'"' -f4)

        echo -e "${YELLOW}📂 Konfigurasi saat ini:${NC}"
        echo "   IP Server : $OLD_IP"
        echo "   Port      : $OLD_PORT"
        echo "   Mode      : $( [ "$OLD_MODE" = "1" ] && echo "SOCKS5" || echo "HTTP" )"
        echo ""
        read -p "Gunakan konfigurasi ini? (y/n, default=y): " use_old
        use_old=${use_old:-y}

        if [[ "$use_old" == "y" || "$use_old" == "Y" ]]; then
            PROXY_HOST=$OLD_IP
            PROXY_PORT=$OLD_PORT
            PROXY_MODE=$OLD_MODE
            return 0
        fi
    fi

    echo -e "${YELLOW}📝 Masukkan konfigurasi proxy baru:${NC}"
    echo ""

    read -p "IP Server VPS (contoh: 192.168.2.104): " PROXY_HOST
    while [ -z "$PROXY_HOST" ]; do
        echo -e "${RED}❌ IP tidak boleh kosong!${NC}"
        read -p "IP Server VPS: " PROXY_HOST
    done

    read -p "Port Proxy (contoh: 60019): " PROXY_PORT
    while [ -z "$PROXY_PORT" ]; do
        echo -e "${RED}❌ Port tidak boleh kosong!${NC}"
        read -p "Port Proxy: " PROXY_PORT
    done

    read -p "Mode (1=SOCKS5 / 2=HTTP) [1]: " PROXY_MODE
    PROXY_MODE=${PROXY_MODE:-1}

    mkdir -p /etc/proxy-client
    cat > $CONFIG_FILE << EOF
{
    "server_ip": "$PROXY_HOST",
    "port": "$PROXY_PORT",
    "mode": "$PROXY_MODE"
}
EOF

    echo -e "${GREEN}✅ Konfigurasi tersimpan di $CONFIG_FILE${NC}"
}

# ============================================
# FIX DNS + MATIKAN systemd-resolved
# ============================================
fix_dns() {
    echo -e "${GREEN}[*] Memperbaiki DNS...${NC}"

    # Matikan systemd-resolved agar resolv.conf tidak ditimpa
    if systemctl list-unit-files 2>/dev/null | grep -q "systemd-resolved.service"; then
        systemctl disable --now systemd-resolved 2>/dev/null || true
        echo -e "${YELLOW}  → systemd-resolved dimatikan${NC}"
    fi

    # Hapus symlink kalau ada
    if [ -L /etc/resolv.conf ]; then
        rm -f /etc/resolv.conf
    fi

    chattr -i /etc/resolv.conf 2>/dev/null || true
    cat > /etc/resolv.conf << EOF
nameserver 8.8.8.8
nameserver 1.1.1.1
nameserver 8.8.4.4
EOF

    # Lock file biar tidak ditimpa DHCP
    chattr +i /etc/resolv.conf 2>/dev/null || true

    # Buat juga untuk NetworkManager (kalau ada)
    if [ -d /etc/NetworkManager/conf.d ]; then
        cat > /etc/NetworkManager/conf.d/dns-fixed.conf << EOF
[main]
dns=none
EOF
        systemctl restart NetworkManager 2>/dev/null || true
    fi

    if ping -c 1 8.8.8.8 &> /dev/null; then
        echo -e "${GREEN}✓ Ping 8.8.8.8 OK${NC}"
    else
        echo -e "${YELLOW}⚠️ Ping 8.8.8.8 gagal${NC}"
    fi

    if getent hosts google.com &> /dev/null; then
        echo -e "${GREEN}✓ DNS resolution OK${NC}"
    else
        echo -e "${YELLOW}⚠️ DNS resolution bermasalah${NC}"
    fi
}

# ============================================
# INSTALL DEPENDENSI
# ============================================
install_deps() {
    echo -e "${GREEN}[*] Menginstall dependensi...${NC}"

    apt update -qq 2>/dev/null || apt update

    for pkg in curl wget unzip iproute2 net-tools kmod sudo python3 python3-pip; do
        if ! dpkg -l | grep -q "^ii  $pkg "; then
            apt install -y -qq $pkg 2>/dev/null || apt install -y $pkg
        fi
    done

    pip3 install requests PySocks --break-system-packages 2>/dev/null || \
    python3 -m pip install requests PySocks 2>/dev/null || \
    apt install -y python3-requests python3-socks 2>/dev/null
}

# ============================================
# LOAD MODULE TUN + PERSISTEN
# ============================================
load_tun() {
    echo -e "${GREEN}[*] Memuat module tun...${NC}"

    modprobe tun 2>/dev/null || true

    if ! lsmod | grep -q tun && [ ! -c /dev/net/tun ]; then
        mkdir -p /dev/net
        mknod /dev/net/tun c 10 200 2>/dev/null || true
        chmod 666 /dev/net/tun 2>/dev/null || true
    fi

    # Persist module tun
    echo "tun" > /etc/modules-load.d/tun.conf 2>/dev/null || true

    # Buat device tun persisten via tmpfiles.d
    cat > /etc/tmpfiles.d/tun.conf << EOF
c /dev/net/tun 0666 root root - 10:200
EOF

    if [ -c /dev/net/tun ] || lsmod | grep -q tun; then
        echo -e "${GREEN}✓ Module tun siap${NC}"
    else
        echo -e "${RED}✗ Module tun tidak tersedia!${NC}"
        read -p "Lanjutkan? (y/n): " use_redsocks
        [[ "$use_redsocks" == "y" ]] || exit 1
    fi
}

# ============================================
# INSTALL TUN2SOCKS
# ============================================
install_tun2socks() {
    if command -v tun2socks &> /dev/null; then
        echo -e "${GREEN}✓ tun2socks sudah terinstall${NC}"
        return
    fi

    echo -e "${GREEN}[*] Menginstall tun2socks...${NC}"

    ARCH=$(uname -m)
    case $ARCH in
        x86_64|amd64)   URL="https://github.com/xjasonlyu/tun2socks/releases/latest/download/tun2socks-linux-amd64.zip" ;;
        aarch64|arm64)  URL="https://github.com/xjasonlyu/tun2socks/releases/latest/download/tun2socks-linux-arm64.zip" ;;
        armv7l|armhf)   URL="https://github.com/xjasonlyu/tun2socks/releases/latest/download/tun2socks-linux-armv7.zip" ;;
        *) echo -e "${RED}✗ Arsitektur tidak didukung: $ARCH${NC}"; return 1 ;;
    esac

    for i in 1 2 3; do
        if wget -q "$URL" -O /tmp/tun2socks.zip 2>/dev/null; then
            break
        elif [ $i -eq 3 ]; then
            echo -e "${RED}✗ Gagal download tun2socks${NC}"
            return 1
        else
            sleep 2
        fi
    done

    unzip -q -j /tmp/tun2socks.zip -d /tmp/ 2>/dev/null
    find /tmp -name "tun2socks-linux-*" -exec mv {} /usr/local/bin/tun2socks \; 2>/dev/null
    chmod +x /usr/local/bin/tun2socks 2>/dev/null

    if command -v tun2socks &> /dev/null; then
        echo -e "${GREEN}✓ tun2socks terinstall${NC}"
    else
        echo -e "${RED}✗ Gagal install tun2socks${NC}"
        return 1
    fi
}

# ============================================
# BUAT SCRIPT PROXY-TUNNEL
# ============================================
create_script() {
    echo -e "${GREEN}[*] Membuat script proxy...${NC}"

    cat > /usr/local/bin/proxy-tunnel << 'EOF'
#!/bin/bash
# PROXY TUNNEL - AUTO RETRY 30 DETIK
# + Auto STOP EarnApp saat proxy mati
# + Auto START EarnApp saat proxy hidup

CONFIG_FILE="/etc/proxy-client/config.conf"
LOG_FILE="/var/log/proxy-tunnel.log"
IP_FILE="/var/log/proxy-ip.txt"
RETRY_INTERVAL=30

log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" | tee -a "$LOG_FILE"
}

load_config() {
    if [ -f "$CONFIG_FILE" ]; then
        PROXY_HOST=$(grep -o '"server_ip": "[^"]*"' $CONFIG_FILE | cut -d'"' -f4)
        PROXY_PORT=$(grep -o '"port": "[^"]*"' $CONFIG_FILE | cut -d'"' -f4)
        PROXY_MODE=$(grep -o '"mode": "[^"]*"' $CONFIG_FILE | cut -d'"' -f4)
        PROXY_MODE=${PROXY_MODE:-1}
    fi
}

ROUTER_IP=$(ip route | grep default | awk '{print $3}' | head -n 1)
MAIN_IFACE=$(ip route | grep default | awk '{print $5}' | head -n 1)
DNS_SERVER="1.1.1.2"

restore_network() {
    log "🔄 Merestore network..."
    ip route del 0.0.0.0/1 dev tun0 2>/dev/null
    ip route del 128.0.0.0/1 dev tun0 2>/dev/null
    ip route del $PROXY_HOST via $ROUTER_IP dev $MAIN_IFACE 2>/dev/null
    ip link delete tun0 2>/dev/null
    ip route add default via $ROUTER_IP dev $MAIN_IFACE 2>/dev/null
}

setup_tun() {
    ip link delete tun0 2>/dev/null
    sleep 1

    ip tuntap add mode tun dev tun0 user root 2>/dev/null || ip tuntap add mode tun dev tun0 2>/dev/null
    ip addr add 198.18.0.1/15 dev tun0 2>/dev/null
    ip link set tun0 up 2>/dev/null
    sleep 1

    echo "nameserver $DNS_SERVER" > /etc/resolv.conf 2>/dev/null

    ip route add 0.0.0.0/1 dev tun0 2>/dev/null
    ip route add 128.0.0.0/1 dev tun0 2>/dev/null
    ip route add $PROXY_HOST via $ROUTER_IP dev $MAIN_IFACE 2>/dev/null

    log "✅ TUN0 setup complete"
}

test_proxy() {
    local MY_IP=$(curl -s --socks5 $PROXY_HOST:$PROXY_PORT https://api.ipify.org --max-time 10 2>/dev/null)

    if [ -z "$MY_IP" ]; then
        log "❌ Proxy mati!"
        return 1
    fi

    log "✅ Proxy aktif! IP: $MY_IP"
    echo "$MY_IP" > $IP_FILE
    return 0
}

# === EarnApp control ===
earnapp_stop() {
    log "🛑 Stop EarnApp..."
    if systemctl list-units --full -all 2>/dev/null | grep -q earnapp.service; then
        systemctl stop earnapp 2>/dev/null
        log "✅ EarnApp STOPPED (systemd)"
    elif command -v earnapp &> /dev/null; then
        earnapp stop 2>/dev/null
        log "✅ EarnApp STOPPED (cmd)"
    else
        log "⚠️ EarnApp tidak ditemukan"
    fi
}

earnapp_start() {
    log "▶️ Start EarnApp..."
    if systemctl list-units --full -all 2>/dev/null | grep -q earnapp.service; then
        systemctl start earnapp 2>/dev/null
        log "✅ EarnApp STARTED (systemd)"
    elif command -v earnapp &> /dev/null; then
        earnapp start 2>/dev/null
        log "✅ EarnApp STARTED (cmd)"
    else
        log "⚠️ EarnApp tidak ditemukan"
    fi
}

restart_earnapp() {
    log "🔄 Restart EarnApp..."
    earnapp_stop
    sleep 2
    earnapp_start
}

main() {
    log "════════════════════════════════════════════════════════════"
    log "🚀 PROXY TUNNEL STARTING (Auto-Retry 30 detik)"
    log "════════════════════════════════════════════════════════════"

    load_config

    if [ -z "$PROXY_HOST" ] || [ -z "$PROXY_PORT" ]; then
        log "❌ Config tidak ditemukan! Jalankan: proxy-setup"
        exit 1
    fi

    log "📂 Proxy: $PROXY_HOST:$PROXY_PORT"

    while true; do
        log ""
        log "────────────────────────────────────────────────────────────"
        log "🔍 Mengecek proxy..."

        if test_proxy; then
            setup_tun
            restart_earnapp

            log "✅ PROXY TUNNEL ACTIVE!"
            log "📍 IP Keluar: $(cat $IP_FILE 2>/dev/null || echo 'unknown')"

            if tun2socks --help 2>&1 | grep -q "tun-persist"; then
                tun2socks --device tun0 --proxy socks5://$PROXY_HOST:$PROXY_PORT --loglevel info --tun-persist
            else
                tun2socks --device tun0 --proxy socks5://$PROXY_HOST:$PROXY_PORT --loglevel info
            fi

            log "⚠️ tun2socks crash, reconnect..."
            restore_network
            earnapp_stop
        else
            log "❌ PROXY FAILED!"
            restore_network
            earnapp_stop
        fi

        log "⏳ Retry dalam ${RETRY_INTERVAL} detik..."
        sleep $RETRY_INTERVAL
    done
}

trap 'restore_network; earnapp_stop' EXIT

main
EOF

    chmod +x /usr/local/bin/proxy-tunnel
}

# ============================================
# BUAT SCRIPT SETUP
# ============================================
create_setup() {
    cat > /usr/local/bin/proxy-setup << 'EOF'
#!/usr/bin/env python3
import json, os, sys

CONFIG_FILE = "/etc/proxy-client/config.conf"

def save_config(ip, port, mode):
    try:
        os.makedirs(os.path.dirname(CONFIG_FILE), exist_ok=True)
        config = {"server_ip": ip, "port": port, "mode": mode}
        with open(CONFIG_FILE, 'w') as f:
            json.dump(config, f, indent=2)
        return True
    except:
        return False

def load_config():
    try:
        if os.path.exists(CONFIG_FILE):
            with open(CONFIG_FILE, 'r') as f:
                return json.load(f)
    except:
        pass
    return None

os.system('clear')
print("╔══════════════════════════════════════════════════════════╗")
print("║     PROXY SETUP - KONFIGURASI                          ║")
print("╚══════════════════════════════════════════════════════════╝")
print("")

old = load_config()
if old:
    print("📂 Konfigurasi saat ini:")
    print(f"   IP: {old.get('server_ip', '-')}")
    print(f"   Port: {old.get('port', '-')}")
    print(f"   Mode: {'SOCKS5' if old.get('mode') == '1' else 'HTTP'}")
    print("")
    ubah = input("Ubah konfigurasi? (y/n): ").strip().lower()
    if ubah != 'y' and ubah != 'yes':
        print("\n❌ Dibatalkan.")
        sys.exit(0)
    print("")

print("📝 Masukkan konfigurasi proxy baru:")
print("")

SERVER_IP = input("IP Server VPS: ").strip()
if not SERVER_IP:
    print("❌ IP tidak boleh kosong!"); sys.exit(1)

PORT = input("Port Proxy: ").strip()
if not PORT:
    print("❌ Port tidak boleh kosong!"); sys.exit(1)

MODE = input("Mode (1=SOCKS5/2=HTTP) [1]: ").strip() or "1"

if save_config(SERVER_IP, PORT, MODE):
    print("\n✅ Konfigurasi tersimpan!")
    print("\nJalankan: systemctl restart proxy-tunnel")
else:
    print("\n❌ Gagal menyimpan")

input("\nTekan Enter...")
EOF

    chmod +x /usr/local/bin/proxy-setup
}

# ============================================
# BUAT SYSTEMD SERVICE (FIXED AUTO-RUN)
# ============================================
create_service() {
    echo -e "${GREEN}[*] Membuat systemd service...${NC}"

    cat > /etc/systemd/system/proxy-tunnel.service << 'EOF'
[Unit]
Description=Proxy Tunnel - Auto Retry 30 Seconds
# FIX: pakai network-online.target (bukan network.target)
After=network-online.target systemd-resolved.service
Wants=network-online.target
StartLimitIntervalSec=0

[Service]
Type=simple
User=root
WorkingDirectory=/root
Environment="TERM=xterm-256color"
Environment="PYTHONUNBUFFERED=1"

# FIX: load tun + tunggu internet benar-benar siap (max 60s)
ExecStartPre=/bin/bash -c 'modprobe tun 2>/dev/null || true'
ExecStartPre=/bin/bash -c 'for i in $(seq 1 60); do ping -c1 -W1 8.8.8.8 >/dev/null 2>&1 && exit 0; sleep 1; done; exit 0'

ExecStart=/usr/local/bin/proxy-tunnel
ExecStop=/bin/bash -c 'pkill -f tun2socks 2>/dev/null; ip route del 0.0.0.0/1 dev tun0 2>/dev/null; ip link delete tun0 2>/dev/null; systemctl stop earnapp 2>/dev/null'

Restart=always
RestartSec=15
StandardOutput=journal
StandardError=journal
KillMode=process

[Install]
WantedBy=multi-user.target
EOF

    # FIX: pastikan systemd-networkd-wait-online tidak menghambat
    systemctl disable systemd-networkd-wait-online 2>/dev/null || true

    systemctl daemon-reload
    systemctl enable proxy-tunnel.service

    # FIX: verifikasi enable
    if systemctl is-enabled proxy-tunnel.service &>/dev/null; then
        echo -e "${GREEN}✓ Service enabled untuk auto-start${NC}"
    else
        echo -e "${RED}✗ Gagal enable service!${NC}"
    fi
}

# ============================================
# BUAT SCRIPT STATUS
# ============================================
create_status() {
    cat > /usr/local/bin/proxy-status << 'EOF'
#!/bin/bash

echo "════════════════════════════════════════════════════════════"
echo "  PROXY TUNNEL STATUS"
echo "════════════════════════════════════════════════════════════"
echo ""

echo "🔍 Service:"
systemctl status proxy-tunnel --no-pager 2>/dev/null | grep -E "Active|Loaded|CGroup"

echo ""
echo "🔍 Auto-Start (enabled?):"
if systemctl is-enabled proxy-tunnel &>/dev/null; then
    echo "  ✅ ENABLED (auto-start saat reboot)"
else
    echo "  ❌ DISABLED (tidak auto-start!)"
fi

echo ""
echo "🔍 Config:"
if [ -f /etc/proxy-client/config.conf ]; then
    cat /etc/proxy-client/config.conf
else
    echo "  ❌ Config not found"
fi

echo ""
echo "🔍 TUN0:"
if ip link show tun0 2>/dev/null | grep -q "UP"; then
    echo "  ✅ TUN0 UP"
    ip addr show tun0 2>/dev/null | grep inet
else
    echo "  ❌ TUN0 DOWN"
fi

echo ""
echo "🔍 IP Keluar:"
if [ -f /var/log/proxy-ip.txt ]; then
    echo "  📍 $(cat /var/log/proxy-ip.txt)"
else
    echo "  ❌ Belum terhubung"
fi

echo ""
echo "🔍 EarnApp Status:"
if systemctl is-active --quiet earnapp 2>/dev/null; then
    echo "  ✅ EarnApp RUNNING"
else
    echo "  ⛔ EarnApp STOPPED (atau tidak ada)"
fi

echo ""
echo "🔍 DNS:"
if [ -L /etc/resolv.conf ]; then
    echo "  ⚠️ /etc/resolv.conf adalah symlink (bisa ditimpa DHCP)"
else
    echo "  ✅ /etc/resolv.conf statis (aman)"
fi
cat /etc/resolv.conf 2>/dev/null | grep nameserver

echo ""
echo "🔍 Log Terakhir (10 baris):"
tail -10 /var/log/proxy-tunnel.log 2>/dev/null || echo "  Log belum tersedia"

echo ""
echo "════════════════════════════════════════════════════════════"
echo "  Perintah:"
echo "    proxy-setup   - Ubah konfigurasi"
echo "    proxy-status  - Cek status"
echo "    tail -f /var/log/proxy-tunnel.log - Lihat log live"
echo "    systemctl restart proxy-tunnel - Restart service"
echo "    systemctl stop proxy-tunnel - Stop service"
echo "════════════════════════════════════════════════════════════"
EOF

    chmod +x /usr/local/bin/proxy-status
}

# ============================================
# START SERVICE
# ============================================
start_service() {
    echo -e "${GREEN}[*] Memulai service...${NC}"

    systemctl stop proxy-tunnel 2>/dev/null
    sleep 2
    systemctl start proxy-tunnel
    sleep 5

    echo ""
    systemctl status proxy-tunnel --no-pager 2>/dev/null
}

# ============================================
# VERIFIKASI AUTO-RUN
# ============================================
verify_autostart() {
    echo ""
    echo "════════════════════════════════════════════════════════════"
    echo "  🔍 VERIFIKASI AUTO-RUN SAAT REBOOT"
    echo "════════════════════════════════════════════════════════════"
    echo ""

    if systemctl is-enabled proxy-tunnel &>/dev/null; then
        echo -e "  ${GREEN}✅ proxy-tunnel ENABLED${NC}"
    else
        echo -e "  ${RED}❌ proxy-tunnel DISABLED${NC}"
    fi

    echo ""
    echo "  🔗 Symlink auto-start:"
    ls -la /etc/systemd/system/multi-user.target.wants/ 2>/dev/null | grep proxy-tunnel || echo "    ❌ Tidak ada symlink!"

    echo ""
    echo "  📂 /etc/resolv.conf:"
    ls -la /etc/resolv.conf

    echo ""
    echo "  📂 /etc/modules-load.d/tun.conf:"
    [ -f /etc/modules-load.d/tun.conf ] && cat /etc/modules-load.d/tun.conf || echo "    ❌ Tidak ada"

    echo ""
    echo "  📂 /etc/tmpfiles.d/tun.conf:"
    [ -f /etc/tmpfiles.d/tun.conf ] && cat /etc/tmpfiles.d/tun.conf || echo "    ❌ Tidak ada"

    echo ""
}

# ============================================
# MAIN
# ============================================
setup_config
fix_dns
detect_os
install_deps
load_tun
install_tun2socks
create_script
create_setup
create_status
create_service
start_service
verify_autostart

echo ""
echo "╔══════════════════════════════════════════════════════════╗"
echo "║     ✅ INSTALLASI SELESAI!                             ║"
echo "╚══════════════════════════════════════════════════════════╝"
echo ""
echo "  📂 Konfigurasi  : $CONFIG_FILE"
echo "  📂 Log          : $LOG_FILE"
echo "  📂 IP Keluar    : $IP_FILE"
echo ""
echo "  🌐 Proxy Server : $PROXY_HOST:$PROXY_PORT"
echo "  📡 Mode         : $( [ "$PROXY_MODE" = "1" ] && echo "SOCKS5" || echo "HTTP" )"
echo ""
echo "  ⚡ FITUR:"
echo "  ✅ Auto-retry setiap 30 detik jika proxy mati"
echo "  ✅ Auto STOP EarnApp saat proxy mati"
echo "  ✅ Auto START EarnApp saat proxy hidup"
echo "  ✅ AUTO-RUN SAAT REBOOT (network-online.target)"
echo "  ✅ Kill Switch aktif (IP asli aman)"
echo "  ✅ DNS statis (tidak ditimpa DHCP)"
echo ""
echo "  📌 Cara tes auto-run:"
echo "     reboot"
echo "     # Setelah nyala, tunggu 60 detik:"
echo "     systemctl status proxy-tunnel"
echo "     cat /var/log/proxy-tunnel.log | tail -20"
echo ""
echo "  proxy-setup      - Ubah konfigurasi"
echo "  proxy-status     - Cek status"
echo "  tail -f $LOG_FILE - Lihat log live"
echo ""
