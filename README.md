# ZTE_G7615_CT

基于 [fxfall/ZWRT](https://github.com/fxfall/ZWRT) 云编译中兴 ZXHN G7615（电信版 / ZX279132）ImmortalWrt 固件，支持 NPU 硬件转发、10G PON 及 MT7916 Wi-Fi 6。

本仓库**不含 OpenWrt 源码**，只放 GitHub Actions 配置。每次构建从上游 `fxfall/ZWRT` 拉取 `master` 最新代码，只编 G7615 一个机型。

## 云编译

工作流：[`.github/workflows/build-g7615.yml`](.github/workflows/build-g7615.yml)

**触发方式**

- **上游有变动自动编译**：每小时轮询一次上游 master 的 commit SHA，与仓库里 `.github/upstream-sha` 记录的“上次成功构建”比对，**只有上游有新提交才真正编译**；无变化时检查步骤几秒结束，不消耗编译时长。
- 手动：`Actions` → `Build ZTE G7615 Firmware` → `Run workflow`（无条件编译）
- 推送本工作流文件时自动触发一次（用于验证配置改动）
- 定时构建成功后会把新 SHA 写回 `.github/upstream-sha` 并由 bot 提交；用的是 `GITHUB_TOKEN`，不会递归触发工作流。

> **为什么不是“上游一推就实时编译”**：上游 `fxfall/ZWRT` 不在我们控制下，没法给它挂 webhook / `repository_dispatch`。所以只能轮询，延迟取决于轮询间隔（每小时）加上 GitHub 对定时任务高峰排队的延迟。
>
> 另一个 GitHub 的限制：仓库连续 60 天无任何活动时，schedule 会被自动停用，偶尔手动触发一次即可保活。

**手动触发的三个选项**

| 选项 | 默认 | 说明 |
| --- | --- | --- |
| `upstream_ref` | 空（= master） | 临时锁定上游分支 / tag / commit，用来躲开上游刚推的坏提交 |
| `with_wifi` | 关闭 | 追加 MT7916 的 `mt76` 开源驱动（`kmod-mt7915e` + 固件 + `wpad-openssl`） |
| `upload_release` | 开启 | 手动触发时按勾选决定是否建 Release；定时构建只要上游确有更新就自动建 |

**编译配置（固定不变）**

```
CONFIG_TARGET_zte=y
CONFIG_TARGET_zte_zx279133=y
CONFIG_TARGET_zte_zx279133_DEVICE_zte_g7615=y
CONFIG_TARGET_ROOTFS_INITRAMFS_SEPARATE=y
```

`make defconfig` 之后会硬校验 `kmod-zte-npu`、`kmod-zte-npu-pon`、`zte-pon-tools`、`kmod-zte-direct-ge` 都在，同时确认没有误开 `CONFIG_TARGET_MULTI_PROFILE`（那会把全部机型都编一遍）。

**产物**

`bin/targets/zte/zx279133/` 下两个文件：

| 文件 | 用途 |
| --- | --- |
| `*-squashfs-sysupgrade.bin` | 刷机包（tar + fwtool metadata），可落到闪存 |
| `*-initramfs-kernel.itb` | 内存引导镜像，RAM 启动、重启即丢，用于先试跑或救砖 |

> 上游 README 与 `docs/README.md` 仍写着 G7615「暂仅产出 `initramfs.itb`」，但代码在 **#139（2026-12-09）** 已经恢复了 `sysupgrade.bin` 生成，只是文档没同步。工作流两种产物都收，并校验 sysupgrade 包里含 `CONTROL` / `kernel` / `root`、rootfs 为 squashfs，以及 FIT 里的 `conf@132SG` 节点。

产物会同时出现在：Actions 运行页的 Artifacts（保留 30 天）、以及构建成功后的 Releases。

**耗时与资源**

完整 ImmortalWrt + Linux 7.3 内核 + NPU 驱动，GitHub 4 核 runner 上通常 2～4 小时，工作流超时上限设 350 分钟。每小时的轮询检查只花几秒，上游没变化就不会产生编译时长。失败时会额外上传 `build.log` 方便定位。

## 本地编译

```bash
git clone --depth 1 https://github.com/fxfall/ZWRT.git
cd ZWRT
cat > .config <<'EOF'
CONFIG_TARGET_zte=y
CONFIG_TARGET_zte_zx279133=y
CONFIG_TARGET_zte_zx279133_DEVICE_zte_g7615=y
EOF
./scripts/feeds update -a && ./scripts/feeds install -a
make defconfig && make -j$(nproc)
```

依赖包清单见上游 README 的「编译指南」。

## 注意

- G7615 在上游标记为**测试阶段、未实机验证**，刷机前先确认自己的分区方案和救砖手段。
- 本仓库只是编译壳子；机型支持、驱动、PON 校准等问题的上游在 [fxfall/ZWRT](https://github.com/fxfall/ZWRT)，提 Issue 请提给上游。

---

## 本 fork 的改动（相对 Mr-Weik/ZTE_G7615_CT 原版）

在原版成熟编译框架基础上，加入以下定制，**无线默认开启**：

1. **MT7916 无线可用**：`scripts/apply-plugins.sh` 打 DTS 补丁，打开原厂禁用的
   `pcie0/1/2` + `msi0/1/2` + `woe` 节点（原版只加驱动包但 PCIe 总线是关的，
   驱动扫不到硬件，无线起不来）。
2. **HONK（eBPF 透明代理）+ BTF**：kenzok8 官方源 + 内核 BTF/CO-RE 依赖全开。
3. **OAF 应用过滤**：destan19 官方源 + Linux 7.3/GCC14 编译补丁。
4. **MaoFan 主题**：huladabang 官方源 4 包全装并设为默认。
5. **strncpy 根治补丁**：Linux 7.3 + GCC14 下 mac80211 backports 的
   `trace.h:1805` 隐式声明，走内核 KCFLAGS 强制 include `linux/string.h`。

无线开关 `with_wifi` 默认已改为 `true`。手动触发编译直接 `Run workflow` 即可。
产物与原版一致：`*-squashfs-sysupgrade.bin` + `*-initramfs.itb`，发布到 Releases。

> 风险提示：上游把 PCIe 关掉是因为冷启动约 60% 概率挂 AXI 总线。本 fork 为
> 启用无线已接受该风险；若遇冷启动卡住，先用 initramfs.itb 内存镜像试跑，
> 不动 Flash 即可回退。
