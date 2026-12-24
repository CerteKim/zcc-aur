# AGENTS.md — 本仓库的维护说明

给 AI agent 和未来的维护者。**面向用户/安装者的说明在 [README.md](README.md)**，
这里只写「怎么改这个仓库」以及改的时候容易踩的东西。

---

## 0. 一句话

`zcc-aur` 是 Xiaomi Book S 12.4（`xiaomi,book-12.4`，Qualcomm **SC8180X** / TIMI）
那台 aarch64 笔记本跑 Arch Linux ARM 所需的 pacman 包装配。仓库只放**打包元数据**
（PKGBUILD、内核补丁、单元/规则文件）；厂商固件与传感器注册表是专有数据，不进 git；
`repo/` 与 `packages/*/{src,pkg}/` 是产物，也不进 git。

目标不是「能编译」，而是**能被本机安装并正常启动**。涉及启动链（GRUB、DTB、
initramfs、DKMS 模块优先级）的改动要格外小心。

---

## 1. 硬约束

1. **永远不要建议或执行 `grub-install`**（包括 `--removable`）。本机在用的 GRUB 核
   是从 linux-surface 的 Surface Pro X 试验镜像里拿的、内嵌板级 DTB 的那一份；
   ALARM 的 `grub` 包构建出来的核在本机进不了菜单。`grub-mkconfig` 可以随便跑。
2. **`/etc` 会盖住 `/usr/lib`**。任何 `systemd` 单元 / udev 规则 / initcpio hook，
   只要 `/etc` 下还留着手工时代的同名文件，包内那份就静默失效。相关 `.install`
   都会提示，删的时候要连 `daemon-reload` / 重登一起说清楚。
3. **打包用的 `sha256sums` 必须和文件同步**。`xiaomi-book-12.4-config`、
   `iio-sensor-proxy-ssc`、`rmtfs`、`xiaomi-book-12.4-firmware`（hook 那一项）用的是
   真实哈希；改了对应源文件就要重算，否则 makepkg 直接失败。其余本地文件是 `SKIP`。
4. **内核补丁必须是 4 位数字前缀、平铺在包目录里**，因为 `makepkg` 按 basename 把本地
   源拷进 `$srcdir`，补丁不能放子目录（`_patches=([0-9][0-9][0-9][0-9]-*.patch)`）。
5. **改包内容（含 `.install`、单元文件、hook）就要 bump `pkgrel`**；改 `pkgver` 时
   记得同步 `dkms.conf` 里的 `PACKAGE_VERSION` 与 `.install` 里的 `FALLBACK_VER`。

---

## 2. 目录结构

```
packages/<pkgname>/       每个包一个目录，makepkg 在这里跑
  PKGBUILD
  *.patch                 iio-sensor-proxy-ssc / rmtfs / linux-mibook-mainline
  *.install               pacman 钩子（提示、DKMS 重建、disable 单元）
  0001..0054-*.patch      linux-mibook-mainline 的补丁集（平铺）
  base.config             linux-mibook-mainline：ALARM bring-up 配置
  xiaomi-only.config      在其上的精简片段（含两个不能删的选项，见 §5）
scripts/
  build.sh                构建 packages/ 下的包并登记进 repo/
  publish.sh              把 db + 全部包发成一个 GitHub Release
repo/                     gitignored：本地 pacman 仓库（db + 二进制包）
README.md                 面向构建/安装的人
AGENTS.md                 本文件
```

`packages/*/src/`、`packages/*/pkg/`、`packages/<vcs-pkg>/<pkgname>/`（makepkg 的
VCS 检出）、`packages/*/*.tar.{gz,xz,zst}` 全部 gitignored。本机磁盘上这些加起来
约 15 GB（内核源码占绝大部分）。

---

## 3. 构建与发布

```sh
./scripts/build.sh                    # 全部包
./scripts/build.sh ra9530-dkms        # 单个/多个
./scripts/build.sh --list             # repo/ 里现有什么
./scripts/build.sh --db               # 只重建 db
./scripts/build.sh --collect <dir>    # 收编别处构建好的 *.pkg.tar.*
./scripts/publish.sh                  # 需要 gh + 已登录
```

* `build.sh` 用 `makepkg --nodeps --force --cleanbuild --noconfirm`，
  **不会自动装依赖** —— 装依赖是人的事（README §3.1 有清单）。
* `prune_old()` 按**每个文件自己解析出的 pkgname**分组，不能用前缀 glob：
  `linux-mibook-mainline` 是 `linux-mibook-mainline-headers` 的前缀，前缀 glob 会让
  前者把后者吞进来，然后「保留最新」把内核包删掉、只留 `-headers`。
* `prune_old()` 只删**同名包的旧版本**。`repo/` 里如果还留着**已 retirement 的包**
  （例如 `xiaomi-book-12.4-tools-*.pkg.tar.xz`），`--db` 不会清掉它，`publish.sh`
  会照样发出去。发布前先手动确认 `repo/` 里没有废弃包。
* 发布必须**一次性上传 db + 全部包**：客户端用
  `releases/latest/download`，每个 Release 都得是完整快照。

### 依赖链（构建顺序）

`qmic` → `pd-mapper` / `rmtfs` / `tqftpserv`（`makedepends=('git' 'qmic')`）。
`qrtr` 是它们的运行时依赖。`build.sh` 按目录名顺序构建，**不是拓扑序**，所以
从零构建时可能要跑两遍，或者先单独构建 `qrtr`/`qmic`。

---

## 4. 两个包无法从仓库独立构建

`xiaomi-book-12.4-firmware` 与 `xiaomi-book-12.4-sensors` 的 tarball 来自本机
Windows 安装的厂商数据，**不进 git，仓库里也没有采集脚本**（这是有意的策略：
不公开发布专有数据）。PKGBUILD 头部注释写了各自需要的文件清单与目标布局。
正常情况下这两个包只从 Release 装二进制，不要试图「修复」它们的 `sha256sums=('SKIP')`。

---

## 5. 内核包（`linux-mibook-mainline`）

* 源是 `cdn.kernel.org` 的 `linux-7.3.8.tar.xz`，delta 是平铺的 85 个补丁（原 7.3 的 DPU DSC `DIV_ROUND_UP` 与 `a6xx_pm_resume` 两处已合入上游 7.3.8 并摘除，`7.3.8-9` 摘除早期临时禁用 DPU UBWC scanout 的补丁以恢复 `DRM_FORMAT_MOD_QCOM_COMPRESSED`，`7.3.8-10` 增加 `0078` 修复 Adreno 680 的 `UCHE_GMEM_RANGE_MIN` / `MSM_PARAM_GMEM_BASE` 2 MiB 对齐问题，`7.3.8-11` 增加 `0079` 将 GPU 空闲唤醒提频收窄到 `+1` OPP 而保留 fence deadline 原版急救提频，`7.3.8-12` 吸纳 `robertijtsma/surface-pro-x-sq2-linux` 的 6 项 SC8180X 通用修复 `0080..0085`，其余按序编号为 `0001..0085`），
  它们是分支 `xiaomi-mainline-7.3`（基线 `upstream-v7.3`）的 `git format-patch` 导出。
* `arch=("aarch64")`，`options=("!strip")`，`makedepends` 见 PKGBUILD。
* 安装布局（`/boot` 下都是自己的名字，可与别的内核并存）：

  ```
  /boot/vmlinuz-linux-mibook-mainline
  /boot/initramfs-linux-mibook-mainline.img
  /boot/dtb/linux-mibook-mainline/qcom/sc8180x-xiaomi-book-12.4.dtb
  ```

