#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <openssl/evp.h>
#include <openssl/sha.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <sys/file.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <limits.h>
#include <unistd.h>

#include "trust_key.h"

#define META_LIMIT (1024U * 1024U)
#define URL_FILE "/etc/kerndd/repository.conf"
#define TRUST_KEY_LEN 32

struct metadata {
    char release[64];
    char architecture[32];
    char kernel[32];
    char artifact[128];
    char digest[65];
    unsigned long long size;
    int package_seen;
};

static void help(void) {
    puts("krn - kerndd system updater\n"
         "Usage: krn <command>\n\n"
         "Commands:\n"
         "  upgrade  Verify and apply a signed system update\n"
         "  version  Show the installed kerndd and kernel versions\n"
         "  help     Show this help\n\n"
         "Installation is available only from the Live environment.\n\n"
         "Configure an HTTPS repository in " URL_FILE ".");
}

static int fail(const char *message) {
    fprintf(stderr, "krn: %s\n", message);
    return 1;
}

static int safe_name(const char *s) {
    if (!*s) return 1;
    if (*s == '/' || strstr(s, "..")) return 0;
    for (; *s; s++)
        if (!( (*s >= 'a' && *s <= 'z') || (*s >= 'A' && *s <= 'Z') ||
               (*s >= '0' && *s <= '9') || *s == '.' || *s == '_' ||
               *s == '-' || *s == '/' )) return 0;
    return 1;
}

static int https_url(const char *s) {
    if (strncmp(s, "https://", 8) != 0) return 0;
    for (; *s; s++) if (*s <= 0x20 || *s == '\\' || *s == '\'') return 0;
    return 1;
}

static int run_curl(const char *url, const char *path, unsigned long long limit) {
    pid_t pid = fork();
    if (pid < 0) return -1;
    if (pid == 0) {
        char maximum[32]; snprintf(maximum, sizeof(maximum), "%llu", limit);
        execl("/usr/bin/curl", "curl", "--fail", "--location", "--silent",
              "--show-error", "--proto", "=https", "--proto-redir", "=https",
              "--max-filesize", maximum, "--tlsv1.2", "--output", path, url, (char *)NULL);
        _exit(127);
    }
    int status;
    while (waitpid(pid, &status, 0) < 0) if (errno != EINTR) return -1;
    return WIFEXITED(status) && WEXITSTATUS(status) == 0 ? 0 : -1;
}

static int load_file(const char *path, unsigned char **data, size_t *size, size_t limit) {
    struct stat st;
    if (stat(path, &st) || st.st_size < 0 || (unsigned long long)st.st_size > limit)
        return -1;
    int fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) return -1;
    unsigned char *buf = malloc((size_t)st.st_size + 1);
    if (!buf) { close(fd); return -1; }
    size_t used = 0;
    while (used < (size_t)st.st_size) {
        ssize_t n = read(fd, buf + used, (size_t)st.st_size - used);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { free(buf); close(fd); return -1; }
        used += (size_t)n;
    }
    close(fd);
    buf[used] = 0;
    *data = buf; *size = used;
    return 0;
}

static int verify_signature(const unsigned char *message, size_t message_size,
                            const unsigned char *signature, size_t signature_size) {
    if (signature_size != 64) return 0;
    EVP_PKEY *key = EVP_PKEY_new_raw_public_key(EVP_PKEY_ED25519, NULL,
                                                KERNDD_UPDATE_PUBLIC_KEY, TRUST_KEY_LEN);
    EVP_MD_CTX *ctx = EVP_MD_CTX_new();
    int ok = key && ctx && EVP_DigestVerifyInit(ctx, NULL, NULL, NULL, key) == 1 &&
             EVP_DigestVerify(ctx, signature, signature_size, message, message_size) == 1;
    EVP_MD_CTX_free(ctx); EVP_PKEY_free(key);
    return ok;
}

