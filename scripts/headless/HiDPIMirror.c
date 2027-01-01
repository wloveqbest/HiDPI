// Tiny LoginWindow LaunchAgent. No AppKit, preferences, event taps or long-lived jobs.
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef enum { NotReady, LoginWindow, UserSession } Session;
#ifndef HIDPI_MIRROR_TEST
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <SystemConfiguration/SystemConfiguration.h>
#include <os/log.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

enum { kLastSecond = 15, kStableSeconds = 3, kEarliestCommit = 5 };
typedef enum { Waiting, Unsupported, Extended, Mirrored } Route;
typedef struct {
  Route route;
  uint32_t count, panel, external, serial, main;
} Snapshot;

// A hardware mirror sink can be online but inactive. Enumerating only active
// displays would lose the built-in panel precisely when mirroring succeeds.
static Snapshot readDisplays(void) {
  Snapshot s = {0};
  CGDirectDisplayID ids[3] = {0};
  if (CGGetOnlineDisplayList(3, ids, &s.count) != kCGErrorSuccess || s.count < 2) return s;
  if (s.count != 2 || !ids[0] || !ids[1] || ids[0] == ids[1]) {
    s.route = Unsupported;
    return s;
  }
  for (unsigned i = 0; i < 2; i++) {
    if (!CGDisplayIsOnline(ids[i])) return s;
    if (CGDisplayIsBuiltin(ids[i])) s.panel = ids[i];
    else s.external = ids[i];
  }
  if (!s.panel || !s.external || CGDisplayVendorNumber(s.external) != 0x4d67 ||
      CGDisplayModelNumber(s.external) != 0x2753 || CGDisplayRotation(s.external) != 0 ||
      CGDisplayRotation(s.panel) != 0) {
    s.route = Unsupported;
    return s;
  }
  s.main = CGMainDisplayID();
  s.serial = CGDisplaySerialNumber(s.external);
  if (!CGDisplayIsActive(s.external) || (s.main != s.panel && s.main != s.external)) return s;
  uint32_t source = CGDisplayMirrorsDisplay(s.panel);
  if (CGDisplayMirrorsDisplay(s.external)) s.route = Unsupported;
  else if (source == s.external && s.main == s.external) s.route = Mirrored;
  else if (source || CGDisplayIsInMirrorSet(s.panel) || CGDisplayIsInMirrorSet(s.external))
    s.route = Unsupported;
  else if (CGDisplayIsActive(s.panel)) s.route = Extended;
  return s;
}

static bool samePair(Snapshot a, Snapshot b) {
  return a.panel == b.panel && a.external == b.external && a.serial == b.serial;
}

static bool sameLayout(Snapshot a, Snapshot b) {
  return samePair(a, b) && a.main == b.main && a.route == b.route;
}

// Sequoia can publish "unknown" (UID 88) before a user's first login.
// Never infer a login window from an empty session dictionary.
static Session classifySession(bool foreground, int64_t uid, bool unknown, int loginDone) {
  if (loginDone > 0) return UserSession;
  if (uid < 0 || !foreground) return NotReady;
  if (!uid || (uid == 88 && unknown && loginDone == 0)) return LoginWindow;
  if (uid == 88) return NotReady;
  return UserSession;
}

#ifndef HIDPI_MIRROR_TEST
static int64_t number(CFTypeRef value) {
  if (value == kCFBooleanTrue) return 1;
  if (value == kCFBooleanFalse) return 0;
  int64_t n;
  return value && CFGetTypeID(value) == CFNumberGetTypeID() &&
    CFNumberGetValue((CFNumberRef)value, kCFNumberSInt64Type, &n) ? n : -1;
}

// Read the foreground console published by loginwindow. The helper's own
// Quartz session can be provisional when launchd starts it early in boot.
static Session consoleSession(CFTypeRef value) {
  if (!value || CFGetTypeID(value) != CFDictionaryGetTypeID()) return NotReady;
  CFDictionaryRef console = (CFDictionaryRef)value;
  CFTypeRef name = CFDictionaryGetValue(console, CFSTR("Name"));
  if (name && !CFEqual(name, CFSTR("loginwindow"))) return UserSession;
  CFArrayRef list = CFDictionaryGetValue(console, CFSTR("SessionInfo"));
  if (!list) return name ? LoginWindow : NotReady;
  if (CFGetTypeID(list) != CFArrayGetTypeID()) return NotReady;
  if (!CFArrayGetCount(list)) return name ? LoginWindow : NotReady;
  Session state = NotReady;
  for (CFIndex i = 0; i < CFArrayGetCount(list); ++i) {
    CFDictionaryRef item = CFArrayGetValueAtIndex(list, i);
    if (CFGetTypeID(item) != CFDictionaryGetTypeID()) return NotReady;
    if (number(CFDictionaryGetValue(item, kCGSessionOnConsoleKey)) != 1) continue;
    if (state != NotReady) return UserSession;
    CFTypeRef who = CFDictionaryGetValue(item, kCGSessionUserNameKey);
    int64_t uid = number(CFDictionaryGetValue(item, kCGSessionUserIDKey));
    int64_t done = number(CFDictionaryGetValue(item, kCGSessionLoginDoneKey));
    state = classifySession(true, uid, who && CFEqual(who, CFSTR("unknown")), (int)done);
  }
  return state;
}

