#!/usr/bin/env bash
# ============================================================
# ZWRT G7615 V1 插件/补丁接入
#   1) DTS 打开 PCIe/WOE（让 MT7916 无线可用，本机型核心修复）
#   2) honk（eBPF 透明代理，作者 kenzok8 官方源）
#   3) OAF 应用过滤（destan19 官方源，含 Linux7.3/GCC14 编译补丁）
#   4) MaoFan 主题（huladabang 官方源，4 包全装）
# 加速驱动（NPU/AES/BTTL SEC/SQM/PON/无线卸载）随 ZWRT 源码默认 +
# .config 显式选中，不在此脚本处理。
# 用法：ZWRT-G7615V1-plugins.sh <ZWRT源码目录>
# ============================================================
set -euo pipefail

OWRT_ROOT="${1:?usage: ZWRT-G7615V1-plugins.sh <zwrt-root>}"
cd "$OWRT_ROOT"

# ------------------------------------------------------------
# 1) DTS：打开 PCIe 0/1/2 + MSI 0/1/2 + WOE
# 下游 G7615 原厂 DTS 为"冷启动避让"把 PCIe/WOE 全 disabled（约 60%
# 冷启动会挂在 15200000.pcie probe），代价是 MT7916 无线完全不可用。
# 用户要求无线必须可用，故显式打开。风险：冷启动可能偶发卡死，已用
# initramfs 内存镜像验证流程兜底，不动 Flash 即可回退。
# 用 sed 按"节点段内 status"精确替换，不依赖行号（云端 clone 最新版行号会变）。
# ------------------------------------------------------------
echo "=== G7615V1: 打 DTS 补丁，打开 PCIe/WOE（无线必需）==="
DTS="target/linux/zte/files/arch/arm64/boot/dts/zte/zx279132-zte-g7615.dts"
[ -f "$DTS" ] || { echo "ERROR: 未找到 G7615 DTS: $DTS（上游结构变了，需人工复核）"; exit 1; }

# 用 python 做"节点块内 status"替换，避免误伤 leds/keys 里的 disabled
python3 - "$DTS" <<'PYEOF'
import re, sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
# 需要打开的节点：msi0..2, pcie0..2, woe
nodes = ["msi0", "msi1", "msi2", "pcie0", "pcie1", "pcie2", "woe"]
for n in nodes:
    # 匹配 &node { ... }; 整段，段内把 status = "disabled" 换成 "okay"
    pat = re.compile(r'(&' + re.escape(n) + r'\s*\{)(.*?)(\};)', re.S)
    m = pat.search(s)
    if not m:
        print(f"WARN: 未找到节点 &{n}，跳过")
        continue
    body = m.group(2)
    if 'status = "disabled"' in body:
        body2 = body.replace('status = "disabled"', 'status = "okay"', 1)
        s = s[:m.start(2)] + body2 + s[m.end(2):]
        print(f"OK: &{n} disabled -> okay")
    elif 'status = "okay"' in body:
        print(f"OK: &{n} 已是 okay")
    else:
        # 没有 status 行则补一行（woe 段有 memory-region，加在 status 位置）
        print(f"WARN: &{n} 段内无 status 行，需人工确认")
open(p, "w", encoding="utf-8").write(s)
# 校验：这 7 个节点都不能再是 disabled
s2 = open(p, encoding="utf-8").read()
bad = []
for n in nodes:
    m = re.search(r'&' + re.escape(n) + r'\s*\{(.*?)\};', s2, re.S)
    if m and 'status = "disabled"' in m.group(1):
        bad.append(n)
assert not bad, f"以下节点仍为 disabled: {bad}"
print("PASS: PCIe/MSI/WOE 全部打开")
PYEOF

# 更新 DTS 顶部注释，说明已被本构建改写，避免误导后来人
sed -i 's#cold-boot PCIe PHY/clock handoff on ZX279132 intermittently hangs the AXI#NOTE: re-enabled by G7615V1 build for MT7916 Wi-Fi (cold-boot risk accepted). Original note: cold-boot PCIe PHY/clock handoff on ZX279132 intermittently hangs the AXI#' "$DTS" 2>/dev/null || :
echo "OK: DTS 补丁完成"

