#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

readonly LOG_FILE="/var/log/vpnify-setup.log"
readonly DB_FILE="/etc/x-ui/x-ui.db"
readonly TELEMT_DIR="/opt/telemt"
readonly WEB_ROOT="/var/www/vpnify"
readonly NGINX_SITE="/etc/nginx/sites-available/vpnify"

RED=''; GREEN=''; YELLOW=''; CYAN=''; NC=''
NEW_USER='' USER_PASS='' LE_EMAIL='' DOMAIN='' SERVER_IP=''
SSH_PORT='3270' PANEL_PORT='2053' SUB_PORT='2097'
REALITY_PORT='8443' HY2_PORT='8444' SS_PORT='8445' TELEMT_PORT='8446'
TUIC_PORT='4430'
PANEL_USER='' PANEL_PASS='' H2_PASS='' TROJAN_PASS='' SS_PASS='' TUIC_PASS='' TELEMT_SECRET=''
UUID='' SUB_ID='' REALITY_SNI='' REALITY_PRIVATE='' REALITY_PUBLIC='' SHORT_ID=''
XHTTP_PATH='' VLESS_WS_PATH='' VMESS_WS_PATH='' TROJAN_GRPC_SERVICE=''
NAME_PREFIX='' NAME_REALITY='' NAME_HYSTERIA2='' NAME_XHTTP='' NAME_VLESS_WS='' NAME_TROJAN_GRPC=''
NAME_VMESS_WS='' NAME_SHADOWSOCKS='' NAME_TUIC='' NAME_TELEMT=''

die() {
  printf '%b[ERROR]%b %s\n' "$RED" "$NC" "$*" >&2
  exit 1
}

log_info() { printf '%b[INFO]%b %s\n' "$CYAN" "$NC" "$*"; }
log_ok() { printf '%b[ OK ]%b %s\n' "$GREEN" "$NC" "$*"; }
log_warn() { printf '%b[WARN]%b %s\n' "$YELLOW" "$NC" "$*"; }

on_error() {
  local rc=$? line=${BASH_LINENO[0]:-unknown}
  printf '[ERROR] Command failed at line %s (exit %s). See %s\n' "$line" "$rc" "$LOG_FILE" >&2
  exit "$rc"
}
trap on_error ERR

ask() {
  local prompt="$1" answer=''
  read -r -p "$prompt" answer </dev/tty || die "Не удалось прочитать ввод из терминала."
  printf '%s' "$answer"
}

ask_secret() {
  local prompt="$1" answer=''
  read -r -s -p "$prompt" answer </dev/tty || die "Не удалось прочитать секрет из терминала."
  printf '\n' >/dev/tty
  printf '%s' "$answer"
}

configure_inbound_names() {
    NAME_PREFIX=$(ask "Общий префикс для всех названий [Enter = без префикса]: ")
  #while true; do
  #  NAME_PREFIX=$(ask "Общий префикс для всех названий [Enter = без префикса]: ")
    # [[ "$NAME_PREFIX" =~ ^[a-zA-Z0-9_-]*$ ]] && break
    # log_warn "Префикс может содержать только латинские буквы, цифры, _ и -."
  #done
  NAME_REALITY="${NAME_PREFIX}VLESS REALITY Vision"
  NAME_HYSTERIA2="${NAME_PREFIX}Hysteria2"
  NAME_XHTTP="${NAME_PREFIX}VLESS XHTTP"
  NAME_VLESS_WS="${NAME_PREFIX}VLESS WebSocket"
  NAME_TROJAN_GRPC="${NAME_PREFIX}Trojan gRPC"
  NAME_VMESS_WS="${NAME_PREFIX}VMess WebSocket"
  NAME_SHADOWSOCKS="${NAME_PREFIX}Shadowsocks"
  NAME_TUIC="${NAME_PREFIX}TUIC"
  NAME_TELEMT="${NAME_PREFIX}Telemt MTProxy"
}