static int parse_metadata(char *text, struct metadata *m) {
    memset(m, 0, sizeof(*m));
    unsigned seen = 0;
    char *save = NULL;
    char *line = strtok_r(text, "\n", &save);
    if (!line || strcmp(line, "KERNDD-REPOSITORY 1") != 0) return -1;
    while ((line = strtok_r(NULL, "\n", &save)) != NULL) {
        char *eq = strchr(line, '=');
        if (!eq) return -1;
        *eq++ = 0;
        unsigned bit = 0;
        if (strcmp(line, "release") == 0) { bit = 1U; snprintf(m->release, sizeof(m->release), "%s", eq); }
        else if (strcmp(line, "architecture") == 0) { bit = 2U; snprintf(m->architecture, sizeof(m->architecture), "%s", eq); }
        else if (strcmp(line, "kernel") == 0) { bit = 4U; snprintf(m->kernel, sizeof(m->kernel), "%s", eq); }
        else if (strcmp(line, "artifact") == 0) { bit = 8U; snprintf(m->artifact, sizeof(m->artifact), "%s", eq); }
        else if (strcmp(line, "sha256") == 0) { bit = 16U; snprintf(m->digest, sizeof(m->digest), "%s", eq); }
        else if (strcmp(line, "size") == 0) {
            bit = 32U;
            char *end = NULL; errno = 0; m->size = strtoull(eq, &end, 10);
            if (errno || !end || *end || m->size == 0) return -1;
        } else if (strcmp(line, "package") == 0) {
            char expected[320];
            snprintf(expected, sizeof(expected), "system,%s,%s,%llu,%s", m->release,
                     m->architecture, m->size, m->digest);
            if (strcmp(eq, expected) != 0) return -1;
            m->package_seen = 1;
        } else return -1;
        if (seen & bit) return -1;
        seen |= bit;
    }
    if (seen != 63U || !m->package_seen || !m->release[0] || !m->architecture[0] || !m->kernel[0] ||
        !safe_name(m->artifact) || strlen(m->digest) != 64) return -1;
    for (size_t i = 0; i < 64; i++)
        if (!((m->digest[i] >= '0' && m->digest[i] <= '9') ||
              (m->digest[i] >= 'a' && m->digest[i] <= 'f'))) return -1;
    return 0;
}

static int get_repository(char *url, size_t capacity) {
    FILE *f = fopen(URL_FILE, "r");
    if (!f) return -1;
    char line[512];
    int found = 0;
    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, "repository=", 11) != 0) continue;
        char *value = line + 11; value[strcspn(value, "\r\n")] = 0;
        if (https_url(value) && strlen(value) < capacity) {
            snprintf(url, capacity, "%s", value); found = 1;
        }
        break;
    }
    fclose(f);
    return found ? 0 : -1;
}

static void sha256_file(const char *path, char hex[65]) {
    FILE *f = fopen(path, "rb");
    EVP_MD_CTX *ctx = EVP_MD_CTX_new();
    unsigned char buf[32768], digest[EVP_MAX_MD_SIZE]; unsigned int len = 0;
    if (!f || !ctx || EVP_DigestInit_ex(ctx, EVP_sha256(), NULL) != 1) goto bad;
    size_t n;
    while ((n = fread(buf, 1, sizeof(buf), f)) > 0)
        if (EVP_DigestUpdate(ctx, buf, n) != 1) goto bad;
    if (ferror(f) || EVP_DigestFinal_ex(ctx, digest, &len) != 1 || len != 32) goto bad;
    for (unsigned int i = 0; i < len; i++) sprintf(hex + i * 2, "%02x", digest[i]);
    hex[64] = 0;
    fclose(f); EVP_MD_CTX_free(ctx); return;
bad:
    hex[0] = 0;
    if (f) fclose(f);
    EVP_MD_CTX_free(ctx);
}

static int compare_release(const char *a, const char *b) {
    while (*a && *b) {
        if (*a >= '0' && *a <= '9' && *b >= '0' && *b <= '9') {
            char *ae, *be; unsigned long av = strtoul(a, &ae, 10), bv = strtoul(b, &be, 10);
            if (av != bv) return av < bv ? -1 : 1;
            a = ae; b = be;
        } else {
            if (*a != *b) return (unsigned char)*a < (unsigned char)*b ? -1 : 1;
            a++; b++;
        }
    }
    return *a ? 1 : *b ? -1 : 0;
}

static int installed_release(char *out, size_t cap) {
    FILE *f = fopen("/usr/share/kerndd/version", "r");
    if (f) {
        if (!fgets(out, (int)cap, f)) { fclose(f); return -1; }
        fclose(f); out[strcspn(out, "\r\n")] = 0; return 0;
    }
    f = fopen("/etc/os-release", "r"); if (!f) return -1;
    char line[256]; int found = 0;
    while (fgets(line, sizeof(line), f)) if (strncmp(line, "VERSION_ID=", 11) == 0) {
        char *v = line + 11; if (*v == '"') v++;
        v[strcspn(v, "\r\n\"")] = 0;
        if (cap == 0 || strlen(v) >= cap) { fclose(f); return -1; }
        memcpy(out, v, strlen(v) + 1); found = 1; break;
    }
    fclose(f); return found ? 0 : -1;
}

