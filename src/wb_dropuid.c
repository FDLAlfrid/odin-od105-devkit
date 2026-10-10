/* SPDX-License-Identifier: MIT */
/*
 * wb_dropuid.c —— 降权到指定 uid/gid 后 exec 目标程序。
 * 用途：以「app 级 uid（>=10000）」去调用 su，验证授权/弹窗链路。
 *
 * ⚠️ 局限（必须写进报告）：本工具**只能忠实模拟 uid 维度的差异**。
 *    它的 SELinux 域仍是调用者原本的域（我们这里是 u:r:shell:s0），
 *    而不是真实 app 的 u:r:untrusted_app:s0。
 *    所以它能验证「非 shell/非 root uid ⇒ 走 send_request 弹窗」这条**授权判定**，
 *    但不能等价于 SELinux 层面 untrusted_app 调用 su 的完整情形。
 *
 * usage: wb_dropuid <uid> <gid> <prog> [args...]
 */
/* glibc 把 setgroups() 藏进 <grp.h> 的 __USE_MISC 分支，只有开了 _GNU_SOURCE /
 * _DEFAULT_SOURCE 才可见；bionic 则直接放在 <unistd.h>。这里统一开 _GNU_SOURCE，
 * 保证 Termux(bionic) 与宿主机(glibc) 在 -std=c11 严格模式下都能编过。 */
#ifndef _GNU_SOURCE
#define _GNU_SOURCE 1
#endif

#include <errno.h>
#include <grp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>  /* uid_t / gid_t：bionic 会经 unistd.h 间接带上，glibc 严格模式下不会 */
#include <unistd.h>

int main(int argc, char **argv)
{
    if (argc < 4) {
        fprintf(stderr, "usage: %s <uid> <gid> <prog> [args...]\n", argv[0]);
        return 2;
    }
    uid_t uid = (uid_t)strtoul(argv[1], NULL, 10);
    gid_t gid = (gid_t)strtoul(argv[2], NULL, 10);

    if (setgroups(0, NULL) != 0 && errno != EPERM) {
        fprintf(stderr, "wb_dropuid: setgroups: %s\n", strerror(errno));
        return 1;
    }
    if (setgid(gid) != 0) {
        fprintf(stderr, "wb_dropuid: setgid(%u): %s\n", (unsigned)gid, strerror(errno));
        return 1;
    }
    if (setuid(uid) != 0) {
        fprintf(stderr, "wb_dropuid: setuid(%u): %s\n", (unsigned)uid, strerror(errno));
        return 1;
    }
    /* 确认真的降下去了（防止 setuid 被静默忽略） */
    if (getuid() != uid || geteuid() != uid) {
        fprintf(stderr, "wb_dropuid: still uid=%u euid=%u, abort\n",
                (unsigned)getuid(), (unsigned)geteuid());
        return 1;
    }

    execvp(argv[3], argv + 3);
    fprintf(stderr, "wb_dropuid: execvp(%s): %s\n", argv[3], strerror(errno));
    return 1;
}
