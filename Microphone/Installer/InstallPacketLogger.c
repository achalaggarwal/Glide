// Built into the local package's Scripts archive only. Neither installation
// phase executes anything from the user-installed PacketLogger.app.
#include "StagePacketLogger.h"
#include <errno.h>
#include <removefile.h>
#include <stdlib.h>
#include <sys/acl.h>
#include <CommonCrypto/CommonDigest.h>
#include <sys/mman.h>

#define TOOLS GLIDE_MIC_TOOLS
#define HELPER TOOLS "/GlideMicHelper"
#define PLIST "/Library/LaunchDaemons/" GLIDE_MIC_SERVICE ".plist"
#define DRIVER "/Library/Audio/Plug-Ins/HAL/GlideRemoteMicrophone.driver"
#define APP "/Applications/Glide.app"
#define RUNTIME GLIDE_MIC_RUNTIME
#define COMPAT TOOLS "/packetlogger"

// Each ancestor is checked before its children. Refuse writable, linked or
// redirected destinations, including existing installations during upgrades.
static void checkPath(const char *path, bool directory, bool required) {
    struct stat st;
    if (lstat(path, &st) != 0) {
        if (!required && errno == ENOENT) return;
        goto invalid;
    }
    if (directory ? !S_ISDIR(st.st_mode) : (!S_ISREG(st.st_mode) || st.st_nlink != 1)) goto invalid;
    if (st.st_uid != 0 || st.st_gid != 0 || (st.st_mode & 0022)) goto invalid;

    acl_t acl = acl_get_link_np(path, ACL_TYPE_EXTENDED);
    if (acl) {
        acl_entry_t entry;
        bool hasEntries = acl_get_entry(acl, ACL_FIRST_ENTRY, &entry) == 0;
        acl_free(acl);
        if (hasEntries) goto invalid;
    } else if (errno != ENOENT) goto invalid;
    return;

invalid:
    fprintf(stderr, "Glide refused an unsafe or missing installation path: %s\n", path);
    exit(EXIT_FAILURE);
}

// The installer registers this daemon immediately after postinstall.
// Check both files against the package's original bytes before authorizing it.
static bool matchesPayload(const char *path, const char *expected) {
    int fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK);
    if (fd < 0) return false;
    struct stat st;
    bool valid = fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_nlink == 1 &&
                 st.st_uid == 0 && st.st_gid == 0 && !(st.st_mode & 0022) &&
                 st.st_size > 0 && st.st_size <= 16 * 1024 * 1024;
    void *data = valid ? mmap(NULL, st.st_size, PROT_READ, MAP_PRIVATE, fd, 0) : MAP_FAILED;
    close(fd);
    if (data == MAP_FAILED) return false;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data, (CC_LONG)st.st_size, digest);
    munmap(data, st.st_size);
    char hex[2 * sizeof(digest) + 1];
    for (size_t i = 0; i < sizeof(digest); ++i) snprintf(hex + 2 * i, 3, "%02x", digest[i]);
    return strcmp(hex, expected) == 0;
}

// Refuse to replace an unrelated app or a symlink. /Applications itself
// is normally writable by admin, unlike the protected helper directory.
static bool validApp(bool post) {
    struct stat st;
    if (lstat("/Applications", &st) || !S_ISDIR(st.st_mode) || st.st_uid || (st.st_mode & 0002))
        return false;
    if (lstat(APP, &st)) return !post && errno == ENOENT;
    if (!S_ISDIR(st.st_mode)) return false;
    return matchesSignature(APP, true, post
        ? CFSTR("identifier \"" GLIDE_APP_ID "\" and (cdhash H\"" GLIDE_APP_ARM_HASH
                "\" or cdhash H\"" GLIDE_APP_INTEL_HASH "\")")
        : CFSTR("identifier \"" GLIDE_APP_ID "\""));
}

// Existing Glide builds use this path for their installation check. The
// helper always opens the real path in Apple/Resources, never this link.
static bool compatibleLink(void) {
    struct stat st;
    if (lstat(COMPAT, &st) != 0) return errno == ENOENT;
    if (S_ISREG(st.st_mode)) {
        checkPath(COMPAT, false, true);
        return true;
    }
    char target[PATH_MAX];
    const char expected[] = "Apple" CLI;
    return S_ISLNK(st.st_mode) && st.st_uid == 0 &&
           readlink(COMPAT, target, sizeof(target)) == (ssize_t)sizeof(expected) - 1 &&
           !memcmp(target, expected, sizeof(expected) - 1);
}