# ------------------------------------------------------------
# 2) 修正 apk 软件源（vsean 302 跳板间歇截断，沿用作者其它机型验证过的修法）
# ------------------------------------------------------------
echo "=== G7615V1: apk 软件源改官方直连 ==="
UCI_DEF="package/emortal/default-settings/files/99-default-settings-chinese"
if [ -f "$UCI_DEF" ]; then
  sed -i 's#https://mirrors.vsean.net/openwrt#https://downloads.immortalwrt.org#g' "$UCI_DEF"
  echo "OK: apk 源改为 downloads.immortalwrt.org"
else
  echo "WARN: 未找到 $UCI_DEF，跳过"
fi

# ------------------------------------------------------------
# 3) hostname 名牌（避免左上角显示 ImmortalWrt）
# ------------------------------------------------------------
echo "=== G7615V1: hostname 名牌 ==="
CFG_GEN="package/base-files/files/bin/config_generate"
if [ -f "$CFG_GEN" ]; then
  sed -i "s/\.hostname='ImmortalWrt'/.hostname='G7615V1'/" "$CFG_GEN"
  grep -q "hostname='G7615V1'" "$CFG_GEN" && echo "OK: hostname=G7615V1" || echo "WARN: hostname 替换未命中"
fi

# ------------------------------------------------------------
# 4) honk（eBPF 透明代理 + LuCI，kenzok8 官方源）
# ------------------------------------------------------------
echo "=== G7615V1: honk feed（kenzok8 官方）==="
grep -q '^src-git honk ' feeds.conf || echo "src-git honk https://github.com/kenzok8/openwrt-honk.git" >> feeds.conf
./scripts/feeds update honk
./scripts/feeds install -p honk honk luci-app-honk 2>/dev/null || ./scripts/feeds install luci-app-honk
echo "OK: honk feed 就位"

# ------------------------------------------------------------
# 5) OAF（destan19 官方源 + Linux7.3/GCC14 全套编译补丁）
# 以下补丁逐条来自 F7005MV3 真机编译踩坑记录，勿删。
# ------------------------------------------------------------
echo "=== G7615V1: OAF（destan19 官方 + 编译补丁）==="
OAF_DIR="package/OpenAppFilter"
rm -rf "$OAF_DIR"
git clone --depth=1 --single-branch --branch master https://github.com/destan19/OpenAppFilter.git "$OAF_DIR"
echo "OAF commit: $(git -C "$OAF_DIR" rev-parse --short HEAD)"

# fix1: fwx_main.c 缺 <linux/string.h>（GCC14 隐式声明）
for src in oaf/src/fwx_main.c; do
  [ -f "$OAF_DIR/$src" ] || continue
  grep -q '#include <linux/string.h>' "$OAF_DIR/$src" || \
    sed -i '0,/^#include /{/^#include /i #include <linux/string.h>
}' "$OAF_DIR/$src"
  grep -q '#include <linux/string.h>' "$OAF_DIR/$src" || echo "WARN: string.h 补丁未命中（继续）"
done
# fix2: 内核模块 KCFLAGS 允许隐式声明；用户态 Makefile -Werror 降级
OAF_KMK="$OAF_DIR/oaf/Makefile"
if [ -f "$OAF_KMK" ]; then
  grep -q -- '-Wno-error=implicit-function-declaration' "$OAF_KMK" || \
    sed -i 's/^KCFLAGS := /KCFLAGS := -Wno-error=implicit-function-declaration \\\n           /' "$OAF_KMK"
fi
APPFILTER_MK="$OAF_DIR/open-app-filter/Makefile"
if [ -f "$APPFILTER_MK" ]; then
  sed -i 's/-Werror=implicit-function-declaration/-Wno-error=implicit-function-declaration/g' "$APPFILTER_MK"
