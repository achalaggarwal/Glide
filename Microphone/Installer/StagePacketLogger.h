// Apple ships the CLI with an @executable_path/../Frameworks dependency.
// Stage only its fixed runtime files in a new, private directory and recheck
// both signatures there. Never run code from a writable application location.
#pragma once

#include <Security/Security.h>
#include <copyfile.h>
#include <fcntl.h>
#include <limits.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define GLIDE_MIC_SERVICE "local.glide.remote.Mic"
#define GLIDE_MIC_TOOLS "/Library/PrivilegedHelperTools/" GLIDE_MIC_SERVICE
#define GLIDE_MIC_RUNTIME GLIDE_MIC_TOOLS "/Apple"
#define CLI "/Resources/packetlogger"
#define FRAMEWORK "/Frameworks/PacketDecoder.framework"
#define VERSION FRAMEWORK "/Versions/A"

static bool joinPath(char out[PATH_MAX], const char *root, const char *suffix) {
    int count = snprintf(out, PATH_MAX, "%s%s", root, suffix);
    return count > 0 && count < PATH_MAX;
}

static bool matchesSignature(const char *path, bool directory, CFStringRef rule) {
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, strlen(path), directory);
    SecStaticCodeRef code = NULL;
    SecRequirementRef requirement = NULL;
    bool valid = url &&
        SecStaticCodeCreateWithPath(url, kSecCSDefaultFlags, &code) == errSecSuccess &&
        SecRequirementCreateWithString(rule, kSecCSDefaultFlags, &requirement) == errSecSuccess &&
        SecStaticCodeCheckValidity(code, kSecCSCheckAllArchitectures | kSecCSStrictValidate |
                                  kSecCSNoNetworkAccess, requirement) == errSecSuccess;
    if (requirement) CFRelease(requirement);
    if (code) CFRelease(code);
    if (url) CFRelease(url);
    return valid;
}

static bool validRuntime(const char *root) {
    char path[PATH_MAX];
    return joinPath(path, root, CLI) &&
        matchesSignature(path, false, CFSTR("identifier \"com.apple.packetlogger\" and anchor apple")) &&
        joinPath(path, root, FRAMEWORK) &&
        matchesSignature(path, true, CFSTR("identifier \"com.apple.PacketDecoder\" and anchor apple"));
}

static const char *findRuntime(void) {
    const char *installed = "/Applications/PacketLogger.app/Contents";
    const char *mounted = "/Volumes/Additional Tools/Hardware/PacketLogger.app/Contents";
    if (validRuntime(installed)) return installed;
    if (validRuntime(mounted)) return mounted;
    // An upgrade can reuse the private, previously installed copy after the
    // disk image is ejected. Never follow the legacy packetlogger shortcut.
    if (validRuntime(GLIDE_MIC_RUNTIME)) return GLIDE_MIC_RUNTIME;
    return NULL;
}

static bool copyRuntimeFile(const char *source, const char *stage, const char *name, bool executable) {
    char from[PATH_MAX], to[PATH_MAX];
    if (!joinPath(from, source, name) || !joinPath(to, stage, name)) return false;
    int input = open(from, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK);
    if (input < 0) return false;
    struct stat st;
    bool ok = !fstat(input, &st) && S_ISREG(st.st_mode) && st.st_nlink == 1 &&
              st.st_size > 0 && st.st_size <= 64 * 1024 * 1024 && (!executable || (st.st_mode & 0111));
    if (ok) {
        int output = open(to, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW_ANY, 0600);
        ok = output >= 0 && fcopyfile(input, output, NULL, COPYFILE_DATA) == 0 &&
             !fchmod(output, executable ? 0755 : 0644);
        if (output >= 0 && close(output)) ok = false;
    }
    close(input);
    return ok;
}

static const char *const runtimeDirectories[] = {
    "/Resources", "/Frameworks", FRAMEWORK, FRAMEWORK "/Versions",
    VERSION, VERSION "/Resources", VERSION "/_CodeSignature", NULL
};
static const char *const runtimeResources[] = {
    VERSION "/Resources/ATTUUIDs.plist", VERSION "/Resources/Info.plist",
    VERSION "/Resources/version.plist", VERSION "/_CodeSignature/CodeResources", NULL
};

// 'stage' is an empty mkdtemp directory under the protected helper directory.
static bool stageRuntime(const char *source, const char *stage) {
    char path[PATH_MAX];
    for (size_t i = 0; runtimeDirectories[i]; ++i) {
        if (!joinPath(path, stage, runtimeDirectories[i]) || mkdir(path, 0755)) return false;
    }
    if (!copyRuntimeFile(source, stage, CLI, true) ||
        !copyRuntimeFile(source, stage, VERSION "/PacketDecoder", true)) return false;
    for (size_t i = 0; runtimeResources[i]; ++i) {
        if (!copyRuntimeFile(source, stage, runtimeResources[i], false)) return false;
    }
    // Recreate standard framework links from constants, never from the source.
    return joinPath(path, stage, FRAMEWORK "/Versions/Current") && !symlink("A", path) &&
           joinPath(path, stage, FRAMEWORK "/PacketDecoder") && !symlink("Versions/Current/PacketDecoder", path) &&
           joinPath(path, stage, FRAMEWORK "/Resources") && !symlink("Versions/Current/Resources", path) &&
           validRuntime(stage);
}
