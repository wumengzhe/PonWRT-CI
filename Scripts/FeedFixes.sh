#!/bin/bash
# SPDX-License-Identifier: MIT

# feed 热修：移除对当前上游版本已冗余或已失效的 feed 补丁
# 在 Custom Packages 步骤（feeds update/install 之后、make 之前）执行。
#
# 背景（2026-10-19）：immortalwrt/packages 将 miniupnpd bump 到 2.3.11 后，
# 以下三个补丁对 2.3.11 已不可用（曾导致 PonWRT-CI run#2 两个 job 构建中断）：
#   020-descr-filter-fix.patch —— 上游 miniupnp 2.3.11 已合并该「权限行解析器重写」
#                                 （tarball 内 upnppermissions.c 已含 iseol/get_sep/dot_cnt，
#                                  与 git tag miniupnpd_2_3_11 逐字节一致），quilt 应用必报
#                                  reversed/already-applied 而失败；
#   030-allow-private-fix.patch —— 上游已含修复形态（upnpsoap.c 为 if (GETFLAG(ALLOWPRIVATEIPV4MASK))）；
#   040-improve-logging.patch   —— 补丁过期（miniupnpd.c 12 个 hunk 挂 4 个，含 #ifdef 结构调整）。
# 保留并可干净应用的补丁：010-upnp-igdv2-compat、900-miniupnpd-format-xml（已本地实打验证 rc=0）。
#
# 维护说明：仅当 PKG_VERSION 仍为 2.3.11 时移除；feed 日后刷新/删除这些补丁后，
# 对应条目即可删除（文件不存在时 rm -f 自然无操作）。

fix_miniupnpd() {
	local PKG_DIR="./feeds/packages/net/miniupnpd"
	local MK="$PKG_DIR/Makefile"
	[ -f "$MK" ] || return 0

	local VER
	VER=$(grep -m1 '^PKG_VERSION:=' "$MK" | cut -d= -f2 | tr -d ' \r')
	if [ "$VER" != "2.3.11" ]; then
		echo "FeedFixes: miniupnpd PKG_VERSION=$VER (非2.3.11)，跳过热修"
		return 0
	fi

	local P
	for P in 020-descr-filter-fix.patch 030-allow-private-fix.patch 040-improve-logging.patch; do
		if [ -f "$PKG_DIR/patches/$P" ]; then
			rm -f "$PKG_DIR/patches/$P"
			echo "FeedFixes: removed redundant/broken miniupnpd patch: $P"
		fi
	done
}

# an7581-evb-multievb 的 DEVICE_PACKAGES 引用了一个「有定义但不会生成」的 kmod。
# 背景（2026-11-09 run#8）：上游 target/linux/airoha/image/an7581.mk 给该 profile 写了
# kmod-sound-soc-an7581-wm8960。package/kernel/linux/modules/sound.mk:290 虽有对应的
# KernelPackage 定义，但它带 $(call AddDepends/sound) 与 +kmod-sound-soc-an7581
# 等依赖，依赖链未闭合，包不会进 packages.adb；开启该 profile 后 per-device rootfs
# 阶段 apk 实测报 "no such package"，target/linux/install 整体失败，
# 16 台 AN7581 实机固件连带全部不出件（AN7583 的 EVB 依赖简单，已全绿）。
# 官方 configs/an7581.config 默认不开 evb-multievb，所以上游 CI 从未走过这条链。
# 处理：EVB 声卡驱动对公版评估板非必需，编译前把这个词从 DEVICE_PACKAGES 摘掉。
# 无条件摘除是有意为之——包「有定义」不等于「能安装」，不能用源码定义做门控；
# 幂等，上游若日后修好依赖链可直接删除本函数。
fix_an7581_evb_packages() {
	local MK="./target/linux/airoha/image/an7581.mk"
	[ -f "$MK" ] || return 0

	if grep -q 'kmod-sound-soc-an7581-wm8960' "$MK"; then
		sed -i 's/ kmod-sound-soc-an7581-wm8960//g' "$MK"
		echo "FeedFixes: an7581-evb-multievb 摘除无法生成的 kmod-sound-soc-an7581-wm8960"
	else
		echo "FeedFixes: an7581-evb-multievb 已无 wm8960（幂等）"
	fi
}

# 2026-12-20 immortalwrt/packages (commit 3a9f8b5d) 删除 lang/rust 与 rust/host，
# Rust 构建助手与工具链迁入 OpenWrt 主树（include/rust-package.mk、tools/rust）。
# pbs05/openwrt-pon-userspace 的 airoha-ponctl / airoha-pon-daemons 仍硬引用
# $(TOPDIR)/feeds/packages/lang/rust/rust-package.mk，导致 PWRT-ALL 三个编译 job
# 全挂在 Compile Firmware：
#   Makefile:16: feeds/packages/lang/rust/rust-package.mk: No such file or directory
# 处理：迁移到 $(INCLUDE_DIR)/rust-package.mk，由 GENERAL.txt 的
# CONFIG_RUST_TOOLCHAIN_PREBUILT=y 提供预编译工具链。新版 rust-package.mk 强制
# --offline 且要求 vendor tarball，而这两个包只拷 Cargo.toml/lock/src，无 vendor，
# 故在 BuildPackage 之前从固化的 Build/Compile 中移除 --offline，允许 cargo 在线拉 crate。
# 幂等；上游日后迁移后可删除本函数。
fix_pon_rust_packages() {
	local MK
	for MK in ./feeds/pon_userspace/airoha-pon-daemons/Makefile \
	          ./feeds/pon_userspace/airoha-ponctl/Makefile; do
		[ -f "$MK" ] || continue

		if grep -q 'feeds/packages/lang/rust/rust-package.mk' "$MK"; then
			sed -i \
				-e 's|^include \$(TOPDIR)/feeds/packages/lang/rust/rust-package.mk$|include $(INCLUDE_DIR)/rust-package.mk\n_PON_CARGO_COMPILE := $(Build/Compile)\nBuild/Compile = $(subst --offline,,$(_PON_CARGO_COMPILE))|' \
				-e 's/^PKG_BUILD_DEPENDS:=rust\/host$/PKG_BUILD_DEPENDS:=/' \
				-e 's/\$(RUST_ARCH_DEPENDS)/$(RUST_PKG_DEPENDS)/g' \
				"$MK"
			echo "FeedFixes: $MK 迁移至 include/rust-package.mk（移除 --offline，允许在线 cargo）"
		else
			echo "FeedFixes: $MK 已迁移（幂等）"
		fi
	done
}

fix_miniupnpd
fix_an7581_evb_packages
fix_pon_rust_packages