### 5.1 `xiaomi-only.config` 里不能删的选项

| 选项 | 为什么 |
|---|---|
| `CONFIG_DRIVER_DEFERRED_PROBE_TIMEOUT=-1` | 7.2 把这个 delay 的默认值变成 10 秒。本机 GPU 偶尔 10 秒后才就位，内核一放弃依赖 `msm-mdss` 就探测失败，显示子系统整个起不来 —— 表现为**背光亮着的白屏**。负值 = 无限等，等同 6.18 那棵树里的板级 hack。 |
| `CONFIG_DRM_PANEL_HIMAX_HX83121A=m` | 必须是 `=m`，`panel-himax-hx83121a-dkms` 才有机会通过 depmod 的 `updates` 优先级覆盖它。`=y` 则内建驱动先绑定面板节点，DKMS 那份永远用不上。 |

`base.config` 是这台机器 bring-up 用的 ALARM 配置；`prepare()` 用
`merge_config.sh` 合并后跑 `olddefconfig`，7.3 新增/删除的符号由它处理。

`xiaomi-only.config` 里还有一组 **dae**（eBPF 透明代理）依赖的选项：它的 CO-RE
加载器必须有 vmlinux BTF（`CONFIG_DEBUG_INFO_BTF=y`，缺了就是 `btf: not found`），
tc/netkit 路径需要 `NET_SCH_INGRESS`/`NET_CLS_BPF`/`NET_CLS_ACT` 与
`BPF_STREAM_PARSER`。这组选项在 7.3 的合并配置里已全部生效；删之前先确认 dae
还能不能加载 eBPF。

### 5.2 维护补丁集

权威副本是内核开发分支（公开在 <https://github.com/CerteKim/linux-a51>）。
仓库里的 `00??-*.patch` 是导出产物。

* **摘提交**：在开发树里 `git rebase -i` 删行（`GIT_SEQUENCE_EDITOR` 非交互），
  不要用 `git revert` —— 那会在序列里留下垃圾提交。改写前把旧 tip 记到
  `refs/backup/...`。摘完**重新导出并重新编号**。
* **重新导出**：`git format-patch -o <pkgdir> upstream-v7.3..xiaomi-mainline-7.3`，
  先清掉旧的 `00??-*.patch`。
* **跟进上游基线**：fetch 新 tag（如 `v7.4`）→ 在开发树 rebase → 重新导出 →
  PKGBUILD 里改 `pkgver`/`pkgrel`、tarball URL、`sha256sums` 第一项。
* `makepkg -e`（`--noextract`）**不会**刷新 `$srcdir` 里的补丁或重新应用它们；
  补丁增删后要么手工同步 `src/linux-7.3`，要么全量重建。

### 5.3 几个值得记住的补丁（改序列前先读）

