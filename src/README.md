# src/ —— main/bins 里全部二进制的源码与编译方式

> 2026-10-07 修订：先前本文件写「su 是外部预编译产物、没有源码」，**这是错的**。
> su 就是随包附带的 `Superuser_phhusson/` 这份源码编出来的，`build_su.sh` 也在本目录。
> 同时 `wb_mount/wb_runcon/wb_dropuid` 三个 .c 原先是按二进制 `strings` 重建的，
> 现已换回原始源码。**本文件不再引用仓库之外的路径。**

## 一、编译环境

五个自研二进制的共同特征（设备上 `file` 的结果）：

```
ELF 64-bit LSB pie executable, ARM aarch64,
interpreter /system/bin/linker64, for Android 24, built by NDK r24 (8215888)
```

即 **aarch64 / Android API 24 / 动态 PIE**。两种可复现方式：

**① Termux 就地编译（最省事，推荐）**
```
pkg install clang -y
sh src/build.sh -o <输出目录>
```

**② 宿主机 NDK 交叉编译**
```
export NDK=/path/to/android-ndk-r24
CC=$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android24-clang \
  sh src/build.sh -o /tmp/out
```

`build.sh` 不带 `-o` 时默认输出到 `../main/bins/`（会**直接覆盖线上二进制**，建议
先 `-o` 到别处、`cmp` 过再覆盖）。

`su` 单独走 `src/build_su.sh`，只能在宿主 Linux + NDK r24 上交叉静态编译，见第三节。

## 二、逐个二进制

| 文件 | 大小 | 用途 | 源码 |
|---|---|---|---|
| `probe26` | 32056 | CVE-2019-2215 利用：readv 自覆写链 → 一次链双写 `selinux_enforcing` 与 `modprobe_path` | ✅ `probe26.c`（**v1.2**，`fopen(...,"a")` 版） |
| `wb_trig_sock` | 6024 | `socket(未注册族)` 触发内核 `request_module` → `call_usermodehelper` | ✅ `wb_trig_sock.c` |
| `wb_mount` | 8424 | 裸 `mount(2)`/`umount2(2)` 封装：bind / robind / rbind / remount-ro / umount / ismnt | ✅ `wb_mount.c`（原始） |
| `wb_runcon` | 7528 | 写 `/proc/self/attr/<attr>` 后 exec（把 daemon 落到 `u:r:shell:s0`） | ✅ `wb_runcon.c`（原始） |
| `wb_dropuid` | 7608 | 降权到指定 uid/gid 后 exec（排查期区分「能力来自 uid 还是 SELinux 域」） | ✅ `wb_dropuid.c`（原始） |
| `su` | 1435200 | phh Superuser 的 su（客户端 + daemon） | ✅ 随包 `Superuser_phhusson/`，脚本 `build_su.sh`（复现验证见 `verify_repro.sh` + `verify/*.log`） |

**六个全部有源码，没有一个是黑盒。**

四个 `wb_*.c` 与 `probe26.c` 现在都在本目录，就是当初在设备上编译用的那份。
注意别拿别处的旧副本——
那份是 **v1.1**，日志头会留 185 字节 NUL 空洞；线上二进制是 **v1.2**。

### 单条编译命令（等价，可单独用）

```
clang -O2 -std=c11 -Wall -Wextra -fPIE -pie -o probe26       probe26.c
clang -O2 -std=c11 -Wall -Wextra -fPIE -pie -o wb_trig_sock  wb_trig_sock.c
clang -O2 -std=c11 -Wall -Wextra -fPIE -pie -o wb_mount      wb_mount.c
clang -O2 -std=c11 -Wall -Wextra -fPIE -pie -o wb_runcon     wb_runcon.c
clang -O2 -std=c11 -Wall -Wextra -fPIE -pie -o wb_dropuid    wb_dropuid.c
```

### 冒烟验证（本次实测结果）

| 命令 | 期望 | 实测 |
|---|---|---|
| `wb_mount ismnt /system/xbin` | 挂载中 rc=0 | ✅ rc=0 |
| `wb_mount bind a b` → `ismnt b` → `umount b` → `ismnt b` | 0 / 0 / 0 / 1 | ✅（root 下往返通过） |
| `wb_mount` 无参 / 未知子命令 | 打 usage，rc=2 | ✅ |
| `wb_trig_sock 30` | rc=0（rc 不携带判定信息） | ✅ rc=0 |
| `wb_runcon exec u:r:shell:s0 /system/bin/sh -c 'id;cat /proc/self/attr/current'` | `uid=0 … u:r:shell:s0` | ✅ |
| `wb_dropuid 10102 10102 /system/bin/sh -c id` | `uid=10102`（非 root 调用会 `setgroups: Operation not permitted`，属正常） | ✅ |
| `probe26 -p <payload> -L <log> -y -q` | `result=OK` | ✅（payload 必须有执行位，`access(X_OK)`） |