static int decompress_archive(const char *archive, const char *tar_path) {
    int output = open(tar_path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (output < 0) return -1;
    pid_t pid = fork();
    if (pid == 0) {
        if (dup2(output, STDOUT_FILENO) < 0) _exit(126);
        close(output);
        execl("/bin/gzip", "gzip", "-dc", archive, (char *)NULL);
        _exit(127);
    }
    close(output);
    int status;
    if (pid < 0 || waitpid(pid, &status, 0) < 0 || !WIFEXITED(status) || WEXITSTATUS(status)) {
        unlink(tar_path);
        return -1;
    }
    return 0;
}

static int safe_archive_list(const char *archive) {
    int fds[2]; if (pipe(fds)) return -1;
    pid_t pid = fork(); if (pid < 0) { close(fds[0]); close(fds[1]); return -1; }
    if (pid == 0) {
        dup2(fds[1], STDOUT_FILENO); close(fds[0]); close(fds[1]);
        execl("/bin/tar", "tar", "-tf", archive, (char *)NULL); _exit(127);
    }
    close(fds[1]); FILE *p = fdopen(fds[0], "r"); if (!p) { close(fds[0]); return -1; }
    char line[4096]; int valid = 1, count = 0;
    while (fgets(line, sizeof(line), p)) {
        line[strcspn(line, "\r\n")] = 0;
        if (!*line || !safe_name(line) || strstr(line, "//")) { valid = 0; break; }
        count++;
    }
    fclose(p); int status; while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
    if (!valid || count == 0 || !WIFEXITED(status) || WEXITSTATUS(status) != 0) return -1;
    if (pipe(fds)) return -1;
    pid = fork(); if (pid < 0) { close(fds[0]); close(fds[1]); return -1; }
    if (pid == 0) {
        dup2(fds[1], STDOUT_FILENO); close(fds[0]); close(fds[1]);
        execl("/bin/tar", "tar", "-tvf", archive, (char *)NULL); _exit(127);
    }
    close(fds[1]); p = fdopen(fds[0], "r"); if (!p) { close(fds[0]); return -1; }
    count = 0;
    while (fgets(line, sizeof(line), p)) {
        if (line[0] != '-' && line[0] != 'd') { valid = 0; break; }
        count++;
    }
    fclose(p); while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
    return valid && count > 0 && WIFEXITED(status) && WEXITSTATUS(status) == 0 ? 0 : -1;
}

static int copy_file(const char *src, const char *dst, mode_t mode) {
    int in = open(src, O_RDONLY | O_CLOEXEC | O_NOFOLLOW); if (in < 0) return -1;
    int out = open(dst, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC | O_NOFOLLOW, mode);
    if (out < 0) { close(in); return -1; }
    char buf[32768]; ssize_t n; int ok = 0;
    while ((n = read(in, buf, sizeof(buf))) != 0) {
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) goto done;
        ssize_t off = 0; while (off < n) { ssize_t w = write(out, buf + off, (size_t)(n - off)); if (w < 0 && errno == EINTR) continue; if (w <= 0) goto done; off += w; }
    }
    if (fchmod(out, mode) == 0 && fsync(out) == 0) ok = 1;
done:
    close(in); close(out); return ok ? 0 : -1;
}

