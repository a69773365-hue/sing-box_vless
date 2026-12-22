#!/usr/bin/env bash
# sbx: sing-box (hy2 + vless-reality + vmess-argo) 一键安装/卸载
# 用法: bash sbx.sh          安装
#       sbx show             查看节点链接
#       sbx delete           卸载
set -Eeuo pipefail
umask 077

DIR=/etc/sbx
BIN=$DIR/bin
CMD=/usr/local/bin/sbx
UNITS=/etc/systemd/system
INSTALLING=0
# 改成你自己仓库的 raw 地址
RAW_URL=${SBX_URL:-https://raw.githubusercontent.com/a69773365-hue/sing-box_vless/main/sbx.sh}

info() { echo -e "\033[32m[+]\033[0m $*"; }
warn() { echo -e "\033[33m[!]\033[0m $*"; }
die()  { echo -e "\033[31m[x]\033[0m $*" >&2; exit 1; }

# ---------- 系统检测与服务管理 ----------
if [[ -d /run/systemd/system ]]; then INIT=systemd
elif command -v rc-service >/dev/null && [[ -e /run/openrc/softlevel ]]; then INIT=openrc
else INIT=none; fi

stop_services() {
  local n pid
  case $INIT in
    systemd)
      systemctl disable --now sbx-argo sbx >/dev/null 2>&1 || true
      rm -f "$UNITS/sbx.service" "$UNITS/sbx-argo.service"
      systemctl daemon-reload || true
      systemctl reset-failed sbx sbx-argo >/dev/null 2>&1 || true ;;
    openrc)
      for n in sbx-argo sbx; do
        [[ -f /etc/init.d/$n ]] || continue
        rc-service "$n" stop >/dev/null 2>&1 || true
        rc-update del "$n" default >/dev/null 2>&1 || true
        rm -f "/etc/init.d/$n"
      done ;;
  esac
  for n in sbx-argo sbx; do       # 无服务管理器时按 PID 结束
    [[ -f $DIR/$n.pid ]] || continue
    pid=$(cat "$DIR/$n.pid")
    if tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null | grep -q "$BIN/"; then kill "$pid" || true; fi
    rm -f "$DIR/$n.pid"
  done
}

add_service() {   # $1=服务名  其余=启动命令
  local n=$1; shift
  case $INIT in
    systemd)
      cat > "$UNITS/$n.service" <<EOF
[Unit]
Description=$n
After=network-online.target
Wants=network-online.target
[Service]
Environment=HOME=$DIR
ExecStart=$*
Restart=on-failure
RestartSec=5
LimitNOFILE=1048576
[Install]
WantedBy=multi-user.target
EOF
      systemctl daemon-reload
      systemctl enable --now "$n" >/dev/null 2>&1 ;;
    openrc)
      cat > "/etc/init.d/$n" <<EOF
#!/sbin/openrc-run
supervisor=supervise-daemon
command="$1"
command_args="${*:2}"
respawn_delay=5
export HOME=$DIR
depend() { after net; }
EOF
      chmod 755 "/etc/init.d/$n"
      rc-update add "$n" default >/dev/null
      rc-service "$n" start ;;
    none)
      HOME=$DIR nohup "$@" >/dev/null 2>&1 &
      echo $! > "$DIR/$n.pid" ;;
  esac
}

# ---------- 卸载 ----------
uninstall() {
  INSTALLING=0
  [[ -f $DIR/.sbx ]] || { warn "未发现本脚本的安装记录，无需卸载"; return 0; }
  info "正在卸载..."
  stop_services

  # 只撤销本脚本添加过的防火墙规则
  if [[ -f $DIR/fw ]]; then
    while read -r tool rule; do
      case $tool in
        ufw) ufw delete allow "$rule" >/dev/null 2>&1 || true ;;
        firewalld)
          firewall-cmd --permanent --remove-port="$rule" >/dev/null 2>&1 || true
          firewall-cmd --remove-port="$rule" >/dev/null 2>&1 || true ;;
      esac
    done < "$DIR/fw"
  fi

  # 只移除本脚本装的依赖；若已被其他软件依赖则保留
  if [[ -f $DIR/pkgs ]]; then
    while read -r p; do
      if command -v apk >/dev/null; then apk del "$p" >/dev/null 2>&1 || warn "保留依赖 $p"
      elif command -v dpkg >/dev/null; then dpkg --remove "$p" >/dev/null 2>&1 || warn "保留依赖 $p"
      else rpm -e "$p" >/dev/null 2>&1 || warn "保留依赖 $p"; fi
    done < "$DIR/pkgs"
  fi

  [[ -f $CMD ]] && grep -q '^# sbx:' "$CMD" && rm -f "$CMD"
  rm -rf "$DIR"
  info "卸载完成"
}

