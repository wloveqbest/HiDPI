#import "hd.h"
#import <CoreGraphics/CoreGraphics.h>
#import <dlfcn.h>
#import <stdbool.h>

// Private, runtime-optional. No CGS mode structures or persistent disconnects.
typedef CGError (*ConfigureConnection)(CGDisplayConfigRef, CGDirectDisplayID, bool);
static ConfigureConnection connectionFunction(void) {
  return (ConfigureConnection)dlsym(RTLD_DEFAULT, "CGSConfigureDisplayEnabled");
}

int hd_activation_available(void) {
  return connectionFunction() != NULL;
}

// The only caller is a short-lived child. Every change, including enabling,
// is scoped to its lifetime, never to the session or to the login screen.
int hd_set_temporary_connection(uint32_t display, int enabled) {
  ConfigureConnection configure = connectionFunction();
  if (!configure || !display || CGDisplayIsBuiltin(display)) return -1;
  if (!enabled && (!CGDisplayIsActive(display) || !CGDisplayIsMain(display) ||
      CGDisplayVendorNumber(display) != 0x4d67 || CGDisplayModelNumber(display) != 0x2753)) return -2;
  CGDisplayConfigRef cfg = NULL;
  CGError result = CGBeginDisplayConfiguration(&cfg);
  if (result != kCGErrorSuccess || !cfg) return -3;
  result = configure(cfg, display, enabled != 0);
  if (result != kCGErrorSuccess) {
    CGCancelDisplayConfiguration(cfg);
    return (int)result;
  }
  return (int)CGCompleteDisplayConfiguration(cfg, kCGConfigureForAppOnly);
}
