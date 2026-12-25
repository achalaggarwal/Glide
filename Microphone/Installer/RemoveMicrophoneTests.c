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
static int run(char *, char *, char *);
#include "RemoveMicrophone.c"

static bool signatures = true, idle = true, loaded = true, receipt = true, failForget = false;
static int bootouts, forgets;

static bool signedCode(const char *path, bool bundle, CFStringRef rule) {
    assert(path && rule);
    if (bundle) assert(!strcmp(path, "/" DRIVER) || !strcmp(path, "/" TOOLS FRAMEWORK));
    else assert(!strcmp(path, "/" TOOLS "/GlideMicHelper") || !strcmp(path, "/" TOOLS CLI) ||
                !strcmp(path, "/" TOOLS "/packetlogger"));
    return signatures;
}

static bool diagnosticsIdle(void) { return idle; }

static int run(char *program, char *action, char *name) {
    if (!strcmp(program, "/bin/launchctl")) {
        assert(!strcmp(name, "system/" SERVICE));
        if (!strcmp(action, "print")) return loaded ? 0 : 113;
        assert(!strcmp(action, "bootout") && loaded);
        loaded = false;
        ++bootouts;
        return 0;
    }
    assert(!strcmp(program, "/usr/sbin/pkgutil") && !strcmp(name, SERVICE));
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
    umask(0022);
    const char *parents[] = {"Library", "Library/LaunchDaemons", "Library/PrivilegedHelperTools",
        "Library/Audio", "Library/Audio/Plug-Ins", "Library/Audio/Plug-Ins/HAL"};
    for (size_t i = 0; i < COUNT(parents); ++i) assert(!mkdir(parents[i], 0755));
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
    assert(!bootouts && !forgets);

    failForget = true;
    assert(!removeSupport() && bootouts == 1 && forgets == 1);
    assert(!access(PLIST, F_OK) && !access(TOOLS CLI, F_OK) && !access(DRIVER, F_OK));
    failForget = false;
    assert(removeSupport() && bootouts == 1 && forgets == 2);
    assert(access(PLIST, F_OK) && access(TOOLS, F_OK) && access(DRIVER, F_OK));
    assert(removeSupport() && bootouts == 1 && forgets == 2);
    assert(!mkdir(TOOLS, 0755));
    writeFile(TOOLS "/GlideMicHelper", "fixture");
    writeFile(TOOLS "/packetlogger", "legacy");
    assert(removeSupport() && access(TOOLS, F_OK));
    assert(!unlink("unrelated"));
    for (size_t i = COUNT(parents); i > 0; --i) assert(!rmdir(parents[i - 1]));
    assert(!fchdir(cwd) && !close(cwd) && !rmdir(root));
    puts("Glide microphone removal fixtures passed.");
    return EXIT_SUCCESS;
}
