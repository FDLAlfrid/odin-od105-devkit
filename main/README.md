# main/ —— 包体：二进制 + 执行链

```
main/
├── bins/       # 六个二进制（含 su）
└── scripts/
    ├── 0.vars_functions/   # prefabricate.sh：常量 + 公共函数（只被 source）
    ├── 1.hijack_kernel/
    ├── 2.trigger_kernel/
    ├── 3.vote_kernel/
    └── kernel_exec/        # 内核态入口 + sub/{root,down,su_daemon}_service.sh
```

用法不在这里，见 [`../start_up/README.md`](../start_up/README.md)。

---

## 工作原理

漏洞用的是 **CVE-2019-2215**（binder UAF）。两步走：

```
① 劫持：probe26 用 readv 自覆写链，一次链里双写
        selinux_enforcing = 0  与  modprobe_path = <payload>

② 点火：socket(30, SOCK_STREAM, 0)  ← 30 是未注册协议族
        内核 __sock_create → request_module("net-pf-30")
        → call_usermodehelper() 以 uid=0 / u:r:kernel:s0 执行 modprobe_path
```

点火后内核侧执行 `kernel_exec`，把 su 办完；用户侧通过**双重物证**判定成功，
不看点火的返回码。

> **不要用 `wb_trig_sock` 的 rc 判定成败。** 本次在本机实测的两例
> —— `wb_trig_sock 2`（AF_INET，已注册族）与 `wb_trig_sock 30`（未注册族）
> —— **返回值都是 0**，而只有 30 会真正触发。两次观察不足以支持"rc 恒为 0"
> 这样的普遍断言，但足以说明**它在这两例下不携带判定信息**，因此本包不依赖它。
> （对照实测见 [`../docs/改动说明.md`](../docs/改动说明.md) 的「实测中暴露并已修的三处」。）

## 四个阶段

| 目录 | 作用 |
|---|---|
| `1.hijack_kernel/` | 跑 probe26 改写内核（`-x` 校验 payload 有执行位） |
| `2.trigger_kernel/` | 清残留 → 写本轮动作 → 点火 → 打时间戳 |
| `3.vote_kernel/` | 轮询物证，判定「已交付」还是「已拆除」 |
| `kernel_exec/` | **内核态**入口；按 `run/request` 分派到 `root_service.sh` / `down_service.sh` |

## 物证（`start_up/run/` 下，运行时生成，不入库）

| 文件 | 含义 |
|---|---|
| `criterion` | 内核通道真的跑过（含 `u:r:kernel:s0` 与版本指纹） |
| `delivered` | su 真的交付完成 |
| `stopped` | 挂载已卸、daemon 已杀 |
| `request` | 本轮动作 `start` / `stop` |
| `fired_ts` | 本轮点火时刻，用于判新鲜度（防止拿旧物证冒充） |

## 拆除为什么也要点火

app 域没有 `umount` 权限。所以 `stop` 只是把 `stop` 写进 `run/request`，然后照常
劫持 + 点火，由内核侧分派到 `down_service.sh` 去卸载。**暂存区 `run/stage` 在拆除时
保留**，所以后续的 `start` 能直接重挂，不用重新复制 su。

---

## 二次开发

**改包只改一处**：常量集中在 `0.vars_functions/prefabricate.sh` ——

| 常量 | 作用 |
|---|---|
| `MARKER` | 版本指纹（改包改这里，物证会跟着变） |
| `TRIG_FAMILY` | 未注册的协议族号；被占用时换号 |
| `XBIN_DIR` / `SU_DST` | 挂载点与 su 落点 |
| `STAGE_DIR` | root 私有暂存区（拆除时保留，供重挂） |
| `CRITERION_FILE` / `DELIVER_FILE` / `STOPPED_FILE` / `REQUEST_FILE` / `FIRED_TS_FILE` | 物证文件名 |

**脚本纪律**：每个可执行脚本都是「`main()` 调用若干函数」的结构，`main "$@"` 收尾；
公共库（如 `prefabricate.sh`）只定义函数、由 `_lib_init` 装好，不单独执行。

**日志**：每个脚本按自身相对路径命名日志文件（`SCRIPT_TAG`），不会互相覆盖。

> 踩过的坑：被 `export` 的变量**不要再用 `-z` 判「未设置」来派生默认值** ——
> `sh "$script"` 拉起子脚本时会继承父级的 `LOG_FILE`，于是 `[ -z "$LOG_FILE" ]` 永远为假，
> 各阶段日志会全写进同一个文件（当时实测 17KB）。改成**无条件赋值**才各自成文件。

**包名不参与定位**：`SELF_ROOT` 是向上逐级找含 `main/` 的目录得到的，
所以改外层目录名不影响运行。