static int write_transaction(const char *stage, const char *root, const char *backup,
                             const char *journal, const char *relative) {
    char src[4096], dst[4096], old[4096], tmp[4096]; struct stat st;
    if (!safe_name(relative) ||
        (relative[0] && strncmp(relative, "bin/", 4) != 0 && strcmp(relative, "bin") != 0 &&
         strncmp(relative, "sbin/", 5) != 0 && strcmp(relative, "sbin") != 0 &&
         strncmp(relative, "lib/", 4) != 0 && strcmp(relative, "lib") != 0 &&
         strncmp(relative, "usr/", 4) != 0 && strcmp(relative, "usr") != 0 &&
         strncmp(relative, "boot/", 5) != 0 && strcmp(relative, "boot") != 0 &&
         strcmp(relative, "etc") != 0 && strcmp(relative, "etc/os-release") != 0) ||
        (strncmp(relative, "etc/", 4) == 0 && strcmp(relative, "etc/os-release") != 0) ||
        strncmp(relative, "home/", 5) == 0 || strncmp(relative, "root/", 5) == 0 ||
        strncmp(relative, "var/", 4) == 0 || strncmp(relative, "boot/grub/", 10) == 0) return 0;
    if (snprintf(src, sizeof(src), "%s/%s", stage, relative) >= (int)sizeof(src) ||
        snprintf(dst, sizeof(dst), "%s/%s", root, relative) >= (int)sizeof(dst) ||
        snprintf(old, sizeof(old), "%s/%s", backup, relative) >= (int)sizeof(old) ||
        snprintf(tmp, sizeof(tmp), "%s.krn-new", dst) >= (int)sizeof(tmp)) return -1;
    if (lstat(src, &st) || S_ISLNK(st.st_mode)) return -1;
    if (S_ISDIR(st.st_mode)) {
        if (mkdir(dst, 0755) && errno != EEXIST) return -1;
        if (mkdir(old, 0700) && errno != EEXIST) return -1;
        DIR *d = opendir(src); if (!d) return -1;
        struct dirent *e; int result = 0;
        while ((e = readdir(d)) != NULL) {
            if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
            char child[4096];
            int length = snprintf(child, sizeof(child), "%s%s%s", relative,
                                  relative[0] ? "/" : "", e->d_name);
            if (length < 0 || length >= (int)sizeof(child) ||
                write_transaction(stage, root, backup, journal, child)) { result = -1; break; }
        }
        closedir(d); return result;
    }
    if (!S_ISREG(st.st_mode)) return -1;
    struct stat previous;
    char record;
    if (lstat(dst, &previous) == 0) {
        if (!S_ISREG(previous.st_mode)) return -1;
        record = 'B';
        if (copy_file(dst, old, previous.st_mode & 07777)) return -1;
    } else {
        if (errno != ENOENT) return -1;
        record = 'N';
    }
    int j = open(journal, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0600);
    if (j < 0) return -1;
    char row[4096]; int n = snprintf(row, sizeof(row), "%c\t%s\n", record, relative);
    int ok = n > 0 && write(j, row, (size_t)n) == n && fsync(j) == 0; close(j);
    if (!ok || copy_file(src, tmp, st.st_mode & 07777) || rename(tmp, dst)) { unlink(tmp); return -1; }
    return 0;
}

static int recover_pending(void) {
    const char *journal = "/var/lib/krn/transaction";
    const char *backup = "/var/lib/krn/rollback";
    pid_t cleanup = fork();
    if (cleanup == 0) { execl("/bin/rm", "rm", "-rf", "/var/lib/krn/committed", (char *)NULL); _exit(127); }
    int cleanup_status;
    if (cleanup < 0 || waitpid(cleanup, &cleanup_status, 0) < 0 || !WIFEXITED(cleanup_status) || WEXITSTATUS(cleanup_status)) return -1;
    if (access(journal, F_OK) != 0) return errno == ENOENT ? 0 : -1;
    FILE *file = fopen(journal, "r");
    if (!file) return -1;
    char **rows = NULL;
    size_t count = 0, capacity = 0;
    char line[PATH_MAX + 8];
    while (fgets(line, sizeof(line), file)) {
        line[strcspn(line, "\r\n")] = 0;
        const char *path = line + 2;
        int allowed = !strncmp(path, "bin/", 4) || !strncmp(path, "sbin/", 5) ||
                      !strncmp(path, "lib/", 4) || !strncmp(path, "usr/", 4) ||
                      !strncmp(path, "boot/", 5) || !strcmp(path, "etc/os-release");
        if ((line[0] != 'B' && line[0] != 'N') || line[1] != '\t' ||
            !safe_name(path) || !allowed) {
            fclose(file);
            for (size_t i = 0; i < count; i++) free(rows[i]);
            free(rows);
            return -1;
        }
        if (count == capacity) {
            size_t next = capacity ? capacity * 2 : 32;
            char **grown = realloc(rows, next * sizeof(*rows));
            if (!grown) { fclose(file); for (size_t i = 0; i < count; i++) free(rows[i]); free(rows); return -1; }
            rows = grown; capacity = next;
        }
        rows[count] = strdup(line);
        if (!rows[count++]) { fclose(file); return -1; }
    }
    fclose(file);
    for (size_t i = count; i > 0; i--) {
        char *row = rows[i - 1], *relative = row + 2;
        char target[PATH_MAX], old[PATH_MAX], temporary[PATH_MAX + 32];
        snprintf(target, sizeof(target), "/%s", relative);
        snprintf(old, sizeof(old), "%s/%s", backup, relative);
        snprintf(temporary, sizeof(temporary), "%s.krn-restore", target);
        if (row[0] == 'B') {
            struct stat st;
            if (stat(old, &st) || copy_file(old, temporary, st.st_mode & 07777) || rename(temporary, target)) {
                for (size_t j = 0; j < count; j++) free(rows[j]);
                free(rows); return -1;
            }
        } else if (unlink(target) != 0 && errno != ENOENT) {
            for (size_t j = 0; j < count; j++) free(rows[j]);
            free(rows); return -1;
        }
    }
    for (size_t i = 0; i < count; i++) free(rows[i]);
    free(rows);
    pid_t pid = fork();
    if (pid == 0) { execl("/bin/rm", "rm", "-rf", backup, (char *)NULL); _exit(127); }
    int status;
    if (pid < 0 || waitpid(pid, &status, 0) < 0 || !WIFEXITED(status) || WEXITSTATUS(status) || unlink(journal)) return -1;
    puts("Recovered and rolled back an interrupted update.");
    return 0;
}