## 三、su —— 本机这份 phh Superuser fork 编出来的

```
sha256  9646e8da6d798e89891eb26daa47cddb215531361e1f8a7ef4abe7fc2d73f948
size    1435200
file    ELF 64-bit LSB executable, ARM aarch64, statically linked,
        for Android 24, built by NDK r24, stripped
```

### 3.1 源码在哪

```
src/Superuser_phhusson/   （即本目录的 Superuser_phhusson/ 子树）
├── Android.mk                    # AOSP 树内构建（mm/mmm），产物 /sbin/su
├── Superuser/
│   ├── packageName               # 内容就是 me.phh.superuser
│   └── jni/
│       ├── Android.mk            # LOCAL_LDFLAGS := -static，含 hacks.c/binds.c
│       ├── Application.mk        # APP_ABI := arm64-v8a, APP_PIE = true
│       ├── sqlite3/sqlite3.c
│       └── su/  su.c daemon.c activity.c db.c utils.c pts.c hacks.c binds.c
```

真正参与编译的是 `Superuser/jni` 子树（10 个 .c）。

### 3.2 它不是一个「纯 phh 上游」

`git log` 显示这是一个 **fork**：

```
origin  https://v6.gh-proxy.org/https://github.com/tyl12/Superuser_phhusson.git
02959e6 comment. change jni su -> xmsu.
```

带 **xmsu 改动**，二进制里能直接看到：

```
/data/xmsu  /data/xmsu/binds  /data/xmsu/init
/dev/xmsu  /dev/xmsu/xmsu  /sbin/xmsu  /system/xbin/xmsu
u:r:xmsu:s0   u:r:xmsu_light:s0   u:object_r:xmsu_daemon:s0
```

而**授权端仍是 phh 的**：`-DREQUESTOR="me.phh.superuser"`，二进制里是
`me.phh.superuser/com.koushikdutta.superuser.RequestActivity`、
`/data/data/me.phh.superuser/databases/su.sqlite`、`/dev/me.phh.superuser.daemon`。
所以设备上 `pm list packages | grep phh` 必须能看到 `me.phh.superuser`，弹窗才有人应答。

> **授权端 APK 不在本仓库内**（它是第三方签名产物，且包名是编译期烧进 su 的常量）。
> 实测那份的渠道是 AndroidFileHost、产地是 F-Droid（v1 签名 `CN=FDroid`，
> versionCode 1033），按 **GPLv3** 对待。来源、核验指纹与换包名的重编方法，
> 见仓库根 `README.md` 的「授权端 APK」一节，以及 `THIRD_PARTY_LICENSES.md` 第五节。

xmsu 那几处（`setexeccon("u:r:xmsu:s0")`、`/data/xmsu/init` 里的初始化脚本、
`/dev/xmsu` 下的 bind）在本设备策略里**没有对应 type / 目录**，调用会返回 -1，
源码里都做了容错（忽略返回值或 LOGE 后 return），不影响本方案用到的
`su --daemon` + `su -c` 主链路。

### 3.3 怎么编 —— 不用 ndk-build，直接用 NDK clang

`jni/Android.mk` 依赖 AOSP 变量（`TARGET_OUT_*`）、`libcutils/libselinux/libsepol`
静态库，以及 AOSP 树里的 `jni/libselinux` 构建脚本，**NDK 独立环境跑不通**；
`ndk-build` 会失败。所以走 `src/build_su.sh`：直接把那 10 个 .c 交给 NDK clang，
再补一个 `su_stub_selinux.c` 提供 libselinux 的三个符号。

```bash
# 宿主 Linux + Android NDK r24
bash src/build_su.sh

# 路径不对时用环境变量覆盖（默认值即本机那份）
NDK_BIN=/path/to/ndk/24.0.8215888/toolchains/llvm/prebuilt/linux-x86_64/bin \
SRC_ROOT="/path/to/Superuser_phhusson/Superuser/jni" \
OUT=/tmp/out  PKG=me.phh.superuser \
  bash src/build_su.sh
```

等价于这一条命令：

```bash
aarch64-linux-android24-clang \
  -O2 -std=gnu11 -fno-emulated-tls \
  -DSQLITE_OMIT_LOAD_EXTENSION -DREQUESTOR=\"me.phh.superuser\" \
  -Ilibselinux/include -Isqlite3 -Isu \
  -static -o su \
  su/su.c su/daemon.c su/activity.c su/db.c su/utils.c su/pts.c \
  su/hacks.c su/binds.c sqlite3/sqlite3.c \
  /path/to/src/su_stub_selinux.c          # 在 Superuser/jni 下执行
```

