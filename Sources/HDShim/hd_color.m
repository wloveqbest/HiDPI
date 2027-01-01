//
//  hd_color.m — ColorSync 颜色描述文件
//

#import "hd.h"
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ColorSync/ColorSync.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

// 只读 ICC 头和标签数量。非显示器类及非 RGB 文件不能传给显示器设置接口。
static BOOL isDisplayProfile(NSString *path) {
  const char *file = path.fileSystemRepresentation;
  if (!file || !path.isAbsolutePath) return NO;
  int fd = open(file, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW);
  if (fd < 0) return NO;

  struct stat st;
  uint8_t bytes[132];
  BOOL readOK = fstat(fd, &st) == 0 && S_ISREG(st.st_mode)
      && read(fd, bytes, sizeof(bytes)) == (ssize_t)sizeof(bytes);
  close(fd);
  if (!readOK) return NO;

  uint32_t size, count;
  memcpy(&size, bytes, sizeof(size));
  memcpy(&count, bytes + 128, sizeof(count));
  size = CFSwapInt32BigToHost(size);
  count = CFSwapInt32BigToHost(count);
  return size >= sizeof(bytes) && size <= st.st_size
      && count > 0 && count <= (size - sizeof(bytes)) / 12
      && memcmp(bytes + 36, "acsp", 4) == 0
      && memcmp(bytes + 12, "mntr", 4) == 0
      && memcmp(bytes + 16, "RGB ", 4) == 0;
}

// 菜单只查询两份已知的系统 ICC，不再遍历所有描述文件目录。
int hd_display_profile_available(const char *path) {
  @autoreleasepool {
    return path && isDisplayProfile([NSString stringWithUTF8String:path]);
  }
}

// Share the full check between file selection and the last moment before a write.
// Never cache a URL as proof that the file at that location is still valid.
static NSURL *verifiedProfileURL(const char *path) {
  if (!path) return nil;
  ColorSyncProfileRef profile = NULL;
  @try {
    NSString *name = [NSString stringWithUTF8String:path];
    if (!isDisplayProfile(name)) return nil;
    NSURL *url = [NSURL fileURLWithPath:name isDirectory:NO];
    profile = ColorSyncProfileCreateWithURL((__bridge CFURLRef)url, NULL);
    return profile && ColorSyncProfileVerify(profile, NULL, NULL) ? url : nil;
  } @catch (NSException *exception) {
    return nil;
  } @finally {
    if (profile) CFRelease(profile);
  }
}

int hd_display_profile_verified(const char *path) {
  @autoreleasepool {
    return verifiedProfileURL(path) != nil;
  }
}

static bool unchangedProfile(const char *path, const struct stat *before) {
  struct stat now;
  return !lstat(path, &now) && S_ISREG(now.st_mode) && before->st_dev == now.st_dev &&
         before->st_ino == now.st_ino && before->st_size == now.st_size &&
         before->st_ctimespec.tv_sec == now.st_ctimespec.tv_sec &&
         before->st_ctimespec.tv_nsec == now.st_ctimespec.tv_nsec &&
         before->st_mtimespec.tv_sec == now.st_mtimespec.tv_sec &&
         before->st_mtimespec.tv_nsec == now.st_mtimespec.tv_nsec;
}

int hd_apply_color_profile(uint32_t displayID, const char *path, int (^ready)(void)) {
  @autoreleasepool {
    CFUUIDRef uuid = CGDisplayCreateUUIDFromDisplayID(displayID);
    if (!uuid) return -1;
    @try {
      id value = (__bridge id)kCFNull;
      struct stat original;
      if (path) {
        if (lstat(path, &original) || !S_ISREG(original.st_mode)) return -5;
        value = verifiedProfileURL(path);
        if (!value) return -5;
      }
      NSDictionary *info = @{(__bridge id)kColorSyncDeviceDefaultProfileID: value};
      if (path && !unchangedProfile(path, &original)) return -5;
      if (!ready || !ready()) return -6;
      return ColorSyncDeviceSetCustomProfiles(kColorSyncDisplayDeviceClass, uuid,
                                              (__bridge CFDictionaryRef)info) ? 0 : -2;
    } @catch (NSException *exception) {
      NSLog(@"[hidpi] ColorSync 拒绝了该描述文件: %@", exception.reason);
      return -2;
    } @finally {
      CFRelease(uuid);
    }
  }
}

