#!/bin/sh
# renewcert.sh 离线测试：重建 PKI 后无论 tls-crypt 密钥是否生成成功，
# 都必须执行服务重启——否则证书已轮换、进程还跑旧证书，用户无从察觉。
# 运行：sh .github/tests/test-renewcert.sh
set -u

cd "$(dirname "$0")/../.."
SRC=root/etc/openvpn/renewcert.sh
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

FAILED=0
pass() { echo "  PASS: $1"; }
fail() { echo "  FAIL: $1"; FAILED=1; }

mkdir -p "$TMP/bin" "$TMP/easy-rsa/pki/issued" "$TMP/easy-rsa/pki/private"
RESTART_MARK="$TMP/restarted"
rm -f "$RESTART_MARK"

# 假 easyrsa：只负责把 renewcert.sh 后面要 cp 的文件造出来
cat > "$TMP/bin/easyrsa" <<'EASYRSA'
#!/bin/sh
# renewcert.sh 以 `easyrsa --batch <cmd>` 调用，跳过 --batch 参数
[ "$1" = "--batch" ] && shift
case "$1" in
init-pki)
	mkdir -p "$EASYRSA_PKI/issued" "$EASYRSA_PKI/private"
	;;
gen-dh) printf 'dummy-dh\n' > "$EASYRSA_PKI/dh.pem" ;;
build-ca) printf 'dummy-ca\n' > "$EASYRSA_PKI/ca.crt" ;;
build-server-full) printf 'dummy-server\n' > "$EASYRSA_PKI/issued/server.crt"
	printf 'dummy-server-key\n' > "$EASYRSA_PKI/private/server.key" ;;
build-client-full) printf 'dummy-client\n' > "$EASYRSA_PKI/issued/client1.crt"
	printf 'dummy-client-key\n' > "$EASYRSA_PKI/private/client1.key" ;;
esac
EASYRSA
chmod 0755 "$TMP/bin/easyrsa"

# 假 openvpn：FAKE_GENKEY_FAIL=1 时让 --genkey 失败（模拟磁盘满/二进制缺失）
cat > "$TMP/bin/openvpn" <<GENKEY
#!/bin/sh
[ "\${FAKE_GENKEY_FAIL:-0}" = "1" ] && exit 1
printf '%s\n' "dummy-tls-crypt-key" > "\$3"
GENKEY
chmod 0755 "$TMP/bin/openvpn"

# 假 init 脚本：被调用即留下标记
cat > "$TMP/bin/init-openvpn-server" <<'INIT'
#!/bin/sh
echo "$1" >> "$RESTART_MARK"
INIT
chmod 0755 "$TMP/bin/init-openvpn-server"

# 把绝对路径重定向到临时目录，避免碰真实 PKI / easy-rsa / 服务
sed -e "s|/etc/easy-rsa|$TMP/easy-rsa|g" \
    -e "s|/etc/openvpn|$TMP/openvpn|g" \
    -e "s|/etc/init.d/openvpn-server|$TMP/bin/init-openvpn-server|g" \
    "$SRC" > "$TMP/renewcert.sh"
chmod 0755 "$TMP/renewcert.sh"

run_renew() {
	rm -f "$RESTART_MARK"
	PATH="$TMP/bin:$PATH" RESTART_MARK="$RESTART_MARK" sh "$TMP/renewcert.sh" >/dev/null 2>&1
	echo $?
}

echo "== 正常路径：密钥生成成功，服务必须重启 =="
rc=$(run_renew)
[ "$rc" = "0" ] && pass "renewcert 正常结束（rc=0）" || fail "renewcert 异常结束（rc=${rc}）"
if [ -s "$RESTART_MARK" ]; then
	pass "服务被重启"
else
	fail "证书已重建但服务未重启"
fi
if [ -s "$TMP/openvpn/pki/tc.key" ]; then
	pass "tc.key 已生成"
else
	fail "tc.key 未生成"
fi

echo "== 密钥生成失败：证书已轮换，仍必须重启服务 =="
rc=$(FAKE_GENKEY_FAIL=1 run_renew)
if [ -s "$RESTART_MARK" ]; then
	pass "密钥生成失败时仍重启服务"
else
	fail "密钥生成失败时跳过重启（进程继续使用旧证书）"
fi

if [ "$FAILED" = "1" ]; then
	echo "结果：存在失败项"
	exit 1
fi
echo "结果：全部通过"
