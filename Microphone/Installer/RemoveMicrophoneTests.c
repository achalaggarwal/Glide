// Compile this file alone. The fixture cannot launch commands, check system
// preferences or run the privileged entry point. All writes stay in mkdtemp.
#include <CoreFoundation/CoreFoundation.h>
#include <assert.h>
#include <stdbool.h>

#ifdef NDEBUG
#error These fixture tests require assertions
#endif
#define GLIDE_REMOVAL_TEST 1
static bool signedCode(const char *, bool, CFStringRef);
static bool diagnosticsIdle(void);
static int run(char *, char *, char *, char *);
#include "RemoveMicrophone.c"

static bool signatures = true, idle = true, loaded = true, receipt = true, failForget = false;
static bool failBootout, busyAfterBootout;
static int bootouts, bootstraps, forgets;

static bool signedCode(const char *path, bool bundle, CFStringRef rule) {
    assert(path && rule);
    if (bundle) assert(!strcmp(path, "/" DRIVER) || !strcmp(path, "/" TOOLS FRAMEWORK));
    else assert(!strcmp(path, "/" TOOLS "/GlideMicHelper") || !strcmp(path, "/" TOOLS CLI) ||
                !strcmp(path, "/" TOOLS "/packetlogger"));
    return signatures;
}

static bool diagnosticsIdle(void) { return idle && !(busyAfterBootout && !loaded); }

static int run(char *program, char *action, char *name, char *path) {
    if (!strcmp(program, "/bin/launchctl")) {
        if (!strcmp(action, "bootstrap")) {
            assert(!loaded && !strcmp(name, "system") && path && !strcmp(path, "/" PLIST));
            assert(validDaemon() && !access(TOOLS "/GlideMicHelper", F_OK));
            assert(!access(TOOLS CLI, F_OK) && !access(DRIVER, F_OK));
            ++bootstraps;
            loaded = true;
            return 0;
        }
        assert(!path && !strcmp(name, "system/" SERVICE));
        if (!strcmp(action, "print")) return loaded ? 0 : 113;
        assert(!strcmp(action, "bootout") && loaded);
        ++bootouts;
        if (failBootout) return 1;
        loaded = false;
        return 0;
    }
    assert(!path && !strcmp(program, "/usr/sbin/pkgutil") && !strcmp(name, SERVICE));
    if (!strcmp(action, "--pkg-info")) return receipt ? 0 : 1;
    assert(!strcmp(action, "--forget") && receipt);
    ++forgets;
    if (failForget) return 1;
    receipt = false;
    return 0;
}

static void writeFile(const char *path, const char *text) {
    int fd = open(path, O_CREAT | O_WRONLY | O_TRUNC | O_NOFOLLOW_ANY, 0644);
    assert(fd >= 0);
    assert(write(fd, text, strlen(text)) == (ssize_t)strlen(text));
    assert(!close(fd));
}

static void makeTree(const char *base, const Node *nodes, size_t count) {
    for (size_t i = 0; i < count; ++i) {
        char path[PATH_MAX];
        assert(join(path, base, nodes[i].suffix));
        if (nodes[i].kind == S_IFDIR) assert(!mkdir(path, 0755));
        else if (nodes[i].kind == S_IFLNK) assert(!symlink(nodes[i].target, path));
        else writeFile(path, "fixture");
    }
}

