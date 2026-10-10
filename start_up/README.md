# start_up/ —— 用户域入口（在 Termux / app 域执行）

| 脚本 | 作用 |
|---|---|
| `start.sh` | `start` / `status` / `restart` / `stop`，默认 `start` |
| `status.sh` | 只读总览：已交付 / 已拆除 / 未完成 |
| `reset.sh` | 清物证，回到冷启动前的状态 |

架构与原理不在这里，见 [`../main/README.md`](../main/README.md)。

---

## 用法

```sh
cd <包目录>

sh start_up/start.sh            # 默认 start：劫持 + 点火 + 交付 su
su -c id                        # → uid=0(root)

sh start_up/start.sh status     # 当前是「已交付 / 已拆除 / 未完成」
sh start_up/start.sh stop       # 卸挂载 + 杀 daemon，su 从 PATH 消失
sh start_up/start.sh restart    # stop 再 start，整条链重装
sh start_up/reset.sh            # 清干净物证
```

### 子命令语义

| 命令 | 动作 | 判定依据 |
|---|---|---|
| `start`（缺省） | 写 `request=start` → 点火 → 内核侧交付 | `criterion` + `delivered` + `su` 可执行 |
| `stop` | 写 `request=stop` → 点火 → 内核侧拆除 | `criterion` + `stopped` + `su` 已消失 |
| `restart` | `stop` 后 `start` | 两者都要过 |
| `status` | 只读，不点火 | — |

运行时状态落在 `start_up/run/`（日志 `run/log/`、pid `run/pid/`、暂存 `run/stage/`），
**不入库**，见 `.gitignore`。

---

## 前置：授权端 APK `me.phh.superuser`

**必须先装。** su 在编译时就通过 `-DREQUESTOR="me.phh.superuser"` 把授权端包名
**烧进二进制**了；运行时它去拉 `me.phh.superuser/com.koushikdutta.superuser.RequestActivity`，
策略写进 `/data/data/me.phh.superuser/databases/su.sqlite`。没有这个 APK 就没有应答方，
`su -c` 会一直等。

### 本仓库不附带 APK —— 只给来源与可核验指纹

**实测这一份是从 AndroidFileHost 下载的**（第三方镜像站，上传者 `rahimali`），
AFH 页面标注 983.9KB，与本地文件 1007563 字节（983.95 KiB）吻合，即同一份。

但**产物本身是 F-Droid 的构建**，不是 AFH 自己编的 —— APK 里带着
`META-INF/fdroidserverid`、`META-INF/buildserverid`，签名证书主体是
`C=UK, O=fdroid.org, OU=FDroid, CN=FDroid`。
即：**F-Droid 构建并签名，第三方把它转载到了 AFH。**

| 项 | 值 |
|---|---|
| 包名 | `me.phh.superuser` |
| 版本 | `versionName=1.0.3.3` / `versionCode=1033` |
| 签名 | `CN=FDroid, O=fdroid.org` —— **仅 v1 / JAR 签名，无 APK Signing Block**，SHA1 |
| 构建时间 | 2016-01-21（`Created-By: 1.7.0_91`） |
| 大小 | 1007563 字节 / 983.95 KiB |
| **sha256** | `8350033f83e9029256046b1ca64519e9192f2b4a3e5bb8fdef679bbd8002ca9d` |

**精确源码**（据 F-Droid 的构建配方 `fdroiddata/metadata/me.phh.superuser.yml`）：
上游 `phhusson/Superuser` @ `1.0.3.3`，`subdir: Superuser`，配方里还有一条
`rm: Superuser/jni` —— **F-Droid 构建这个 APK 时把 `jni/` 删掉了**
（GPLv3 的 su 源码就在那里），所以 APK 里只剩 Java 应用本体。

> ⚠️ 随包的 `../src/Superuser_phhusson/` 是同一个 app 的**更晚的 fork**
> （HEAD `02959e6`），**不是** 1033 这次构建的精确源码。用它编出来的包名一致、
> 也能弹窗，但不是同一份产物。要复现 1033，请用上游 `phhusson/Superuser` 的 `1.0.3.3`。

取得方式（推荐优先级从高到低）：

1. **上游 / 官方** —— 源码 `github.com/phhusson/Superuser`；官方发布走 Google Play
   （`me.phh.superuser`）与 phh 的构建机 `superuser.phh.me`。
2. **F-Droid** —— 该 app 的元数据仍在 `fdroiddata`（`ArchivePolicy: 0`），
   可取其 `me.phh.superuser_1033` 归档。
3. **镜像兜底** —— Internet Archive 有 `me.phh.superuser_1033` 条目；
   AFH 这类第三方镜像（本仓库实测用的就是）**任何人都能上传**，只宜兜底。

拿到后自检：

```sh
sha256sum me.phh.superuser.apk
# 期望 8350033f83e9029256046b1ca64519e9192f2b4a3e5bb8fdef679bbd8002ca9d
```

> 为什么**不把 APK 二进制提交进仓库**：它是第三方签名的固定构建（2016 年），
> 本仓库无法为它的构建输入背书；放进来既不能保证新鲜度，也把第三方二进制的
> 再分发义务揽了进来（且它按 GPLv3 分发，见 `../THIRD_PARTY_LICENSES.md`）。
> 给出指纹让你自己取并核验，更安全。

### 两条安全提醒

1. **su 不校验 APK 的签名，只看包名。** phh 本人在 XDA 上说过：这个名字
   "没有认证、没有签名，任何人都能有一个叫这个名字的 app"。
   所以"装上了、能弹窗"只说明流程通了，**不代表那个 APK 可信** ——
   设备上同一时刻只能存在一个同名包，这是唯一的约束。
2. **这份 APK 只有 v1 签名**（没有 APK Signing Block）。Android 5.0–8.0 上
   v1-only 签名受 Janus 一类篡改手法影响，而本方案的验证机正是 Android 7。
   所以 F-Droid 签名能证明"它出自 F-Droid 构建"，但在设备上**不等于完整的
   完整性保证**。要更稳，就用上游源码自己重编一个并自签。

### 换包名的话要连 su 一起重编

包名是编译期常量。若改用别的授权端（比如自己签一个 `com.example.su`）：

```bash
PKG=com.example.su bash ../src/build_su.sh   # 等价于 -DREQUESTOR=\"com.example.su\"
```

只换 APK 不重编 su，su 仍会去找 `me.phh.superuser`，依旧无人应答。
（phh 本人也说过：改包名"需要重编 su 二进制"。）

顺带记一下这个 fork 的改包名手法：`Superuser/AndroidManifest.xml` 里写的
`package` 其实是 `com.koushikdutta.superuser`，真正的包名由 `build.gradle` 的
`applicationId f.text` 从 **`Superuser/packageName`** 文件读出（内容
`me.phh.superuser`）—— 改包名就改那个文件。