static NSString *pathFromProfileValue(id value) {
  if ([value isKindOfClass:NSString.class] && ![value hasPrefix:@"/"]) {
    value = [NSURL URLWithString:value];
  }
  if ([value isKindOfClass:NSURL.class] && [value isFileURL]) value = [value path];
  if (![value isKindOfClass:NSString.class] || ![value hasPrefix:@"/"] || [value length] < 2) return nil;
  // Reject embedded NULs before converting a path to a C string.
  const char *bytes = [value UTF8String];
  return bytes && strlen(bytes) == [value lengthOfBytesUsingEncoding:NSUTF8StringEncoding] ? value : nil;
}

// A failed ColorSync query must not show a checkmark next to "system default".
static int readSelection(NSDictionary *info, char **factoryPath, char **selection) {
  if (![info isKindOfClass:NSDictionary.class] || !info.count) return -1;
  NSDictionary *factory = info[(__bridge NSString *)kColorSyncFactoryProfiles];
  NSDictionary *custom = info[(__bridge NSString *)kColorSyncCustomProfiles];
  if (factory && ![factory isKindOfClass:NSDictionary.class]) return -1;
  if (custom && ![custom isKindOfClass:NSDictionary.class]) return -1;
  NSString *key = (__bridge NSString *)kColorSyncDeviceDefaultProfileID;
  NSString *defaultID = factory[key];
  if (![defaultID isKindOfClass:NSString.class] || !defaultID.length) {
    if (factory.count > 1) return -1;
    defaultID = factory.allKeys.firstObject;
  }
  NSDictionary *entry = defaultID ? factory[defaultID] : nil;
  if (entry && ![entry isKindOfClass:NSDictionary.class]) return -1;
  id original = entry[(__bridge NSString *)kColorSyncDeviceProfileURL];
  NSString *originalPath = pathFromProfileValue(original);
  if (original && original != (__bridge id)kCFNull && !originalPath.length) return -1;

  id selected = defaultID ? custom[defaultID] : nil;
  if (!selected) selected = custom[key];
  if (!selected && !defaultID && custom.count) {
    if (custom.count != 1) return -1;
    selected = custom.allValues.firstObject;
  }
  NSString *path = pathFromProfileValue(selected);
  if (selected && selected != (__bridge id)kCFNull && !path.length) return -1;
  // Metadata, a dangling mode ID or an empty profile record alone cannot
  // establish a factory selection. A valid active custom path is sufficient.
  if (!path.length && !originalPath.length) return -1;
  const char *a = originalPath.UTF8String;
  const char *b = path.UTF8String;
  if ((originalPath && !a) || (path && !b)) return -1;
  char *factoryCopy = a ? strdup(a) : NULL;
  char *customCopy = b ? strdup(b) : NULL;
  if ((a && !factoryCopy) || (b && !customCopy)) {
    free(factoryCopy);
    free(customCopy);
    return -1;
  }
  *factoryPath = factoryCopy;
  *selection = customCopy;
  return 0;
}

int hd_read_color_profile(uint32_t displayID, char **factoryPath, char **selection) {
  if (!factoryPath || !selection || factoryPath == selection) return -1;
  *factoryPath = NULL;
  *selection = NULL;
  @autoreleasepool {
    CFUUIDRef uuid = CGDisplayCreateUUIDFromDisplayID(displayID);
    if (!uuid) return -1;
    CFDictionaryRef info = NULL;
    @try {
      info = ColorSyncDeviceCopyDeviceInfo(kColorSyncDisplayDeviceClass, uuid);
      return readSelection((__bridge NSDictionary *)info, factoryPath, selection);
    } @catch (NSException *exception) {
      NSLog(@"[hidpi] 读取 ColorSync 设备信息失败: %@", exception.reason);
      return -1;
    } @finally {
      if (info) CFRelease(info);
      CFRelease(uuid);
    }
  }
}
