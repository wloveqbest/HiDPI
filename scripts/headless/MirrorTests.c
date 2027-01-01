// Compile the production state machine and transaction against in-memory
// substitutes only. This executable cannot call a real display service.
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

typedef uint32_t CGDirectDisplayID;
typedef void *CGDisplayConfigRef;
enum { kCGErrorSuccess = 0, kCGConfigureForSession = 1, panelID = 61, externalID = 82 };
typedef struct {
  uint32_t id, source;
  bool builtin, active, online, inSet;
  int rotation;
} Display;
typedef struct {
  Display panel, external;
  uint32_t count, vendor, model, serial, main;
  bool reverseList, user, notReady, listError, beginError, configureError, commitError, slow;
  unsigned time, begins, configs, commits, cancels, attempts, first;
  void (*tick)(void);
  void (*beforeCommit)(void);
} Fixture;
static Fixture f;

static void reset(void) {
  f = (Fixture){
    .panel = {.id = panelID, .builtin = true, .active = true, .online = true},
    .external = {.id = externalID, .active = true, .online = true},
    .count = 2, .vendor = 0x4d67, .model = 0x2753, .main = panelID, .serial = 55,
  };
}
static Display display(uint32_t id) {
  assert(id == f.panel.id || id == f.external.id);
  return id == f.panel.id ? f.panel : f.external;
}
static void mirrored(void) {
  f.panel.source = f.main = f.external.id;
  f.panel.active = false;
  f.panel.inSet = f.external.inSet = true;
}
static int CGGetOnlineDisplayList(unsigned max, uint32_t *ids, uint32_t *count) {
  assert(max == 3);
  ids[f.reverseList] = f.panel.id;
  ids[!f.reverseList] = f.external.id;
  *count = f.count;
  return f.listError;
}
static uint32_t CGDisplayVendorNumber(uint32_t id) { assert(id == f.external.id); return f.vendor; }
static uint32_t CGDisplayModelNumber(uint32_t id) { assert(id == f.external.id); return f.model; }
static uint32_t CGDisplaySerialNumber(uint32_t id) { assert(id == f.external.id); return f.serial; }
static uint32_t CGMainDisplayID(void) { return f.main; }
static bool CGDisplayIsOnline(uint32_t id) { return display(id).online; }
static bool CGDisplayIsBuiltin(uint32_t id) { return display(id).builtin; }
static bool CGDisplayIsActive(uint32_t id) { return display(id).active; }
static int CGDisplayRotation(uint32_t id) { return display(id).rotation; }
static uint32_t CGDisplayMirrorsDisplay(uint32_t id) { return display(id).source; }
static bool CGDisplayIsInMirrorSet(uint32_t id) { return display(id).inSet; }
static int CGBeginDisplayConfiguration(CGDisplayConfigRef *cfg) {
  assert(!f.user && !f.begins++);
  f.first = f.time;
  *cfg = &f;
  return f.beginError;
}
static int CGConfigureDisplayMirrorOfDisplay(CGDisplayConfigRef cfg, uint32_t sink, uint32_t src) {
  assert(cfg == &f && !f.user && !f.configs++ && sink == f.panel.id && src == f.external.id);
  if (f.beforeCommit) f.beforeCommit();
  return f.configureError;
}
static int CGCancelDisplayConfiguration(CGDisplayConfigRef cfg) {
  assert(cfg == &f && !f.cancels++ && !f.attempts);
  return 0;
}
static int CGCompleteDisplayConfiguration(CGDisplayConfigRef cfg, unsigned scope) {
  assert(cfg == &f && !f.user && !f.attempts++ && !f.cancels && scope == kCGConfigureForSession);
  if (f.commitError) return 1;
  f.commits++;
  if (!f.slow) mirrored();
  return 0;
}
static void fakeSleep(unsigned n) {
  assert(n == 1);
  f.time++;
  if (f.tick) f.tick();
}

#define HIDPI_MIRROR_TEST 1
#define main mirrorMain
#define sleep fakeSleep
#define alarm(n) ((void)(n))
#define os_log(log, fmt, result) ((void)(result))
#include "HiDPIMirror.c"
#undef main

static Session sessionState(void) {
  return f.user ? UserSession : (f.notReady ? NotReady : LoginWindow);
}

static void delayed(void) { if (f.time == 6) f.count = 2; }
static void ready(void) { if (f.time == 4) f.notReady = false; }
static void sequoiaBoot(void) {
  if (f.time == 1) f.notReady = false;
  if (f.time == 3) f.main = panelID;
}
static void sessionLost(void) { f.notReady = true; }
static void late(void) { if (f.time == kLastSecond - 1) f.count = 2; }
static void lifecycle(void) { if (f.time == 2) f.user = true; }
static void replaced(void) { f.serial++; }
static void replug(void) { if (f.time == 2) f.external.id++; }
static void login(void) { f.user = true; }
static void detach(void) { f.count = 1; }
static void lag(void) { if (f.time == 8) mirrored(); }
static void shortcut(void) { if (f.time == 2) mirrored(); }

