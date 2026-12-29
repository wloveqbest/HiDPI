// Display idle sleep assertion, owned only by the requesting process.
#import "hd.h"
#import <IOKit/pwr_mgt/IOPMLib.h>

static IOPMAssertionID gSleepAssertion = 0;

int hd_prevent_sleep(int enable) {
  if (enable) {
    if (gSleepAssertion != 0) {
      return 0;
    }
    IOPMAssertionID created = 0;
    IOReturn result = IOPMAssertionCreateWithName(
        kIOPMAssertionTypePreventUserIdleDisplaySleep,
        kIOPMAssertionLevelOn,
        CFSTR("HiDPI: keep display awake"),
        &created);
    if (result != kIOReturnSuccess || created == 0) return -1;
    gSleepAssertion = created;
    return 0;
  }
  if (gSleepAssertion != 0) {
    if (IOPMAssertionRelease(gSleepAssertion) != kIOReturnSuccess) return -1;
    gSleepAssertion = 0;
  }
  return 0;
}

int hd_sleep_prevented(void) {
  return gSleepAssertion != 0 ? 1 : 0;
}