static int upgrade(void) {
    if (geteuid() != 0) return fail("upgrade requires administrative privileges");
    char repo[512], current[64];
    if (get_repository(repo, sizeof(repo))) return fail("set repository=https://... in " URL_FILE);
    if (installed_release(current, sizeof(current))) return fail("could not read installed release from /etc/os-release");
    int lockfd = open("/run/krn.lock", O_CREAT | O_RDWR | O_CLOEXEC, 0600);
    if (lockfd < 0 || flock(lockfd, LOCK_EX | LOCK_NB) != 0) {
        if (lockfd >= 0) close(lockfd);
        return fail("another update is running");
    }
    if (recover_pending()) { close(lockfd); return fail("interrupted update recovery failed; inspect /var/lib/krn"); }
    char work[] = "/tmp/krn.XXXXXX";
    if (!mkdtemp(work)) { close(lockfd); return fail("cannot create a temporary update directory"); }
    char meta_url[1024], sig_url[1024], meta_path[512], sig_path[512], artifact_path[512];
    snprintf(meta_url, sizeof(meta_url), "%s/metadata", repo);
    snprintf(sig_url, sizeof(sig_url), "%s/metadata.sig", repo);
    snprintf(meta_path, sizeof(meta_path), "%s/metadata", work);
    snprintf(sig_path, sizeof(sig_path), "%s/metadata.sig", work);
    int result = 1;
    if (run_curl(meta_url, meta_path, META_LIMIT) || run_curl(sig_url, sig_path, 128)) { fail("could not retrieve repository metadata over HTTPS"); goto done; }
    unsigned char *meta = NULL, *sig = NULL; size_t meta_size = 0, sig_size = 0;
    if (load_file(meta_path, &meta, &meta_size, META_LIMIT) || load_file(sig_path, &sig, &sig_size, 128) ||
        !verify_signature(meta, meta_size, sig, sig_size)) { fail("repository metadata signature is invalid"); free(meta); free(sig); goto done; }
    struct metadata m;
    if (parse_metadata((char *)meta, &m)) { fail("repository metadata format is invalid"); free(meta); free(sig); goto done; }
    free(meta); free(sig);
    if (strcmp(m.architecture, "x86_64") != 0) { fail("update architecture does not match x86_64"); goto done; }
    if (compare_release(m.release, current) <= 0) {
        printf("Installed release %s is current; repository offers %s.\n", current, m.release);
        result = 0;
        goto done;
    }
    printf("kerndd update available: %s -> %s\nKernel: %s\nArtifact: %s (%llu bytes)\n",
           current, m.release, m.kernel, m.artifact, m.size);
    struct statvfs vfs; if (m.size > UINT64_MAX / 2 || statvfs("/", &vfs) ||
        (unsigned long long)vfs.f_bavail * vfs.f_frsize < m.size * 2) {
        fail("insufficient free space for staging and recovery data"); goto done;
    }
    printf("Apply update? Type 'upgrade' to continue: "); fflush(stdout);
    char answer[32]; if (!fgets(answer, sizeof(answer), stdin) || strcmp(answer, "upgrade\n") != 0) { puts("Update cancelled."); result = 0; goto done; }
    snprintf(artifact_path, sizeof(artifact_path), "%s/%s", work, m.artifact);
    char artifact_url[1024]; snprintf(artifact_url, sizeof(artifact_url), "%s/%s", repo, m.artifact);
    if (run_curl(artifact_url, artifact_path, m.size)) { fail("update artifact download failed"); goto done; }
    struct stat ast; char actual[65]; sha256_file(artifact_path, actual);
    if (stat(artifact_path, &ast) || (unsigned long long)ast.st_size != m.size || strcmp(actual, m.digest)) {
        fail("update artifact size or SHA-256 does not match signed metadata"); goto done;
    }
    char tar_path[512], stage[512], backup[512], journal[512];
    snprintf(tar_path, sizeof(tar_path), "%s/update.tar", work);
    snprintf(stage, sizeof(stage), "%s/stage", work);
    snprintf(backup, sizeof(backup), "/var/lib/krn/rollback");
    snprintf(journal, sizeof(journal), "/var/lib/krn/transaction");
    if (decompress_archive(artifact_path, tar_path) || safe_archive_list(tar_path)) {
        fail("update archive contains unsafe paths or is invalid"); goto done;
    }
    if (mkdir(stage, 0700) || (mkdir("/var/lib", 0755) && errno != EEXIST) ||
        (mkdir("/var/lib/krn", 0700) && errno != EEXIST) || mkdir(backup, 0700)) {
        fail("could not create update staging/rollback directories"); goto done;
    }
    pid_t pid = fork();
    if (pid == 0) { execl("/bin/tar", "tar", "-xf", tar_path, "-C", stage, (char *)NULL); _exit(127); }
    int status; if (pid < 0 || waitpid(pid, &status, 0) < 0 || !WIFEXITED(status) || WEXITSTATUS(status)) { fail("could not extract update into staging"); goto done; }
    if (write_transaction(stage, "/", backup, journal, "")) { fail("update application failed; recovery journal retained"); goto done; }
    if (rename(journal, "/var/lib/krn/committed")) {
        int error = errno;
        fprintf(stderr, "krn: could not commit update: %s; recovery journal retained\n",
                strerror(error));
        goto done;
    }
    {
        pid_t cleanup = fork();
        if (cleanup == 0) { execl("/bin/rm", "rm", "-rf", backup, (char *)NULL); _exit(127); }
        int cleanup_status;
        if (cleanup < 0 || waitpid(cleanup, &cleanup_status, 0) < 0 || !WIFEXITED(cleanup_status) || WEXITSTATUS(cleanup_status) ||
            unlink("/var/lib/krn/committed")) { fail("update installed, but rollback cleanup needs attention"); goto done; }
    }
    puts("Update files were applied. Reboot to use the updated kernel and userspace.");
    result = 0;
done:
    { pid_t p = fork(); if (p == 0) { execl("/bin/rm", "rm", "-rf", work, (char *)NULL); _exit(127); }
      if (p > 0) { int s; while (waitpid(p, &s, 0) < 0 && errno == EINTR) {} } }
    close(lockfd);
    return result;
}

int main(int argc, char **argv) {
    if (argc != 2 || strcmp(argv[1], "help") == 0 || strcmp(argv[1], "--help") == 0) { help(); return argc == 2 ? 0 : 2; }
    if (strcmp(argv[1], "version") == 0) {
        char release[64] = "unknown", kernel[64] = "unknown";
        (void)installed_release(release, sizeof(release));
        FILE *f = fopen("/proc/sys/kernel/osrelease", "r"); if (f) { (void)fgets(kernel, sizeof(kernel), f); fclose(f); kernel[strcspn(kernel, "\r\n")] = 0; }
        printf("kerndd v%s (Linux %s)\n", release, kernel); return 0;
    }
    if (strcmp(argv[1], "install") == 0)
        return fail("installation is available only from the Live environment; boot the kerndd Live ISO and run 'krn install'");
    if (strcmp(argv[1], "upgrade") == 0) return upgrade();
    help(); return 2;
}