| 补丁 | 内容 |
|---|---|
| 0026 | `drm/msm/adreno: restore the CX GBIF config on A640 and A680`。上游 `60a4e18e0e8a` 把 `GBIF_QSB_SIDE0..3` 搬进 catalog 时漏给 `ADRENO_6XX_GEN2` 挂 list，GEN2 的 GBIF QoS 侧配置整批丢失 → 进 GNOME 几十秒后 GPU 卡死、GMU 不再响应 HFI；GBIF 在 CX 域而 `a6xx_recover()` 复位的是 GX 域，所以复位救不回来。**通用缺陷，值得发上游**（带 `Fixes:` 与 `Signed-off-by`）。 |
| 0028 / 0029 | 触摸在 resume 时挂掉：Himax `HIMX1234`（HID `4858:121a`）NAK `SET_POWER(SLEEP)`，abort 让 GENI 连后续传输也做不完。DTS 加 `wakeup-source` + 驱动加 `NO_SLEEP_ON_SUSPEND`（`hid-ids.h` 里加该 id），于是挂起阶段这条总线零流量。 |
| 0032 | 背光 PWM 频率对齐原厂（19200 Hz / 9-bit）。`pwm-qcom-lpg` 会把周期量化到 `resolution × pre_div × 2^M / refclk` 的格点，原厂值**精确不可达**；取 `53230 ns` 得 18786 Hz（低 2.2%）。**陷阱**：填原厂的 `52083 ns` 会掉到 6-bit 分辨率、落到 `52500 ns`，频率只近 1.4% 但占空从 511 级掉到 63 级 —— 必须从**上方**逼近。 |
| 0030 / 0031 / 0033 | 内置麦克风（DTS 的 `audio-routing` 要 `"DMICn" -> "MIC BIASx"` **和** `"DMICn" -> "MCLK"`）、采集前端收窄到 `S16_LE`、`DEC0 Volume` 限幅到 0 dB（UCM 把它当采集音量暴露，WirePlumber 100% 会映射到控件最大值 +40 dB）。 |
| 0034 | `pinctrl: qcom: sc8180x` 标记坏掉的 PDC 双边沿 errata。 |
| 0046 | `soundwire: qcom: reset the link when the clock-stop handshake fails`。两颗 WSA881x 功放由**自己的** runtime PM 在 3 秒 autosuspend 时拉高 `SD_N` 断电，而 WCD9340 里的 SoundWire master 也在同一个 3 秒点做 clock-stop 握手；顺序不利时广播读 `SDW_SCP_STAT` 拿不到 ack（`-EIO`），`swrm_runtime_suspend()` 把错误返回，`dev->power.runtime_error` 就此锁死 —— 之后每次开 PCM 都死在 `ASoC error (-22): at snd_soc_pcm_component_pm_runtime_get()`，重启 PipeWire 无效，只能重启机器（`wcd934x-soundwire.6.auto` 的 `power/runtime_status` 停在 `error`，两颗功放 `UNATTACHED`）。现在握手失败只 warn + 标记 `link_reset_required`，下一次 resume 走既有的 SW_RESET + 重新枚举路径把功放接回来；resume 时 `sdw_bus_exit_clk_stop()` 失败也回退到同一路径。**通用缺陷，值得发上游**。 |
| 0045 | `arm64: dts: qcom: sc8180x: describe the remaining apps_smmu context interrupts`。厂商 IORT（与固件自带 DT 的前 106 条逐条一致）记了 128 个 context 中断，而 `sc8180x.dtsi` 只写了前 106 个；EL1 下 QHEE 把 SMMU 模拟成 106 个 context bank 所以够用，**EL2（slbounce）下真实硬件 IDR1 报 127**，`arm_smmu_device_probe()` 直接拒绝 → 所有带 `iommus` 的设备永久 defer。补上缺的 21 个（`GIC_SPI 776..796`），EL1 由 arm-smmu 截断到 106 不受影响；EL2 overlay 那份**伪造**的 128 条表（把 context-fault 处理器注册到不属于任何 context bank 的 SPI 上）随之删掉。**通用缺陷，值得发上游**。 |
| 0047 | `tools: include: linux/types.h: provide __s128/__u128`。宿主 linux-api-headers 7.3 的 `asm/ptrace.h` 用了 `__u128`，而 tools 的 `linux/types.h` 遮蔽宿主同名头且没有这个 typedef；libbpf 的 `usdt.c` 一 include `linux/ptrace.h` 就报 `unknown type name '__u128'`，`resolve_btfids` 编不出来，`CONFIG_DEBUG_INFO_BTF=y` 的 cleanbuild 直接失败。补上内核 UAPI 同款 typedef（`__SIZEOF_INT128__` 保护）。 |
| 0048 | `arm64: dts: qcom: sc8180x-xiaomi-book-12.4: drop the ramoops node`。DTS 的 `ramoops@a0500000` 每次启动四个 zone 都报 `uncorrectable error in header`，1 MiB 保留区只换来日志噪声；删掉节点，连带去掉只为它加的 `PSTORE_CONSOLE`/`PSTORE_RAM` 覆盖。 |
| 0049 | `power: supply: qcom_battmgr: match the battery chemistry case-insensitively`。`battery_chemistry` 是 4 字节定宽、无 NUL 的字段；本机固件报 `"Lion"`，而驱动拿 `BATTMGR_CHEMISTRY_LEN`（4）去比全大写 `"LIO"`，所以 `technology` 一直是 `Unknown`，每次 BAT_INFO 刷新都打一条 `Unknown battery technology 'Lion'`。改成只比前 3 个有效字符并忽略大小写（`LIP`/`LiP` 两种写法随之合并）。上游后来只修了长度 4→3、没管大小写，跟进新基线时注意合并。 |
| 0050 | `soc: qcom: rpmh-rsc: Skip read requests on unsupported platforms`。SC8180X 的 AOSS 不回应 RPMh read：7.3 新增的 regulator 读回会占住 ACTIVE TCS，之后所有写请求都等不到响应，表现为 `qcom-rpmh-regulator ... failed to read VOLTAGE ret = -110` 后启动卡死。这是上游 v2 workaround 的 backport（7.3 尚未合并）：在 `qcom,sm8150`/`qcom,sc8180x` 上直接跳过 read，返回 0（data=0），让 regulator core 按约束写电压而不是去读。 |
| 0051 | `net: qrtr: ns: keep going when an announcement cannot be sent`。7.3 的 QRTR HELLO gate 在 remoteproc 刚启动、还没有 glink rx intent 时会拒绝 NS 的 broadcast；`announce_servers()` 和 `ctrl_cmd_new_server()` 遇到第一次发送失败就 return，导致 modem/rmtfs 服务公告丢失。改成记录错误后继续。 |
| 0052 | `net: qrtr: hold control packets behind the HELLO gate instead of dropping them`。把 HELLO 之前发不出去的控制包排队（上限 64），HELLO 成功后按序补发；数据包仍然拒绝，endpoint 消失时清队列。这是 SC8180X modem 每 40 秒 watchdog 崩溃、WiFi 晚 4 分钟才起来的根因；上游 v1 系列，7.3 尚未合并。 |
| 0053 | `arm64: dts: qcom: sc8180x-xiaomi-book-12.4: probe the touchscreen with the panel`。固件把 HIMX1234 交接成「已上电但停在待机」：i2c-hid 在 i2c probe 时做的那次上电对已经开着的轨是空操作，地址 probe 被 NAK → `-ENXIO` → 驱动核心只重试 `-EPROBE_DEFER`，于是面板一直不绑定。改成 **panel follower**（`panel = <&display_panel>`，上游 `sdm845-xiaomi-beryllium-ebbg.dts` 同样写法）：i2c-hid 等面板 prepare 之后才上电 + probe，之后触摸的电源跟着面板走（suspend 时 i2c_hid 跳过 `SET_POWER(SLEEP)` 并断轨，resume 时真的重新上电）。`wakeup-source` 随之删掉——i2c-hid 明确拒绝「既是 follower 又是 wakeup source」（会 warn 并强制关掉）。**不需要任何驱动改动**；之前试过的 `power-cycle-on-probe` 属性和 probe 重试全部作废。 |
| 0054 | `arm64: dts: qcom: sc8180x-xiaomi-book-12.4: keep the cover USB controller wakeup-capable`。cover 的键盘/触控板在 `usb_mp`（`0xa4f8800` / dwc3 `a400000`）上；板上 DTS 一直没写 `wakeup-source`，dwc3-qcom 于是 `device_init_wakeup(..., false)`，`dwc3_suspend_common()` 每次系统 suspend 都走 `!device_may_wakeup(dwc->dev)` 分支调 `dwc3_core_exit()` —— 控制器和 PHY 全断电，resume 时从零初始化，于是**每次唤醒都 `usb 1-2: reset`**；键盘固件偶尔在 reset 后持续回 `-EOVERFLOW`（`input irq status -75`，~1000 行/秒，几十秒后靠掉线重枚举自愈）。ACPI 对同一控制器（`\_SB.USB2`，`_HID QCOM04A6`，`_S0W=3` + 8 条 `SharedAndWake` + `_DEP PEP0`）声明它是可唤醒的；sc8280xp 等板子同样写 `wakeup-source`。给 `&usb_mp` 补上后 PHY 留在 L2、端口状态保留，a4f8800 不再报 `HS-PHY not in L2`。cover 的设备级 remote wake 仍由 `89-xiaomi-book-cover-usb-wakeup.rules` 关着，不会引入合盖误唤醒；USB-C 的两个控制器（a6/a8）故意没加。 |
| 0055 | `arm64: dts: qcom: sc8180x-xiaomi-book-12.4: enable venus for out-of-tree Iris DKMS`。在 EL1 板级 DTS 中默认启用 `&venus`（`compatible = "certe,sc8180x-vpu-diag"`、`iommus = <&apps_smmu 0x2300 0x60>`、`vpu-diag-iova` 保留区，与 `book-s-iris.dtso` 一致），使 `xiaomi-book-iris` DKMS 开机自动探测、无需再手叠 DTB 或手写 GRUB 条目；未装 Iris 包时无主线驱动匹配该 compatible、零副作用。EL2 overlay（`sc8180x-el2.dtso`）显式保持 `&venus` 为 `disabled`。 |
| 0056 | `iommu/arm-smmu-qcom: share stage-1 pagetables with qcom,secure-vmid`。SC8180X 固件 `qcvss8180.mbn` 在编码会话里无条件把 CVP `CP_STATUS.ARP_CP_EN` 置 1，导致编码器 `HFI_BUFFER_INTERNAL_PERSIST`（0x4，ARP）必须放在 `VMID_CP_NON_PIXEL`（`0xB`）权限的安全 SMMU context bank 里。按 msm-4.14 `arm_smmu_assign_table()` 的方式，在 `qcom_smmu_cfg_probe` / `qcom_smmu_init_context` 中解析节点上的 `qcom,secure-vmid` 属性，通过 `qcom_scm_assign_mem()` 将该 context bank 的 Stage-1 页表页共享为 `{HLOS: RW, secure_vmid: RO}`，使 QSMMU-v500 硬件可走 `VMID_CP_NON_PIXEL` 翻译表而不触发安全违例。 |
| 0057 | `arm64: dts: qcom: sc8180x-xiaomi-book-12.4: add venus-sec-non-pixel node for encoder ARP`。在 EL1 板级 DTS 新增 `venus-sec-non-pixel` 节点（`compatible = "certe,sc8180x-venus-sec-non-pixel"`、`iommus = <&apps_smmu 0x2304 0x60>`、`qcom,secure-vmid = <0xb>`，SID 来自本机 ACPI IORT `\_SB.GPU0` `0x40bxxxx`），供 `xiaomi-book-iris` `0.3.0+` 编码器分配 `CP_NONPIXEL` ARP 缓冲；EL2 overlay 保持其 `disabled`。 |
| 0058 | `soc: qcom: pmic_glink_altmode: fix SC8180X DP altmode handling`。修复 7.3 主线在 SC8180X 上的 4 处 USB-C DP Alt Mode 缺陷：（1）`pmic_glink_altmode_sc8180xp_notify()` 漏设 `alt_port->mux_ctrl = mux`，导致 `mux_ctrl` 恒为 0（`NO_CONN`），worker 永远把 SBU mux 切到 `SAFE` 而从不调 `enable_dp()`；（2）`svid` 原只认 `mux == 2`（4-lane DP），补上 `mux == 3`（`MUX_CTRL_STATE_USB3_DP`，带 USB 的 HDMI/DP 扩展坞）；（3）SC8180X 的 `mode`（1-based `DPAM_HPD_A`）同步减 `DPAM_HPD_A` 对齐 0-based `TYPEC_MODAL_STATE()`；（4）拔线时 SC8180X 报 `mux=0, svid=0`，在 `MUX_CTRL_STATE_NO_CONN` 分支补发 `drm_aux_hpd_bridge_notify(disconnected)`，消除拔出后幽灵副屏并防止翻面反插时 `qmp_combo_typec_switch_set()` 在 DP 仍运行状态下硬复位 PHY 触发看门狗重启。**通用主线回归，值得发上游**。 |
| 0059 | `arm64: dts: qcom: sc8180x-xiaomi-book-12.4: enable USB-C DisplayPort output`。经本机 ACPI DSDT（`\_SB.UCS0`）核实 Port 0 的 orientation/SBU mux GPIO（38/152/100）与现有 DTS 一致且无外置 retimer；启用 `&mdss_dp0` 并将其 `mdss_dp0_out`（`data-lanes = <0 1>`）与 `&usb_prim_qmpphy_dp_in` 互连，同时修正 `&usb_prim_qmpphy` 写反的 `vdda-phy-supply`（`0p88`）/`vdda-pll-supply`（`1p2`）。实机验收正插、反插、热插拔与直接拔出均正常。 |
| 0058 (7.3.8) | `drm/bridge: aux-hpd-bridge: cache and replay HPD status on hpd_enable`。开机前已插着 USB-C 外接屏时，`pmic_glink_altmode` 可能早于 `msm` 发出 `connected` 通知而被丢弃；在 `aux-hpd-bridge` 缓存 `last_status` 并在 `.hpd_enable()` 重放，修复冷启动外接屏不亮（参考 `kanco107/googlebookos-xiaomi-book-s-12.4`）。 |
| 0059–0062 (7.3.8) | 前后双摄全链路支持（参考 `googlebookos_surface_pro_x` 与 `kanco107/googlebookos-xiaomi-book-s-12.4`）：`0059` 移植 SC8180X `qcom-camss`（含 1-cycle D-PHY 接收延迟、VFE-lite FIFO 与 halt/reset 修复、单传感器立即注册 subdev）；`0060` 在 `qcom_spmi-regulator` 暴露 PMIC A 摄像头 LDO（L1A/L2A/L10A/L14A/L17A）；`0061` 加入前置 5MP `gc5035` 与后置 13MP `s5k3l6`（含 `GT9769T` VCM）驱动；`0062` 在板级 DTS 描述 `cci0`、`isp@acb3000`、摄像头 LDO 与双摄节点。 |
| 0063–0064 (7.3.8) | EL2 Wi-Fi 与 MPSS 内核侧支持（参考 `kanco107/googlebookos-xiaomi-book-s-12.4`）：`0063` 为 `rmtfs_mem` 增加 `qcom,el2-preassigned` 属性以跳过 EL2 下不可用的 `qcom_scm_assign_mem()`；`0064` 在 `sc8180x-el2.dtso` 为 `&remoteproc_mpss` 加 `qcom,broken-reset`/`qcom,needs-tzmem`、为 `&rmtfs_mem` 加 `qcom,el2-preassigned`、为 `&wifi` 加 `qcom,msa-fixed-perm`（需搭配支持 MPSS RPMh 投票与 `rmtfs_mem` 预授权的 `qebspil`）。 |
| 0065–0068 (7.3.8) | EL2 全功能对齐补丁：`0065` 在 `remoteproc_sysfs.c` 中对带 `qcom,broken-reset` 的 `RPROC_ATTACHED` 节点暴露真实 DT `firmware-name`（解决 `pd-mapper`/`tqftpserv` 找不到 `wlanmdsp.mbn` 导致 EL2 Wi-Fi 起不来）；`0066` 在 `qcom_q6v5_pas.c` 中遇到 EL2 下 SMP2P 返回 `-ENODEV` 时仍 attach 到 `qebspil` 预启动的 ADSP/CDSP/SLPI（恢复声音与传感器）；`0067` 在 `sc8180x-el2.dtso` 重新放开 `pmic-glink` 与 `mdss_dp0`（恢复电池电量与 Type-C DP）；`0068` 在 `sc8180x-el2.dtso` 启用 `videocc`/`venus`/`venus_sec_non_pixel`（`qcom,secure-vmid = <0>` 跳过 EL1 SCM 页表共享）并新增 `venus-firmware`（SID `0x2342`），配合 `iris-vaapi-sc8180` 的 EL2 no-TZ 启动实现 EL2 零拷贝 VA-API 硬件编解码。 |
| 0069–0070 (7.3.8) | 摄像头对焦与切换稳定性修复：`0069` 在 `camss-vfe.c` 的 `vfe_buf_done()` 采样 `SGRBG10P` 中央 16 页计算归一化 Tenengrad 清晰度并喂给 `a51_s5k3l6_af_feed()` 驱动 `GT9769T` 连续 CDAF（按 `sgt->orig_nents` 遍历而非 IOMMU 合并后的 `sgt->nents`，修复 4208×3120 16 MB 帧下采样不到的缺陷）；`0070` 在 `s5k3l6`/`gc5035` 的寄存器读写与 VCM DAC 写入中增加短暂重试，避免前后摄共用 `cci0`/`a51_cam_l14a` 切换时单次 `master 0 queue 0 timeout` 中断 `s_stream()` 导致 `libcamera`/WirePlumber 卡死。 |
| 0070 (7.3.8) | `arm64: dts: qcom: sc8180x-xiaomi-book-12.4: enable USB dual-role on usb_prim`。将外置 Type-C（`&usb_prim_dwc3`）切为 `dr_mode = "otg"` + `usb-role-switch`（默认 `host`），支持外接主机设备模式，并在未插设备时由 `pmic-glink` 切 `role=none` 自动拆掉 `xhci` 与 PHY 供电。 |
| 0071 (7.3.8) | `ASoC: codecs: wcd934x: fix extclk and sysclk refcount leak on playback stop`。`__wcd934x_cdc_mclk_enable(wcd, false)` 原先在读到 `WCD934X_CDC_SWR_CLK_EN_MASK` 时直接 `return 0`，而音频停播时 DAPM `POST_PMD` 早于 SoundWire 3 秒 autosuspend 执行，导致每次播音都永久泄漏 +1 次 `wcd->sysclk_users` 与 `wcd->extclk`（`RPMH_LN_BB_CLK2`），XO 缓冲时钟整机不关。移除该早退并用 `guard(mutex)(&wcd->sysclk_mutex)` 串行化模拟偏置与 sysclk 开关，停播后 `ln_bb_clk2` 归零。**通用主线缺陷，值得发上游**。 |
| 0072 (7.3.8) | `arm64: dts: qcom: sc8180x-xiaomi-book-12.4: disable unused usb_sec`。禁用物理未接线的次 Type-C 控制器 `usb_sec`（`a8f8800.usb`、`usb_sec_hsphy`/`qmpphy`、`connector@1`、`usbsec-sbu-mux`），消除其空转 PHY 长期 LDO 投票与时钟开销。**注意**：不可同时裁掉 `&usb_mp` 的 `usb_mp_qmpphy0`/`1`（多口 `qcom,sc8180x-dwc3-mp` 缺 PIPE 时钟会导致键盘盖 `2717:5032` 休眠唤醒后卡顿和 `-EOVERFLOW` 刷屏）。 |
| 0073 (7.3.8) | `drm/msm/adreno: bind minimal a6xx-gmu platform driver for fw_devlink sync_state`。`2c6a000.gmu` 在 DT 中同时是 `100000.clock-controller`（GCC）与 `2c90000.clock-controller`（GPUCC）的 consumer，却从未绑定任何 `platform_driver`，导致两颗时钟控制器的 `fw_devlink` `sync_state` 永久卡在 `0`、`usb30_sec`/`ufs_phy`/`ufs_card_2`/`pcie_0`/`pcie_3`/`gpu_cx`/`gpu_gx` 7 个 GDSC 永远留在 `on`。在 `a6xx_gmu.c` 注册只返回 0 的极简 `a6xx-gmu` 平台驱动后，两颗时钟控制器开机自动 `state_synced=1`，空闲 GDSC 全部断电，待机时 `cx`/`mx` 可降至 `0x0`。 |
| 0074 (7.3.8) | `drm/msm/dsi/phy: manage iface clk explicitly outside runtime PM`。`dsi_phy` 原用 `pm_clk_add("iface")` 挂住 `disp_cc_mdss_ahb_clk`，且 probe 后从未释放 runtime PM 引用，导致 `af00000.clock-controller`（`dispcc`）熄屏后永远不 runtime suspend、拖死 `xo.lvl`。改为显式管理 `phy->ahb_clk`（probe 的 PLL 初始化与 `msm_dsi_phy_enable()`/`msm_dsi_phy_disable()` 内开关，避开与 CCF `prepare_lock` 的 AB-BA 死锁），熄屏后 `dispcc` 正常 suspend、`xo.lvl` 归零。 |
| 0075 (7.3.8) | `usb: dwc3-qcom: allow usb_prim runtime suspend when unplugged`。去掉 `&usb_prim_dwc3` 的 `role-switch-default-mode = "host"`，仅对 `OTG && usb-role-switch` 启用 runtime PM，并修复 `dwc3-qcom-legacy.c` 三处缺陷（非 host 态不做 L2 校验、resume 恢复 VBUS override、`.prepare` 直接放行 + `pm_resume` 同步 `pm_runtime_set_active()`）。未插外设或仅插充电器时 `usb30_prim_gdsc` 断电、`a6f8800`/`a600000` 自动 `suspended`，插拔 U 盘与充电器正常恢复；`usb_mp`（键盘盖）保持 `on` 不受影响。 |
| 0076 (7.3.8) | `clk: qcom: gcc-sc8180x: guard pcie2 tbu and display axi clocks`。在 `sc8180x.dtsi` 给 `&pcie2` 补上 `GCC_AGGRE_NOC_PCIE_TBU_CLK`（`"tbu"`），并为 `gcc_aggre_noc_pcie_tbu_clk`、`gcc_disp_hf_axi_clk`、`gcc_disp_sf_axi_clk` 加上 `CLK_IGNORE_UNUSED`，作为未来移除 `clk_ignore_unused` 的前置安全保障。 |
| 0077 (7.3.8) | `slimbus: qcom-ngd-ctrl: add stream disable support and free wcd934x sruntime`。主线 `qcom-ngd-ctrl.c` 只实现了 `enable_stream` 却把 `disable_stream` 留空，且 `slim_stream_disable()` 发出的 `CORE` reconfig 消息被 NGD 驱动静默丢弃，导致首次播音后 ADSP SLIMbus 通道 144/145 永久占用、ADSP 0% 睡眠。补齐 `qcom_slim_ngd_disable_stream()`（`SLIM_USR_MC_CHAN_CTRL` `SLIM_CH_REMOVE` + `SLIM_USR_MC_RECONFIG_NOW`）并在 `wcd934x_hw_free()` 释放 `dai_data->sruntime`，播音后 `slim-ngd.1`/`sdw-master`/`wsa881x` 全部 `suspended`，s2idle 期间 ADSP 睡眠率达 98%+。**通用主线缺陷，值得发上游**。 |
| 0080–0085 (7.3.8) | 吸纳自 `robertijtsma/surface-pro-x-sq2-linux` 的 6 项 SC8180X 通用修复：`0080` 在 `dpu_runtime_resume()` 重写 SC8180X 的 `MDP_DP_PHY_INTF_SEL`（上游 `msm-next` `a344ff0f2e18`），修复外接 USB-C DP 在 `MDSS_GDSC` 休眠恢复后失联；`0081` 修复外置 HPD bridge 下 DP AUX reset、1 µs `HPD_REFTIMER` 使能与 `msm_dp_aux_is_link_connected()` 状态判断；`0082` 修复 `msm_dp_bridge_detect()` 重复探测/拔出时的 `pm_runtime` 引用计数泄漏；`0083` 在 `dpu_encoder_kickoff()` 前递增 `frame_pending` 消除 frame-done IRQ 竞态；`0084` 将 `disp_cc_mdss_mdp_clk_src` 切为 `clk_rcg2_shared_no_init_park_ops` 避免初始化时 park 正在扫描的 UEFI 显示时钟；`0085` 为 Adreno 680 启用专属 `a680_hwcg` 时钟门控表（保留 `a6xx_set_hwcg()` 末尾统一写 `RBBM_CLOCK_CNTL`，避免表内提前开时钟门控）。 |