static Session readConsole(void) {
  CFStringRef key = SCDynamicStoreKeyCreateConsoleUser(NULL);
  if (!key) return NotReady;
  CFTypeRef value = SCDynamicStoreCopyValue(NULL, key);
  CFRelease(key);
  Session state = consoleSession(value);
  if (value) CFRelease(value);
  return state;
}

static Session sessionState(void) {
  struct stat console;
  if (getppid() != 1 || getuid() != 0 || geteuid() != 0) {
    os_log(OS_LOG_DEFAULT, "HiDPI login mirror: not a root launch agent");
    return UserSession;
  }
  if (stat("/dev/console", &console) || !S_ISCHR(console.st_mode)) return NotReady;
  if (console.st_uid != 0 && console.st_uid != 88) {
    os_log(OS_LOG_DEFAULT, "HiDPI login mirror: console device in use");
    return UserSession;
  }
  Session s = readConsole();
  if (s == UserSession) os_log(OS_LOG_DEFAULT, "HiDPI login mirror: foreground user");
  return s;
}
#else
static Session sessionState(void);
#endif

// Never toggle the mirror hotkey. A single transaction names both roles,
// never changes modes or disconnects either display, and cannot persist.
static bool mirror(Snapshot expected) {
  CGDisplayConfigRef config = NULL;
  if (sessionState() != LoginWindow || CGBeginDisplayConfiguration(&config) != kCGErrorSuccess || !config)
    return false;
  if (CGConfigureDisplayMirrorOfDisplay(config, expected.panel, expected.external) != kCGErrorSuccess ||
      !sameLayout(expected, readDisplays()) || sessionState() != LoginWindow) {
    CGCancelDisplayConfiguration(config);
    return false;
  }
  return CGCompleteDisplayConfiguration(config, kCGConfigureForSession) == kCGErrorSuccess;
}

static const char *run(void) {
  Snapshot previous = {0};
  unsigned since = 0;
  bool ready = false, committed = false;
  for (unsigned second = 0; second <= kLastSecond; second++) {
    if (second) sleep(1);
    Session state = sessionState();
    if (!ready && state == NotReady) continue; // launchd can precede the login UI.
    if (state != LoginWindow) return "outside-login-window";
    ready = true;
    Snapshot now = readDisplays();
    if (committed) {
      if (now.route == Mirrored && samePair(previous, now)) return "verified";
      if (now.route == Unsupported || (now.route != Waiting && !samePair(previous, now))) break;
      continue; // Only observe after committing, even if a user presses Command-F1.
    }
    if (!sameLayout(previous, now)) since = second;
    previous = now;
    if (now.route == Waiting || second - since < kStableSeconds) continue;
    if (now.route == Mirrored) return "already-mirrored";
    if (now.route == Unsupported) return "unsupported";
    if (second < kEarliestCommit) continue;
    if (second == kLastSecond) break;
    if (!mirror(now)) return "cancelled-or-failed";
    committed = true;
  }
  return committed ? "unverified" : "timed-out";
}

int main(int argc, char **argv) {
#ifdef HIDPI_WALLPAPER
  if (argc == 3 && (!strcmp(argv[1], "--wallpaper") || !strcmp(argv[1], "--wallpaper-remove"))) {
    extern int wallpaper_main(int, char **);
    return wallpaper_main(argc, argv);
  }
#endif
  if (argc == 2 && strcmp(argv[1], "--inspect") == 0) {
    const char *names[] = {"waiting", "unsupported", "extended", "mirrored"};
    Snapshot s = readDisplays();
    printf("route=%s online=%u builtin=%u external=%u main=%u\n",
           names[s.route], s.count, s.panel, s.external, s.main);
#ifndef HIDPI_MIRROR_TEST
    const char *sessions[] = {"not-ready", "login-window", "user-session"};
    printf("console=%s\n", sessions[readConsole()]);
#endif
    return 0;
  }
  if (argc != 1) return 64;
  alarm(20); // Last resort for a stalled display service.
  const char *result = run();
  os_log(OS_LOG_DEFAULT, "HiDPI login mirror: %{public}s", result);
  return 0;
}