static unsigned tests;
static void check(const char *result, unsigned begins, unsigned cancels, unsigned commits) {
  const char *reason = run();
  assert(strcmp(reason, result) == 0);
  assert(f.begins == begins && f.cancels == cancels && f.commits == commits);
  assert(f.time <= kLastSecond);
  tests++;
}

int main(void) {
  assert(classifySession(true, 0, false, 0) == LoginWindow);
  assert(classifySession(true, 88, true, 0) == LoginWindow);
  assert(classifySession(true, 88, false, 0) != LoginWindow);
  assert(classifySession(true, 88, true, -1) != LoginWindow);
  assert(classifySession(true, 501, false, 0) != LoginWindow);
  assert(classifySession(true, 0, false, 1) != LoginWindow);
  assert(classifySession(false, 0, false, 0) == NotReady);
  assert(classifySession(true, -1, false, -1) == NotReady);
  reset(); check("verified", 1, 0, 1); assert(f.first == kEarliestCommit);
  reset(); f.reverseList = true; f.main = externalID; check("verified", 1, 0, 1);
  reset(); mirrored(); check("already-mirrored", 0, 0, 0);
  reset(); mirrored(); f.panel.active = true; check("already-mirrored", 0, 0, 0);
  reset(); f.tick = shortcut; check("already-mirrored", 0, 0, 0);
  reset(); f.user = true; check("outside-login-window", 0, 0, 0); assert(f.time == 0);
  reset(); f.notReady = true; f.tick = ready; check("verified", 1, 0, 1); assert(f.first == 7);
  reset(); f.notReady = true; f.tick = sequoiaBoot; check("verified", 1, 0, 1); assert(f.first == 5);
  // A real change of primary at t=3 restarts the three-second stability window.
  reset(); f.notReady = true; f.main = externalID; f.tick = sequoiaBoot;
  check("verified", 1, 0, 1); assert(f.first == 6);
  reset(); f.notReady = true; check("timed-out", 0, 0, 0);
  reset(); f.notReady = true; f.tick = lifecycle; check("outside-login-window", 0, 0, 0);
  reset(); f.tick = sessionLost; check("outside-login-window", 0, 0, 0);
  reset(); f.tick = lifecycle; check("outside-login-window", 0, 0, 0);
  reset(); f.count = 1; f.tick = delayed; check("verified", 1, 0, 1); assert(f.first == 9);
  reset(); f.count = 1; f.tick = late; check("timed-out", 0, 0, 0);
  reset(); f.tick = replug; check("verified", 1, 0, 1); assert(f.first == 5);
  reset(); f.count = 0; check("timed-out", 0, 0, 0);
  reset(); f.listError = true; check("timed-out", 0, 0, 0);
  reset(); f.count = 3; check("unsupported", 0, 0, 0);
  reset(); f.external.id = f.panel.id; check("unsupported", 0, 0, 0);
  reset(); f.external.builtin = true; check("unsupported", 0, 0, 0);
  reset(); f.panel.builtin = false; check("unsupported", 0, 0, 0);
  reset(); f.vendor++; check("unsupported", 0, 0, 0);
  reset(); f.model++; check("unsupported", 0, 0, 0);
  reset(); f.external.rotation = 90; check("unsupported", 0, 0, 0);
  reset(); f.external.active = false; check("timed-out", 0, 0, 0);
  reset(); f.panel.online = false; check("timed-out", 0, 0, 0);
  reset(); f.main = 51; check("timed-out", 0, 0, 0);
  reset(); f.external.source = panelID; check("unsupported", 0, 0, 0);
  reset(); f.panel.inSet = true; check("unsupported", 0, 0, 0);
  reset(); f.beginError = true; check("cancelled-or-failed", 1, 0, 0);
  reset(); f.configureError = true; check("cancelled-or-failed", 1, 1, 0);
  reset(); f.commitError = true; check("cancelled-or-failed", 1, 0, 0); assert(f.attempts == 1);
  reset(); f.beforeCommit = login; check("cancelled-or-failed", 1, 1, 0);
  reset(); f.beforeCommit = sessionLost; check("cancelled-or-failed", 1, 1, 0);
  reset(); f.beforeCommit = replaced; check("cancelled-or-failed", 1, 1, 0);
  reset(); f.beforeCommit = detach; check("cancelled-or-failed", 1, 1, 0);
  reset(); f.beforeCommit = mirrored; check("cancelled-or-failed", 1, 1, 0);
  reset(); f.slow = true; f.tick = lag; check("verified", 1, 0, 1);
  reset(); f.slow = true; check("unverified", 1, 0, 1); assert(f.time == kLastSecond);
  reset();
  char *argv[] = {"HiDPIMirror", "--inspect", NULL};
  assert(mirrorMain(2, argv) == 0 && !f.begins && !f.time);
  mirrored();
  assert(mirrorMain(2, argv) == 0 && !f.begins && !f.time);
  argv[1] = "--force";
  assert(mirrorMain(2, argv) == 64 && !f.begins && !f.time);
  printf("HiDPIMirror: %u simulated cases, 8 session and 3 CLI checks passed.\n", tests);
  return 0;
}