---

## 6. 已知陷阱

* **`09_xiaomi_book_dtb` 负责正式的 `grub-mkconfig` 生成**。动态通过 `findmnt -no UUID /`
  与 `/boot` 获取根分区和 ESP UUID，自动输出 `insmod gzio/part_gpt/fat` 与 `search --fs-uuid`，
  不再硬编码旧 UUID。若 `/boot/dtb/<k>/qcom/sc8180x-xiaomi-book-12.4-iris.dtb` 存在（旧内核
  `7.3-6` 过渡用 overlay）则优先作为默认项并附带基础 DTB 条目；`7.3-7+` 基础 DTB 已原生启用
  `venus`，直接作为默认项。`fallback.img`、`EL2` 与 `EFI Shell` 仅在对应文件实际存在时输出；
  若 `/boot` 未挂载仍会输出首选内核默认条目兜底。改这个脚本后**务必**用假 `/boot`（设置
  `XIAOMI_BOOK_BOOT_DIR`）验证三种情况（原生 DTB+EL2+EFI Shell / Iris overlay / 空 `/boot`）。
* **改 `09_xiaomi_book_dtb` 要重算 PKGBUILD 里第一个 `sha256sums`**（§1.3）。
* **`.install` 里的版本号**：pacman 传给 `post_install` 的是完整版本串
  `pkgver-pkgrel`，DKMS 只认不带 `pkgrel` 的 `PACKAGE_VERSION`，所以 `ra9530-dkms`
  里用 `dkms_version()` 砍掉结尾。按 `$2` 取版本是错的（历史上撞过一次）。