valid_port() {
  [[ "$1" =~ ^[0-9]{1,5}$ ]] && (( 10#$1 >= 1 && 10#$1 <= 65535 ))
}

port_in_use() {
  local port="$1"
  ss -H -lnt 2>/dev/null | awk '{print $4}' | grep -Eq "(^|:)${port}$" ||
    ss -H -lnu 2>/dev/null | awk '{print $4}' | grep -Eq "(^|:)${port}$"
}

port_owned_by() {
  local port="$1" process="$2"
  ss -H -lntup 2>/dev/null | grep -Eq ":${port}[[:space:]].*${process}"
}

require_root_and_os() {
  [[ $EUID -eq 0 ]] || die "Запусти установщик от root: sudo bash setup.sh"
  [[ -t 0 ]] || die "Установщик интерактивный; запусти его в терминале Ubuntu."
  [[ -r /etc/os-release ]] || die "Не удалось определить ОС."
  . /etc/os-release
  [[ "${ID:-}" == ubuntu ]] || die "Поддерживается Ubuntu Server 24.04/26.04 LTS."
  [[ "${VERSION_ID:-}" == 24.04 || "${VERSION_ID:-}" == 26.04 ]] || \
    die "Поддерживаются Ubuntu Server 24.04/26.04 LTS (обнаружена ${VERSION_ID:-unknown})."
  mkdir -p "$(dirname "$LOG_FILE")"
  touch "$LOG_FILE"
  chmod 600 "$LOG_FILE"
  exec > >(tee -a "$LOG_FILE") 2>&1
}

collect_configuration() {
  local answer
  echo "Установщик рассчитан на чистый Ubuntu Server 24.04/26.04 и требует DNS A-запись домена на IP сервера."
  echo "Домен будет один: сайт, панель, подписка, HTTP-транспорты и Telemt используют его."
  echo "Hysteria2, Reality, Shadowsocks и TUIC используют отдельные порты того же домена."
  echo

  while true; do
    NEW_USER=$(ask "Имя нового SSH-пользователя [vpsadmin]: ")
    NEW_USER="${NEW_USER:-vpsadmin}"
    [[ "$NEW_USER" =~ ^[a-z_][a-z0-9_-]{1,31}$ ]] && break
    log_warn "Имя пользователя должно содержать 2-32 строчных символа, цифры, _ или -."
  done
  if id "$NEW_USER" >/dev/null 2>&1; then
    [[ "$(ask "Пользователь $NEW_USER уже создан предыдущим запуском. Продолжить с ним? [yes/no]: ")" == yes ]] || \
      die "Подтверди повторное использование пользователя или выбери другое имя."
  else
    USER_PASS=$(ask_secret "Пароль нового пользователя (не сохраняется): ")
    [[ -n "$USER_PASS" ]] || die "Пароль не может быть пустым."
    answer=$(ask_secret "Повтори пароль: ")
    [[ "$USER_PASS" == "$answer" ]] || die "Пароли не совпадают."
  fi

  while true; do
    LE_EMAIL=$(ask "Email для Let's Encrypt: ")
    [[ "$LE_EMAIL" =~ ^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$ ]] && break
    log_warn "Укажи корректный адрес электронной почты."
  done
  while true; do
    DOMAIN=$(ask "Единственный домен (например, example.com): ")
    DOMAIN="${DOMAIN,,}"
    [[ "$DOMAIN" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?\.[a-z]{2,}$ && "$DOMAIN" != *..* ]] && break
    log_warn "Укажи домен без схемы https:// и без пути."
  done

  SERVER_IP=$(curl -4fsS --max-time 8 https://api.ipify.org || true)
  [[ -n "$SERVER_IP" ]] || SERVER_IP=$(hostname -I | awk '{print $1}')
  [[ -n "$SERVER_IP" ]] || die "Не удалось определить IPv4 сервера."
  printf 'Обнаружен публичный IPv4: %s\n' "$SERVER_IP"
  answer=$(ask "Если IP неверен, введи правильный IPv4; Enter — оставить: ")
  [[ -n "$answer" ]] && SERVER_IP="$answer"
  [[ "$SERVER_IP" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || die "Нужен корректный IPv4-адрес."
  local octet
  local -a ip_octets
  IFS=. read -r -a ip_octets <<<"$SERVER_IP"
  for octet in "${ip_octets[@]}"; do
    (( 10#$octet <= 255 )) || die "Некорректный IPv4-адрес: $SERVER_IP"
  done

  SSH_PORT=$(ask "SSH-порт [3270]: ")
  SSH_PORT="${SSH_PORT:-3270}"
  PANEL_PORT=$(ask "Внутренний порт панели 3x-ui [2053]: ")
  PANEL_PORT="${PANEL_PORT:-2053}"
  for port in "$SSH_PORT" "$PANEL_PORT" "$REALITY_PORT" "$HY2_PORT" "$SS_PORT" "$TELEMT_PORT" "$TUIC_PORT"; do
    valid_port "$port" || die "Некорректный порт: $port"
  done
  local ports=("$SSH_PORT" "$PANEL_PORT" "$REALITY_PORT" "$HY2_PORT" "$SS_PORT" "$TELEMT_PORT" "$TUIC_PORT" \
    80 443 2444 2445 2446 2447)
  local i j
  for ((i=0; i<${#ports[@]}; i++)); do
    for ((j=i+1; j<${#ports[@]}; j++)); do
      [[ "${ports[i]}" != "${ports[j]}" ]] || die "Порт ${ports[i]} указан более одного раза."
    done
  done
  for port in 80 443 "$SSH_PORT" "$PANEL_PORT" "$REALITY_PORT" "$HY2_PORT" "$SS_PORT" "$TELEMT_PORT" "$TUIC_PORT" 2444 2445 2446 2447; do
    if port_in_use "$port"; then
      if [[ "$port" == "$SSH_PORT" ]] && port_owned_by "$port" sshd; then
        continue
      fi
      if [[ "$port" == 80 || "$port" == 443 ]] && port_owned_by "$port" nginx; then
        continue
      fi
      if systemctl is-active --quiet x-ui && [[ "$port" == "$PANEL_PORT" || "$port" == "$REALITY_PORT" || \
          "$port" == "$HY2_PORT" || "$port" == "$SS_PORT" || "$port" == "$TUIC_PORT" || \
          "$port" == 2444 || "$port" == 2445 || "$port" == 2446 || "$port" == 2447 ]]; then
        continue
      fi
      if [[ "$port" == "$TELEMT_PORT" ]] && command -v docker >/dev/null 2>&1 && \
          docker ps --format '{{.Names}}' 2>/dev/null | grep -qx telemt; then
        continue
      fi
      die "Порт $port уже занят. Освободи его перед установкой."
    fi
  done
  H2_PASS=$(openssl rand -hex 24)
  TROJAN_PASS=$(openssl rand -hex 24)
  SS_PASS=$(openssl rand -hex 24)
  TUIC_PASS=$(openssl rand -hex 24)
  TELEMT_SECRET=$(openssl rand -hex 16)
  PANEL_USER="vpn_$(openssl rand -hex 4)"
  PANEL_PASS=$(openssl rand -hex 16)
  UUID=$(cat /proc/sys/kernel/random/uuid)
  SUB_ID=$(openssl rand -hex 8)
  SHORT_ID=$(openssl rand -hex 4)
  XHTTP_PATH="/$(openssl rand -hex 8)"
  VLESS_WS_PATH="/$(openssl rand -hex 8)"
  VMESS_WS_PATH="/$(openssl rand -hex 8)"
  TROJAN_GRPC_SERVICE="$(openssl rand -hex 6)"
  echo
  configure_inbound_names

  echo
  printf 'Домен: %s\nIP: %s\nПользователь: %s\nSSH: %s\n' "$DOMAIN" "$SERVER_IP" "$NEW_USER" "$SSH_PORT"
  answer=$(ask "Начать установку? Введи yes: ")
  [[ "$answer" == yes ]] || die "Установка отменена."
}

install_packages() {
  log_info "Обновление Ubuntu и установка системных пакетов."
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  apt-get upgrade -y
  apt-get install -y ca-certificates curl openssl sqlite3 python3 ufw fail2ban \
    nginx certbot dnsutils iproute2 sudo openssh-server
}

configure_server_basics() {
  log_info "Создание административного пользователя и базовая защита."
  if id "$NEW_USER" >/dev/null 2>&1; then
    log_warn "Повторно используем пользователя $NEW_USER, созданного предыдущим запуском."
  else
    [[ -n "$USER_PASS" ]] || die "Для создания пользователя требуется пароль."
    useradd --create-home --shell /bin/bash "$NEW_USER"
    printf '%s:%s\n' "$NEW_USER" "$USER_PASS" | chpasswd
    unset USER_PASS
  fi
  usermod -aG sudo "$NEW_USER"
  printf '%s ALL=(ALL) NOPASSWD:ALL\n' "$NEW_USER" >"/etc/sudoers.d/$NEW_USER"
  chmod 440 "/etc/sudoers.d/$NEW_USER"
  visudo -cf "/etc/sudoers.d/$NEW_USER" >/dev/null

  if ! swapon --show=NAME --noheadings | grep -qx /swapfile; then
    if [[ ! -e /swapfile ]]; then
      fallocate -l 1G /swapfile
      chmod 600 /swapfile
      mkswap /swapfile >/dev/null
    fi
    swapon /swapfile
    grep -qE '^/swapfile[[:space:]]' /etc/fstab || echo '/swapfile none swap sw 0 0' >>/etc/fstab
  fi
  grep -qE '^[[:space:]]*vm.swappiness=10([[:space:]]|$)' /etc/sysctl.conf || \
    echo 'vm.swappiness=10' >>/etc/sysctl.conf
  sysctl -p >/dev/null
  timedatectl set-timezone Europe/Moscow

  local ssh_dropin="/etc/ssh/sshd_config.d/00-vpnify.conf"
  [[ -e "$ssh_dropin" ]] && cp -a "$ssh_dropin" "${ssh_dropin}.bak.$(date +%s)"
  cat >"$ssh_dropin" <<EOF
Port ${SSH_PORT}
PermitRootLogin no
PasswordAuthentication yes
PubkeyAuthentication yes
AllowUsers ${NEW_USER}
MaxAuthTries 3
X11Forwarding no
AllowTcpForwarding no
EOF
  sshd -t || die "Проверка конфигурации SSH не прошла."
local ssh_effective
ssh_effective=$(sshd -T)
grep -qx "port ${SSH_PORT}" <<<"$ssh_effective" || die "Эффективная конфигурация SSH не использует порт $SSH_PORT."
grep -qx "passwordauthentication yes" <<<"$ssh_effective" || die "SSH не разрешает парольную аутентификацию."
grep -qx "permitrootlogin no" <<<"$ssh_effective" || die "SSH не отключил вход root."
grep -qx "allowusers ${NEW_USER}" <<<"$ssh_effective" || die "SSH не ограничен созданным пользователем."
  systemctl enable ssh
  systemctl restart ssh
  echo
  printf '%bПроверь SSH в новом терминале: ssh -p %s %s@%s%b\n' "$YELLOW" "$SSH_PORT" "$NEW_USER" "$SERVER_IP" "$NC"
  [[ "$(ask "Успешно вошёл в новом терминале или через консоль провайдера? [yes/no]: ")" == yes ]] || \
    die "Не подтверждён доступ по SSH. Текущая сессия оставлена открытой; исправь SSH вручную."

  ufw default deny incoming
  ufw default allow outgoing
  ufw allow "${SSH_PORT}/tcp" comment 'vpnify-ssh'
  ufw allow 80/tcp comment 'vpnify-http'
  ufw allow 443/tcp comment 'vpnify-https'
  ufw allow "${REALITY_PORT}/tcp" comment 'vpnify-reality'
  ufw allow "${HY2_PORT}/udp" comment 'vpnify-hysteria2'
  ufw allow "${SS_PORT}/tcp" comment 'vpnify-shadowsocks-tcp'
  ufw allow "${SS_PORT}/udp" comment 'vpnify-shadowsocks-udp'
  ufw allow "${TELEMT_PORT}/tcp" comment 'vpnify-telemt'
  ufw allow "${TUIC_PORT}/udp" comment 'vpnify-tuic'
  ufw --force enable

  cat >/etc/fail2ban/jail.d/vpnify.local <<EOF
[DEFAULT]
bantime = 1h
findtime = 10m
maxretry = 5
backend = systemd
ignoreip = 127.0.0.1/8 ::1

[sshd]
enabled = true
port = ${SSH_PORT}
maxretry = 3
EOF
  systemctl enable --now fail2ban
}

install_docker() {
  if ! command -v docker >/dev/null 2>&1; then
    log_info "Установка Docker Engine."
    curl -fsSL https://get.docker.com -o /tmp/vpnify-get-docker.sh
    sh /tmp/vpnify-get-docker.sh
    rm -f /tmp/vpnify-get-docker.sh
  fi
  docker compose version >/dev/null 2>&1 || die "Docker Compose v2 не найден."
  systemctl enable --now docker
}

issue_certificate() {
  log_info "Проверка DNS и получение сертификата Let's Encrypt."
  local resolved nginx_was_active=0

  if [[ -s "/etc/letsencrypt/live/${DOMAIN}/fullchain.pem" && -s "/etc/letsencrypt/live/${DOMAIN}/privkey.pem" ]]; then
    local renewal_config="/etc/letsencrypt/renewal/${DOMAIN}.conf"
    if [[ -f "$renewal_config" ]] && ! grep -q '^authenticator = standalone$' "$renewal_config"; then
      log_info "Переключение существующего сертификата на standalone для продления."
      systemctl is-active --quiet nginx && nginx_was_active=1
      if (( nginx_was_active )); then
        systemctl stop nginx
      fi
      if ! certbot reconfigure --cert-name "$DOMAIN" --authenticator standalone; then
        (( nginx_was_active )) && systemctl start nginx || true
        die "Не удалось переключить конфигурацию продления Certbot на standalone."
      fi
      if (( nginx_was_active )); then
        systemctl start nginx
      fi
    fi
    install_standalone_renewal_hooks
    log_ok "Сертификат для ${DOMAIN} уже существует; используем его."
    return
  fi

  if [[ -e "/etc/letsencrypt/live/${DOMAIN}/fullchain.pem" || -e "/etc/letsencrypt/live/${DOMAIN}/privkey.pem" ]]; then
    die "Сертификат найден не полностью; проверь /etc/letsencrypt/live/${DOMAIN}/."
  fi
  resolved=$(dig +short A "$DOMAIN" | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' | head -n1 || true)
  [[ "$resolved" == "$SERVER_IP" ]] || die "DNS A для ${DOMAIN} должен указывать на ${SERVER_IP}; сейчас: ${resolved:-нет записи}."
  install_standalone_renewal_hooks

  systemctl is-active --quiet nginx && nginx_was_active=1
  if (( nginx_was_active )); then
    systemctl stop nginx
  fi
  if ! certbot certonly --standalone --preferred-challenges http -d "$DOMAIN" -m "$LE_EMAIL" \
    --agree-tos --non-interactive --keep-until-expiring; then
    (( nginx_was_active )) && systemctl start nginx || true
    die "Let's Encrypt не подтвердил домен. Проверь DNS A, доступность TCP/80 и Firewall/security group VPS."
  fi
  if (( nginx_was_active )); then
    systemctl start nginx
  fi
  [[ -s "/etc/letsencrypt/live/${DOMAIN}/fullchain.pem" ]] || die "Сертификат не создан."
}

install_standalone_renewal_hooks() {
  mkdir -p /etc/letsencrypt/renewal-hooks/pre /etc/letsencrypt/renewal-hooks/post
  cat >/etc/letsencrypt/renewal-hooks/pre/vpnify-stop-nginx.sh <<'EOF'
#!/usr/bin/env bash
systemctl stop nginx
EOF
  cat >/etc/letsencrypt/renewal-hooks/post/vpnify-start-nginx.sh <<'EOF'
#!/usr/bin/env bash
systemctl start nginx
EOF
  chmod 750 /etc/letsencrypt/renewal-hooks/pre/vpnify-stop-nginx.sh \
    /etc/letsencrypt/renewal-hooks/post/vpnify-start-nginx.sh
}

install_3xui() {
  log_info "Установка 3x-ui официальным установщиком (без Docker)."
  if [[ ! -x /usr/local/x-ui/x-ui ]]; then
    local installer="/tmp/vpnify-3xui-install.sh"
    curl -fsSL https://raw.githubusercontent.com/mhsanaei/3x-ui/master/install.sh -o "$installer"
    if ! printf 'y\n' | bash "$installer" >>"$LOG_FILE" 2>&1; then
      rm -f "$installer"
      die "Установка 3x-ui завершилась ошибкой; см. $LOG_FILE."
    fi
    rm -f "$installer"
  fi
  [[ -x /usr/local/x-ui/x-ui ]] || die "Бинарный файл 3x-ui не найден."
  systemctl stop x-ui || true
  mkdir -p /etc/x-ui
  [[ -f "$DB_FILE" ]] || die "База данных 3x-ui не найдена: $DB_FILE"
  /usr/local/x-ui/x-ui setting -username "$PANEL_USER" -password "$PANEL_PASS" \
    >>"$LOG_FILE" 2>&1 || die "Не удалось задать учётные данные панели."

  DOMAIN="$DOMAIN" PANEL_PORT="$PANEL_PORT" SUB_PORT="$SUB_PORT" PANEL_PATH="$PANEL_PATH" \
  python3 - "$DB_FILE" <<'PY'
import os
import sqlite3
import sys

db = sqlite3.connect(sys.argv[1])
try:
    columns = {row[1] for row in db.execute("PRAGMA table_info(settings)")}
    if not {"key", "value"}.issubset(columns):
        raise RuntimeError("Unexpected 3x-ui settings schema")
    values = {
        "webPort": os.environ["PANEL_PORT"],
        "webBasePath": os.environ["PANEL_PATH"],
        "webListen": "127.0.0.1",
        "webCertFile": "",
        "webKeyFile": "",
        "subEnable": "true",
        "subPort": os.environ["SUB_PORT"],
        "subPath": "/sub/",
        "subListen": "127.0.0.1",
        "subDomain": os.environ["DOMAIN"],
        "subCertFile": "",
        "subKeyFile": "",
        "subURI": "https://" + os.environ["DOMAIN"] + "/sub/",
        "subJsonPath": "/json/",
        "subJsonURI": "https://" + os.environ["DOMAIN"] + "/json/",
        "subJsonEnable": "true",
        "subClashPath": "/clash/",
        "subEncrypt": "false",
        "subShowInfo": "true",
    }
    with db:
        for key, value in values.items():
            row = db.execute("SELECT id FROM settings WHERE key=? LIMIT 1", (key,)).fetchone()
            if row:
                db.execute("UPDATE settings SET value=? WHERE id=?", (value, row[0]))
            else:
                db.execute("INSERT INTO settings (key, value) VALUES (?, ?)", (key, value))
finally:
    db.close()
PY
}

generate_reality_keys() {
  local xray_bin output
  xray_bin=$(find /usr/local/x-ui/bin -maxdepth 1 -type f -name 'xray-linux-*' -print -quit 2>/dev/null || true)
  [[ -n "$xray_bin" ]] || die "Не найден Xray внутри установки 3x-ui."
  output=$("$xray_bin" x25519 2>/dev/null) || die "Xray не смог создать REALITY-ключи."
  REALITY_PRIVATE=$(printf '%s\n' "$output" | awk -F: 'tolower($1) ~ /private[[:space:]]*key/ {gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2); print $2; exit}')
  REALITY_PUBLIC=$(printf '%s\n' "$output" | awk -F: 'tolower($1) ~ /password/ || tolower($1) ~ /public[[:space:]]*key/ {gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2); print $2; exit}')
  if [[ -z "$REALITY_PRIVATE" || -z "$REALITY_PUBLIC" ]]; then
    local labels
    labels=$(printf '%s\n' "$output" | awk -F: 'NF > 1 {gsub(/^[[:space:]]+|[[:space:]]+$/, "", $1); print $1}' | paste -sd ',')
    die "Не удалось разобрать пару REALITY-ключей Xray (поля вывода: ${labels:-нет})."
  fi
  REALITY_SNI="www.google.com"
  SHORT_ID=$(openssl rand -hex 4)
}

create_inbounds() {
  log_info "Создание 8 inbounds в базе 3x-ui с одним клиентом."
  export DB_FILE DOMAIN PANEL_PORT SUB_PORT PANEL_PATH REALITY_PORT HY2_PORT SS_PORT TUIC_PORT
  export UUID SUB_ID H2_PASS TROJAN_PASS SS_PASS TUIC_PASS REALITY_SNI REALITY_PRIVATE REALITY_PUBLIC SHORT_ID
  export NAME_REALITY NAME_HYSTERIA2 NAME_XHTTP NAME_VLESS_WS NAME_TROJAN_GRPC
  export NAME_VMESS_WS NAME_SHADOWSOCKS NAME_TUIC
  export XHTTP_PATH VLESS_WS_PATH VMESS_WS_PATH TROJAN_GRPC_SERVICE
  export CERT_FILE="/etc/letsencrypt/live/${DOMAIN}/fullchain.pem"
  export KEY_FILE="/etc/letsencrypt/live/${DOMAIN}/privkey.pem"

  python3 - "$DB_FILE" <<'PY'
import json
import os
import sqlite3
import sys
import time

db = sqlite3.connect(sys.argv[1])
db.row_factory = sqlite3.Row
try:
    columns = {row["name"] for row in db.execute("PRAGMA table_info(inbounds)")}
    required = {"user_id", "remark", "enable", "listen", "port", "protocol",
                "settings", "stream_settings", "tag", "sniffing"}
    if not required.issubset(columns):
        raise RuntimeError("Unexpected 3x-ui inbounds schema; refusing to write")

    domain = os.environ["DOMAIN"]
    uid = os.environ["UUID"]
    subid = os.environ["SUB_ID"]
    h2pass = os.environ["H2_PASS"]
    trojanpass = os.environ["TROJAN_PASS"]
    sspass = os.environ["SS_PASS"]
    tuicpass = os.environ["TUIC_PASS"]
    cert = os.environ["CERT_FILE"]
    key = os.environ["KEY_FILE"]
    private = os.environ["REALITY_PRIVATE"]
    public = os.environ["REALITY_PUBLIC"]
    sni = os.environ["REALITY_SNI"]
    shortid = os.environ["SHORT_ID"]
    xhttp = os.environ["XHTTP_PATH"]
    vlessws = os.environ["VLESS_WS_PATH"]
    vmessws = os.environ["VMESS_WS_PATH"]
    grpc = os.environ["TROJAN_GRPC_SERVICE"]
    client = {"id": uid, "level": 0, "subId": subid, "enable": True}
    external = [{"forceTls": "tls", "dest": domain, "port": 443, "remarks": ""}]

    def item(remark, port, protocol, listen, settings, stream, tag):
        return (1, remark, 1, listen, port, protocol, json.dumps(settings, separators=(",", ":")),
                json.dumps(stream, separators=(",", ":")), tag,
                json.dumps({"enabled": True, "destOverride": ["http", "tls", "quic"],
                            "metadataOnly": False, "routeOnly": False}, separators=(",", ":")))

    entries = [
        item(os.environ["NAME_REALITY"], int(os.environ["REALITY_PORT"]), "vless", "",
             {"clients": [{**client, "email": "vpnify-reality", "flow": "xtls-rprx-vision"}],
              "decryption": "none", "fallbacks": []},
             {"network": "tcp", "security": "reality",
              "realitySettings": {"show": False, "xver": 0, "dest": sni + ":443", "target": sni + ":443",
                                  "serverNames": [sni], "privateKey": private, "publicKey": public,
                                  "settings": {"publicKey": public, "fingerprint": "chrome",
                                               "serverName": "", "spiderX": "/"},
                                  "minClient": "", "maxClient": "", "maxTimediff": 0, "shortIds": [shortid]},
              "tcpSettings": {"acceptProxyProtocol": False, "header": {"type": "none"}}},
             "vpnify-reality"),
        item(os.environ["NAME_HYSTERIA2"], int(os.environ["HY2_PORT"]), "hysteria", "",
             {"version": 2, "clients": [{"email": "vpnify-hysteria2", "level": 0, "auth": h2pass,
                                         "subId": subid, "enable": True}]},
             {"network": "hysteria", "security": "tls",
              "tlsSettings": {"serverName": domain, "minVersion": "1.2", "maxVersion": "1.3",
                              "certificates": [{"certificateFile": cert, "keyFile": key}], "alpn": ["h3"]},
              "hysteriaSettings": {"version": 2}},
             "vpnify-hysteria2"),
        item(os.environ["NAME_XHTTP"], 2444, "vless", "127.0.0.1",
             {"clients": [{**client, "email": "vpnify-xhttp"}], "decryption": "none"},
             {"network": "xhttp", "security": "none", "externalProxy": external,
              "xhttpSettings": {"path": xhttp, "host": "", "headers": {}}},
             "vpnify-xhttp"),
        item(os.environ["NAME_VLESS_WS"], 2445, "vless", "127.0.0.1",
             {"clients": [{**client, "email": "vpnify-vless-ws"}], "decryption": "none"},
             {"network": "ws", "security": "none", "externalProxy": external,
              "wsSettings": {"path": vlessws, "headers": {}}},
             "vpnify-vless-ws"),
        item(os.environ["NAME_TROJAN_GRPC"], 2446, "trojan", "127.0.0.1",
             {"clients": [{"password": trojanpass, "email": "vpnify-trojan-grpc", "level": 0,
                           "subId": subid, "enable": True}],
              "fallbacks": []},
             {"network": "grpc", "security": "none", "externalProxy": external,
              "grpcSettings": {"serviceName": grpc, "multiMode": False}},
             "vpnify-trojan-grpc"),
        item(os.environ["NAME_VMESS_WS"], 2447, "vmess", "127.0.0.1",
             {"clients": [{**client, "email": "vpnify-vmess-ws"}]},
             {"network": "ws", "security": "none", "externalProxy": external,
              "wsSettings": {"path": vmessws, "headers": {}}},
             "vpnify-vmess-ws"),
        item(os.environ["NAME_SHADOWSOCKS"], int(os.environ["SS_PORT"]), "shadowsocks", "",
             {"method": "chacha20-ietf-poly1305", "password": sspass, "network": "tcp,udp",
              "clients": [{"email": "vpnify-shadowsocks", "level": 0, "password": sspass,
                           "method": "chacha20-ietf-poly1305", "subId": subid, "enable": True}]},
             {"network": "tcp", "security": "none"},
             "vpnify-shadowsocks"),
        item(os.environ["NAME_TUIC"], int(os.environ["TUIC_PORT"]), "tuic", "",
             {"server": {"certificate": cert, "private_key": key, "congestion_control": "bbr",
                         "alpn": ["h3"], "udp_relay_mode": "native", "zero_rtt_handshake": False,
                         "log_level": "warn", "sni": domain},
              "clients": [{"uuid": uid, "id": "", "password": tuicpass, "email": "vpnify-tuic", "level": 0,
                           "subId": subid, "enable": True}]},
             {},
             "vpnify-tuic"),
    ]

    with db:
        traffic_table = db.execute(
            "SELECT 1 FROM sqlite_master WHERE type='table' AND name='client_traffics'"
        ).fetchone()
        if not traffic_table:
            raise RuntimeError("3x-ui client_traffics table is missing; cannot register traffic counters")
        traffic_columns = {row["name"] for row in db.execute("PRAGMA table_info(client_traffics)")}
        traffic_required = {"id", "inbound_id", "email", "up", "down"}
        if not traffic_required.issubset(traffic_columns):
            raise RuntimeError("Unexpected 3x-ui client_traffics schema; cannot register traffic counters")

        has_clients = db.execute(
            "SELECT 1 FROM sqlite_master WHERE type='table' AND name='clients'"
        ).fetchone() is not None
        has_client_inbounds = db.execute(
            "SELECT 1 FROM sqlite_master WHERE type='table' AND name='client_inbounds'"
        ).fetchone() is not None
        if has_clients != has_client_inbounds:
            raise RuntimeError("3x-ui normalized client tables are incomplete")
        if has_clients:
            client_columns = {row["name"] for row in db.execute("PRAGMA table_info(clients)")}
            link_columns = {row["name"] for row in db.execute("PRAGMA table_info(client_inbounds)")}
            if not {"id", "email"}.issubset(client_columns) or not {"client_id", "inbound_id"}.issubset(link_columns):
                raise RuntimeError("Unexpected 3x-ui normalized client schema")

        old_ids = [row[0] for row in db.execute("SELECT id FROM inbounds WHERE tag LIKE 'vpnify-%'")]
        if old_ids:
            placeholders = ",".join("?" for _ in old_ids)
            db.execute(f"DELETE FROM client_traffics WHERE inbound_id IN ({placeholders})", old_ids)
            if has_client_inbounds:
                db.execute(f"DELETE FROM client_inbounds WHERE inbound_id IN ({placeholders})", old_ids)
        db.execute("DELETE FROM inbounds WHERE tag LIKE 'vpnify-%'")
        db.execute("DELETE FROM history_of_seeders WHERE seeder_name='ClientsTable'") \
            if db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='history_of_seeders'").fetchone() else None
        ports = {int(row["port"]) for row in db.execute("SELECT port FROM inbounds")}
        for entry in entries:
            if entry[4] in ports:
                raise RuntimeError("Inbound port is already used by another 3x-ui inbound: " + str(entry[4]))
            ports.add(entry[4])
        db.executemany(
            "INSERT INTO inbounds (user_id, remark, enable, listen, port, protocol, settings, "
            "stream_settings, tag, sniffing) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            entries,
        )

        traffic_values = {
            "enable": 1, "up": 0, "down": 0, "expiry_time": 0, "total": 0,
            "reset": 0, "last_online": 0,
        }
        managed_tags = tuple(entry[8] for entry in entries)
        new_rows = db.execute(
            "SELECT id, tag, settings FROM inbounds WHERE tag IN ({})".format(
                ",".join("?" for _ in managed_tags)
            ),
            managed_tags,
        ).fetchall()
        if len(new_rows) != len(entries):
            raise RuntimeError("Could not verify newly created managed inbounds")
        now_ms = int(time.time() * 1000)
        for row in new_rows:
            clients = json.loads(row["settings"] or "{}").get("clients", [])
            if not clients or not isinstance(clients[0], dict) or not clients[0].get("email"):
                raise RuntimeError("Managed inbound has no client email for traffic tracking: " + row["tag"])
            client = clients[0]
            email = client["email"]
            if has_clients:
                record_values = {
                    "email": email, "sub_id": client.get("subId", ""),
                    "uuid": client.get("id") or client.get("uuid", ""),
                    "password": client.get("password", ""),
                    "auth": client.get("auth", ""), "flow": client.get("flow", ""),
                    "security": client.get("security", ""),
                    "reverse": json.dumps(client.get("reverse", {}), separators=(",", ":")),
                    "client_host_rule_ids": json.dumps(client.get("clientHostRuleIds", []), separators=(",", ":")),
                    "wg_devices": json.dumps(client.get("wireguardDevices", []), separators=(",", ":")),
                    "wg_device_limit": client.get("wgDeviceLimit", 0),
                    "wg_private_key": client.get("privateKey", ""),
                    "wg_public_key": client.get("publicKey", ""),
                    "wg_allowed_ips": json.dumps(client.get("allowedIPs", []), separators=(",", ":")),
                    "wg_pre_shared_key": client.get("preSharedKey", ""),
                    "wg_keep_alive": 0, "wg_keep_alive_range": "",
                    "wg_forwarded_ports": client.get("forwardedPorts", ""),
                    "secret": client.get("secret", ""), "ad_tag": client.get("adTag", ""),
                    "limit_ip": client.get("limitIp", 0), "limit_hwid": client.get("limitHwid", 0),
                    "total_gb": client.get("totalGB", 0), "expiry_time": client.get("expiryTime", 0),
                    "enable": int(client.get("enable", True)), "tg_id": client.get("tgId", 0),
                    "group_name": client.get("group", ""), "comment": client.get("comment", ""),
                    "reset": client.get("reset", 0), "reset_day": client.get("resetDay", 0),
                    "reset_weekday": client.get("resetWeekday", 0), "reset_max": client.get("resetMax", 0),
                    "traffic_reset": client.get("trafficReset", "never"),
                    "traffic_reset_day": client.get("trafficResetDay", 1),
                    "created_at": client.get("created_at", now_ms),
                    "updated_at": client.get("updated_at", now_ms),
                }
                record_columns = [name for name in record_values if name in client_columns]
                record = db.execute("SELECT id FROM clients WHERE email=? LIMIT 1", (email,)).fetchone()
                if record:
                    update_columns = [name for name in record_columns if name != "email"]
                    if update_columns:
                        db.execute(
                            "UPDATE clients SET {} WHERE id=?".format(
                                ",".join(name + "=?" for name in update_columns)
                            ),
                            [record_values[name] for name in update_columns] + [record["id"]],
                        )
                    client_id = record["id"]
                else:
                    db.execute(
                        "INSERT INTO clients ({}) VALUES ({})".format(
                            ",".join(record_columns), ",".join("?" for _ in record_columns)
                        ),
                        [record_values[name] for name in record_columns],
                    )
                    client_id = db.execute("SELECT id FROM clients WHERE email=?", (email,)).fetchone()["id"]
                link_values = {"client_id": client_id, "inbound_id": row["id"],
                               "flow_override": "", "created_at": now_ms}
                selected_links = [name for name in link_values if name in link_columns]
                db.execute(
                    "INSERT OR IGNORE INTO client_inbounds ({}) VALUES ({})".format(
                        ",".join(selected_links), ",".join("?" for _ in selected_links)
                    ),
                    [link_values[name] for name in selected_links],
                )
            values = {"inbound_id": row["id"], "email": email, **traffic_values}
            columns = [name for name in values if name in traffic_columns]
            db.execute(
                "INSERT INTO client_traffics ({}) VALUES ({})".format(
                    ",".join(columns), ",".join("?" for _ in columns)
                ),
                [values[name] for name in columns],
            )

        row = db.execute("SELECT value FROM settings WHERE key='xrayTemplateConfig' LIMIT 1").fetchone()
        if row and row[0]:
            template = json.loads(row[0])
            for _ in range(8):
                if isinstance(template, str):
                    template = json.loads(template)
                if not isinstance(template, dict) or "xraySetting" not in template:
                    break
                if any(key in template for key in ("inbounds", "outbounds", "routing", "policy", "stats")):
                    break
                template = template["xraySetting"]
            if not isinstance(template, dict):
                raise RuntimeError("3x-ui xrayTemplateConfig is not a JSON object")
        else:
            template = {
                "log": {"access": "none", "dnsLog": False, "error": "", "loglevel": "warning"},
                "api": {"tag": "api", "services": ["HandlerService", "LoggerService", "StatsService", "RoutingService"]},
                "inbounds": [{"tag": "api", "listen": "127.0.0.1", "port": 62789,
                              "protocol": "tunnel", "settings": {"rewriteAddress": "127.0.0.1"}}],
                "outbounds": [
                    {"tag": "direct", "protocol": "freedom",
                     "settings": {"finalRules": [{"action": "block", "ip": ["geoip:private"]},
                                                 {"action": "allow"}]}},
                    {"tag": "blocked", "protocol": "blackhole", "settings": {}},
                ],
                "policy": {},
                "routing": {"domainStrategy": "AsIs", "rules": [
                    {"type": "field", "inboundTag": ["api"], "outboundTag": "api"},
                ]},
                "stats": {},
            }
        api = template.setdefault("api", {"tag": "api", "services": []})
        if not isinstance(api, dict):
            raise RuntimeError("3x-ui Xray API config is not an object")
        services = api.setdefault("services", [])
        if not isinstance(services, list):
            raise RuntimeError("3x-ui Xray API services config is not a list")
        if "StatsService" not in services:
            services.append("StatsService")

        policy = template.setdefault("policy", {})
        if not isinstance(policy, dict):
            raise RuntimeError("3x-ui Xray policy config is not an object")
        levels = policy.setdefault("levels", {})
        if not isinstance(levels, dict):
            raise RuntimeError("3x-ui Xray policy levels config is not an object")
        level_zero = levels.setdefault("0", {})
        if not isinstance(level_zero, dict):
            raise RuntimeError("3x-ui Xray policy level 0 config is not an object")
        level_zero["statsUserUplink"] = True
        level_zero["statsUserDownlink"] = True
        system_policy = policy.setdefault("system", {})
        if not isinstance(system_policy, dict):
            raise RuntimeError("3x-ui Xray system policy config is not an object")
        system_policy["statsInboundUplink"] = True
        system_policy["statsInboundDownlink"] = True
        stats = template.setdefault("stats", {})
        if not isinstance(stats, dict):
            raise RuntimeError("3x-ui Xray stats config is not an object")
        serialized = json.dumps(template, separators=(",", ":"))
        row_id = db.execute("SELECT id FROM settings WHERE key='xrayTemplateConfig' LIMIT 1").fetchone()
        if row_id:
            db.execute("UPDATE settings SET value=? WHERE id=?", (serialized, row_id[0]))
        else:
            db.execute("INSERT INTO settings (key, value) VALUES ('xrayTemplateConfig', ?)", (serialized,))
    print("Created", len(entries), "inbounds")
finally:
    db.close()
PY
}

write_nginx_config() {
  log_info "Настройка Nginx для сайта, панели, подписок и HTTP-транспортов."
  mkdir -p "$WEB_ROOT" /etc/nginx/sites-available /etc/nginx/sites-enabled
  chmod 755 "$WEB_ROOT"
  cat >"${WEB_ROOT}/index.html" <<EOF
<!doctype html>
<html lang="ru">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="description" content="Резюме системного администратора: серверы, сети, автоматизация и эксплуатация ИТ-инфраструктуры.">
  <meta name="theme-color" content="#101820">
  <title>Системный администратор — резюме</title>
  <style>
    :root {
      color-scheme: dark;
      --bg: #101820;
      --panel: #17232c;
      --panel-soft: #1d2b35;
      --text: #eef4f1;
      --muted: #9caaa8;
      --accent: #b5f36d;
      --line: rgba(224, 239, 230, .13);
    }
    * { box-sizing: border-box; }
    html { scroll-behavior: smooth; }
    body {
      margin: 0;
      background:
        radial-gradient(ellipse at 82% 4%, rgba(86, 139, 102, .2), transparent 34rem),
        var(--bg);
      color: var(--text);
      font: 16px/1.65 Inter, ui-sans-serif, system-ui, -apple-system, "Segoe UI", sans-serif;
    }
    a { color: inherit; }
    .wrap { width: min(1080px, calc(100% - 40px)); margin: 0 auto; }
    .topbar { display: flex; justify-content: space-between; align-items: center; padding: 26px 0; }
    .brand { display: flex; align-items: center; gap: 12px; font-size: 13px; letter-spacing: .11em; text-transform: uppercase; }
    .brand-mark { display: grid; width: 36px; height: 36px; place-items: center; border: 1px solid rgba(181, 243, 109, .55); border-radius: 12px; color: var(--accent); font-weight: 800; }
    .top-link { color: var(--muted); font-size: 14px; text-decoration: none; }
    .top-link:hover, .text-link:hover { color: var(--accent); }
    .hero { display: grid; grid-template-columns: minmax(0, 1.5fr) minmax(250px, .75fr); gap: 64px; align-items: center; padding: 78px 0 94px; }
    .eyebrow { color: var(--accent); font-size: 12px; font-weight: 700; letter-spacing: .16em; text-transform: uppercase; }
    h1 { max-width: 720px; margin: 18px 0 20px; font-size: clamp(42px, 7vw, 76px); line-height: 1.02; letter-spacing: -.055em; }
    .lead { max-width: 620px; margin: 0; color: #b5c1bd; font-size: clamp(17px, 2vw, 20px); }
    .actions { display: flex; flex-wrap: wrap; gap: 12px; margin-top: 32px; }
    .button { display: inline-flex; min-height: 48px; align-items: center; justify-content: center; padding: 0 20px; border: 1px solid var(--line); border-radius: 8px; font-size: 14px; font-weight: 700; text-decoration: none; transition: transform .18s ease, border-color .18s ease; }
    .button:hover { transform: translateY(-2px); border-color: var(--accent); }
    .button.primary { background: var(--accent); color: #142019; border-color: var(--accent); }
    .profile-card { position: relative; overflow: hidden; padding: 28px; border: 1px solid var(--line); border-radius: 18px; background: linear-gradient(145deg, rgba(33, 50, 59, .96), rgba(20, 32, 40, .9)); box-shadow: 0 24px 80px rgba(0, 0, 0, .22); }
    .profile-card:after { position: absolute; top: -56px; right: -44px; width: 150px; height: 150px; border: 1px solid rgba(181, 243, 109, .22); border-radius: 50%; box-shadow: 0 0 0 20px rgba(181, 243, 109, .035), 0 0 0 42px rgba(181, 243, 109, .025); content: ""; }
    .avatar { display: grid; width: 68px; height: 68px; place-items: center; margin-bottom: 22px; border-radius: 18px; background: rgba(181, 243, 109, .12); color: var(--accent); font-size: 25px; font-weight: 800; }
    .profile-card h2 { margin: 0; font-size: 22px; }
    .profile-card p { margin: 6px 0 22px; color: var(--muted); font-size: 14px; }
    .status { display: inline-flex; align-items: center; gap: 9px; color: #cbd6d1; font-size: 13px; }
    .status:before { width: 8px; height: 8px; border-radius: 50%; background: var(--accent); box-shadow: 0 0 14px rgba(181, 243, 109, .65); content: ""; }
    .section { padding: 32px 0 64px; }
    .section-heading { display: flex; align-items: baseline; gap: 18px; margin-bottom: 26px; }
    .section-number { color: var(--accent); font-size: 12px; letter-spacing: .12em; }
    h2 { margin: 0; font-size: clamp(25px, 4vw, 34px); letter-spacing: -.035em; }
    .about { max-width: 790px; margin: 0; color: #b5c1bd; font-size: 18px; }
    .grid { display: grid; grid-template-columns: repeat(3, 1fr); gap: 14px; }
    .skill { min-height: 166px; padding: 23px; border: 1px solid var(--line); border-radius: 12px; background: rgba(23, 35, 44, .75); }
    .skill-index { color: var(--accent); font-size: 12px; }
    .skill h3 { margin: 17px 0 7px; font-size: 17px; }
    .skill p { margin: 0; color: var(--muted); font-size: 14px; }
    .approach { display: grid; grid-template-columns: repeat(3, 1fr); gap: 1px; overflow: hidden; border: 1px solid var(--line); border-radius: 12px; background: var(--line); }
    .approach article { padding: 24px; background: var(--panel); }
    .approach h3 { margin: 0 0 8px; font-size: 16px; }
    .approach p { margin: 0; color: var(--muted); font-size: 14px; }
    .contact { display: flex; justify-content: space-between; align-items: center; gap: 24px; padding: 32px; border: 1px solid rgba(181, 243, 109, .24); border-radius: 16px; background: linear-gradient(120deg, rgba(181, 243, 109, .08), rgba(23, 35, 44, .9) 54%); }
    .contact p { max-width: 560px; margin: 9px 0 0; color: var(--muted); font-size: 14px; }
    footer { display: flex; justify-content: space-between; gap: 16px; padding: 34px 0; border-top: 1px solid var(--line); color: var(--muted); font-size: 12px; }
    .text-link { color: var(--text); text-decoration-color: rgba(181, 243, 109, .55); text-underline-offset: 4px; }
    @media (max-width: 760px) {
      .hero { grid-template-columns: 1fr; gap: 34px; padding: 48px 0 64px; }
      .profile-card { max-width: 480px; }
      .grid { grid-template-columns: repeat(2, 1fr); }
      .approach { grid-template-columns: 1fr; }
      .contact { align-items: flex-start; flex-direction: column; }
    }
    @media (max-width: 480px) {
      .wrap { width: min(100% - 28px, 1080px); }
      .topbar { padding: 18px 0; }
      .top-link { font-size: 12px; }
      .grid { grid-template-columns: 1fr; }
      .skill { min-height: auto; }
      .section { padding-bottom: 46px; }
      footer { flex-direction: column; }
    }
    @media (prefers-reduced-motion: reduce) {
      html { scroll-behavior: auto; }
      *, *:before, *:after { transition-duration: .01ms !important; }
    }
  </style>
</head>
<body id="top">
  <header class="wrap topbar">
    <a class="brand" href="#" aria-label="На главную">
      <span class="brand-mark">SA</span><span>Профессиональный профиль</span>
    </a>
    <a class="top-link" href="#contacts">Контакты <span aria-hidden="true">↗</span></a>
  </header>
  <main>
    <section class="wrap hero" aria-labelledby="hero-title">
      <div>
        <div class="eyebrow">Резюме · ИТ-инфраструктура</div>
        <h1 id="hero-title">Системный<br>администратор</h1>
        <p class="lead">Поддержка серверов, сетей и сервисов. Фокус — стабильная работа инфраструктуры, понятные процессы и автоматизация рутины.</p>
        <div class="actions">
          <a class="button primary" href="#contacts">Связаться</a>
          <a class="button" href="#expertise">Ключевые направления</a>
        </div>
      </div>
      <aside class="profile-card" aria-label="Краткая информация">
        <div class="avatar" aria-hidden="true">SA</div>
        <h2>Ваше имя</h2>
        <p>Системный администратор</p>
        <span class="status">Открыт к профессиональному диалогу</span>
      </aside>
    </section>

    <section class="wrap section" aria-labelledby="about-title">
      <div class="section-heading"><span class="section-number">01 / ПРОФИЛЬ</span><h2 id="about-title">Обо мне</h2></div>
      <p class="about">Занимаюсь поддержкой и развитием ИТ-среды: от серверной операционной системы и сетевых служб до резервного копирования и мониторинга. Ценю надёжные решения, документирование и аккуратные изменения без сюрпризов для пользователей.</p>
    </section>

    <section class="wrap section" id="expertise" aria-labelledby="expertise-title">
      <div class="section-heading"><span class="section-number">02 / ЭКСПЕРТИЗА</span><h2 id="expertise-title">Ключевые направления</h2></div>
      <div class="grid">
        <article class="skill"><span class="skill-index">01</span><h3>Серверы и ОС</h3><p>Linux, Ubuntu Server, Windows Server, службы и обновления.</p></article>
        <article class="skill"><span class="skill-index">02</span><h3>Сети</h3><p>TCP/IP, DNS, маршрутизация, VPN и диагностика соединений.</p></article>
        <article class="skill"><span class="skill-index">03</span><h3>Веб-инфраструктура</h3><p>Nginx, TLS-сертификаты, reverse proxy и публикация сервисов.</p></article>
        <article class="skill"><span class="skill-index">04</span><h3>Виртуализация и контейнеры</h3><p>Docker, Compose и эксплуатация изолированных сервисов.</p></article>
        <article class="skill"><span class="skill-index">05</span><h3>Надёжность</h3><p>Резервное копирование, мониторинг, журналы и восстановление.</p></article>
        <article class="skill"><span class="skill-index">06</span><h3>Автоматизация</h3><p>Bash, повторяемые настройки и сокращение ручных операций.</p></article>
      </div>
    </section>

    <section class="wrap section" aria-labelledby="approach-title">
      <div class="section-heading"><span class="section-number">03 / ПОДХОД</span><h2 id="approach-title">Как работаю</h2></div>
      <div class="approach">
        <article><h3>Сначала диагностика</h3><p>Проверяю симптомы, журналы и зависимости, прежде чем менять конфигурацию.</p></article>
        <article><h3>Изменения под контролем</h3><p>Сохраняю резервные копии и проверяю результат после каждого этапа.</p></article>
        <article><h3>Понятная эксплуатация</h3><p>Документирую настройки и автоматизирую повторяемые задачи.</p></article>
      </div>
    </section>

    <section class="wrap section" id="contacts" aria-labelledby="contact-title">
      <div class="contact">
        <div><div class="eyebrow">ОБСУДИМ ЗАДАЧУ</div><h2 id="contact-title">Буду рад знакомству</h2><p id="contact-details">Добавьте сюда актуальный email, Telegram или ссылку на профессиональный профиль перед публикацией резюме.</p></div>
        <a class="button primary" href="#contact-details">Мои контакты</a>
      </div>
    </section>
  </main>
  <footer class="wrap"><span>© ${DOMAIN} · Резюме системного администратора</span><a class="text-link" href="#top">Наверх ↑</a></footer>
</body>
</html>
EOF
  chmod 644 "${WEB_ROOT}/index.html"
  cat >"$NGINX_SITE" <<EOF
server {
    listen 80;
    server_name ${DOMAIN};
    location ^~ /.well-known/acme-challenge/ { root ${WEB_ROOT}; try_files \$uri =404; }
    location / { return 301 https://\$host\$request_uri; }
}

server {
    listen 443 ssl http2;
    server_name ${DOMAIN};
    ssl_certificate /etc/letsencrypt/live/${DOMAIN}/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/${DOMAIN}/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_session_cache shared:SSL:10m;
    ssl_session_timeout 1d;
    server_tokens off;

    location = /sub { return 301 /sub/; }
    location /sub/ {
        proxy_pass http://127.0.0.1:${SUB_PORT}/sub/;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }
    location /json/ {
        proxy_pass http://127.0.0.1:${SUB_PORT}/json/;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
    }
    location ^~ ${PANEL_PATH}/ {
        proxy_pass http://127.0.0.1:${PANEL_PORT}${PANEL_PATH}/;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
    }
    location ^~ ${XHTTP_PATH} {
        proxy_pass http://127.0.0.1:2444;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_request_buffering off;
        proxy_buffering off;
        proxy_read_timeout 1h;
    }
    location ^~ ${VLESS_WS_PATH} {
        proxy_pass http://127.0.0.1:2445;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_read_timeout 1h;
    }
    location ^~ /${TROJAN_GRPC_SERVICE}/ {
        grpc_pass grpc://127.0.0.1:2446;
        grpc_set_header Host \$host;
        grpc_read_timeout 1h;
        grpc_send_timeout 1h;
    }
    location ^~ ${VMESS_WS_PATH} {
        proxy_pass http://127.0.0.1:2447;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_read_timeout 1h;
    }
    location / {
        root ${WEB_ROOT};
        index index.html;
        try_files \$uri \$uri/ /index.html;
    }
}
EOF
  ln -sfn "$NGINX_SITE" /etc/nginx/sites-enabled/vpnify
  rm -f /etc/nginx/sites-enabled/vpnify-acme /etc/nginx/sites-enabled/default
  nginx -t
  systemctl reload nginx
}

install_telemt() {
  log_info "Установка Telemt MTProxy в Docker (FakeTLS использует тот же домен)."
  local config_dir="${TELEMT_DIR}/config"
  mkdir -p "$config_dir"
  cat >"${config_dir}/config.toml" <<EOF
[general]
use_middle_proxy = true

[general.modes]
classic = false
secure = false
tls = true

[general.links]
show = "*"
public_host = "${DOMAIN}"
public_port = ${TELEMT_PORT}

[server]
port = ${TELEMT_PORT}

[[server.listeners]]
ip = "0.0.0.0"

[censorship]
tls_domain = "${DOMAIN}"

[access.users]
main = "${TELEMT_SECRET}"
EOF
  chown -R 65532:65532 "$config_dir"
  chmod 750 "$config_dir"
  chmod 640 "${config_dir}/config.toml"
  cat >"${TELEMT_DIR}/compose.yaml" <<EOF
services:
  telemt:
    image: ghcr.io/telemt/telemt:latest
    container_name: telemt
    restart: unless-stopped
    ports:
      - "${TELEMT_PORT}:${TELEMT_PORT}/tcp"
    working_dir: /run/telemt
    command: ["/etc/telemt/config.toml"]
    volumes:
      - ${config_dir}:/etc/telemt:rw
    tmpfs:
      - /run/telemt:rw,mode=1777,size=4m
      - /tmp:noexec,nosuid,size=10m
    environment:
      RUST_LOG: info
    cap_drop:
      - ALL
    read_only: true
    security_opt:
      - no-new-privileges:true
    ulimits:
      nofile:
        soft: 65536
        hard: 262144
    healthcheck:
      test: ["CMD", "/app/telemt", "healthcheck", "/etc/telemt/config.toml", "--mode", "liveness"]
      interval: 30s
      timeout: 5s
      retries: 3
      start_period: 20s
EOF
  docker compose -f "${TELEMT_DIR}/compose.yaml" pull
  docker compose -f "${TELEMT_DIR}/compose.yaml" up -d
  local attempt health_status
  for ((attempt=0; attempt<36; attempt++)); do
    if ! docker ps --format '{{.Names}}' | grep -qx telemt; then
      break
    fi
    health_status=$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' telemt 2>/dev/null || true)
    [[ "$health_status" == healthy ]] && break
    [[ "$health_status" == unhealthy ]] && break
    sleep 5
  done
  if ! docker ps --format '{{.Names}}' | grep -qx telemt || [[ "$health_status" != healthy ]]; then
    docker compose -f "${TELEMT_DIR}/compose.yaml" logs --no-color --tail 80 telemt || true
    die "Telemt не перешёл в состояние healthy (состояние: ${health_status:-нет данных}). Проверь журнал выше."
  fi
}

read_telemt_settings() {
  local config_file="${TELEMT_DIR}/config/config.toml"
  [[ -f "$config_file" ]] || config_file="${TELEMT_DIR}/config.toml"
  [[ -r "$config_file" ]] || die "Не найден конфиг Telemt: ${TELEMT_DIR}/config.toml"
  mapfile -t telemt_values < <(python3 - "$config_file" <<'PY'
import sys
import tomllib

with open(sys.argv[1], "rb") as f:
    config = tomllib.load(f)
port = config.get("server", {}).get("port")
domain = config.get("censorship", {}).get("tls_domain", "")
users = config.get("access", {}).get("users", {})
secret = users.get("main", "")
if not isinstance(port, int) or not 1 <= port <= 65535:
    raise SystemExit("Telemt config has an invalid server.port")
if not isinstance(domain, str) or not domain:
    raise SystemExit("Telemt config has no censorship.tls_domain")
if not isinstance(secret, str) or len(secret) != 32 or any(c not in "0123456789abcdefABCDEF" for c in secret):
    raise SystemExit("Telemt config has no valid 32-character main secret")
print(domain)
print(port)
print(secret)
PY
  ) || die "Не удалось прочитать текущие параметры Telemt."
  [[ "${#telemt_values[@]}" -eq 3 ]] || die "Не удалось прочитать domain/port/secret Telemt."
  DOMAIN="${telemt_values[0]}"
  TELEMT_PORT="${telemt_values[1]}"
  TELEMT_SECRET="${telemt_values[2]}"
  valid_port "$TELEMT_PORT" || die "Некорректный текущий порт Telemt."
}

repair_existing_3xui() {
  [[ -f "$DB_FILE" ]] || die "Не найдена база 3x-ui: $DB_FILE"
  [[ -x /usr/local/x-ui/x-ui ]] || die "Не найден бинарный файл 3x-ui."

  configure_inbound_names

  local backup="${DB_FILE}.backup.$(date +%Y%m%d-%H%M%S)"
  cp -a "$DB_FILE" "$backup"
  log_info "Резервная копия базы 3x-ui: $backup"
  systemctl stop x-ui
  if ! DB_FILE="$DB_FILE" NAME_REALITY="$NAME_REALITY" NAME_HYSTERIA2="$NAME_HYSTERIA2" \
    NAME_XHTTP="$NAME_XHTTP" NAME_VLESS_WS="$NAME_VLESS_WS" NAME_TROJAN_GRPC="$NAME_TROJAN_GRPC" \
    NAME_VMESS_WS="$NAME_VMESS_WS" NAME_SHADOWSOCKS="$NAME_SHADOWSOCKS" NAME_TUIC="$NAME_TUIC" \
    python3 - "$DB_FILE" <<'PY'
import json
import os
import sqlite3
import sys
import time

db = sqlite3.connect(sys.argv[1])
try:
    db.row_factory = sqlite3.Row
    columns = {row["name"] for row in db.execute("PRAGMA table_info(inbounds)")}
    if not {"id", "remark", "settings", "tag"}.issubset(columns):
        raise RuntimeError("Unexpected 3x-ui inbounds schema")
    names = {
        "vpnify-reality": os.environ["NAME_REALITY"],
        "vpnify-hysteria2": os.environ["NAME_HYSTERIA2"],
        "vpnify-xhttp": os.environ["NAME_XHTTP"],
        "vpnify-vless-ws": os.environ["NAME_VLESS_WS"],
        "vpnify-trojan-grpc": os.environ["NAME_TROJAN_GRPC"],
        "vpnify-vmess-ws": os.environ["NAME_VMESS_WS"],
        "vpnify-shadowsocks": os.environ["NAME_SHADOWSOCKS"],
        "vpnify-tuic": os.environ["NAME_TUIC"],
    }
    client_emails = {
        "vpnify-reality": "vpnify-reality",
        "vpnify-hysteria2": "vpnify-hysteria2",
        "vpnify-xhttp": "vpnify-xhttp",
        "vpnify-vless-ws": "vpnify-vless-ws",
        "vpnify-trojan-grpc": "vpnify-trojan-grpc",
        "vpnify-vmess-ws": "vpnify-vmess-ws",
        "vpnify-shadowsocks": "vpnify-shadowsocks",
        "vpnify-tuic": "vpnify-tuic",
    }
    if not db.execute(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name='client_traffics'"
    ).fetchone():
        raise RuntimeError("3x-ui client_traffics table is missing; cannot register traffic counters")
    traffic_columns = {row["name"] for row in db.execute("PRAGMA table_info(client_traffics)")}
    if not {"id", "inbound_id", "email", "up", "down"}.issubset(traffic_columns):
        raise RuntimeError("Unexpected 3x-ui client_traffics schema; cannot register traffic counters")
    traffic_defaults = {
        "enable": 1, "up": 0, "down": 0, "expiry_time": 0, "total": 0,
        "reset": 0, "last_online": 0,
    }
    has_clients = db.execute(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name='clients'"
    ).fetchone() is not None
    has_client_inbounds = db.execute(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name='client_inbounds'"
    ).fetchone() is not None
    if has_clients != has_client_inbounds:
        raise RuntimeError("3x-ui normalized client tables are incomplete")
    if has_clients:
        client_columns = {row["name"] for row in db.execute("PRAGMA table_info(clients)")}
        link_columns = {row["name"] for row in db.execute("PRAGMA table_info(client_inbounds)")}
        if not {"id", "email"}.issubset(client_columns) or not {"client_id", "inbound_id"}.issubset(link_columns):
            raise RuntimeError("Unexpected 3x-ui normalized client schema")
    now_ms = int(time.time() * 1000)
    with db:
        rows = db.execute("SELECT id, tag, settings FROM inbounds WHERE tag LIKE 'vpnify-%'").fetchall()
        if not rows:
            raise RuntimeError("No vpnify-managed inbounds found")
        for row in rows:
            if row["tag"] == "vpnify-mtproto-ws":
                if has_client_inbounds:
                    db.execute("DELETE FROM client_inbounds WHERE inbound_id=?", (row["id"],))
                db.execute("DELETE FROM inbounds WHERE id=?", (row["id"],))
                continue
            name = names.get(row["tag"])
            if name is None:
                continue
            settings = json.loads(row["settings"] or "{}")
            clients = settings.get("clients", [])
            if not isinstance(clients, list):
                raise RuntimeError("Invalid clients JSON for " + row["tag"])
            if has_client_inbounds:
                db.execute("DELETE FROM client_inbounds WHERE inbound_id=?", (row["id"],))
            for client in clients:
                if isinstance(client, dict):
                    client["level"] = 0
                    if client.get("email") == "primary":
                        client["email"] = client_emails[row["tag"]]
            db.execute("UPDATE inbounds SET remark=?, settings=? WHERE id=?",
                       (name, json.dumps(settings, separators=(",", ":")), row["id"]))
            for client in clients:
                email = client.get("email") if isinstance(client, dict) else None
                if not email:
                    raise RuntimeError("Managed client has no email for traffic tracking: " + row["tag"])
                if has_clients:
                    record_values = {
                        "email": email, "sub_id": client.get("subId", ""),
                        "uuid": client.get("id") or client.get("uuid", ""),
                        "password": client.get("password", ""),
                        "auth": client.get("auth", ""), "flow": client.get("flow", ""),
                        "security": client.get("security", ""),
                        "reverse": json.dumps(client.get("reverse", {}), separators=(",", ":")),
                        "client_host_rule_ids": json.dumps(client.get("clientHostRuleIds", []), separators=(",", ":")),
                        "wg_devices": json.dumps(client.get("wireguardDevices", []), separators=(",", ":")),
                        "wg_device_limit": client.get("wgDeviceLimit", 0),
                        "wg_private_key": client.get("privateKey", ""),
                        "wg_public_key": client.get("publicKey", ""),
                        "wg_allowed_ips": json.dumps(client.get("allowedIPs", []), separators=(",", ":")),
                        "wg_pre_shared_key": client.get("preSharedKey", ""),
                        "wg_keep_alive": 0, "wg_keep_alive_range": "",
                        "wg_forwarded_ports": client.get("forwardedPorts", ""),
                        "secret": client.get("secret", ""), "ad_tag": client.get("adTag", ""),
                        "limit_ip": client.get("limitIp", 0), "limit_hwid": client.get("limitHwid", 0),
                        "total_gb": client.get("totalGB", 0), "expiry_time": client.get("expiryTime", 0),
                        "enable": int(client.get("enable", True)), "tg_id": client.get("tgId", 0),
                        "group_name": client.get("group", ""), "comment": client.get("comment", ""),
                        "reset": client.get("reset", 0), "reset_day": client.get("resetDay", 0),
                        "reset_weekday": client.get("resetWeekday", 0), "reset_max": client.get("resetMax", 0),
                        "traffic_reset": client.get("trafficReset", "never"),
                        "traffic_reset_day": client.get("trafficResetDay", 1),
                        "created_at": client.get("created_at", now_ms),
                        "updated_at": client.get("updated_at", now_ms),
                    }
                    record_columns = [field for field in record_values if field in client_columns]
                    record = db.execute("SELECT id FROM clients WHERE email=? LIMIT 1", (email,)).fetchone()
                    if record:
                        update_columns = [field for field in record_columns if field != "email"]
                        if update_columns:
                            db.execute(
                                "UPDATE clients SET {} WHERE id=?".format(
                                    ",".join(field + "=?" for field in update_columns)
                                ),
                                [record_values[field] for field in update_columns] + [record["id"]],
                            )
                        client_id = record["id"]
                    else:
                        db.execute(
                            "INSERT INTO clients ({}) VALUES ({})".format(
                                ",".join(record_columns), ",".join("?" for _ in record_columns)
                            ),
                            [record_values[field] for field in record_columns],
                        )
                        client_id = db.execute("SELECT id FROM clients WHERE email=?", (email,)).fetchone()["id"]
                    link_values = {"client_id": client_id, "inbound_id": row["id"],
                                   "flow_override": "", "created_at": now_ms}
                    link_fields = [field for field in link_values if field in link_columns]
                    db.execute(
                        "INSERT OR IGNORE INTO client_inbounds ({}) VALUES ({})".format(
                            ",".join(link_fields), ",".join("?" for _ in link_fields)
                        ),
                        [link_values[field] for field in link_fields],
                    )
                traffic_row = db.execute(
                    "SELECT id, inbound_id FROM client_traffics WHERE email=? LIMIT 1",
                    (email,),
                ).fetchone()
                if traffic_row:
                    if traffic_row["inbound_id"] != row["id"]:
                        db.execute("UPDATE client_traffics SET inbound_id=? WHERE id=?",
                                   (row["id"], traffic_row["id"]))
                    continue
                values = {"inbound_id": row["id"], "email": email, **traffic_defaults}
                columns = [name for name in values if name in traffic_columns]
                db.execute(
                    "INSERT INTO client_traffics ({}) VALUES ({})".format(
                        ",".join(columns), ",".join("?" for _ in columns)
                    ),
                    [values[name] for name in columns],
                )

        if db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='history_of_seeders'").fetchone():
            db.execute("DELETE FROM history_of_seeders WHERE seeder_name='ClientsTable'")

        row = db.execute("SELECT value FROM settings WHERE key='xrayTemplateConfig' LIMIT 1").fetchone()
        if row and row[0]:
            template = json.loads(row[0])
            for _ in range(8):
                if isinstance(template, str):
                    template = json.loads(template)
                if not isinstance(template, dict) or "xraySetting" not in template:
                    break
                if any(key in template for key in ("inbounds", "outbounds", "routing", "policy", "stats")):
                    break
                template = template["xraySetting"]
            if not isinstance(template, dict):
                raise RuntimeError("3x-ui xrayTemplateConfig is not a JSON object")
        else:
            template = {
                "log": {"access": "none", "dnsLog": False, "error": "", "loglevel": "warning"},
                "api": {"tag": "api", "services": ["HandlerService", "LoggerService", "StatsService", "RoutingService"]},
                "inbounds": [{"tag": "api", "listen": "127.0.0.1", "port": 62789,
                              "protocol": "tunnel", "settings": {"rewriteAddress": "127.0.0.1"}}],
                "outbounds": [{"tag": "direct", "protocol": "freedom", "settings": {}},
                              {"tag": "blocked", "protocol": "blackhole", "settings": {}}],
                "policy": {},
                "routing": {"domainStrategy": "AsIs", "rules": [
                    {"type": "field", "inboundTag": ["api"], "outboundTag": "api"},
                ]},
                "stats": {},
            }
        api = template.setdefault("api", {"tag": "api", "services": []})
        if not isinstance(api, dict):
            raise RuntimeError("3x-ui Xray API config is not an object")
        services = api.setdefault("services", [])
        if not isinstance(services, list):
            raise RuntimeError("3x-ui Xray API services config is not a list")
        if "StatsService" not in services:
            services.append("StatsService")

        policy = template.setdefault("policy", {})
        levels = policy.setdefault("levels", {})
        level_zero = levels.setdefault("0", {})
        level_zero["statsUserUplink"] = True
        level_zero["statsUserDownlink"] = True
        system_policy = policy.setdefault("system", {})
        system_policy["statsInboundUplink"] = True
        system_policy["statsInboundDownlink"] = True
        stats = template.setdefault("stats", {})
        if not isinstance(stats, dict):
            raise RuntimeError("3x-ui Xray stats config is not an object")
        serialized = json.dumps(template, separators=(",", ":"))
        row = db.execute("SELECT id FROM settings WHERE key='xrayTemplateConfig' LIMIT 1").fetchone()
        if row:
            db.execute("UPDATE settings SET value=? WHERE id=?", (serialized, row["id"]))
        else:
            db.execute("INSERT INTO settings (key, value) VALUES ('xrayTemplateConfig', ?)", (serialized,))
finally:
    db.close()
PY
  then
    systemctl start x-ui || true
    die "Не удалось обновить настройки 3x-ui. База сохранена в ${backup}; исходный сервис перезапущен."
  fi
  systemctl start x-ui
  sleep 3
  systemctl is-active --quiet x-ui || die "3x-ui не запустился после обновления; база сохранена в ${backup}."
  log_ok "Имена inbound и учёт трафика обновлены; неподдерживаемый Xray MTProto удалён."
}

repair_existing() {
  require_root_and_os
  log_info "Обновление существующей установки без смены UUID и секретов клиентов."
  read_telemt_settings
  repair_existing_3xui
  ufw allow "${TELEMT_PORT}/tcp" comment 'vpnify-telemt' >/dev/null
  install_docker
  install_telemt
  local telemt_domain_hex telemt_link
  telemt_domain_hex=$(python3 -c 'import sys; print(sys.argv[1].encode().hex())' "$DOMAIN")
  telemt_link="tg://proxy?server=${DOMAIN}&port=${TELEMT_PORT}&secret=ee${TELEMT_SECRET}${telemt_domain_hex}"
  log_ok "Существующая установка обновлена без генерации новых клиентских секретов."
  printf 'Telemt link: %s\n' "$telemt_link"
  printf 'Проверь: docker compose -f %s/compose.yaml ps\n' "$TELEMT_DIR"
}

write_credentials() {
  local file="/root/vpnify-credentials.txt"
  local reality_link h2_uri sub_url telemt_secret_hex telemt_link ss_link tuic_uri
  sub_url="https://${DOMAIN}/sub/${SUB_ID}"
  reality_link="vless://${UUID}@${DOMAIN}:${REALITY_PORT}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${REALITY_SNI}&fp=chrome&pbk=${REALITY_PUBLIC}&sid=${SHORT_ID}&type=tcp#REALITY"
  h2_uri="hysteria2://${H2_PASS}@${DOMAIN}:${HY2_PORT}?sni=${DOMAIN}&insecure=0#Hysteria2"
  ss_link=$(python3 - "$SS_PASS" "$DOMAIN" "$SS_PORT" <<'PY'
import base64, sys
auth = base64.urlsafe_b64encode(("chacha20-ietf-poly1305:" + sys.argv[1]).encode()).decode().rstrip("=")
print(f"ss://{auth}@{sys.argv[2]}:{sys.argv[3]}#Shadowsocks")
PY
)
  tuic_uri="tuic://${UUID}:${TUIC_PASS}@${DOMAIN}:${TUIC_PORT}?congestion_control=bbr&udp_relay_mode=native&alpn=h3&sni=${DOMAIN}#TUIC"
  telemt_domain_hex=$(python3 -c 'import sys; print(sys.argv[1].encode().hex())' "$DOMAIN")
  telemt_secret_hex="ee${TELEMT_SECRET}${telemt_domain_hex}"
  telemt_link="tg://proxy?server=${DOMAIN}&port=${TELEMT_PORT}&secret=${telemt_secret_hex}"

  cat >"$file" <<EOF
vpnify setup credentials
Domain: ${DOMAIN}
Server IPv4: ${SERVER_IP}

SSH user: ${NEW_USER}
SSH port: ${SSH_PORT}
3x-ui URL: https://${DOMAIN}${PANEL_PATH}/
3x-ui username: ${PANEL_USER}
3x-ui password: ${PANEL_PASS}
3x-ui panel path: ${PANEL_PATH}/

3x-ui subscription URL: ${sub_url}
Subscription id: ${SUB_ID}
Client UUID: ${UUID}

VLESS REALITY URL:
${reality_link}

Hysteria2 URL:
${h2_uri}
Hysteria2 password: ${H2_PASS}

Shadowsocks URL:
${ss_link}

TUIC URL:
${tuic_uri}

Trojan gRPC password: ${TROJAN_PASS}
Shadowsocks password: ${SS_PASS}
TUIC password: ${TUIC_PASS}

Telemt secret: ${TELEMT_SECRET}
Telemt display name: ${NAME_TELEMT}
Telemt Telegram link:
${telemt_link}
Telemt TLS camouflage domain: ${DOMAIN}

HTTP transports use the 3x-ui subscription above:
VLESS XHTTP path: ${XHTTP_PATH}
VLESS WebSocket path: ${VLESS_WS_PATH}
Trojan gRPC service: ${TROJAN_GRPC_SERVICE}
VMess WebSocket path: ${VMESS_WS_PATH}
Ports:
  80/tcp, 443/tcp: Nginx HTTP/HTTPS, website, panel and subscription
  ${REALITY_PORT}/tcp: VLESS REALITY
  ${HY2_PORT}/udp: Hysteria2
  ${SS_PORT}/tcp+udp: Shadowsocks
  ${TELEMT_PORT}/tcp: Telemt MTProxy
  ${TUIC_PORT}/udp: TUIC

Do not share this file. It contains administrator credentials and client secrets.
EOF
  chmod 600 "$file"
  log_ok "Данные доступа записаны в $file (права 600)."
}

main() {
  if [[ "${1:-}" == "--repair-existing" ]]; then
    repair_existing
    return
  fi
  require_root_and_os
  log_info "vpnify single-domain installer started: $(date -Is)"
  collect_configuration
  install_packages
  configure_server_basics
  install_docker
  issue_certificate
  PANEL_PATH="/panel-$(openssl rand -hex 8)"
  export PANEL_PATH
  install_3xui

  generate_reality_keys
  create_inbounds
  systemctl enable x-ui
  systemctl restart x-ui
  sleep 3
  systemctl is-active --quiet x-ui || die "Сервис x-ui не запустился."
  write_nginx_config
  install_telemt

  mkdir -p /etc/letsencrypt/renewal-hooks/deploy
  cat >/etc/letsencrypt/renewal-hooks/deploy/vpnify-reload.sh <<'EOF'
#!/usr/bin/env bash
systemctl restart x-ui
systemctl reload nginx
EOF
  chmod 750 /etc/letsencrypt/renewal-hooks/deploy/vpnify-reload.sh
  write_credentials
  echo
  log_ok "Установка завершена."
  printf 'Сайт:        https://%s/\n' "$DOMAIN"
  printf 'Панель:      https://%s%s/\n' "$DOMAIN" "$PANEL_PATH"
  printf 'Подписка:    https://%s/sub/%s\n' "$DOMAIN" "$SUB_ID"
  printf 'Секреты:     /root/vpnify-credentials.txt\n'
  printf 'Лог:         %s\n' "$LOG_FILE"
  echo "Проверь доступность UDP-портов в панели управления VPS/облака."
}

main "$@"
