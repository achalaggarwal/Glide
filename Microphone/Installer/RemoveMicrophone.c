// Standalone macOS Installer postinstall tool. All paths are relative to the
// startup disk root, selected here rather than inherited from Installer.
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <spawn.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/acl.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#define SERVICE "local.glide.remote.Mic"
#define TOOLS "Library/PrivilegedHelperTools/" SERVICE
#define PLIST "Library/LaunchDaemons/" SERVICE ".plist"
#define DRIVER "Library/Audio/Plug-Ins/HAL/GlideRemoteMicrophone.driver"
#define DRIVER_ID "local.glide.remote.GlideMicrophone.driver"
#define FRAMEWORK "/Apple/Frameworks/PacketDecoder.framework"
#define VERSION FRAMEWORK "/Versions/A"
#define CLI "/Apple/Resources/packetlogger"
#define COUNT(a) (sizeof(a) / sizeof((a)[0]))

// A missing whole component is fine. Once present, require its complete
// layout. The helper, runtime and compatibility shortcut upgrade separately.
typedef struct {
    const char *suffix;
    mode_t kind;
    const char *target;
} Node;

static const Node tools[] = {
    {"", S_IFDIR, NULL},
    {"/GlideMicHelper", S_IFREG, NULL},
    {"/packetlogger", S_IFLNK, "Apple/Resources/packetlogger"},
    {"/Apple", S_IFDIR, NULL},
    {"/Apple/Resources", S_IFDIR, NULL},
    {CLI, S_IFREG, NULL},
    {"/Apple/Frameworks", S_IFDIR, NULL},
    {FRAMEWORK, S_IFDIR, NULL},
    {FRAMEWORK "/Versions", S_IFDIR, NULL},
    {VERSION, S_IFDIR, NULL},
    {VERSION "/PacketDecoder", S_IFREG, NULL},
    {VERSION "/Resources", S_IFDIR, NULL},
    {VERSION "/Resources/ATTUUIDs.plist", S_IFREG, NULL},
    {VERSION "/Resources/Info.plist", S_IFREG, NULL},
    {VERSION "/Resources/version.plist", S_IFREG, NULL},
    {VERSION "/_CodeSignature", S_IFDIR, NULL},
    {VERSION "/_CodeSignature/CodeResources", S_IFREG, NULL},
    {FRAMEWORK "/Versions/Current", S_IFLNK, "A"},
    {FRAMEWORK "/PacketDecoder", S_IFLNK, "Versions/Current/PacketDecoder"},
    {FRAMEWORK "/Resources", S_IFLNK, "Versions/Current/Resources"},
};
static const Node driver[] = {
    {"", S_IFDIR, NULL},
    {"/Contents", S_IFDIR, NULL},
    {"/Contents/Info.plist", S_IFREG, NULL},
    {"/Contents/MacOS", S_IFDIR, NULL},
    {"/Contents/MacOS/GlideMicrophone", S_IFREG, NULL},
    {"/Contents/_CodeSignature", S_IFDIR, NULL},
    {"/Contents/_CodeSignature/CodeResources", S_IFREG, NULL},
};
static const Node daemonFiles[] = {{"", S_IFREG, NULL}};

static bool protectedNode(const char *path, const struct stat *st, mode_t kind) {
    if ((st->st_mode & S_IFMT) != kind || st->st_uid != geteuid() || st->st_gid != getegid() ||
        (st->st_mode & 0022) || (kind != S_IFDIR && st->st_nlink != 1) ||
        (st->st_flags & (UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND))) return false;
    acl_t acl = acl_get_link_np(path, ACL_TYPE_EXTENDED);
    if (!acl) return errno == ENOENT;
    acl_entry_t entry;
    bool empty = acl_get_entry(acl, ACL_FIRST_ENTRY, &entry) != 0;
    acl_free(acl);
    return empty;
}

static bool join(char path[PATH_MAX], const char *base, const char *suffix) {
    int size = snprintf(path, PATH_MAX, "%s%s", base, suffix);
    return size > 0 && size < PATH_MAX;
}

