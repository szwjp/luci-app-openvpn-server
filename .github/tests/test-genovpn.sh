#!/bin/sh
# genovpn.sh 离线测试：验证客户端 .ovpn 带上 tun-mtu/mssfix/tls-crypt，
# 以及 tls-crypt 开启但密钥缺失时必须失败，而不是生成一份坏配置。
# 另覆盖：升级场景（旧配置没有新选项）必须照常生成配置。
# 运行：sh .github/tests/test-genovpn.sh
set -u

cd "$(dirname "$0")/../.."
SRC=root/etc/openvpn/genovpn.sh
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

FAILED=0
pass() { echo "  PASS: $1"; }
fail() { echo "  FAIL: $1"; FAILED=1; }

mkdir -p "$TMP/pki" "$TMP/bin"
for f in ca.crt client1.crt client1.key; do
	printf 'dummy-%s\n' "$f" > "$TMP/pki/$f"
done
printf 'dummy-tls-crypt-key\n' > "$TMP/pki/tc.key"

# 假 uci：选项来自状态文件（每行 "<option>=<value>"），查不到时返回 1，
# 与真实 uci -q get 一致。早期版本对白名单键一律返回成功，掩盖了
# "旧配置缺新选项 → set -e 直接退出" 的缺陷。
STATE_FILE="$TMP/state"
FAKE_GENOVPN_STATE="$STATE_FILE"
export FAKE_GENOVPN_STATE
cat > "$TMP/bin/uci" <<'UCI'
#!/bin/sh
[ "$1" = "-q" ] && shift
case "$1" in
get)
	# $2 形如 openvpn-server.<section>.<option>
	opt="${2##*.}"
	v=$(grep "^${opt}=" "$FAKE_GENOVPN_STATE" 2>/dev/null | tail -1 | sed 's/^[^=]*=//')
	[ -n "$v" ] || exit 1
	echo "$v"
	;;
show)
	echo "openvpn-server.myvpn.enabled='1'"
	;;
*) exit 1 ;;
esac
UCI
chmod 0755 "$TMP/bin/uci"

set_state() { # $@ = option=value
	: > "$STATE_FILE"
	for kv in "$@"; do printf '%s\n' "$kv" >> "$STATE_FILE"; done
}

# 路径改到临时目录，避免碰真实 PKI 和 /tmp/my.ovpn
sed -e "s|/etc/openvpn/pki|$TMP/pki|g" \
    -e "s|/tmp/my.ovpn|$TMP/my.ovpn|g" \
    "$SRC" > "$TMP/genovpn.sh"
chmod 0755 "$TMP/genovpn.sh"

run_genovpn() {
	rm -f "$TMP/my.ovpn"
	PATH="$TMP/bin:$PATH" sh "$TMP/genovpn.sh" >/dev/null 2>&1
}

BASE="ddns=1.2.3.4 port=1194 proto=tcp-server dev=tun"

echo "== 新配置：tls-crypt 与 MTU/MSS 全部启用 =="
set_state $BASE tls_crypt=1 tun_mtu=1400 mssfix=1360
run_genovpn
rc=$?
[ "$rc" = "0" ] && pass "生成客户端配置成功" || fail "生成客户端配置失败（rc=${rc}）"

for pat in '^tun-mtu 1400$' '^mssfix 1360$' '^<tls-crypt>$' '^dummy-tls-crypt-key$' '^<cert>$'; do
	if grep -q "$pat" "$TMP/my.ovpn" 2>/dev/null; then
		pass "客户端配置包含 $pat"
	else
		fail "客户端配置缺少 $pat"
	fi
done

echo "== 升级场景：旧配置没有 tls_crypt/tun_mtu/mssfix =="
set_state $BASE
run_genovpn
rc=$?
[ "$rc" = "0" ] && pass "缺新选项时仍能生成（rc=0）" || fail "缺新选项时脚本失败（rc=${rc}）"
if [ -f "$TMP/my.ovpn" ]; then
	pass "缺新选项时仍产出 .ovpn"
else
	fail "缺新选项时未产出 .ovpn"
fi
for pat in '^tun-mtu' '^mssfix' '^<tls-crypt>'; do
	if grep -q "$pat" "$TMP/my.ovpn" 2>/dev/null; then
		fail "旧配置不应输出 $pat"
	else
		pass "旧配置不含 $pat"
	fi
done

echo "== tls_crypt=0：不应嵌入 <tls-crypt> =="
set_state $BASE tls_crypt=0
run_genovpn
if grep -q '^<tls-crypt>$' "$TMP/my.ovpn" 2>/dev/null; then
	fail "tls_crypt=0 仍嵌入了 <tls-crypt>"
else
	pass "tls_crypt=0 时不嵌入 <tls-crypt>"
fi

echo "== tls_crypt=true：与 init 的 config_get_bool 口径一致，应启用 =="
set_state $BASE tls_crypt=true
run_genovpn
if grep -q '^<tls-crypt>$' "$TMP/my.ovpn" 2>/dev/null; then
	pass "tls_crypt=true 时嵌入 <tls-crypt>"
else
	fail "tls_crypt=true 时未嵌入 <tls-crypt>（服务端会启用而客户端配置对不上）"
fi

echo "== tls-crypt 密钥缺失：必须失败 =="
set_state $BASE tls_crypt=1
rm -f "$TMP/pki/tc.key"
run_genovpn
rc=$?
[ "$rc" != "0" ] && pass "tls-crypt 密钥缺失时失败" || fail "tls-crypt 密钥缺失时仍成功（不应发生）"

if [ "$FAILED" = "1" ]; then
	echo "结果：存在失败项"
	exit 1
fi
echo "结果：全部通过"