fi
# fix3: NF_IP_PRI_* -> NF_IP6_PRI_*（Linux 6.12+ 删除旧枚举）
for src in oaf/src/fwx_client.c oaf/src/fwx_main.c; do
  [ -f "$OAF_DIR/$src" ] || continue
  sed -i 's/NF_IP_PRI_FIRST/NF_IP6_PRI_FIRST/g; s/NF_IP_PRI_LAST/NF_IP6_PRI_LAST/g; s/NF_IP_PRI_CONNTRACK/NF_IP6_PRI_CONNTRACK/g' "$OAF_DIR/$src"
done
# fix4: strncpy 未被内核导出 → 注入自包含 inline oaf_strncpy 并替换调用
python3 - "$OAF_DIR" <<'PYEOF'
import re, sys, os
oaf_dir = sys.argv[1]
helper = (
    "/* OAF local strncpy: Linux 6.x arm64 no longer exports strncpy symbol; "
    "header skips extern under __HAVE_ARCH_STRNCPY. Self-contained inline. */\n"
    "static inline char *oaf_strncpy(char *dest, const char *src, unsigned long n)\n"
    "{\n\tchar *d = dest;\n\tconst char *s = src;\n"
    "\twhile (n && (*d++ = *s++)) n--;\n\twhile (n--) *d++ = 0;\n\treturn dest;\n}\n"
)
for f in ("oaf/src/fwx_main.c", "oaf/src/fwx_client_fs.c", "oaf/src/fwx_utils.c"):
    p = os.path.join(oaf_dir, f)
    if not os.path.isfile(p):
        continue
    t = open(p, encoding="utf-8").read()
    if "static inline char *oaf_strncpy" not in t:
        m = re.search(r"^#include ", t, re.M)
        pos = m.start() if m else 0
        t = t[:pos] + helper + t[pos:]
    t = re.sub(r"(?<![A-Za-z0-9_])strncpy\(", "oaf_strncpy(", t)
    open(p, "w", encoding="utf-8").write(t)
    print(f"OK: OAF {f} oaf_strncpy 注入完成")
PYEOF
for mk in luci-app-oaf/Makefile oaf/Makefile open-app-filter/Makefile; do
  [ -f "$OAF_DIR/$mk" ] || echo "WARN: OAF 官方包缺失 $mk（继续，该包可能被跳过）"
done
for PKG in open-app-filter luci-app-appfilter; do
  rm -rf "package/feeds/packages/$PKG" "package/feeds/luci/$PKG" 2>/dev/null || :
  find ./feeds/ -maxdepth 4 -type d -name "$PKG" -exec rm -rf {} + 2>/dev/null || :
done
echo "OK: OAF 就位"

# ------------------------------------------------------------
# 6) MaoFan 主题（huladabang 官方源，4 包 + nlbwmon）
# ------------------------------------------------------------
echo "=== G7615V1: MaoFan 主题（huladabang 官方）==="
MF_TMP="./package/_maofan-official"
rm -rf "$MF_TMP"
git clone --depth 1 https://github.com/huladabang/luci-theme-maofan.git "$MF_TMP"
mkdir -p package/maofan
for pkg in maofan-data maofan-stun luci-app-maofan luci-theme-maofan; do
  [ -d "$MF_TMP/packages/$pkg" ] || { echo "WARN: MaoFan 缺包 $pkg，跳过"; continue; }
  rm -rf "package/maofan/$pkg"
  cp -af "$MF_TMP/packages/$pkg" "package/maofan/$pkg"
done
grep -q '^PKG_VERSION:=1' "$MF_TMP/packages/luci-theme-maofan/Makefile" && echo "OK: MaoFan 包就位"
rm -rf "$MF_TMP"
# 清掉 feeds 里可能同名包，避免冲突
for PKG in luci-theme-maofan luci-app-maofan maofan-data maofan-stun; do
  rm -rf "package/feeds/luci/$PKG" 2>/dev/null || :
  find ./feeds/ -maxdepth 4 -type d -name "$PKG" -exec rm -rf {} + 2>/dev/null || :
done

# 设 MaoFan 为默认主题（改 collections Makefile 的默认 theme 依赖）
find feeds/luci/collections -type f -name Makefile \
  -exec sed -i 's/luci-theme-design/luci-theme-maofan/g; s/luci-theme-bootstrap/luci-theme-maofan/g' {} + 2>/dev/null || :