* **`panel-himax-hx83121a-dkms` 覆盖内核内建模块的唯一前提是 `=m`**。
  `ra9530-dkms` 是纯外挂驱动，没有这个前提 —— 写新 DKMS 包时别照抄错。
* **`iio-sensor-proxy-ssc` 用 `provides`/`conflicts` 顶替发行版**：升级时要保证
  `provides` 的版本号跟着 `pkgver` 走，否则依赖方会以为没装。
* **`91-fastrpc-sensors.rules` 补的是上游缺口**：上游
  `80-iio-sensor-proxy.rules` 只给 FastRPC 设备打 `ssc-light ssc-compass`，而
  `drv-ssc-accel.c` / `drv-ssc-proximity.c` 各自要求精确字符串，所以加速度计和
  接近传感器永远不会被拉起。`92-fastrpc-accel-matrix.rules` 的安装矩阵**只有打了
  补丁的 iio-sensor-proxy 才认**。
* **`hexagonrpcd-sdsp.path` 才是拉起守护进程的那个单元**，不是 `.service`：服务自带
  的 `ConditionPathExists` 会在 `/dev/fastrpc-sdsp` 出现前 1.3 秒就判定失败，而
  systemd 不重试失败的条件。
* **不要在 `linux-mibook-mainline` 的 `_package()` 里改用 `$(make -s image_name)`**：
  arm64 上它展开成 `Image.gz`，再 gzip 一次会得到 GRUB 引导不了的「gzip 套 gzip」。
