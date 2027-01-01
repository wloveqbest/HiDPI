// Exercise the real dictionary reader, but never call the production entry point.
#import <Foundation/Foundation.h>
#include <assert.h>
#define main mirrorToolMain
#include "HiDPIMirror.c"
#undef main

static Session readValue(NSDictionary *value) {
  return consoleSession((__bridge CFDictionaryRef)value);
}
int main(void) {
  @autoreleasepool {
    NSDictionary *cold = @{
      @"kCGSSessionUserIDKey": @88, @"kCGSSessionUserNameKey": @"unknown",
      @"kCGSSessionOnConsoleKey": @YES, @"kCGSessionLoginDoneKey": @NO
    };
    NSDictionary *live = @{
      @"kCGSSessionUserIDKey": @502, @"kCGSSessionUserNameKey": @"test",
      @"kCGSSessionOnConsoleKey": @YES, @"kCGSessionLoginDoneKey": @YES
    };
    assert(readValue(nil) == NotReady);
    assert(readValue(@{}) == NotReady);
    assert(readValue(@{@"SessionInfo": @[cold]}) == LoginWindow);
    assert(readValue(@{@"Name": @"loginwindow"}) == LoginWindow);
    assert(readValue(@{@"Name": @"test", @"SessionInfo": @[cold]}) == UserSession);
    assert(readValue(@{@"SessionInfo": @[live]}) == UserSession);
    assert(readValue(@{@"SessionInfo": @[cold, live]}) == UserSession);
    assert(readValue(@{@"SessionInfo": @"invalid"}) == NotReady);
    NSMutableDictionary *transition = [cold mutableCopy];
    transition[@"kCGSSessionOnConsoleKey"] = @1;
    transition[@"kCGSessionLoginDoneKey"] = @0;
    assert(readValue(@{@"SessionInfo": @[transition]}) == LoginWindow);
    [transition removeObjectForKey:@"kCGSessionLoginDoneKey"];
    assert(readValue(@{@"SessionInfo": @[transition]}) == NotReady);
    transition[@"kCGSSessionOnConsoleKey"] = @NO;
    assert(readValue(@{@"SessionInfo": @[transition]}) == NotReady);
    puts("Console dictionary: 11 cases passed, including the macOS 15 cold-start record.");
  }
  return 0;
}