# 同时设 uci 默认 mediaurlbase（config_generate 里）
CFG_GEN="package/base-files/files/bin/config_generate"
if [ -f "$CFG_GEN" ]; then
  sed -i "s#/luci-static/bootstrap#/luci-static/maofan#g; s#/luci-static/design#/luci-static/maofan#g" "$CFG_GEN" 2>/dev/null || :
fi
echo "OK: MaoFan 主题就位并设为默认"

# ------------------------------------------------------------
# 7) mac80211 backports + Linux 7.3 / GCC14 编译修复（无线驱动必需）
# 报错：net/mac80211/trace.h:1805 implicit declaration of 'strncpy'
# 真正原因：内核 Makefile 在 EXTRA_CFLAGS 之后追加 -Werror=implicit-function-declaration，
#           所以单独加 -Wno-error 会被后面的 -Werror 覆盖，日志里仍是 error。
# 正确修法：在 EXTRA_CFLAGS 里强制 -include linux/string.h，让 strncpy 有声明，从根本上消除隐式声明。
# ------------------------------------------------------------
echo "=== G7615V1: mac80211 strncpy forced-include fix（无线必需）==="
M80211_MK="package/kernel/mac80211/Makefile"
if [ -f "$M80211_MK" ]; then
  # 老补丁升级：已有 -Wno-error 但没有强制 include 时补上
  if grep -q -- '-Wno-error=implicit-function-declaration' "$M80211_MK" && \
     ! grep -q -- '-include linux/string.h' "$M80211_MK"; then
    sed -i 's#-Wno-error=implicit-function-declaration #-Wno-error=implicit-function-declaration -include linux/string.h #' "$M80211_MK"
  fi
  # 全新补丁：直接把 -Wno-error + -include 一起注入
  grep -q -- '-Wno-error=implicit-function-declaration' "$M80211_MK" || \
    sed -i 's#EXTRA_CFLAGS="-I$(PKG_BUILD_DIR)/include#EXTRA_CFLAGS="-Wno-error=implicit-function-declaration -Wno-error=incompatible-pointer-types -include linux/string.h -I$(PKG_BUILD_DIR)/include#' "$M80211_MK"
  if grep -q -- '-include linux/string.h' "$M80211_MK"; then
    echo "OK: mac80211 EXTRA_CFLAGS forced-include linux/string.h"
  else
    echo "WARN: mac80211 EXTRA_CFLAGS 强制 include 替换未命中（由内核 KCFLAGS 兜底，继续）"
  fi
else
  echo "WARN: mac80211 Makefile 未找到（feeds 未装？），跳过"
fi

# ---- 根治：内核 kbuild 全局注入 linux/string.h ----
# 上面改 package/kernel/mac80211/Makefile 的 EXTRA_CFLAGS 只作用于 backports 构建系统，
# 但报错的 trace.o 由 linux-7.3.8/scripts/Makefile.build 编译，走内核 KBUILD_CFLAGS，
# EXTRA_CFLAGS 传不进去，所以之前几次全部无效。KCFLAGS 是内核官方支持的环境变量注入点，
# 一定会被追加到 KBUILD_CFLAGS，能从根本上消除 strncpy 隐式声明。
echo "=== G7615V1: kernel KCFLAGS 强制 include linux/string.h（strncpy 根治）==="
KDEFAULT_MK="include/kernel-defaults.mk"
if [ -f "$KDEFAULT_MK" ]; then
  grep -q -- '-include linux/string.h' "$KDEFAULT_MK" || \
    echo 'export KCFLAGS += -include linux/string.h' >> "$KDEFAULT_MK"
  grep -q -- '-include linux/string.h' "$KDEFAULT_MK" && \
    echo "OK: kernel KCFLAGS += -include linux/string.h" || \
    echo "WARN: kernel KCFLAGS 注入未命中（master 可能不需要此补丁，继续）"
else
  echo "WARN: include/kernel-defaults.mk 未找到（master 源码结构不同，跳过此可选补丁）"
fi
# MAC80211_STRNCPY_FIXED
# MAC80211_FORCEINCLUDE_FIXED

echo "=== G7615V1: 全部插件/补丁接入完成 ==="
