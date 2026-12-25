// The repair package is outside the removable helper tree. No installer
// operation may traverse a link or write under a user-controlled directory.
#define _DARWIN_C_SOURCE
#include <CommonCrypto/CommonDigest.h>
#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/acl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#define SUPPORT "/Library/Application Support"
#define GLIDE SUPPORT "/Glide"
#define CACHE GLIDE "/Microphone"

static bool validPath(const char *path, mode_t mode, bool required) {
    struct stat st;
    if (lstat(path, &st)) return !required && errno == ENOENT;
    if (st.st_uid || (st.st_mode & 0022)) return false;
    if (mode == 0) {
        // Leave the system-owned ancestors and their group unchanged.
        if (!S_ISDIR(st.st_mode)) return false;
    } else if (st.st_gid || st.st_mode != mode) {
        return false;
    }
    if (S_ISREG(st.st_mode) && st.st_nlink != 1) return false;
    acl_t acl = acl_get_link_np(path, ACL_TYPE_EXTENDED);
    if (!acl) return errno == ENOENT;
    acl_entry_t entry;
    bool empty = acl_get_entry(acl, ACL_FIRST_ENTRY, &entry) != 0;
    acl_free(acl);
    return empty;
}

static bool matches(const char *path, const char *expected) {
    int fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK);
    if (fd < 0) return false;
    struct stat st;
    bool valid = !fstat(fd, &st) && S_ISREG(st.st_mode) && st.st_size > 0 && st.st_size <= 256 * 1024 * 1024;
    void *bytes = valid ? mmap(NULL, st.st_size, PROT_READ, MAP_PRIVATE, fd, 0) : MAP_FAILED;
    close(fd);
    if (bytes == MAP_FAILED) return false;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes, (CC_LONG)st.st_size, digest);
    munmap(bytes, st.st_size);
    char hex[2 * sizeof(digest) + 1];
    for (size_t i = 0; i < sizeof(digest); ++i) snprintf(hex + 2 * i, 3, "%02x", digest[i]);
    return strcmp(hex, expected) == 0;
}

int main(int argc, char **argv) {
    if (geteuid() != 0 || argc != 4 || strcmp(argv[3], "/") ||
        (strcmp(argv[2], SUPPORT) && strcmp(argv[2], SUPPORT "/"))) return EXIT_FAILURE;
    bool post = !strcmp(argv[1], "postinstall");
    if (!post && strcmp(argv[1], "preinstall")) return EXIT_FAILURE;
    if (!validPath("/Library", 0, true) || !validPath(SUPPORT, 0, true) ||
        !validPath(GLIDE, S_IFDIR | 0755, post) || !validPath(CACHE, S_IFDIR | 0755, post) ||
        !validPath(CACHE "/Glide.pkg", S_IFREG | 0644, post) ||
        !validPath(CACHE "/Info.plist", S_IFREG | 0644, post) ||
        (post && (!matches(CACHE "/Glide.pkg", GLIDE_SETUP_HASH) ||
                  !matches(CACHE "/Info.plist", GLIDE_SETUP_INFO_HASH)))) {
        fprintf(stderr, "Glide refused an unsafe or unverified microphone setup cache.\n");
        return EXIT_FAILURE;
    }
    return EXIT_SUCCESS;
}
