# odin-od105-devkit

CVE-2019-2215 的临时 root 交付包。在 3.18.31 / arm64 内核上拿一次内核任意写，劫持 `modprobe_path`，让内核自己把 payload 拉起来，再在 `/system/xbin` 上叠一层 tmpfs，把 su 放进去。重启后一切回到原样，也可以当场 `start.sh stop` 拆掉。

仓库早期叫 `cve-2019-2215-oppo-a77t`，随包的 docs 里还留着那台 OPPO A77t 的实测记录。现在的目标机是坚果 Pro（od105）。两台都是 Android 7 / 3.18.31 / arm64，但内核地址不一样。换机时从目标机的 `System.map` 重新取 `selinux_enforcing` 和 `modprobe_path`，别抄旧数。

## 这台机器能做什么，不能做什么

能拿到 uid 0 的 root shell，su 在 `/system/xbin`，应用域通过 `me.phh.superuser` 授权。不刷 boot，不刷 recovery，不改 system 分区，只在 `/system/xbin` 上盖一层 tmpfs。重启全部消失。

不能拿它刷机。锤子的 aboot 对 boot/recovery 做 RSA 验签，devinfo 也是锁着的，改过的镜像起不来。坚果 Pro 的 9008 工程线在这台机上点不亮，真要救砖得开盖短接测试点。所以拿到 root 之后别顺手去改 boot，否则从“重启恢复”变成“拆机救砖”。

前置条件：内核没打 2215 补丁、arm64、KASLR 关、lockdep 关、`CONFIG_MODULES=y`、`/data/local/tmp` 可执行。实测机是 SELinux Permissive；利用链本身会清零 `selinux_enforcing`，但 Enforcing 启动的机器没验过授权弹窗那条路。

这份包的代码和文档有相当一部分是借助 AI 写的，我没逐行审完。当实验品看，用之前自己读一遍脚本。

## 用法

设备上先装 `me.phh.superuser`。su 在编译期就把这个包名写死了，没有它 `su -c` 会一直等。仓库不附 APK，来源和 sha256 在 [start_up/README.md](start_up/README.md)，自己核验。

把整包放到设备上（adb push、下载、U 盘都行）。运行期不需要 adb。脚本和二进制要有 exec 位，`probe26` 会对 payload 做 `access(X_OK)`，644 会报“payload 不存在或不可执行”。

```sh
cd <包目录>
chmod +x main/bins/* main/scripts/*/*.sh main/scripts/*/*/*.sh start_up/*.sh 2>/dev/null
sh start_up/start.sh            # 劫持 + 点火 + 交付 su
su -c id                        # uid=0(root)
sh start_up/start.sh status     # 已交付 / 已拆除 / 未完成
sh start_up/start.sh stop       # 杀 daemon，卸 tmpfs，su 从 PATH 消失
sh start_up/start.sh restart    # stop 再 start
```

`start.sh` 默认就是 `start`。拆除也走内核通道，因为 app 域没有 `umount` 权限。子命令的细节和判定方式在 [start_up/README.md](start_up/README.md)。

## 文档

- [start_up/README.md](start_up/README.md)：用法、授权端 APK 的来源与指纹
- [main/README.md](main/README.md)：架构、四个阶段、常量、二次开发
- [src/README.md](src/README.md)：六个二进制的来源、编译与冒烟验证
- [docs/改动说明.md](docs/改动说明.md)：相对自有基线的改动和 2026-10-07 实测记录
- [docs/问题说明.md](docs/问题说明.md)：P1–P4 已知未修问题，暂无修复计划
- [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md)：第三方来源与许可核验

## 编译

```sh
sh src/build.sh -o /tmp/out     # 五个自研工具，Termux 就地编或 NDK 交叉
bash src/build_su.sh            # su，宿主 Linux + Android NDK r24，交叉静态
bash src/verify_repro.sh        # 校验随包源码能否复现 main/bins/su
```

细节在 [src/README.md](src/README.md)。

## 许可

自研部分（`main/scripts/`、`start_up/`、`src/*.c`、`src/*.sh`、文档）按 MIT 分发。`src/Superuser_phhusson/` 是混合许可，多数 Apache-2.0，su 本体 GPLv3。`main/bins/su` 和授权端 APK `me.phh.superuser` 都是 GPLv3，APK 不随包分发。

详见 [LICENSE](LICENSE) 和 [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md)。

## 声明

只在你有合法处置权的设备上跑。这是提权代码，不是普通工具。

本包从作者自有的 `root-start/` 基线复制修改而来，基线不随包分发。`src/probe26.c` 的触发原语参考公开 PoC（Project Zero bug 1942），利用链是本工程自己接的。
