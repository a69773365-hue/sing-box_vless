# sing-box_vless

一键部署 sing-box：Hysteria2 + VLESS-Reality + VMess-Argo，支持完整卸载。

## 一键安装

用 root 运行：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/a69773365-hue/sing-box_vless/main/sbx.sh)
```

没有 bash/curl 时先安装：

- Alpine：`apk add bash curl`
- Debian/Ubuntu：`apt-get update && apt-get install -y curl`

## 安装步骤

1. 自动检测系统和架构，直接下载安装依赖、sing-box 和 cloudflared
1. 输入 vless/ss/vmess/anytls/https 链接或订阅地址作为中转出口，空格或回车跳过（本机直连）
2. 输入 Hysteria2 端口（UDP），回车随机
3. 输入 VLESS-Reality 端口（TCP），回车随机
4. 输入 Reality SNI，空格或回车默认 `a-trust.at`
5. 自动生成 VMess-Argo，并打印节点链接

## 常用命令

| 命令 | 作用 |
| --- | --- |
| `sbx` 或 `sbx show` | 查看节点链接 |
| `sbx delete` | 卸载 |

安装过程中在任意提示处输入 `delete` 也会卸载。

## 系统要求

- Alpine（OpenRC）、Debian、Ubuntu、CentOS 等
- 没有 systemd/OpenRC 时以后台进程运行，重启后不自启
- amd64 或 arm64
- root 权限

## 注意事项

- 云服务商安全组需手动放行 Hysteria2 的 UDP 端口和 Reality 的 TCP 端口
- Argo 为临时隧道，服务重启后域名会变，用 `sbx show` 获取新链接
- Hysteria2 使用自签证书，客户端不验证服务器身份（`insecure=1`），有中间人攻击风险
- HTTPS 代理中转不支持 UDP
- 订阅地址只取第一个支持的节点，不支持 xhttp
- 卸载会删除脚本的服务、文件和防火墙规则；部分依赖库和系统日志可能残留
- 请遵守当地法律和服务商条款
