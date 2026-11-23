# cve-2019-2215-oppo-a77t
⚠️ 包括二进制源码和脚本以及介绍大部分都由AI完成，可能会存在不同部分的疏漏！

> 利用 CVE-2019-2215（binder UAF）在 Android 7 设备上交付 root 的完整工程。
> 内核任意写 → `modprobe_path` 劫持 → 内核态执行 → su 落地 → 可反复装卸。

## 这是什么

一套在设备本机运行的 Android root 交付包。在普通 app 域（Termux）里执行一条命令，
把 `su` 挂进系统 PATH；再执行一条把它卸干净，`su` 从 PATH 消失，之后还能再挂回来。
不改系统分区（只在 `/system/xbin` 上叠一层 tmpfs），**运行期不需要 adb**
（把包放到设备上这一步用任意文件通道即可）。

**验证环境**：Android 7 / 内核 3.18.31 / arm64 / SELinux Permissive，一台实测机。
**其他机型与内核版本均未验证。**

> 本包是作者在自有 `root-start/` 基线之上复制修改而来（该基线未随包分发）。
> 相对基线的每一处改动记在 [`docs/改动说明.md`](docs/改动说明.md)。

## 快速使用

1. 设备上安装授权端 `me.phh.superuser`（**必需**，否则 su 无人应答）。
   来源与核验指纹见 [`start_up/README.md`](start_up/README.md)。
2. 把整包放到设备上（adb push / 下载 / U 盘，任意文件通道）。
3. 在 Termux 里：

```sh
cd <包目录>
- 建议设置二进制和脚本可执行权限，否则会报一些奇怪🤔错误信息。
sh start_up/start.sh            # 交付 su
su -c id                        # → uid=0(root)
sh start_up/start.sh stop       # 卸载，su 从 PATH 消失
sh start_up/start.sh status     # 查看状态
```

完整子命令与判定方式见 [`start_up/README.md`](start_up/README.md)。

## 文档

| 想看什么 | 去哪 |
|---|---|
| 用法、子命令、授权端 APK | `start_up/README.md` |
| 架构、四个阶段、常量与二次开发 | `main/README.md` |
| 编译六个二进制、复现验证记录 | `src/README.md` |
| 许可审计、第三方来源核验 | `THIRD_PARTY_LICENSES.md` |
| 相对上游的改动与实测记录 | `docs/改动说明.md` |
| **已知未修问题**（P1–P4，暂无修复计划） | `docs/问题说明.md` |

## 编译

```sh
sh src/build.sh -o /tmp/out     # 5 个自研工具（Termux 就地编，或 NDK 交叉）
bash src/build_su.sh            # su（宿主 Linux + Android NDK r24，交叉静态）
bash src/verify_repro.sh        # 校验「随包源码 → main/bins/su」是否可复现
```

细节见 [`src/README.md`](src/README.md)。

## 许可

| 部分 | 许可 |
|---|---|
| 自研部分（`main/scripts/`、`start_up/`、`src/*.c`、`src/*.sh`、文档） | **MIT** |
| `src/Superuser_phhusson/` 源码树 | 混合（多数 Apache-2.0，root GPLv3） |
| **`main/bins/su`** | **GPLv3** |
| 授权端 APK `me.phh.superuser`（未随包） | **GPLv3** |

详见 [`LICENSE`](LICENSE) 与 [`THIRD_PARTY_LICENSES.md`](THIRD_PARTY_LICENSES.md)。

## 声明

安全研究与自有设备的提权验证用途，请只在你有合法处置权的设备上运行。

本包由作者自有 `root-start/` 基线复制修改而来（基线未随包分发）。
`src/probe26.c` 的触发原语参考自公开 PoC（上游 Project Zero bug 1942），
利用链为本工程实现 —— 详见 [`THIRD_PARTY_LICENSES.md`](THIRD_PARTY_LICENSES.md)。
