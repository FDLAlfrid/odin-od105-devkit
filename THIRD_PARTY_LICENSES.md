# 第三方组件与再分发许可审计

公开仓库前对 `main/bins/` 六个二进制做的逐项溯源与许可核查（2026-10-07）。

---

## 一、`main/bins/` 逐个来源与许可

| 文件 | 大小 | 来源 | 许可 | 源码位置 | 可自建 |
|---|---|---|---|---|---|
| `probe26` | 32056 | 本工程自研（CVE-2019-2215 利用） | **MIT** | `src/probe26.c` | ✅ |
| `wb_trig_sock` | 6024 | 本工程自研 | **MIT** | `src/wb_trig_sock.c` | ✅ |
| `wb_mount` | 8424 | 本工程自研 | **MIT** | `src/wb_mount.c` | ✅ |
| `wb_runcon` | 7528 | 本工程自研 | **MIT** | `src/wb_runcon.c` | ✅ |
| `wb_dropuid` | 7608 | 本工程自研 | **MIT** | `src/wb_dropuid.c` | ✅ |
| `su` | 1435200 | phh Superuser 的 fork（`tyl12/Superuser_phhusson`，HEAD `02959e6`） | **GPLv3** | `src/Superuser_phhusson/` + `src/build_su.sh` + `src/su_stub_selinux.c` | ✅（复现验证见 `src/verify_repro.sh` + `src/verify/*.log`） |

**六个全部有源码**，没有需要「二进制再分发」的黑盒。

---

## 二、`su` 为什么是 GPLv3（关键）

`src/Superuser_phhusson/` 是**混合许可**，不是单一许可。容易误判成 Apache-2.0，
因为多数源文件头写的是 Apache-2.0；但树根的 `LICENSE` 是 GPLv3，而且**有一份
GPLv3 的文件参与了编译**：

| 文件 | 参与 su 编译 | 许可 | 版权 |
|---|---|---|---|
| `jni/su/binds.c` | ✅ | **GPLv3** | 2016 Pierre-Hugues Husson |
| `jni/su/hacks.c` | ✅ | 无文件头 → 随树默认 **GPLv3** | — |
| `jni/su/su.c` | ✅ | Apache-2.0 | 2015 phh、2010 Adam Shanks、2008 Zinx Verituse |
| `jni/su/daemon.c` | ✅ | Apache-2.0 | 2010 Adam Shanks、2008 Zinx Verituse |
| `jni/su/activity.c` | ✅ | Apache-2.0 | 2010 Adam Shanks、2008 Zinx Verituse |
| `jni/su/db.c` | ✅ | Apache-2.0 | 2013 Koushik Dutta |
| `jni/su/utils.c` | ✅ | Apache-2.0 | 2012 CyanogenMod |
| `jni/su/pts.c` | ✅ | Apache-2.0 | 2013 Tan Chee Eng |
| `jni/sqlite3/sqlite3.c` | ✅ | Public domain | SQLite |
| 树根 `LICENSE` | — | **GPLv3** | 2013 Koushik Dutta、2015 Pierre-Hugues Husson |

**判定**：`binds.c`（GPLv3）被链进 `su` 这个可执行文件 ⇒ 该二进制是含 GPLv3 代码的
组合作品，**整体必须按 GPLv3 分发**。

**兼容性**：Apache-2.0 对 GPLv3 是**单向兼容**的（Apache-2.0 → GPLv3 可以，
反过来不行）。所以把 Apache-2.0 的 `su.c` / `daemon.c` 等并入 GPLv3 的 su 是允许的，
只需**保留这些文件原有的 Apache-2.0 声明**（本仓库原样保留了，未删改）。

**我们自己的 `src/su_stub_selinux.c` 也会被链进 su**，它按 MIT 许可。MIT 与 GPLv3
兼容，因此不产生冲突；但最终产物 `su` 仍按 GPLv3 分发。

---

## 三、再分发 `su` 的合规清单

GPLv3 对「分发二进制」的要求，逐条对照：

