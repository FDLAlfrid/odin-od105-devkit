/* SPDX-License-Identifier: MIT */
/*
 * wb_mount.c —— 用裸 mount(2)/umount2(2) 做 bind / ro-bind / detach-umount。
 *
 * 为什么不用 toybox 的 mount：
 *   实测 `mount -o remount,ro,bind <dir>` 在 Android 7(toybox) 上会 EBUSY —— 它把
 *   source 当成底层块设备传下去，于是内核去 remount 整个 ext4/data 卷，必然 busy。
 *   正确做法是 `mount(NULL, target, NULL, MS_REMOUNT|MS_BIND|MS_RDONLY, NULL)`
 *   —— source/fstype 必须为 NULL，只有裸系统调用能表达。本工具就是干这个。
 *
 * 子命令：
 *   wb_mount bind   <src> <dst>    MS_BIND，dst 上挂 src 的树
 *   wb_mount robind <src> <dst>    MS_BIND 之后 MS_REMOUNT|MS_BIND|MS_RDONLY（只读绑定）
 *   wb_mount rbind  <src> <dst>    MS_BIND|MS_REC
 *   wb_mount remount-ro <dst>      把已存在的 bind 挂载改只读
 *   wb_mount umount <dst>          umount2(MNT_DETACH)
 *   wb_mount ismnt  <dst>          目标是否已是独立挂载点（1=是 0=否）
 */
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <unistd.h>

static int is_mountpoint(const char *path)
{
    /*
     * 不能只比 st_dev：本方案是 /data → /data 的 bind，源与目标同一文件系统，
     * st_dev 完全相同 ⇒ 会漏判。改为解析 /proc/self/mountinfo 的第 5 个字段
     * （挂载点）做精确匹配。
     */
    FILE *fp = fopen("/proc/self/mountinfo", "re");
    if (!fp) return 0;
    char line[4096];
    int found = 0;
    while (fgets(line, sizeof(line), fp)) {
        /* 格式: id parent maj:min root MOUNTPOINT opts... */
        char *p = line;
        int field = 0;
        while (field < 4 && *p) {
            while (*p && *p != ' ') p++;
            if (*p == ' ') { *p = '\0'; p++; field++; }
        }
        if (field != 4 || !*p) continue;
        char *mp = p;
        char *end = mp;
        while (*end && *end != ' ') end++;
        *end = '\0';
        if (strcmp(mp, path) == 0) { found = 1; break; }
    }
    fclose(fp);
    return found;
}

int main(int argc, char **argv)
{
    if (argc < 2) {
        fprintf(stderr, "usage: %s bind|robind|rbind|remount-ro|umount|ismnt ...\n", argv[0]);
        return 2;
    }
    const char *cmd = argv[1];

    if (strcmp(cmd, "ismnt") == 0) {
        if (argc != 3) { fprintf(stderr, "ismnt needs <dst>\n"); return 2; }
        int r = is_mountpoint(argv[2]);
        printf("%d\n", r);
        return r ? 0 : 1;
    }

    if (strcmp(cmd, "umount") == 0) {
        if (argc != 3) { fprintf(stderr, "umount needs <dst>\n"); return 2; }
        if (umount2(argv[2], MNT_DETACH) != 0) {
            fprintf(stderr, "wb_mount: umount2(%s): %s\n", argv[2], strerror(errno));
            return 1;
        }
        return 0;
    }

    if (strcmp(cmd, "remount-ro") == 0) {
        if (argc != 3) { fprintf(stderr, "remount-ro needs <dst>\n"); return 2; }
        if (mount(NULL, argv[2], NULL, MS_REMOUNT | MS_BIND | MS_RDONLY, NULL) != 0) {
            fprintf(stderr, "wb_mount: remount-ro(%s): %s\n", argv[2], strerror(errno));
            return 1;
        }
        return 0;
    }

    if (strcmp(cmd, "bind") == 0 || strcmp(cmd, "robind") == 0 || strcmp(cmd, "rbind") == 0) {
        if (argc != 4) { fprintf(stderr, "%s needs <src> <dst>\n", cmd); return 2; }
        unsigned long flags = MS_BIND;
        if (strcmp(cmd, "rbind") == 0) flags |= MS_REC;
        if (mount(argv[2], argv[3], NULL, flags, NULL) != 0) {
            fprintf(stderr, "wb_mount: bind(%s -> %s): %s\n", argv[2], argv[3], strerror(errno));
            return 1;
        }
        if (strcmp(cmd, "robind") == 0) {
            if (mount(NULL, argv[3], NULL, MS_REMOUNT | MS_BIND | MS_RDONLY, NULL) != 0) {
                fprintf(stderr, "wb_mount: remount-ro(%s): %s\n", argv[3], strerror(errno));
                /* 绑定已成功，只是没设成 ro —— 明确报错但仍算部分成功，交由调用方决定 */
                return 3;
            }
        }
        return 0;
    }

    fprintf(stderr, "wb_mount: unknown cmd %s\n", cmd);
    return 2;
}
