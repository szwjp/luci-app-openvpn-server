#!/bin/sh
# 重建整个 PKI（CA + 服务端 + client1 证书）。
# 注意：重建会作废所有已分发的客户端证书，客户端必须重新导入。

set -e

export EASYRSA_PKI="/etc/easy-rsa/pki"
export EASYRSA_VARS_FILE="/etc/easy-rsa/vars-server"
export EASYRSA_CLI="easyrsa --batch"

# Cleanup
echo -en "yes\nyes\n" | $EASYRSA_CLI init-pki

# Generate DH
$EASYRSA_CLI gen-dh

# Generate for the CA
$EASYRSA_CLI build-ca nopass

# Generate for the server
$EASYRSA_CLI build-server-full server nopass

# Generate for the client
$EASYRSA_CLI build-client-full client1 nopass

# Copy files
mkdir -p /etc/openvpn/pki
cp /etc/easy-rsa/pki/ca.crt /etc/openvpn/pki/
cp /etc/easy-rsa/pki/dh.pem /etc/openvpn/pki/
cp /etc/easy-rsa/pki/issued/server.crt /etc/openvpn/pki/
cp /etc/easy-rsa/pki/private/server.key /etc/openvpn/pki/
cp /etc/easy-rsa/pki/issued/client1.crt /etc/openvpn/pki/
cp /etc/easy-rsa/pki/private/client1.key /etc/openvpn/pki/
chmod 600 /etc/openvpn/pki/server.key /etc/openvpn/pki/client1.key

# 重建 PKI 会作废所有客户端证书，顺便轮换 tls-crypt 密钥；
# 旧客户端本来就必须重新下载 .ovpn，不会造成额外影响。
# 脚本开了 set -e，生成失败时若直接中断，证书已复制完但下面的 restart 不会执行，
# 结果是 PKI 已轮换、进程还跑旧证书。这里只记日志，不阻断重启；
# 密钥缺失由 init 启动时补生成（失败则拒绝启动，不会静默跑坏）。
( umask 077; openvpn --genkey secret /etc/openvpn/pki/tc.key ) || \
	logger -t openvpn-server "failed to rotate tls-crypt key, init will retry on start" 2>/dev/null || true
chmod 600 /etc/openvpn/pki/tc.key 2>/dev/null || true

# Restart openvpn
/etc/init.d/openvpn-server restart

echo "OpenVPN Cert renew successfully"