* **头文件包必须带 `tools/bpf/resolve_btfids/resolve_btfids`**：`CONFIG_DEBUG_INFO_BTF_MODULES=y`
  时每个外部 `.ko` 都要它，否则 DKMS 报 exit 127。PKGBUILD 里已按 Arch 的做法处理。
* **触摸屏（Himax HIMX1234，i2c `0-004f`）第一次 probe 会被 NAK，而且没人重试**。
  固件把 LDO4_C/LDO12_E 留在开启状态、控制器停在待机，`i2c_hid_of` 的第一次 probe
  只看到「已经开着的电」，读 HID 描述符地址时被 NAK；驱动核心把 `-ENXIO` 当成
  「这个驱动不接受该设备」，只打一条 `dev_dbg`（`rejects match`），**既不进
  deferred 列表也不重试**。所以 `dmesg` 干净、`0-004f/driver` 不存在、手动
  `echo 0-004f > /sys/bus/i2c/drivers/i2c_hid_of/bind` 又能好——失败路径把电断了，
  第二次 probe 才是一次真正的掉电重启。
  `xiaomi-book-12.4-config` 里的 `89-xiaomi-touchscreen-bind.rules` +
  `xiaomi-touchscreen-bind.service` 把这个手动 bind 自动化（带重试）。
  **0053 之后不再需要它**：触摸改成 panel follower，跟着面板 prepare 才上电 +
  probe（见下一条），helper 留作旧内核的兜底。
* **唤醒侧现在是跟着面板走的**：触摸是 panel follower，suspend 时面板 unprepare →
  follower 调 `i2c_hid_core_suspend(force_poweroff=true)`（0029 的 quirk 保证不发
  `SET_POWER(SLEEP)`）→ 断轨；resume 时面板 prepare → follower 调
  `i2c_hid_core_resume()` → `power_up()`（真上电边沿）→ `PWR_ON`，所以以前那句
  `i2c_hid_of 0-004f: PM: failed to resume async: error -6` 应该消失。
  `xiaomi-book-12.4-config` 里的 `90-xiaomi-touchscreen-rebind.sh` + `--rebind`
  留作兜底（`drm_panel_add_follower()` 对已 prepare 的面板会**立刻**回调，所以
  unbind/bind 仍然能触发一次重新初始化）。**根治**仍是 DT 里补 ACPI
  `\_SB.PEP0.LPXC` 给 `\_SB.TSC1` 的上电时序（GPIO 54 → LDO4_C/LDO12_E → 200 ms →
  IRQ 122，见 `~/repo/acpi-dumps/dsdt.dsl`）。
* **不要给 `usb_prim`（`a6f8800.usb`/`a600000.usb`）或 `usb_mp`（`a4f8800.usb`/`a400000.usb` 及 `xhci-hcd.*.auto`）加 udev `power/control=auto` 规则**：`usb_prim` 的未插线省电已由 `0075` 在内核 OTG/role-switch 路径安全接管，额外加 udev 规则会干扰插 U 盘枚举；`usb_mp` 与息屏禁端口规则 `89-xiaomi-book-cover-backlight.rules`（`usb1-port2/disable=1`）冲突，息屏 6 秒后会反复触发 `a4f8800.usb: port-2 HS-PHY not in L2` 并诱发键盘盖 `2717:5032` 唤醒后卡顿 / `-75`（`-EOVERFLOW`）刷屏。键盘盖省电与背光同步统一交由 `89-xiaomi-book-cover-backlight.rules` + `usbcore.quirks=2717:5032:g` 处理。
* **`09_xiaomi_book_dtb` 已移除 `pd_ignore_unused`（实机 EL2 验收正常）**：`venus_gdsc`、`vcodec0_gdsc`、`vcodec1_gdsc` 与 `titan_top_gdsc` 均可在空闲时自然落到 `off-0`，而显示/MMNOC 链路所需的 `mdss_gdsc` 与 `hlos1_vote_mmnoc_mmu_tbu_*` 仍保持 `on`。`clk_ignore_unused` 暂仍保留。
* **cover 的 USB wakeup 默认是开的**：`2717:5032`（键盘/触控板复合设备，本机唯一
  的非 hub USB 设备）`power/wakeup=enabled`，合盖装包时一次按键就能把机器叫醒，
  醒来要付 2.1 s 的 resume。`89-xiaomi-book-cover-usb-wakeup.rules` 把它关掉；
  六个根 hub 本来就是 disabled，所以这等于关掉整机 USB 唤醒来源。盖子的
  `SW_LID`（input0 = gpio-keys）是另一条路，规则管不到。

### 6.1 Book S Iris 硬件编解码（`xiaomi-book-iris`）