static bool knownChildren(const char *path, const Node *nodes, size_t count, const char *parent) {
    DIR *directory = opendir(path);
    if (!directory) return false;
    bool ok = true;
    while (ok) {
        errno = 0;
        struct dirent *child = readdir(directory);
        if (!child) { ok = errno == 0; break; }
        if (!strcmp(child->d_name, ".") || !strcmp(child->d_name, "..")) continue;
        char suffix[PATH_MAX];
        int size = snprintf(suffix, sizeof(suffix), "%s/%s", parent, child->d_name);
        ok = false;
        if (size <= 0 || size >= PATH_MAX) break;
        for (size_t i = 1; i < count; ++i) {
            if (!strcmp(suffix, nodes[i].suffix)) { ok = true; break; }
        }
    }
    return closedir(directory) == 0 && ok;
}

static CFDictionaryRef readDictionary(const char *path) {
    int fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK);
    if (fd < 0) return NULL;
    UInt8 bytes[16384];
    ssize_t n = read(fd, bytes, sizeof(bytes));
    close(fd);
    if (n <= 0 || n == (ssize_t)sizeof(bytes)) return NULL;
    CFDataRef data = CFDataCreate(NULL, bytes, n);
    if (!data) return NULL;
    CFPropertyListRef value = CFPropertyListCreateWithData(NULL, data, kCFPropertyListImmutable, NULL, NULL);
    CFRelease(data);
    if (value && CFGetTypeID(value) != CFDictionaryGetTypeID()) { CFRelease(value); return NULL; }
    return value;
}

static bool equals(CFTypeRef object, CFTypeRef expected) {
    return object && CFEqual(object, expected);
}

static bool validDaemon(void) {
    CFDictionaryRef plist = readDictionary(PLIST);
    if (!plist) return false;
    CFDictionaryRef services = CFDictionaryGetValue(plist, CFSTR("MachServices"));
    CFArrayRef args = CFDictionaryGetValue(plist, CFSTR("ProgramArguments"));
    bool ok = CFDictionaryGetCount(plist) == 3 &&
        equals(CFDictionaryGetValue(plist, CFSTR("Label")), CFSTR(SERVICE)) &&
        services && CFGetTypeID(services) == CFDictionaryGetTypeID() && CFDictionaryGetCount(services) == 1 &&
        equals(CFDictionaryGetValue(services, CFSTR(SERVICE)), kCFBooleanTrue) &&
        args && CFGetTypeID(args) == CFArrayGetTypeID() && CFArrayGetCount(args) == 3 &&
        equals(CFArrayGetValueAtIndex(args, 0), CFSTR("/" TOOLS "/GlideMicHelper"));
    for (int i = 1; ok && i <= 2; ++i) {
        CFStringRef hash = CFArrayGetValueAtIndex(args, i);
        char text[41];
        ok = CFGetTypeID(hash) == CFStringGetTypeID() && CFStringGetLength(hash) == 40 &&
             CFStringGetCString(hash, text, sizeof(text), kCFStringEncodingASCII) &&
             strspn(text, "0123456789abcdef") == 40;
    }
    if (ok) ok = !CFEqual(CFArrayGetValueAtIndex(args, 1), CFArrayGetValueAtIndex(args, 2));
    CFRelease(plist);
    return ok;
}

#ifndef GLIDE_REMOVAL_TEST
static bool signedCode(const char *path, bool bundle, CFStringRef rule) {
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, strlen(path), bundle);
    SecStaticCodeRef code = NULL;
    SecRequirementRef requirement = NULL;
    bool ok = url && SecStaticCodeCreateWithPath(url, kSecCSDefaultFlags, &code) == errSecSuccess &&
        SecRequirementCreateWithString(rule, kSecCSDefaultFlags, &requirement) == errSecSuccess &&
        SecStaticCodeCheckValidity(code, kSecCSCheckAllArchitectures | kSecCSStrictValidate |
                                  kSecCSNoNetworkAccess, requirement) == errSecSuccess;
    if (code) CFRelease(code);
    if (requirement) CFRelease(requirement);
    if (url) CFRelease(url);
    return ok;
}