- [x] **提供 GPLv3 全文** —— `src/Superuser_phhusson/LICENSE`（原样保留，未删改）
- [x] **保留所有版权声明** —— 各源文件头的 Copyright 行均未动
- [x] **保留 Apache-2.0 声明** —— `su.c` / `daemon.c` / `activity.c` / `db.c` / `utils.c` / `pts.c` 头部原样
- [x] **提供 Corresponding Source（§6）** —— `src/Superuser_phhusson/` 完整源码 +
      `src/build_su.sh` + `src/su_stub_selinux.c`；复现由 `src/verify_repro.sh` 验证，
      记录见 `src/verify/*.log`（本次：重编与 `main/bins/su` 逐字节相同，PASS）。
      注意该结论**依赖具体工具链**，换工具链需重跑验证
- [x] **§5(a) 修改标注** —— 不适用：本仓库内的副本未修改任何上游文件
      （本工程的增补是新增 `su_stub_selinux.c`，不是改写）。
      ⚠️ 这项当初是与仓库外的源树 `diff -rq` 得出的，**随包后无法从本仓库复核**；
      若需自证，请自行取上游 `phhusson/Superuser` 对比
- [ ] **若日后修改 `binds.c` / `hacks.c` 等 GPL 文件** —— 必须加显著声明，说明改了什么、改动日期

> ⚠️ 换一个新的 su 二进制时，请重跑 `sha256sum` 并同步更新 `src/README.md` 里的校验清单。

---

## 四、随附但未链进 `su` 的第三方

这些在源码树里，但 `build_su.sh` **不编译**它们（我们用 `su_stub_selinux.c` 替代了
libselinux 的三个符号）：

| 组件 | 许可 | 说明 |
|---|---|---|
| `jni/libsepol/` | LGPL-2.1 | 未参与编译；源码随附，保留其 `COPYING` |
| `jni/libselinux/` | Public domain（NSA `NOTICE`） | 只用到 `include/` 头文件；保留其 `NOTICE` |
| `jni/sqlite3/` | Public domain（SQLite blessing） | ✅ 参与编译，编译进 su |
| `Superuser/`（APK 工程 Java/res） | 随上游树 | 不参与 su 编译 |

保留完整源码树（约 15M）是有意为之：GPL / LGPL 的源码提供义务最稳妥，
也保留了走 AOSP `mmm` 构建路径的可能。

---

## 五、授权端 APK（`me.phh.superuser`）—— 未随包分发

它是 su 的**运行时依赖**（授权应答端），但**不是本仓库的构建产物**，也没有提交进仓库。

### 核验结果（2026-10-07）

| 项 | 值 |
|---|---|
| 取得渠道 | **AndroidFileHost**（第三方镜像站，上传者 `rahimali`，页面标 983.9KB） |
| 包名 | `me.phh.superuser` |
| 版本 | `versionName=1.0.3.3` / `versionCode=1033` |
| 签名 | `CN=FDroid, O=fdroid.org` —— F-Droid 构建签名；**仅 v1 / JAR，无 Signing Block** |
| 构建时间 | 2016-01-21（`Created-By: 1.7.0_91`） |
| 大小 | 1007563 字节 / 983.95 KiB（与 AFH 页面标注吻合） |
| sha256 | `8350033f83e9029256046b1ca64519e9192f2b4a3e5bb8fdef679bbd8002ca9d` |

**渠道与产物的关系要说清楚**：下载渠道是 AFH（任何人都能上传），但**产物本身是
F-Droid 构建并签名的**（`META-INF/fdroidserverid`、`buildserverid` +
`CN=FDroid` 签名），第三方只是转载。**产地是 F-Droid，渠道是 AFH。**

里外对得上：su 二进制里烧的 `me.phh.superuser/com.koushikdutta.superuser.RequestActivity`
与该 APK 内声明的组件一致。

### 许可判定 —— **按 GPLv3 对待**

**权威依据**：F-Droid 的元数据 `fdroiddata/metadata/me.phh.superuser.yml` 明写
**`License: GPL-3.0-only`**，`SourceCode: https://github.com/phhusson/Superuser`。

容易误判成 Apache-2.0 的原因，以及为什么不应这么判：

| 观察 | 说明 |
|---|---|
| APK 内**只有 `classes.dex` + 资源，无任何 `.so`** | 确实没链入 C 代码 —— 但这不是许可判定的依据 |
| Java 源码头多为 **Apache-2.0**（2013 Koushik Dutta） | 那是从 koush 原版继承的文件级声明；**文件级声明不等于整个 app 的对外许可** |
| F-Droid 配方里有 **`rm: Superuser/jni`** | GPLv3 的 `binds.c` 就在 `jni/` 下，**构建 APK 时被删掉了**，所以 APK 里没有它 |