### 3.4 两个必须知道的坑

**① `-fno-emulated-tls` 不能省。** 否则 su 在 Android 7（Bionic）静态启动时直接 abort：

```
error: "<path>": executable's TLS segment is underaligned:
       alignment is 8, needs to be at least 64 for ARM64 Bionic
```

NDK r24 的 `aarch64-linux-android*` triple 默认开**模拟 TLS（emutls）**，`__thread`
变量被编译成 `__emutls_v.NAME`（普通 .data + 运行时 malloc），根本不进 `.tdata/.tbss`，
于是 `PT_TLS` 只剩 Bionic 自带那 8 字节、对齐 8 的段，`__bionic_check_tls_alignment()`
直接判失败。加了 flag 后，配合 `su_stub_selinux.c` 里那个
`__attribute__((aligned(64), used))` 的 `__thread char g_tls_align64[64]`，
`PT_TLS` 对齐才顶到 `0x40`（`nm` 可见 `B g@0x40`），检查通过。

**② `su_stub_selinux.c` 是必需的补丁文件。** su 源码只用到 libselinux 的三个符号：
`su.c` 的 `setexeccon("u:r:xmsu:s0")`、`daemon.c` 的 `setfilecon(...)` 与
`setfscreatecon("u:object_r:xmsu_daemon:s0")`。NDK 里没有 libselinux，AOSP 树里的
`jni/libselinux + jni/libsepol` 又编不出来 —— 故在此最小重实现（本质是往
`/proc/self/attr/*` 写字符串 / 设 `security.selinux` xattr，不需要 libsepol 的策略解析）。
少了它，链接期会报 `undefined symbol: setexeccon / setfilecon`
（`build_su.sh` 失败时会在输出目录留下 `su_build_static.log` / `su_build_pie.log`）。

### 3.5 复现验证

「`main/bins/su` 可由本仓库源码重建」是一条**强断言**，所以它配了可复核的记录：

```sh
bash src/verify_repro.sh      # 重编 → 与 main/bins/su 逐字节比对 → 写日志
```

脚本会把「工具链版本、重编 sha256、基准 sha256、cmp 结果、PASS/FAIL」写进
`src/verify/repro-<时间戳>.log`。本次结果（2026-10-07，NDK r24 的
`aarch64-linux-android24-clang`，clang 14.0.1）：

| 项 | 值 |
|---|---|
| 重编（strip 后） | 1435200 B，sha256 `9646e8da6d798e89891eb26daa47cddb215531361e1f8a7ef4abe7fc2d73f948` |
| `main/bins/su` | 1435200 B，sha256 `9646e8da6d798e89891eb26daa47cddb215531361e1f8a7ef4abe7fc2d73f948` |
| `cmp` | 相同 → **PASS** |

即：**在本机这套工具链下，随包源码能编出与随包二进制逐字节相同的 su**。

**范围说明**（不要把这条读大了）：

- 它只验证「随包源码 → 随包二进制」这一条；
- 它**不**验证「随包源码 == 上游原始源码」—— 那是溯源问题，见
  `../THIRD_PARTY_LICENSES.md`；
- 工具链版本变了请重跑本脚本。**换工具链后产物未必仍逐字节一致**，
  这是正常的，不必当作回归。

`build_su.sh` 已把 strip 步骤内置（未 strip 版另存为 `su.unstripped`）。

### 3.6 换二进制后要重验

```
daemon 域仍为 u:r:shell:s0   →  cat /proc/<pid>/attr/current
su -c id 仍返回 uid=0        →  timeout 10 /system/xbin/su -c id </dev/null
授权弹窗仍能起来             →  pm list packages | grep me.phh.superuser
```

覆盖 `main/bins/su` 前先 `cmp` 一下新旧。

## 四、打包时的校验清单

```
cd main/bins
sha256sum -c <<'EOF'
da42de8644ca3649f2b5c16a59901539d45e7e3f5b408d4de98ef98009dce2d2  probe26
9646e8da6d798e89891eb26daa47cddb215531361e1f8a7ef4abe7fc2d73f948  su
85f273539fe240c4ca3acdae898142b94db7c512505430acd9e59e469e8cdc1e  wb_dropuid
bcadc760024b85305d3cf11fe7683ab0cbe846325fff1325a93d81bb5bbb5b27  wb_mount
a5daab085b3995980e28a27e2e3ce458942ffc2ad5847dcf90bff4e7be3c6677  wb_runcon
e33913fd4902e6094c53f0296c70698d82570da8d386d8fb3dc96bb690675956  wb_trig_sock
EOF
```

另外别忘了 **脚本要有 exec 位**：`probe26` 对 payload 做 `access(X_OK)`，
`main/scripts/kernel_exec/main.sh` 是 644 的话劫持会直接失败（实测踩过）。