int main(void) {
    if (!getuid() || !geteuid()) return EXIT_FAILURE;
    int cwd = open(".", O_RDONLY | O_DIRECTORY);
    char root[] = "Glide-removal-tests.XXXXXXXX";
    assert(cwd >= 0 && mkdtemp(root) && !chdir(root));
    // macOS inherits the parent directory's group even under a temporary
    // checkout. Give this private fixture the group the real checks expect.
    struct stat info;
    assert(!stat(".", &info));
    if (info.st_gid != getegid()) assert(!chown(".", (uid_t)-1, getegid()));
    umask(0022);
    const char *parents[] = {"Library", "Library/LaunchDaemons", "Library/PrivilegedHelperTools",
        "Library/Audio", "Library/Audio/Plug-Ins", "Library/Audio/Plug-Ins/HAL",
        "Library/Application Support", "Library/Application Support/Glide",
        "Library/Application Support/Glide/Microphone", "Applications", "Applications/PacketLogger.app"};
    for (size_t i = 0; i < COUNT(parents); ++i) assert(!mkdir(parents[i], 0755));
    const char *preserved[] = {"Applications/PacketLogger.app/original",
        "Library/Application Support/Glide/Microphone/Glide.pkg",
        "Library/Application Support/Glide/Microphone/Info.plist"};
    for (size_t i = 0; i < COUNT(preserved); ++i) writeFile(preserved[i], "keep");
    makeTree(TOOLS, tools, COUNT(tools));
    makeTree(DRIVER, driver, COUNT(driver));
    writeFile("unrelated", "must survive");
    writeFile(PLIST, "<plist><dict><key>Label</key><string>wrong</string></dict></plist>");
    assert(!removeSupport());
    writeFile(PLIST, "<plist><dict><key>Label</key><string>" SERVICE "</string>"
        "<key>MachServices</key><dict><key>" SERVICE "</key><true/></dict>"
        "<key>ProgramArguments</key><array><string>/" TOOLS "/GlideMicHelper</string>"
        "<string>aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa</string>"
        "<string>bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb</string></array></dict></plist>");
    assert(!removeSupport()); // wrong driver metadata
    writeFile(DRIVER "/Contents/Info.plist", "<plist><dict><key>CFBundleIdentifier</key>"
        "<string>" DRIVER_ID "</string><key>CFBundleExecutable</key><string>GlideMicrophone</string></dict></plist>");

    signatures = false;
    assert(!removeSupport());
    signatures = true;
    idle = false;
    assert(!removeSupport());
    idle = true;
    writeFile(DRIVER "/Contents/extra", "do not remove");
    assert(!removeSupport() && !unlink(DRIVER "/Contents/extra"));
    assert(!link(PLIST, "hardlink"));
    assert(!removeSupport() && !unlink("hardlink"));
    assert(!chmod(TOOLS, 0777));
    assert(!removeSupport() && !chmod(TOOLS, 0755));
    assert(!unlink(TOOLS "/packetlogger") && !symlink("../../unrelated", TOOLS "/packetlogger"));
    assert(!removeSupport() && !unlink(TOOLS "/packetlogger"));
    assert(!symlink("Apple/Resources/packetlogger", TOOLS "/packetlogger"));
    assert(!unlink(TOOLS FRAMEWORK "/Versions/Current") && !symlink("B", TOOLS FRAMEWORK "/Versions/Current"));
    assert(!removeSupport() && !unlink(TOOLS FRAMEWORK "/Versions/Current"));
    assert(!symlink("A", TOOLS FRAMEWORK "/Versions/Current"));
    assert(!rename("Library/Audio", "real-audio") && !symlink("../real-audio", "Library/Audio"));
    assert(!removeSupport() && !unlink("Library/Audio") && !rename("real-audio", "Library/Audio"));
    assert(!rename(PLIST, "missing-plist"));
    assert(!removeSupport() && !rename("missing-plist", PLIST));
    assert(!rename(TOOLS "/GlideMicHelper", "missing-helper"));
    assert(!removeSupport() && !rename("missing-helper", TOOLS "/GlideMicHelper"));
    assert(!bootouts && !bootstraps && !forgets);

    failBootout = true;
    assert(!removeSupport() && loaded && bootouts == 1 && !bootstraps && !forgets);
    failBootout = false;
    bootouts = 0;
    busyAfterBootout = true;
    assert(!removeSupport() && loaded && bootouts == 1 && bootstraps == 1 && !forgets);
    busyAfterBootout = false;
    bootouts = bootstraps = 0;
    failForget = true;
    assert(!removeSupport() && loaded && bootouts == 1 && bootstraps == 1 && forgets == 1);
    assert(!access(PLIST, F_OK) && !access(TOOLS CLI, F_OK) && !access(DRIVER, F_OK));
    bootouts = bootstraps = forgets = 0;
    loaded = false;
    assert(!removeSupport() && !loaded && !bootouts && !bootstraps && forgets == 1);
    loaded = true;
    forgets = 0;
    failForget = false;
    assert(removeSupport() && !loaded && bootouts == 1 && !bootstraps && forgets == 1);
    assert(access(PLIST, F_OK) && access(TOOLS, F_OK) && access(DRIVER, F_OK));
    assert(removeSupport() && !loaded && bootouts == 1 && !bootstraps && forgets == 1);
    assert(!mkdir(TOOLS, 0755));
    writeFile(TOOLS "/GlideMicHelper", "fixture");
    writeFile(TOOLS "/packetlogger", "legacy");
    assert(removeSupport() && access(TOOLS, F_OK));
    for (size_t i = 0; i < COUNT(preserved); ++i) {
        int fd = open(preserved[i], O_RDONLY | O_NOFOLLOW_ANY);
        char bytes[5];
        assert(fd >= 0 && read(fd, bytes, sizeof(bytes)) == 4 && !memcmp(bytes, "keep", 4));
        assert(!close(fd) && !unlink(preserved[i]));
    }
    assert(!unlink("unrelated"));
    for (size_t i = COUNT(parents); i > 0; --i) assert(!rmdir(parents[i - 1]));
    assert(!fchdir(cwd) && !close(cwd) && !rmdir(root));
    puts("Glide microphone removal fixtures passed.");
    return EXIT_SUCCESS;
}