⇒ **对外的许可声明是 GPLv3（app 级），我们按 GPLv3 对待这个 APK**，
不因为"文件头写着 Apache-2.0、里面没有 GPL 的目标文件"就降级判定。
（与 su 的结论一致：`su` 也是 GPLv3。）

**精确源码**：上游 `phhusson/Superuser` @ `1.0.3.3`，`subdir: Superuser`。
注意随包的 `src/Superuser_phhusson/` 是**更晚的 fork**（HEAD `02959e6`），
**不是** 1033 这次构建的精确源码 —— 能用，但不是同一份产物。

### 为什么不提交进仓库

1. 它是**第三方签名**产物（F-Droid 签名），本仓库无法为其构建输入背书；
2. 它是 2016 年的固定构建，放进仓库反而锁死版本、拿不到修复；
3. 它按 **GPLv3** 分发，入库就把它连同 su 的再分发义务一起揽进来。

因此在 README 中给出**渠道 + 产地 + sha256 指纹**，由使用者自己获取并核验。

### 完整性提醒（安全）

- **su 不校验 APK 的签名，只看包名。** phh 在 XDA 上说过：这个名字"没有认证、
  没有签名，任何人都能有一个叫这个名字的 app"。设备上同一时刻只能存在一个同名包 ——
  这是唯一约束。所以"能弹窗"不代表 APK 可信。
- **该 APK 仅 v1 签名**（无 APK Signing Block，SHA1）。Android 5.0–8.0 上 v1-only
  签名受 Janus 一类篡改手法影响，而本方案目标机正是 Android 7。F-Droid 签名可证
  "出自 F-Droid 构建"，但在设备上**不构成完整的完整性保证**。

---

## 六、漏洞利用代码的声明

`src/probe26.c` 针对 **CVE-2019-2215**（binder UAF，即 Project Zero
[bug 1942](https://bugs.chromium.org/p/project-zero/issues/detail?id=1942)）的利用，
属已公开披露并已修复的内核漏洞。公布本代码用于**安全研究、教学与自有设备的提权验证**，
请只在你拥有合法处置权的设备上运行。

### 归属（说准确：哪些是参考的，哪些是自己的）

**触发原语参考自公开 PoC** ——
`github.com/DimitriFourny/cve-2019-2215`（本工程开发时的本地副本 HEAD `46f7f7a`，
其上游就是 Project Zero bug 1942 的复现器）。以下几步与该 PoC / P0 复现器同源：

- `/dev/binder` + `BINDER_THREAD_EXIT`(0x40046208) 释放 `binder_thread`
- `epoll_ctl(EPOLL_CTL_ADD → EPOLL_CTL_DEL)` 制造 UAF
- `sched_setaffinity` 钉核压竞态窗口

**利用链是本工程自己的实现** —— 该 PoC 的链路是 `writev`（泄漏 task_struct 地址）+
`recvmsg`（改写 `addr_limit`）+ 直接改 `cred.uid/gid`；而 `probe26.c` 走的是
**readv 自覆写链 → 一次链双写 `selinux_enforcing` 与 `modprobe_path`**，
进而借 `call_usermodehelper` 拿内核态执行。两者路径不同。

对账结果（归一化空白后求两文件逐行交集）：**仅 19 行相同**，且全部是
`#include` / `return 0;` / 花括号一类样板；函数名、结构体偏移常量、魔数地址
（PoC 的 `0xcafecafe` / `0x1000000000` / `INIT_USER_NS` 等）在本文件中一概不存在。

`probe26.c` 许可沿用本仓库的 **MIT**（见根 `LICENSE`）。

---

## 七、本仓库自身

自研部分（`main/scripts/`、`start_up/`、`src/probe26.c`、`src/wb_*.c`、
`src/su_stub_selinux.c`、`src/build*.sh`、文档）采用 **MIT**，见根目录 `LICENSE`。

MIT 与 GPLv3 兼容，因此与 GPLv3 的 `su` 同仓分发不冲突 —— 双方是独立可执行文件，
通过 `exec` / socket 交互，属 GPLv3 §5 意义上的**聚合（aggregation）**，
本仓库的脚本不会被 GPLv3 传染。
