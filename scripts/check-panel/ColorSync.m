// Standalone tests. Replace the ColorSync write API with a local capture
// before compiling the shim. No display profiles are registered or changed.
#import <Foundation/Foundation.h>
#import <ColorSync/ColorSync.h>
#import <CoreGraphics/CoreGraphics.h>
#include <assert.h>
#include <stdlib.h>
#include <string.h>

static int calls = 0;
static int verifications = 0;
static bool rejectProfile = false;
static NSString *expected = nil;
static bool capture(CFStringRef cls, CFUUIDRef device, CFDictionaryRef payload) {
  assert(CFEqual(cls, kColorSyncDisplayDeviceClass) && device);
  NSDictionary *info = (__bridge NSDictionary *)payload;
  id value = info[(__bridge NSString *)kColorSyncDeviceDefaultProfileID];
  assert(info.count == 1);
  if (expected) {
    assert([value isKindOfClass:NSURL.class] && [[value path] isEqualToString:expected]);
  } else {
    assert(value == NSNull.null);
  }
  calls++;
  return true;
}

#ifdef HIDPI_OFFLINE
// The CI runner need not have a display or a ColorSync device registration.
static CFUUIDRef testUUID(CGDirectDisplayID display) {
  assert(display == 1);
  return CFUUIDCreate(NULL);
}
#define CGDisplayCreateUUIDFromDisplayID testUUID
#endif
#define ColorSyncDeviceSetCustomProfiles capture
#define ColorSyncProfileVerify(...) (++verifications, !rejectProfile && ColorSyncProfileVerify(__VA_ARGS__))
#import "../../Sources/HDShim/hd_color.m"
#undef ColorSyncProfileVerify
#undef ColorSyncDeviceSetCustomProfiles

int main(void) {
  @autoreleasepool {
    NSString *factoryKey = (__bridge NSString *)kColorSyncFactoryProfiles;
    NSString *customKey = (__bridge NSString *)kColorSyncCustomProfiles;
    NSString *defaultKey = (__bridge NSString *)kColorSyncDeviceDefaultProfileID;
    NSString *pathKey = (__bridge NSString *)kColorSyncDeviceProfileURL;
    NSString *sRGB = @"/System/Library/ColorSync/Profiles/sRGB Profile.icc";
    NSString *p3 = @"/System/Library/ColorSync/Profiles/Display P3.icc";
    NSString *original = @"/Library/ColorSync/Profiles/Displays/H27T22C.icc";
    NSDictionary *factory = @{defaultKey:@"HDMI HD", @"HDMI HD":@{pathKey:[NSURL fileURLWithPath:original]},
                              @"HDMI SD":@{pathKey:[NSURL fileURLWithPath:sRGB]}};
    NSDictionary *selected = @{@"HDMI HD":[NSURL fileURLWithPath:p3], @"HDMI SD":[NSURL fileURLWithPath:sRGB]};
    char *a = NULL, *b = NULL;
    assert(readSelection(@{factoryKey:factory, customKey:selected}, &a, &b) == 0);
    assert(a && b && !strcmp(a, original.UTF8String) && !strcmp(b, p3.UTF8String));
    free(a); free(b);
    a = b = NULL;
    assert(readSelection(@{factoryKey:factory, customKey:@{@"HDMI SD":selected[@"HDMI SD"]}}, &a, &b) == 0);
    assert(a && !b); free(a); a = NULL;
    assert(readSelection(nil, &a, &b) != 0);
    assert(readSelection(@{factoryKey:factory, customKey:@{@"HDMI HD":@"invalid"}}, &a, &b) != 0);
    // Device metadata or a dangling mode reference is not proof of a factory profile.
    NSArray *missing = @[
      @{@"description":@"H27T22C"},
      @{factoryKey:@{}, customKey:@{}},
      @{factoryKey:@{defaultKey:@"HDMI HD", @"HDMI SD":factory[@"HDMI SD"]}},
      @{factoryKey:@{@"HDMI HD":@{}}},
      @{factoryKey:@{@"HDMI HD":@{pathKey:NSNull.null}}},
      @{customKey:@{defaultKey:NSNull.null}},
      @{customKey:@{@"HDMI HD":@"relative.icc"}},
      @{customKey:@{@"HDMI HD":[NSString stringWithFormat:@"/tmp/name%Csuffix.icc", (unichar)0]}},
      @{customKey:selected}
    ];
    for (NSDictionary *info in missing) {
      assert(readSelection(info, &a, &b) != 0);
      assert(!a && !b);
    }
    // A sole factory mode, an explicit reset, and a known custom selection
    // without a readable factory path are all valid.
    NSDictionary *single = @{@"HDMI HD":factory[@"HDMI HD"]};
    assert(readSelection(@{factoryKey:single, customKey:@{defaultKey:NSNull.null}}, &a, &b) == 0);
    assert(a && !strcmp(a, original.UTF8String) && !b);
    free(a); a = NULL;
    NSArray *customOnly = @[
      @{customKey:@{@"HDMI HD":selected[@"HDMI HD"]}},
      @{customKey:@{defaultKey:p3}},
      @{factoryKey:@{defaultKey:@"HDMI HD"}, customKey:selected}
    ];
    for (NSDictionary *info in customOnly) {
      assert(readSelection(info, &a, &b) == 0);
      assert(!a && b && !strcmp(b, p3.UTF8String));
      free(b); b = NULL;
    }

#ifdef HIDPI_OFFLINE
    CGDirectDisplayID display = 1;
#else
    CGDirectDisplayID display = CGMainDisplayID();
    assert(hd_read_color_profile(display, &a, &b) == 0);
    free(a); free(b);
#endif
    assert(!hd_display_profile_verified(NULL));
    assert(!hd_display_profile_verified("/does-not-exist.icc"));
    assert(!hd_display_profile_verified("/dev/null"));
    assert(verifications == 0 && calls == 0);
    int (^ready)(void) = ^int{ return 1; };
    for (NSString *profile in @[sRGB, p3]) {
      expected = profile;
      int previous = verifications, writes = calls;
      assert(hd_display_profile_available(profile.UTF8String));
      assert(verifications == previous);
      assert(hd_display_profile_verified(profile.UTF8String));
      assert(verifications == previous + 1 && calls == writes);
      // Model a file that fails full validation after the picker accepted it.
      rejectProfile = true;
      assert(hd_apply_color_profile(display, profile.UTF8String, ready) == -5);
      assert(verifications == previous + 2 && calls == writes);
      rejectProfile = false;
      // The last guard must run *after* full verification, including when a
      // different main screen or an external selection cancels the write.
      int (^changed)(void) = ^int{ assert(verifications == previous + 3); return 0; };
      assert(hd_apply_color_profile(display, profile.UTF8String, changed) == -6);
      assert(calls == writes);
      assert(hd_apply_color_profile(display, profile.UTF8String, ready) == 0);
      assert(verifications == previous + 4 && calls == writes + 1);
    }
    expected = nil;
    assert(hd_apply_color_profile(display, NULL, ^int{ return 0; }) == -6);
    assert(hd_apply_color_profile(display, NULL, ready) == 0);
    assert(hd_apply_color_profile(display, "/dev/null", ready) == -5);
    assert(hd_apply_color_profile(display, "/does-not-exist.icc", ready) == -5);
    assert(calls == 3);
    puts("ColorSync OK: HD/SD, missing records, custom only, sRGB, P3, reset, revalidation (mock writes)");
  }
  return 0;
}