* **源码托管与发版流程**：内核 DKMS 驱动、VA-API 后端、DT overlay 与 modprobe 默认配置统一托管于
  [CerteKim/iris-vaapi-sc8180](https://github.com/CerteKim/iris-vaapi-sc8180)（基于上游
  `CFM880/nabu-iris@6323e318` 与 `CFM880/iris-vaapi@98524792`）。`zcc-aur` 仅保留精简
  `PKGBUILD`，直接拉取 tag tarball（`v$pkgver.tar.gz`，真实 sha256）。
  **改驱动先在 `iris-vaapi-sc8180` 提交、同步 `kernel/dkms.conf` 的 `PACKAGE_VERSION` 并打 tag，
  再更新这里的 `pkgver` / `sha256sums`**（§1.5）。
* **安装布局与系统前提**：VA-API 后端装到 libva 标准路径 `/usr/lib/dri/msm_drv_video.so`（保留发行版
  Mesa/libdrm）；DKMS 源码落在 `/usr/src/xiaomi-book-iris-$pkgver`；overlay 落在
  `/usr/share/xiaomi-book-iris/book-s-iris.dtbo`。依赖 EL1 内核及 headers、启用 Iris 的 DTB、
  以及本机固件 `qcvss8180.mbn`。固件延迟到首次分配编解码缓冲才启动；`0.7.3+` 在 EL2 下默认开启
  `s2idle` 与空闲 5 秒自动断电（`sc_s2idle_poweroff=1`、`sc_idle_poweroff_ms=5000`）：执行
  `HFI_CMD_SYS_PC_PREP` → 同步停 IRQ → `WRAPPER_A9SS_SW_RESET` 停 ARM9 → `iommu_unmap` 固件 5 MiB →
  关时钟/清 ICC/释放 `venus`/`vcodec0`/`vcodec1` GDSC 与 `mmcx` 性能态，支持无限次 `s2idle` 并在
  下次编解码时 `~10 ms` `CTRL_INIT` 按需冷重启；EL1 下可通过 `sc_s2idle_test=1` 走保留域回退路径。
* **`0.6.0-1` 实机验收能力**：
  - **硬件解码（`/dev/video0`，VA-API + V4L2 M2M）**：H.264 / HEVC Main / HEVC Main 10（P010）/ VP8 /
    VP9 Profile 0 / VP9 Profile 2（10-bit P010，含 alt-ref），全编码最高 **4096×4096**。
  - **硬件编码（`/dev/video1`，VA-API `VAEntrypointEncSlice` + V4L2 M2M）**：线性 `NV12` 与压缩
    `NV12_UBWC`（`V4L2_PIX_FMT_QC08C`，支持 `VIDIOC_EXPBUF` 与 Turnip `vpu_vk_copy_nv12_to_ubwc`）→
    H.264（ConstrainedBaseline / Main / High）/ HEVC Main，最高 **4096×4096**、最高 **160 Mbps**
    （CBR / VBR / CQP），支持动态码率、动态帧率与 `FORCE_KEY_FRAME`（IDR）。依赖
    `linux-mibook-mainline 7.3-8+` 的 `venus-sec-non-pixel` 节点与 `qcom,secure-vmid` Stage-1 页表共享
    （在旧内核上驱动自动跳过注册 `/dev/video1`、仅启用解码以保证兼容）。
  - **硬件 VPP（`VAProfileNone` / `VAEntrypointVideoProc`）**：基于 Adreno FD680 GLES3 +
    `EGL_EXT_image_dma_buf_import_modifiers` + 64 槽 LRU `EGLImage/GLuint` 缓存（surface 销毁自动回收）
    实现零拷贝 DMA-BUF `BGRA/RGBA/BGRX/RGBX <-> NV12`（含 `GL_TEXTURE_EXTERNAL_OES` 原生 `NV12_UBWC`
    硬件采样）与双线性缩放/裁剪，打通 Chrome `VaapiVideoEncodeAccelerator` 与 FFmpeg `scale_vaapi` 全硬件管线。
  - **全零拷贝与 4K 吞吐实测**：编码输入/输出全零拷贝（8 槽异步管线 + 4K50/60 编码 `6.4 GB/s`
    `video-mem` 带宽投票 + 批量 `SET_PROPERTY`）。实机通过 V4L2 M2M 4K60（H.264 **49.7 fps** / HEVC
    **50.3 fps**）、VA-API HEVC 4K60（**33.6 fps**，39.9 dB，`in_zc=60 cap_zc=60`）、VA-API H.264
    4K60（**30.2 fps**，39.4 dB）、VA-API HEVC 4K60 100 Mbps（**30.1 fps**，49.9 dB）、端到端
    `NV12_UBWC` 编码（`VPU_ENC_UBWC=1`：1080p60 **66.1 fps** / 40.7 dB、4K60 **30.6 fps** / 39.9 dB）、
    缓存硬件 VPP `BGRA 1080p -> 720p NV12 -> h264_vaapi`（**62.6–63.7 fps**，较无缓存 +40%）及空闲降频至
    `240 MHz / MMCX 64`。
  - **数据通路**：8-bit 解码全编码走单流 `NV12_UBWC` + Turnip Vulkan DMA-BUF 零拷贝（`SYS_UBWC_CONFIG`
    实测精确匹配 Adreno A680：`channels=8, mal=32, hbb=15`）；10-bit 走导出的线性 `OUTPUT2` 零内核拷贝。
  - **动态频率与带宽**：`240 / 338 / 365 / 444 / 533 MHz` 多会话聚合 DVFS + MMCX + ICC 投票，
    空闲自动回落 `240 MHz / MMCX 64`。
  - **多会话与流内 DRC**：支持 Venus 5.10 硬件上限 **16 路并发活动会话**（2400 MiB IOVA 预算、每会话锁与错误隔离）
    及流内升降分辨率切换（`SEQ_CHANGED` 三阶段 flush/重配/continue + VP9 帧间 crop）。实机通过 4 路异构并发
    （H.264 4K + 3×1080p，7.89 s）、8 路满载并发（1.29 s）、H.264 `720p→1080p→720p` 与 HEVC
    `720p→4K→1080p` DRC，全部逐字节一致且 0 IRQ/会话错误。
* **几个不能回退的硬坑**：
  - VP9 Profile 2 初始化查询时固件按 8-bit 算 `SCRATCH_1`，首帧 10-bit 重算会超出；内核须对 VP9 10-bit
    预留 2× `SCRATCH_1` 空间（4K 约 1.11 MiB）。
  - VP9 `SEQ_CHANGED` 的 `HFI_PROPERTY_PARAM_FRAME_SIZE.buffer_type` 是固件未初始化栈值，须同主线
    `iris` 忽略该字段。
  - 已断开会话的晚到 HFI 回包必须忽略而不能置位全局 `irq_error`；DRC 切换期间旧 CAPTURE 队列
    `QBUF` 放行 `sizeimage` 检查并在 CAPTURE `STREAMOFF` 清理 `dqbuf_crop_valid`。
  - 编码器 `HFI_BUFFER_INTERNAL_PERSIST`（0x4，ARP）必须通过 `qcom_scm_assign_mem(HLOS -> CP_NON_PIXEL)`
    分配并映射到 `venus-sec-non-pixel`（`0x2304 0x60`）的 `CP_NONPIXEL` IOVA（`0x01000000+`），且在移交
    `CP_NON_PIXEL` 前**必须**用 `dma_map_single(..., DMA_TO_DEVICE)` 把清零后的 CPU 缓存 clean 到 DRAM（PoC），
    否则非一致性的 Venus/CVP 会读到物理页残留脏数据并触发 CVP access fault。
  - 编码器 `OUTPUT` 码流缓存 ring 必须使用 `DMA_BIDIRECTIONAL`（映射 `IOMMU_READ | IOMMU_WRITE`），
    不可用仅映射写权限的 `DMA_FROM_DEVICE`，否则固件读回码流头时触发挂起。
  - VA-API 设备探测（`vaapi/src/platform/qcom/iris.c`）在 `/dev/video0` 与 `/dev/video1` 共存时必须按
    sysfs `name` 筛选解码节点（`"qcom-iris-decoder"` / `"Iris Decoder"`），不可假定只有单个 `video*` 节点。

## 7. 历史决策（不要翻案）

* **`packages/linux-mibook`（6.18 + linux-surface 栈）已删除**。它的 `source` 指向维护者
  本机的一个 3+ GB 内核 mirror（`file://`），别处根本构建不出来，差分也不可读。
  现在唯一的内核包是 `linux-mibook-mainline`（上游 tarball + 可读补丁集）。
* **`xiaomi-book-12.4-tools` 已撤回**：它把一批运维脚本又拷了一份进包，而系统上从未
  安装过、两份拷贝已经漂移。脚本不再随仓库分发。
* **`rmtfs-dummy` 未收录**：它的 `0001-Redirect-file-lookups-to-var-lib-rmtfs.patch`
  跟不上上游（`rmtfs.service.in` 处 `patch does not apply`），`prepare()` 直接失败。
  它想做的事（EFS 走目录而不是裸分区）现在由 `rmtfs` 包自己的单元 `-r -s -o /var/lib/rmtfs`
  加 `/usr/lib/tmpfiles.d/rmtfs.conf` 完成。
* **fastrpc 的 remote-heap 补丁不要装回来**：它假定 sensors PD 必须走 remote heap，但本机
  fastrpc 节点没有 `memory-region`，remote-heap 分配会把 DSP 打死（整机起不来）；
  而它想取代的 context-bank 路径在本板本来就是好的。
* **EL1 基础 DTB 默认启用 `venus`（2026-12-09 变更，补丁 0055）**：原先 7.2 阶段曾保留
  `venus = disabled`，现因 `xiaomi-book-iris`（`0.2.0-1`）已实机稳定验收且固件懒加载（未解码前
  不影响挂起），改为在 EL1 基础 DTB 中直接启用 `compatible = "certe,sc8180x-vpu-diag"` 的 `venus`
  节点（配合 `09_xiaomi_book_dtb` 即可原生走 `grub-mkconfig`，不再需要手工诊断条目）。EL2 overlay
  显式保持 `&venus` 为 `disabled`。
  下面保留 2026-10 在 7.2 上排查时的历史记录供参考。
  - `MP/0x16` assign **从 EL1 可用**：`src HLOS -> {0x0b:r, HLOS:rw}` 返回 0。6.18 上
    “六组全 -EINVAL”是 `qcom_tzmem` 走 SHM bridge 的差异（7.2 把 sc8180x 放进了
    blocklist、改走普通内存），不是 VTL1 拦截；
  - Venus510 的寄存器布局和主线 sm8250 **不同**：`0xB0000` wrapper 不能碰（第一笔写
    就挂死 NoC），中断状态/掩码/清除在 AON 组 `0xE000C/0xE0010/0xE0014`，AON/BRIC 要写
    `0xE2000=0`、`0xE2010=0`、`0xE0018=0x55`、`0xE0010=0x1F6`；
  - 当时手工投全部 reset 会让 `qcom_scm_pas_auth_and_reset(9)` 不返回。后续在
    7.3 上验证了现有驱动的两个 branch reset 和 PAS 顺序。
  - 当时 PAS auth 和 `mem_protect_video_var` 能过，旧 CPU_CS 地址访问会触发
    external abort 或挂死。从 Linux 调 PIL/6 也曾冻结整机。后续确认 CPU_CS
    在 `+0xd2000`，沿现有驱动的队列发布与 `CTRL_INIT` 顺序成功启动固件。
  - Windows 侧逆向结论（`qcdxkm8180.sys` 的 Venus510 上电序列、寄存器表）在
    `debug/windows-video/KMD-POWERON.md`（本机，不入库；二进制和反汇编同样不入库）。
* **`driver_deferred_probe_timeout` 用配置表达，不要改 `drivers/base/dd.c`**（见 §5.1）。
* **SLPI 在 EL2 下不要再去 EFI 侧折腾**：唯一能启动 SLPI 的是 EL1 内核；qebspil 的
  `std` 与 `abl` 两种 SCM 后端对 `pas_id=12` 都是"返回成功但核不启动"。电源域、
  metadata、加载顺序、启动顺序都已实测排除；在 EBS 阶段发 `PAS_SHUTDOWN` 会挂死整机。
  要传感器就回 EL1，要 KVM 就进 EL2，二者在这台机器上互斥。
* **SC8180X Type-C DP 音频暂缓（实验保存在 `exp/dp-audio` 分支）**：2026-12-11 实机排查发现，
  虽然 `sound` 节点挂载 `MultiMedia4` + `q6afedai DISPLAY_PORT_RX` + `mdss_dp0` 后能正常暴露
  `hw:0,3` 与 `DP0 Jack`（且 `DP0 Jack` 热插拔状态准确），但播放时 `q6afe` 向 ADSP 发送
  `AFE_PORT_CMD_DEVICE_START`（`0x100e5`）启动 `AFE_PORT_ID_HDMI_OVER_DP_RX`（`0x6020`）会无条件超时（`-110`，3s 与 6s 均超时），紧接着重试返回 `ADSP_EALREADY`（`0x9`），并拖住 PipeWire 导致整机无声。
  - 已排除 ASoC `prepare` 顺序问题（在 `sdm845_snd_prepare()` 中提前调用 `msm_dp_audio_prepare()` 打开 `MMSS_DP_AUDIO_CFG` 仍同样超时）。
  - 反汇编 Windows 音频驱动 `qcadcm8180.sys`（`0x14007bb78`）发现 Windows 在 `AFE_PARAM_ID_HDMI_CONFIG`（`0x10210`）之外还打包发送了两个 8 字节私有参数 `0x000102B5` 与 `0x000102B6`（`{ u32 minor_version = 1; u32 value; }`）；实测 `qcadsp8180.mbn` 接受这两个参数（均返回 `0`），但遍历 `(0..2, 0..1)` 后 `0x100e5` 仍超时。
  - 后续若继续攻克，需在 `qcadcm8180.sys` 中追踪 `[x20+60]`/`[x20+64]` 的来源并结合 `qcdxkm8180.sys` 的 DP 音频协作流程；上游 `sc8180x-primus` 与 `sc8180x-lenovo-flex-5g` 目前也均未启用 DP 音频。
* **GRUB 核是手工资产**：不要试图用 `grub-install`「修好」它。

---

## 8. 改动前后的检查清单

提交前至少跑一遍（都在仓库根目录）：

```sh
# 1. shell 语法
for f in scripts/*.sh packages/*/*.install packages/xiaomi-book-12.4-config/09_xiaomi_book_dtb; do
    bash -n "$f" || echo "FAIL $f"
done

# 2. PKGBUILD 的 source / sha256sums 数量一致（数组长度不等 makepkg 会直接报错）
for d in packages/*/; do (cd "$d" && bash -c '
    shopt -s nullglob; source ./PKGBUILD >/dev/null 2>&1
    [ "${#source[@]}" -eq "${#sha256sums[@]}" ] \
      && echo "ok   $PWD" || echo "MISMATCH $PWD"'); done

# 3. 真实哈希的本地源文件仍然是当前内容
for d in packages/*/; do (cd "$d" && bash -c '
    shopt -s nullglob; source ./PKGBUILD >/dev/null 2>&1 || exit 0
    bad=""
    for i in "${!source[@]}"; do
        h=${sha256sums[$i]:-}; s=${source[$i]}
        [ "$h" = SKIP ] && continue
        case "$s" in *::*|*://*) continue;; esac      # 只管本地文件
        printf "%s  %s\n" "$h" "$s" | sha256sum -c --status 2>/dev/null || bad="$bad $s"
    done
    [ -n "$bad" ] && echo "BAD HASH:$bad" || echo "ok   $PWD"'); done

# 4. 没有指向已删除文件/本机路径的悬空引用
git grep -nE 'SYSTEM-CONFIG|maintainer/|sync-panel-dkms|make-(firmware|sensors-registry)-tarball|regen-patches|drop-commits|/home/certe|aarch64-packages|qcom-slpi'
```

另外：

* 改了内核补丁集 → 确认 57 个补丁**编号连续**且 `linux-mibook-mainline/PKGBUILD`
  的 `_patches` glob 能匹配到它们；
* 改了 `09_xiaomi_book_dtb` → 用假 `/boot` 验证 §6 里的三种情况；
* bump 了 `pkgver`/`pkgrel` → 同步 `dkms.conf` 的 `PACKAGE_VERSION`（DKMS 包）与
  `iio-sensor-proxy-ssc` 的 `provides`；
* 发布前 → 确认 `repo/` 里没有已撤回的包（§3）。
