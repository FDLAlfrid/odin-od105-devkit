/* SPDX-License-Identifier: MIT */
/*
 * wb_runcon.c —— 精确设置 /proc/self/attr/<attr> 后 exec 目标程序。
 *
 * 为什么需要它：
 *   su daemon 由内核 usermodehelper 拉起，SELinux 域是 u:r:kernel:s0。
 *   实测 servicemanager 的 `find` 检查是**用户态 libselinux 查询**（日志 tag 为
 *   "E SELinux :"），**不认全局 Permissive** —— 于是 kernel 域永远拿不到
 *   `activity` 服务，daemon 的 am 弹窗路径必然失败：
 *       avc: denied { find } for service=activity scontext=u:r:kernel:s0
 *            tcontext=u:object_r:activity_service:s0 permissive=0
 *   而 u:r:shell:s0 能摸到 AMS（adb shell am start 正常）。
 *   所以要在 exec daemon 之前，把下一跳 exec 域设为可用的域。
 *
 * 用法：
 *   wb_runcon <attr> <context> <prog> [args...]
 *   例：wb_runcon exec u:r:shell:s0 /data/local/tmp/su --daemon
 *
 * 说明：写入不带 NUL（与 libselinux setexeccon 一致，内核侧 strstrip 处理）。
 *       写失败会把 errno 原样打印，便于诊断。
 */
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv)
{
    if (argc < 4) {
        fprintf(stderr, "usage: %s <attr> <context> <prog> [args...]\n", argv[0]);
        fprintf(stderr, "   eg: %s exec u:r:shell:s0 /data/local/tmp/su --daemon\n", argv[0]);
        return 2;
    }

    const char *attr = argv[1];
    const char *ctx  = argv[2];
    char path[64];
    snprintf(path, sizeof(path), "/proc/self/attr/%s", attr);

    int fd = open(path, O_WRONLY);
    if (fd < 0) {
        fprintf(stderr, "wb_runcon: open(%s) failed: %s\n", path, strerror(errno));
        return 1;
    }
    size_t n = strlen(ctx);
    ssize_t w = write(fd, ctx, n);
    if (w != (ssize_t)n) {
        fprintf(stderr, "wb_runcon: write(%s, \"%s\") = %zd failed: %s\n",
                path, ctx, w, strerror(errno));
        close(fd);
        return 1;
    }
    if (close(fd) != 0) {
        fprintf(stderr, "wb_runcon: close failed: %s\n", strerror(errno));
        return 1;
    }

    execvp(argv[3], argv + 3);
    fprintf(stderr, "wb_runcon: execvp(%s) failed: %s\n", argv[3], strerror(errno));
    return 1;
}
