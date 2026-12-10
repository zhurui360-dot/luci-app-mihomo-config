#!/bin/sh
# 纯函数级测试：把 asset_candidates / describe_arch 从 mihomo-kernel.sh 抠出来跑矩阵
# 用法: sh tools/arm_matrix_test.sh [/path/to/mihomo-kernel.sh]

HERE=$(cd "$(dirname "$0")" && pwd)
for guess in \
	"$HERE/../files/usr/bin/mihomo-kernel.sh" \
	"$HERE/luci-app-mihomo-config/files/usr/bin/mihomo-kernel.sh" \
	"$PWD/luci-app-mihomo-config/files/usr/bin/mihomo-kernel.sh"
do
	[ -f "$guess" ] && { DEF="$guess"; break; }
done
SRC="${1:-$DEF}"
[ -f "$SRC" ] || { echo "找不到 mihomo-kernel.sh，请显式传路径"; exit 1; }

# 只取函数段（从 detect_arch 到 describe_arch 结束），不执行入口
sed -n '/^detect_arch()/,/^describe_arch()/p' "$SRC" | sed '$d' > /tmp/.fn1.$$
sed -n '/^describe_arch()/,/^}/p' "$SRC" >> /tmp/.fn1.$$

# 覆盖真实环境探测函数，纯测映射表
cat > /tmp/.fn2.$$ <<'EOF'
armfp_class() { echo "${FAKE_FP:-hard}"; }
detect_arch() { echo "$FAKE_ARCH"; }
EOF

cat /tmp/.fn1.$$ /tmp/.fn2.$$ > /tmp/.mtest.$$
. /tmp/.mtest.$$

PASS=0; FAIL=0
chk() { # chk <arch> <期望候选串> <fp>
	FAKE_ARCH="$1"; FAKE_FP="${3:-hard}"
	got=$(asset_candidates "$1")
	desc=$(describe_arch "$1")
	if [ "$got" = "$2" ]; then
		PASS=$((PASS+1)); mark="ok  "
	else
		FAIL=$((FAIL+1)); mark="FAIL"
	fi
	printf '%s %-34s %-52s | %s\n' "$mark" "$1" "$got" "$desc"
	if [ "$got" != "$2" ]; then printf '      期望: %s\n' "$2"; fi
}

echo "=== x86 ==="
chk x86_64          "linux-amd64-v1 linux-amd64-v2 linux-amd64-compatible linux-amd64"
chk i386            "linux-386"

echo "=== ARM64 ==="
chk aarch64_generic          "linux-arm64"
chk aarch64_cortex-a53       "linux-arm64"
chk aarch64_cortex-a72       "linux-arm64"

echo "=== ARMv7 硬浮点 ==="
chk arm_cortex-a7_neon-vfpv4 "linux-armv7 linux-armv6"
chk arm_cortex-a7            "linux-armv7 linux-armv6"
chk arm_cortex-a9_vfpv3-d16  "linux-armv7 linux-armv6"
chk arm_cortex-a15_neon-vfpv4 "linux-armv7 linux-armv6"
chk arm_cortex-a5_vfpv4      "linux-armv7 linux-armv6"

echo "=== ARMv7 32 位用户空间跑在 64 位核上 ==="
chk arm_cortex-a53_neon-vfpv4 "linux-armv7 linux-armv6"
chk arm_neon_quad            "linux-armv7 linux-armv6"

echo "=== ARMv7 软浮点（应退 armv6）==="
chk arm_cortex-a7            "linux-armv6 linux-armv7 linux-armv5" soft
chk arm_cortex-a9            "linux-armv6 linux-armv7 linux-armv5" soft

echo "=== ARMv6 / 老平台 ==="
chk arm_arm1176jzf-s_vfp     "linux-armv6 linux-armv5"
chk arm_arm1176jzf-s         "linux-armv6 linux-armv5"
chk arm_arm926ejs            "linux-armv6 linux-armv5"
chk arm_xscale               "linux-armv6 linux-armv5"
chk arm_armeb                "linux-armv6 linux-armv5"

echo "=== 兜底 arm_* ==="
chk arm_fa526                "linux-armv7 linux-armv6"
chk arm_920t                 "linux-armv6 linux-armv5" soft

echo "=== MIPS / 其他 ==="
chk mipsel_24kc "linux-mipsle-softfloat linux-mipsle-hardfloat"
chk mips_24kc   "linux-mips-softfloat linux-mips-hardfloat"
chk mips64el_octeon "linux-mips64le"
chk riscv64_riscv64 "linux-riscv64"
chk loongarch64_generic "linux-loong64-abi1 linux-loong64-abi2"

echo
echo "PASS=$PASS FAIL=$FAIL"
rm -f /tmp/.fn1.$$ /tmp/.fn2.$$ /tmp/.mtest.$$
[ "$FAIL" = "0" ] || exit 1