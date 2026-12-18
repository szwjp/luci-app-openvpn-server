#!/bin/sh
# 重建整个 PKI（CA + 服务端 + client1 证书）。
# 注意：重建会作废所有已分发的客户端证书，客户端必须重新导入。

set -e

# 非强制且已有证书时直接退出
if [ "$1" != "--force" ] && [ -s /etc/openvpn/pki/server.crt ] && [ -s /etc/openvpn/pki/server.key ]; then
    echo "PKI already exists, skip. Use --force to rebuild."
    exit 0
fi

# 使用 ECC，避免 RSA 密钥生成在 J1900 上耗时
export EASYRSA_PKI="/etc/easy-rsa/pki"
export EASYRSA_VARS_FILE="/etc/easy-rsa/vars-server"
export EASYRSA_CLI="easyrsa --batch"

# 环境变量优先于 vars-server 中的 set_var
export EASYRSA_ALGO="ec"
export EASYRSA_CURVE="secp384r1"

# 可选：备份旧 PKI，避免 init-pki 清空后生成失败导致旧证书丢失
if [ -d "$EASYRSA_PKI" ]; then
    BACKUP="/etc/easy-rsa/pki.bak.$(date +%s)"
    cp -a "$EASYRSA_PKI" "$BACKUP"
    echo "Old PKI backed up to $BACKUP"
fi

# 统一权限
umask 077

# Cleanup
echo -en "yes\nyes\n" | $EASYRSA_CLI init-pki

# Generate DH
# 原实现为 $EASYRSA_CLI gen-dh（等价于 openssl dhparam 2048，搜索安全素数），
# 在 J1900 这类无 AES-NI 的低功耗 CPU 上单次耗时 100~180 秒，占满整个开机时间。
# 改用椭圆曲线参数：ecparam 为毫秒级，且 secp384r1 的前向保密强度（约 192 bit）
# 高于 2048 位有限域 DH（约 112 bit）。
# 生成物仍写入 dh.pem 以保持 UCI 配置中的路径不变；init 脚本据文件头
# "BEGIN EC" 识别为 EC 参数，输出 "dh none" + "ecdh-curve secp384r1"。
( umask 077; openssl ecparam -name secp384r1 -genkey -noout -out "$EASYRSA_PKI/dh.pem" )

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
chmod 600 /etc/openvpn/pki/server.key /etc/openvpn/pki/client1.key /etc/openvpn/pki/dh.pem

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