static bool installRuntime(const char *source) {
    char stage[] = TOOLS "/.runtime.XXXXXXXX";
    if (!mkdtemp(stage)) return false;
    bool ok = stageRuntime(source, stage) && chmod(stage, 0755) == 0;
    if (ok) {
        // Replace the complete pair together, including during upgrades.
        if (renamex_np(stage, RUNTIME, RENAME_EXCL) == 0) {
            stage[0] = 0;
        } else {
            ok = errno == EEXIST && renamex_np(stage, RUNTIME, RENAME_SWAP) == 0;
        }
    }
    if (stage[0]) removefile(stage, NULL, REMOVEFILE_RECURSIVE);
    if (!ok || !validRuntime(RUNTIME)) return false;

    char link[] = TOOLS "/.link.XXXXXXXX";
    if (!mkdtemp(link)) return false;
    char path[PATH_MAX];
    ok = joinPath(path, link, "/packetlogger") && !symlink("Apple" CLI, path) && !rename(path, COMPAT);
    removefile(link, NULL, REMOVEFILE_RECURSIVE);
    return ok;
}

int main(int argc, char **argv) {
    if (geteuid() != 0 || argc != 4 || strcmp(argv[2], "/") || strcmp(argv[3], "/")) {
        fprintf(stderr, "Install Glide audio support on the current startup disk.\n");
        return EXIT_FAILURE;
    }
    bool post = strcmp(argv[1], "postinstall") == 0;
    if (!post && strcmp(argv[1], "preinstall")) return EXIT_FAILURE;
    if (!validApp(post)) {
        fprintf(stderr, "Glide refused a conflicting or unverified /Applications/Glide.app.\n");
        return EXIT_FAILURE;
    }

    const char *dirs[] = {
        "/Library", "/Library/PrivilegedHelperTools", TOOLS, "/Library/LaunchDaemons",
        "/Library/Audio", "/Library/Audio/Plug-Ins", "/Library/Audio/Plug-Ins/HAL",
        DRIVER, DRIVER "/Contents", DRIVER "/Contents/MacOS", DRIVER "/Contents/_CodeSignature",
        NULL
    };
    const char *files[] = {
        HELPER, PLIST,
        DRIVER "/Contents/Info.plist", DRIVER "/Contents/MacOS/GlideMicrophone",
        DRIVER "/Contents/_CodeSignature/CodeResources",
        NULL
    };
    for (size_t i = 0; dirs[i]; ++i) checkPath(dirs[i], true, post);
    for (size_t i = 0; files[i]; ++i) checkPath(files[i], false, post);
    checkPath(RUNTIME, true, false);
    if (!compatibleLink()) return EXIT_FAILURE;
    if (post && (!matchesPayload(PLIST, GLIDE_PLIST_HASH) || !matchesPayload(HELPER, GLIDE_HELPER_HASH))) {
        fprintf(stderr, "Glide refused to register a modified helper or LaunchDaemon.\n");
        return EXIT_FAILURE;
    }

    const char *source = findRuntime();
    if (!source) {
        fprintf(stderr, "No verified PacketLogger runtime in Applications, mounted Additional Tools or the prior installation.\n");
        return EXIT_FAILURE;
    }
    if (!strcmp(source, RUNTIME)) {
        // Validate every fixed input path before re-staging an existing copy.
        // Rebuild the framework links and verify both new signatures exactly
        // as for a first install. No previously installed code is executed.
        char path[PATH_MAX];
        checkPath(TOOLS, true, true);
        checkPath(source, true, true);
        for (size_t i = 0; runtimeDirectories[i]; ++i) {
            if (!joinPath(path, source, runtimeDirectories[i])) return EXIT_FAILURE;
            checkPath(path, true, true);
        }
        if (!joinPath(path, source, CLI)) return EXIT_FAILURE;
        checkPath(path, false, true);
        if (!joinPath(path, source, VERSION "/PacketDecoder")) return EXIT_FAILURE;
        checkPath(path, false, true);
        for (size_t i = 0; runtimeResources[i]; ++i) {
            if (!joinPath(path, source, runtimeResources[i])) return EXIT_FAILURE;
            checkPath(path, false, true);
        }
    }
    if (post && !installRuntime(source)) {
        fprintf(stderr, "Glide could not stage and validate Apple's PacketLogger runtime.\n");
        return EXIT_FAILURE;
    }
    return EXIT_SUCCESS;
}