on_exit() {
  local code=$?
  if [[ $INSTALLING == 1 ]]; then
    warn "安装未完成，自动回滚"
    uninstall
  fi
  exit $code
}
trap on_exit EXIT
trap 'exit 130' INT TERM

# 读取输入：空格/回车 = 空值；输入 delete = 卸载
ask() {
  local ans
  read -r -p "$1" ans </dev/tty
  ans="${ans#"${ans%%[![:space:]]*}"}"; ans="${ans%"${ans##*[![:space:]]}"}"
  if [[ ${ans,,} == delete ]]; then uninstall; exit 0; fi
  REPLY=$ans
}

# ---------- 依赖 ----------
install_deps() {
  local need=() p
  command -v curl    >/dev/null || need+=(curl)
  command -v openssl >/dev/null || need+=(openssl)
  command -v python3 >/dev/null || need+=(python3)
  command -v tar     >/dev/null || need+=(tar)
  command -v ss      >/dev/null || { if command -v apk >/dev/null || command -v apt-get >/dev/null; then need+=(iproute2); else need+=(iproute); fi; }
  [[ ${#need[@]} -eq 0 ]] && return 0
  info "缺少依赖: ${need[*]}"
  if command -v apk >/dev/null; then
    apk add --no-cache "${need[@]}" ca-certificates
  elif command -v apt-get >/dev/null; then
    apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${need[@]}" ca-certificates
  elif command -v dnf >/dev/null; then dnf install -y -q "${need[@]}" ca-certificates
  elif command -v yum >/dev/null; then yum install -y -q "${need[@]}" ca-certificates
  else die "不支持的包管理器"; fi
  for p in "${need[@]}"; do echo "$p" >> "$DIR/pkgs"; done
}

install_bins() {
  local arch url
  case $(uname -m) in
    x86_64) arch=amd64 ;;
    aarch64|arm64) arch=arm64 ;;
    *) die "仅支持 amd64 / arm64" ;;
  esac
  info "下载 sing-box..."
  local libc=""; [[ -f /etc/alpine-release ]] && libc=-musl
  url=$(curl -fsSL https://api.github.com/repos/SagerNet/sing-box/releases/latest |
        ARCH=$arch LIBC=$libc python3 -c '
import os,sys,json
r=json.load(sys.stdin); v=r["tag_name"].lstrip("v")
a={x["name"]:x["browser_download_url"] for x in r["assets"]}
base="sing-box-%s-linux-%s" % (v, os.environ["ARCH"])
print(a.get(base+os.environ["LIBC"]+".tar.gz") or a[base+".tar.gz"])')
  curl -fL --progress-bar -o "$DIR/sb.tgz" "$url"
  tar -xzf "$DIR/sb.tgz" -C "$BIN" --strip-components=1
  rm -f "$DIR/sb.tgz"
  info "下载 cloudflared..."
  curl -fL --progress-bar -o "$BIN/cloudflared" \
    "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-$arch"
  chmod 755 "$BIN/sing-box" "$BIN/cloudflared"
}

# ---------- 上游链接解析 ----------
parse_link() {   # 成功时写入 $DIR/upstream.json
  LINK="$1" OUT="$DIR/upstream.json" python3 <<'PY'
import os, sys, json, base64, urllib.request
from urllib.parse import urlsplit, parse_qs, unquote

def b64(s):
    s = s.strip().replace('-', '+').replace('_', '/')
    return base64.b64decode(s + '=' * (-len(s) % 4)).decode()

def vless(link):
    u = urlsplit(link)
    q = {k: v[0] for k, v in parse_qs(u.query).items()}
    o = {"type": "vless", "tag": "proxy", "server": u.hostname,
         "server_port": u.port, "uuid": unquote(u.username)}
    if q.get("flow"): o["flow"] = q["flow"]
    sec = q.get("security", "none")
    if sec in ("tls", "reality"):
        tls = {"enabled": True, "server_name": q.get("sni") or u.hostname}
        if q.get("alpn"): tls["alpn"] = q["alpn"].split(",")
        if q.get("allowInsecure") == "1" or q.get("insecure") == "1":
            tls["insecure"] = True
        if q.get("fp") or sec == "reality":
            tls["utls"] = {"enabled": True, "fingerprint": q.get("fp") or "chrome"}
        if sec == "reality":
            tls["reality"] = {"enabled": True, "public_key": q["pbk"],
                              "short_id": q.get("sid", "")}
        o["tls"] = tls
    t = q.get("type", "tcp")
    if t == "ws":
        o["transport"] = {"type": "ws", "path": q.get("path", "/")}
        if q.get("host"): o["transport"]["headers"] = {"Host": q["host"]}
    elif t == "grpc":
        o["transport"] = {"type": "grpc", "service_name": q.get("serviceName", "")}
    elif t == "httpupgrade":
        o["transport"] = {"type": "httpupgrade", "path": q.get("path", "/"),
                          "host": q.get("host", "")}
    elif t not in ("tcp", "raw"):
        raise ValueError("sing-box 不支持的传输方式: " + t)
    return o

def tls_of(host, sni=None, insecure=False, alpn=None, fp=None):
    t = {"enabled": True, "server_name": sni or host}
    if insecure: t["insecure"] = True
    if alpn: t["alpn"] = alpn.split(",")
    if fp: t["utls"] = {"enabled": True, "fingerprint": fp}
    return t

def vmess(link):
    c = json.loads(b64(link[8:].split("#")[0]))
    o = {"type": "vmess", "tag": "proxy", "server": c["add"], "server_port": int(c["port"]),
         "uuid": c["id"], "security": c.get("scy") or "auto",
         "alter_id": int(c.get("aid") or 0)}
    if c.get("tls") == "tls":
        o["tls"] = tls_of(c["add"], c.get("sni") or c.get("host"),
                          alpn=c.get("alpn"), fp=c.get("fp"))
    net, path, host = c.get("net") or "tcp", c.get("path") or "/", c.get("host") or ""
    if net == "ws":
        o["transport"] = {"type": "ws", "path": path}
        if host: o["transport"]["headers"] = {"Host": host}
    elif net == "grpc":
        o["transport"] = {"type": "grpc", "service_name": c.get("path", "")}
    elif net == "httpupgrade":
        o["transport"] = {"type": "httpupgrade", "path": path, "host": host}
    elif net == "h2" or (net == "tcp" and c.get("type") == "http"):
        o["transport"] = {"type": "http", "path": path}
        if host: o["transport"]["host"] = host.split(",")
    elif net != "tcp":
        raise ValueError("sing-box 不支持的传输方式: " + net)
    return o

def anytls(link):
    u = urlsplit(link)
    q = {k: v[0] for k, v in parse_qs(u.query).items()}
    return {"type": "anytls", "tag": "proxy", "server": u.hostname,
            "server_port": u.port or 443, "password": unquote(u.username),
            "tls": tls_of(u.hostname, q.get("sni"),
                          q.get("insecure") == "1" or q.get("allowInsecure") == "1",
                          q.get("alpn"), q.get("fp"))}

def https_proxy(link):
    u = urlsplit(link)
    o = {"type": "http", "tag": "proxy", "server": u.hostname,
         "server_port": u.port or 443, "tls": tls_of(u.hostname)}
    if u.username:
        o["username"], o["password"] = unquote(u.username), unquote(u.password or "")
    return o

def is_https_proxy(link):   # 带账号，或只有 主机:端口 → 代理节点；否则是订阅地址
    u = urlsplit(link)
    return u.scheme == "https" and bool(
        u.username or (u.port and u.path in ("", "/") and not u.query))

def ss(link):
    body = link[5:].split("#")[0]
    if "@" not in body:                       # 旧格式：整体 base64
        main, _, query = body.partition("?")
        body = b64(main.rstrip("/")) + ("?" + query if query else "")
    userinfo, rest = body.rsplit("@", 1)
    userinfo = unquote(userinfo)
    if ":" not in userinfo: userinfo = b64(userinfo)
    method, password = userinfo.split(":", 1)
    u = urlsplit("ss://x@" + rest)
    o = {"type": "shadowsocks", "tag": "proxy", "server": u.hostname,
         "server_port": u.port, "method": method, "password": password}
    plugin = parse_qs(u.query).get("plugin")
    if plugin:
        name, _, opts = plugin[0].partition(";")
        name = "obfs-local" if name == "simple-obfs" else name
        o["plugin"], o["plugin_opts"] = name, opts
    return o

try:
    link = os.environ["LINK"]
    if link.startswith(("http://", "https://")) and not is_https_proxy(link):   # 订阅地址：取第一个可用节点
        req = urllib.request.Request(link, headers={"User-Agent": "v2rayN"})
        text = urllib.request.urlopen(req, timeout=20).read().decode()
        if "://" not in text: text = b64("".join(text.split()))
        nodes = [l.strip() for l in text.splitlines()
                 if l.strip().startswith(("vless://", "ss://", "vmess://", "anytls://"))]
        if not nodes: raise ValueError("订阅里没有支持的节点")
        link = nodes[0]
    if link.startswith("vless://"): out = vless(link)
    elif link.startswith("ss://"): out = ss(link)
    elif link.startswith("vmess://"): out = vmess(link)
    elif link.startswith("anytls://"): out = anytls(link)
    elif is_https_proxy(link): out = https_proxy(link)
    else: raise ValueError("只支持 vless/ss/vmess/anytls/https 节点或订阅地址")
    if not out["server"] or not out["server_port"]: raise ValueError("缺少地址或端口")
    json.dump(out, open(os.environ["OUT"], "w"))
except Exception as e:
    print("链接解析失败:", e, file=sys.stderr); sys.exit(1)
PY
}

port_free() {   # $1=tcp|udp  $2=端口
  local flag=-lnt; [[ $1 == udp ]] && flag=-lnu
  ! ss -H $flag | awk '{print $4}' | grep -qE ":$2\$"
}

ask_port() {    # $1=提示  $2=tcp|udp
  local p
  while true; do
    ask "$1 (回车随机): "
    p=${REPLY:-$((RANDOM % 40000 + 20000))}
    [[ $p =~ ^[1-9][0-9]{0,4}$ ]] && ((p <= 65535)) || { warn "端口无效"; continue; }
    port_free "$2" "$p" || { warn "端口 $p 已被占用"; continue; }
    PORT=$p; info "$1: $p"; return
  done
}

open_port() {   # $1=端口  $2=tcp|udp
  local r="$1/$2" out
  if command -v ufw >/dev/null && ufw status | grep -q "Status: active"; then
    out=$(ufw allow "$r")
    [[ $out == *Skipping* ]] || echo "ufw $r" >> "$DIR/fw"
  elif command -v firewall-cmd >/dev/null && firewall-cmd --state >/dev/null 2>&1; then
    if ! firewall-cmd --query-port="$r" >/dev/null 2>&1; then
      echo "firewalld $r" >> "$DIR/fw"
      firewall-cmd --add-port="$r" >/dev/null
      firewall-cmd --permanent --add-port="$r" >/dev/null
    fi
  fi
}

# ---------- 显示链接 ----------
show() {
  [[ -f $DIR/env ]] || die "尚未安装"
  # shellcheck disable=SC1091
  source "$DIR/env"
  local host="" i
  for i in $(seq 30); do
    host=$(grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' "$DIR/argo.log" 2>/dev/null |
           grep -v '//api\.' | tail -n1 | sed 's#https://##') || true
    [[ -n $host ]] && break
    sleep 1
  done

  echo; echo "================ 节点链接 ================"
  echo; echo "hysteria2://$HY2_PASS@$IP:$HY2_PORT/?sni=bing.com&insecure=1#sbx-hy2"
  echo; echo "vless://$UUID@$IP:$VL_PORT?encryption=none&flow=xtls-rprx-vision&security=reality&sni=$SNI&fp=chrome&pbk=$PUB&sid=$SID&type=tcp#sbx-reality"
  echo
  if [[ -n $host ]]; then
    HOST=$host UUID=$UUID WSPATH=$WSPATH python3 <<'PY'
import os, json, base64
h = os.environ["HOST"]
c = {"v": "2", "ps": "sbx-argo", "add": h, "port": "443", "id": os.environ["UUID"],
     "aid": "0", "scy": "auto", "net": "ws", "type": "none", "host": h,
     "path": os.environ["WSPATH"], "tls": "tls", "sni": h}
print("vmess://" + base64.b64encode(json.dumps(c).encode()).decode())
PY
  else
    warn "暂未拿到 Argo 域名，稍后执行 sbx show；日志: $DIR/argo.log"
  fi
  echo; echo "=========================================="
}

# ---------- 安装 ----------
install() {
  [[ -e $CMD ]] && ! grep -q '^# sbx:' "$CMD" && die "$CMD 已被其他程序占用"
  [[ -e $DIR || -e $UNITS/sbx.service || -e $UNITS/sbx-argo.service || -e /etc/init.d/sbx || -e /etc/init.d/sbx-argo ]] &&
    die "$DIR 或同名服务已存在且非本脚本创建，已停止"

  local os
  os=$(. /etc/os-release 2>/dev/null && echo "$PRETTY_NAME") || os=未知
  info "检测到系统: $os | 架构: $(uname -m) | 服务管理: $INIT"
  [[ $INIT == none ]] && warn "没有 systemd/OpenRC：将以后台进程运行，重启后不会自启"
  ask "输入 y 允许自动下载安装必备依赖: "
  [[ ${REPLY,,} == y ]] || { info "已取消，未做任何改动"; return 0; }
  INSTALLING=1
  mkdir -p "$BIN"; touch "$DIR/.sbx"
  install_deps
  if [[ -f ${BASH_SOURCE[0]:-} ]]; then
    cp "${BASH_SOURCE[0]}" "$CMD"
  else   # 在线运行时重新下载一份，作为 sbx 命令
    curl -fsSL "$RAW_URL" -o "$CMD" || die "下载失败，请检查 RAW_URL: $RAW_URL"
    grep -q '^# sbx:' "$CMD" || { rm -f "$CMD"; die "下载到的不是本脚本"; }
  fi
  chmod 755 "$CMD"
  install_bins

  while true; do
    ask "请输入中转链接 vless/ss/vmess/anytls/https 或订阅地址 (空格或回车跳过): "
    [[ -z $REPLY ]] && { info "跳过，服务器直连出站"; break; }
    parse_link "$REPLY" && break
  done

  ask_port "Hysteria2 端口 (UDP)" udp; HY2_PORT=$PORT
  ask_port "VLESS-Reality 端口 (TCP)" tcp; VL_PORT=$PORT
  while true; do
    ask "VLESS-Reality SNI (空格或回车默认 a-trust.at): "
    SNI=${REPLY:-a-trust.at}
    [[ $SNI =~ ^[A-Za-z0-9.-]+$ ]] && break
    warn "域名格式不对"
  done
  timeout 10 openssl s_client -connect "$SNI:443" -servername "$SNI" -tls1_3 </dev/null >/dev/null 2>&1 ||
    warn "无法确认 $SNI 支持 TLS 1.3，若 Reality 连不上请换 SNI"

  local ARGO_PORT=$VL_PORT
  while [[ $ARGO_PORT == "$VL_PORT" ]] || ! port_free tcp "$ARGO_PORT"; do
    ARGO_PORT=$((RANDOM % 20000 + 30000))
  done

  local sb=$BIN/sing-box keys
  UUID=$($sb generate uuid)
  HY2_PASS=$($sb generate rand --hex 16)
  SID=$($sb generate rand --hex 8)
  WSPATH=/$($sb generate rand --hex 6)
  keys=$($sb generate reality-keypair)
  PRIV=$(awk '/PrivateKey/{print $2}' <<<"$keys")
  PUB=$(awk '/PublicKey/{print $2}' <<<"$keys")
  IP=$(curl -4fsS --max-time 10 https://api.ipify.org || true)
  if [[ -z $IP ]]; then IP="[$(curl -6fsS --max-time 10 https://api64.ipify.org)]"; fi

  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3650 \
    -keyout "$DIR/key.pem" -out "$DIR/cert.pem" -subj "/CN=bing.com" 2>/dev/null

  DIR=$DIR UUID=$UUID HY2_PASS=$HY2_PASS SID=$SID WSPATH=$WSPATH PRIV=$PRIV SNI=$SNI \
  HY2_PORT=$HY2_PORT VL_PORT=$VL_PORT ARGO_PORT=$ARGO_PORT python3 <<'PY'
import os, json
e = os.environ; d = e["DIR"]
cfg = {
  "log": {"level": "warn", "timestamp": True, "output": d + "/sb.log"},
  "dns": {"servers": [{"type": "local", "tag": "local"}]},
  "inbounds": [
    {"type": "hysteria2", "tag": "hy2", "listen": "::", "listen_port": int(e["HY2_PORT"]),
     "users": [{"password": e["HY2_PASS"]}],
     "tls": {"enabled": True, "alpn": ["h3"],
             "certificate_path": d + "/cert.pem", "key_path": d + "/key.pem"}},
    {"type": "vless", "tag": "reality", "listen": "::", "listen_port": int(e["VL_PORT"]),
     "users": [{"uuid": e["UUID"], "flow": "xtls-rprx-vision"}],
     "tls": {"enabled": True, "server_name": e["SNI"],
             "reality": {"enabled": True,
                         "handshake": {"server": e["SNI"], "server_port": 443},
                         "private_key": e["PRIV"], "short_id": [e["SID"]]}}},
    {"type": "vmess", "tag": "argo", "listen": "127.0.0.1", "listen_port": int(e["ARGO_PORT"]),
     "users": [{"uuid": e["UUID"]}],
     "transport": {"type": "ws", "path": e["WSPATH"]}}
  ],
  "outbounds": [{"type": "direct", "tag": "direct"}],
  "route": {"rules": [{"ip_is_private": True, "action": "reject"}],
            "final": "direct", "default_domain_resolver": "local"}
}
up = d + "/upstream.json"
if os.path.exists(up):
    cfg["outbounds"].append(json.load(open(up)))
    cfg["route"]["final"] = "proxy"
json.dump(cfg, open(d + "/config.json", "w"), indent=2)
PY
  $sb check -c "$DIR/config.json" || die "配置校验失败"

  printf '%s=%q\n' IP "$IP" UUID "$UUID" HY2_PASS "$HY2_PASS" HY2_PORT "$HY2_PORT" \
    VL_PORT "$VL_PORT" SNI "$SNI" PUB "$PUB" SID "$SID" WSPATH "$WSPATH" > "$DIR/env"

  : > "$DIR/cf.yml"
  open_port "$HY2_PORT" udp
  open_port "$VL_PORT" tcp
  add_service sbx "$BIN/sing-box" run -c "$DIR/config.json"
  add_service sbx-argo "$BIN/cloudflared" tunnel --config "$DIR/cf.yml" --no-autoupdate \
    --logfile "$DIR/argo.log" --url "http://127.0.0.1:$ARGO_PORT"
  sleep 3
  if port_free tcp "$VL_PORT"; then
    tail -n 20 "$DIR/sb.log" 2>/dev/null || true
    die "sing-box 启动失败"
  fi

  INSTALLING=0
  show
  info "查看链接: sbx show    卸载: sbx delete"
  warn "云服务商安全组需另行放行 UDP $HY2_PORT 和 TCP $VL_PORT"
}

# ---------- 入口 ----------
[[ $EUID -eq 0 ]] || die "请用 root 运行"

case "${1:-}" in
  delete) uninstall ;;
  show) show ;;
  "")
    if [[ -f $DIR/.sbx ]]; then
      ask "已安装。回车查看链接，输入 delete 卸载: "
      show
    else
      install
    fi ;;
  *) die "用法: sbx [show|delete]" ;;
esac