static bool diagnosticsIdle(void) {
    struct stat st;
    const char *file = "Library/Preferences/com.apple.MobileBluetooth.debug.plist";
    if (lstat(file, &st) == 0) {
        if (!protectedNode(file, &st, S_IFREG)) return false;
    } else if (errno != ENOENT) return false;
    CFStringRef domain = CFSTR("com.apple.MobileBluetooth.debug");
    if (!CFPreferencesSynchronize(domain, kCFPreferencesAnyUser, kCFPreferencesAnyHost)) return false;
    CFDictionaryRef values = CFPreferencesCopyMultiple(NULL, domain, kCFPreferencesAnyUser, kCFPreferencesAnyHost);
    if (!values) return false;
    bool idle = CFDictionaryGetCount(values) == 0;
    CFRelease(values);
    return idle;
}

static int run(char *program, char *action, char *name, char *path) {
    char *args[] = {program, action, name, path, NULL};
    char *env[] = {"PATH=/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL=C", NULL};
    posix_spawn_file_actions_t files;
    if (posix_spawn_file_actions_init(&files)) return -1;
    pid_t pid;
    int error = posix_spawn_file_actions_addopen(&files, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
    if (!error) error = posix_spawn(&pid, program, &files, NULL, args, env);
    posix_spawn_file_actions_destroy(&files);
    if (error) return -1;
    int status;
    while (waitpid(pid, &status, 0) < 0) if (errno != EINTR) return -1;
    return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
}
#endif

enum { serviceNotFound = 113 };

static int serviceStatus(void) {
    return run("/bin/launchctl", "print", "system/" SERVICE, NULL);
}

typedef struct {
    const char *base;
    const Node *nodes;
    size_t count;
    bool present;
    char staged[PATH_MAX];
} Component;

static bool validate(Component *item, dev_t volume) {
    item->present = false;
    bool runtime = false, helper = false, legacy = false;
    for (size_t i = 0; i < item->count; ++i) {
        const Node *node = &item->nodes[i];
        char path[PATH_MAX];
        if (!join(path, item->base, node->suffix)) return false;
        struct stat st;
        if (lstat(path, &st)) {
            if (errno != ENOENT) return false;
            if (!i) return true;
            if (item->nodes != tools || (runtime && strncmp(node->suffix, "/Apple/", 7) == 0)) return false;
            continue;
        }
        mode_t kind = node->kind;
        if (item->nodes == tools && !strcmp(node->suffix, "/packetlogger") && S_ISREG(st.st_mode)) {
            legacy = true;
            kind = S_IFREG;
        }
        if (st.st_dev != volume || !protectedNode(path, &st, kind)) return false;
        if (kind == S_IFDIR && !knownChildren(path, item->nodes, item->count, node->suffix)) return false;
        if (kind == S_IFLNK) {
            char link[PATH_MAX];
            ssize_t size = readlink(path, link, sizeof(link));
            if (size != (ssize_t)strlen(node->target) || memcmp(link, node->target, (size_t)size)) return false;
        }
        if (!strcmp(node->suffix, "/Apple")) runtime = true;
        if (!strcmp(node->suffix, "/GlideMicHelper")) helper = true;
    }
    item->present = true;
    if (item->nodes == daemonFiles) return validDaemon();
    if (item->nodes == driver) {
        CFDictionaryRef info = readDictionary(DRIVER "/Contents/Info.plist");
        if (!info) return false;
        bool ok = equals(CFDictionaryGetValue(info, CFSTR("CFBundleIdentifier")), CFSTR(DRIVER_ID)) &&
                  equals(CFDictionaryGetValue(info, CFSTR("CFBundleExecutable")), CFSTR("GlideMicrophone"));
        CFRelease(info);
        return ok && signedCode("/" DRIVER, true, CFSTR("identifier \"" DRIVER_ID "\""));
    }
    CFStringRef apple = CFSTR("identifier \"com.apple.packetlogger\" and anchor apple");
    return (!helper || signedCode("/" TOOLS "/GlideMicHelper", false, CFSTR("identifier \"" SERVICE "\""))) &&
           (!legacy || signedCode("/" TOOLS "/packetlogger", false, apple)) &&
           (!runtime || (signedCode("/" TOOLS CLI, false, apple) &&
              signedCode("/" TOOLS FRAMEWORK, true, CFSTR("identifier \"com.apple.PacketDecoder\" and anchor apple"))));
}

static bool removeSupport(void) {
    const char *parents[] = {"Library", "Library/Preferences", "Library/PrivilegedHelperTools",
        "Library/LaunchDaemons", "Library/Audio", "Library/Audio/Plug-Ins", "Library/Audio/Plug-Ins/HAL"};
    struct stat st;
    dev_t volume = 0;
    for (size_t i = 0; i < COUNT(parents); ++i) {
        if (lstat(parents[i], &st)) {
            if (i && errno == ENOENT) continue;
            return false;
        }
        if (!protectedNode(parents[i], &st, S_IFDIR)) return false;
        if (!i) volume = st.st_dev;
        if (st.st_dev != volume) return false;
    }
    Component items[] = {
        {PLIST, daemonFiles, COUNT(daemonFiles), false, ""},
        {TOOLS, tools, COUNT(tools), false, ""},
        {DRIVER, driver, COUNT(driver), false, ""}
    };
    for (size_t i = 0; i < COUNT(items); ++i) if (!validate(&items[i], volume)) return false;
    if (!diagnosticsIdle()) return false;
    int receipt = run("/usr/sbin/pkgutil", "--pkg-info", SERVICE, NULL);
    if (receipt != 0 && receipt != 1) return false;
    int status = serviceStatus();
    if (status != 0 && status != serviceNotFound) return false;
    bool wasLoaded = status == 0;
    // A partial, unloaded installation is removable. Never unload a service
    // whose registration we cannot restore in case staging fails.
    Component *daemon = &items[0], *helper = &items[1];
    if (wasLoaded && (!daemon->present || access(TOOLS "/GlideMicHelper", F_OK))) return false;

    // Rename whole validated components on the same volume. Never recurse into
    // unknown content. Roll back before deleting anything if staging fails.
    char stage[] = "Library/.GlideMic-remove.XXXXXXXX";
    if (!mkdtemp(stage)) return false;
    size_t moved = 0;
    bool restored = true;
    if (wasLoaded && (run("/bin/launchctl", "bootout", "system/" SERVICE, NULL) ||
                      serviceStatus() != serviceNotFound)) goto rollback;
    if (!diagnosticsIdle()) goto rollback;
    for (; moved < COUNT(items); ++moved) {
        Component *item = &items[moved];
        if (!item->present) continue;
        if (!join(item->staged, stage, strrchr(item->base, '/')) ||
            renamex_np(item->base, item->staged, RENAME_EXCL)) goto rollback;
    }
    if (!receipt && run("/usr/sbin/pkgutil", "--forget", SERVICE, NULL)) goto rollback;
    for (size_t i = 0; i < COUNT(items); ++i) {
        Component *item = &items[i];
        if (!item->present) continue;
        for (size_t j = item->count; j > 0; --j) {
            const Node *node = &item->nodes[j - 1];
            char path[PATH_MAX];
            if (!join(path, item->staged, node->suffix)) return false;
            if ((node->kind == S_IFDIR ? rmdir(path) : unlink(path)) && errno != ENOENT) return false;
        }
    }
    return rmdir(stage) == 0;

rollback:
    while (moved) {
        Component *item = &items[--moved];
        if (item->present && renamex_np(item->staged, item->base, RENAME_EXCL)) {
            restored = false;
            fprintf(stderr, "Could not restore %s from %s.\n", item->base, stage);
        }
    }
    (void)rmdir(stage);
    if (wasLoaded) {
        // A failed bootout can leave the original registration intact.
        // Recheck the restored definition and code before asking launchd.
        status = serviceStatus();
        if (status == serviceNotFound && restored &&
            validate(daemon, volume) && daemon->present && validate(helper, volume) &&
            !access(TOOLS "/GlideMicHelper", F_OK) &&
            !run("/bin/launchctl", "bootstrap", "system", "/" PLIST)) {
            status = serviceStatus();
        }
        if (status != 0) fprintf(stderr, "Could not confirm the Glide microphone helper is registered. Reinstall microphone support.\n");
    }
    return false;
}

#ifndef GLIDE_REMOVAL_TEST
int main(int argc, char **argv) {
    if (argc != 3 || strcmp(argv[1], "/") || strcmp(argv[2], "/") ||
        getuid() != 0 || geteuid() != 0 || getegid() != 0 || chdir("/") != 0) return EXIT_FAILURE;
    umask(0077);
    if (removeSupport()) return EXIT_SUCCESS;
    fprintf(stderr, "Glide could not safely remove microphone support. Check diagnostics and installed files.\n");
    return EXIT_FAILURE;
}
#endif
