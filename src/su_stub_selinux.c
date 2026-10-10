/* SPDX-License-Identifier: MIT —— 注意：本文件会被链进 GPLv3 的 su，产物按 GPLv3 分发 */
/*
 * su_stub_selinux.c —— 补齐 libselinux 的三个符号，使 su 能自包含静态链接
 *
 * 背景：Superuser_phhusson 的 su 源码里只用到 **三个** libselinux 符号：
 *   daemon.c: setfscreatecon("u:object_r:xmsu_daemon:s0")
 *   daemon.c: setfilecon(path, "u:object_r:system_file:s0")
 *   su.c    : setexeccon("u:r:xmsu:s0")
 * 而 jni/libselinux + jni/libsepol 是 AOSP 源码树（需要 Android 源码环境 / AOSP 变量才能编），
 * NDK 独立环境编不出来，NDK 里也没有 libselinux。这三个函数的实现都只是
 * 「往 /proc/self/attr/ 下写一个字符串」或「设 security.selinux xattr」，
 * 不需要 libsepol 的策略解析 —— 故在此最小重实现，产出真正的自包含静态 su。
 *
 * 行为说明：设备策略里没有 xmsu/xmsu_daemon/system_file 以外的自定义 type 时，
 * 这些调用会返回 -1；调用点都做了容错（忽略返回值或 LOGE 后 return），不影响主体功能。
 */
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/xattr.h>
#include <unistd.h>

/*
 * ★ 关键：把 PT_TLS 的 p_align 顶到 64
 *
 * NDK r24 编译出的 aarch64 静态可执行文件，其 TLS 段（.tdata/.tbss）默认只有 8 字节对齐，
 * 而 Android 7（Bionic）的静态可执行文件在 __init_static_tls() -> __bionic_check_tls_alignment()
 * 里会检查：
 *     error: "<path>": executable's TLS segment is underaligned:
 *            alignment is 8, needs to be at least 64 for ARM64 Bionic
 * 然后直接 abort —— 即 su 根本起不来（本机实测原样：su_daemon.log 里只有这一行错误）。
 *
 * 光加这个变量还不够！NDK r24 的 android triple 默认开**模拟 TLS（emutls）**：
 * 此时 __thread 会被编译成 __emutls_v.g（普通 .data 变量 + 运行时 malloc 块），
 * 压根不进 .tdata/.tbss，PT_TLS 依旧是 Bionic 自带的 8 字节/对齐 8。
 * 必须同时在编译命令行加 -fno-emulated-tls（见 build_su.sh），这个 64 字节对齐的
 * __thread 变量才会真正落进 .tbss，把整个 TLS 段的对齐顶到 0x40。
 * 实测（build/tls_test/）：加 flag 后 nm 可见 "B g@0x40"，PT_TLS align=0x40。
 * used 防止被优化掉。
 */
__thread char g_tls_align64[64] __attribute__((aligned(64), used));

/* 对应 libselinux 的 /proc/self/attr/{exec,fscreate} 写法 */
static int write_attr(const char *attr, const char *context)
{
    char path[64];
    snprintf(path, sizeof(path), "/proc/self/attr/%s", attr);
    int fd = open(path, O_WRONLY);
    if (fd < 0)
        return -1;
    if (!context) {
        ssize_t r = write(fd, "\0", 1);
        close(fd);
        return (r == 1) ? 0 : -1;
    }
    size_t len = strlen(context);
    ssize_t r = write(fd, context, len);
    close(fd);
    return (r == (ssize_t)len) ? 0 : -1;
}

int setexeccon(const char *context)      { return write_attr("exec", context); }
int setfscreatecon(const char *context)  { return write_attr("fscreate", context); }

/* 对应 libselinux 的 lsetfilecon：写 security.selinux 扩展属性 */
int setfilecon(const char *path, const char *context)
{
    if (!context)
        return lremovexattr(path, "security.selinux");
    return lsetxattr(path, "security.selinux", context, strlen(context) + 1, 0);
}
