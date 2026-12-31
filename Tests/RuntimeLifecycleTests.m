// Link against the app's Release Objective-C objects, not its Swift entry point.
#import "Core/XrayCoreRunner.h"
#include <unistd.h>

// Exercise the actual spawn, exit notification and termination paths without
// installing a helper, opening network listeners or touching system settings.
@interface IsolatedRunner : XrayCoreRunner
@end
@implementation IsolatedRunner
- (void)ensureDirectoriesAndLogs {}
- (void)applySystemProxyForCurrentMode {}
- (void)stopTunSessionAndDaemon {}
- (void)backupSystemProxy { abort(); }
- (void)appendCoreLogLine:(NSString*)line {}
- (NSString*)resolvedXrayBinaryPath { return NSBundle.mainBundle.executablePath; }
@end

static void apply(IsolatedRunner *runner, BOOL enabled, NSString *payload) {
    [runner applyRuntimeWithEnabled:enabled mode:VXProxyModeManual useNativeXrayTun:NO
                 restoreSystemProxy:NO socksPort:1081 httpPort:8001 logLevel:@"none"
              serverHostsForTunSync:@[] configDataProvider:^NSData*(NSString *name) {
        NSCAssert(!NSThread.isMainThread, @"Config provider blocked main");
        NSCAssert(![payload isEqual:@"sentinel"], @"Stale request executed");
        return [payload dataUsingEncoding:NSUTF8StringEncoding];
    }];
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc == 2 && !strcmp(argv[1], "-version")) {
            puts("Xray 26.12.22 (test)");
            return 0;
        }
        if (argc == 3 && !strcmp(argv[1], "-config")) {
            NSData *data = [NSData dataWithContentsOfFile:@(argv[2])];
            if ([data isEqual:[@"exit" dataUsingEncoding:NSUTF8StringEncoding]]) return 42;
            sleep(8);
            return 1;
        }
        IsolatedRunner *runner = [IsolatedRunner new];
        NSCAssert(runner.coreSupportsNativeTun && runner.coreRejectsTLSAllowInsecure &&
                  runner.coreRejectsLegacyOutboundNesting, @"Incorrect capabilities");
        __block int starts = 0, stops = 0, errors = 0;
        __weak IsolatedRunner *weakRunner = runner;
        runner.onCoreStateChanged = ^(BOOL running) {
            if (!running) { stops++; return; }
            starts++;
            if (starts == 1) {
                apply(weakRunner, NO, @"");
                apply(weakRunner, YES, @"exit");
            } else if (starts == 3) {
                [weakRunner performTerminationCleanupWithRestoreSystemProxy:NO completion:^{
                    NSCAssert(starts == 3 && stops == 3 && errors == 1 && !weakRunner.isCoreRunning,
                              @"Incorrect lifecycle events");
                    puts("Runtime lifecycle checks passed");
                    exit(0);
                }];
            }
        };
        runner.onUnexpectedCoreExit = ^(int code, NSString *message) {
            NSCAssert(code == 42 && starts == 2, @"Unexpected child exit");
            errors++;
            apply(weakRunner, YES, @"wait");
        };
        // Queue a burst behind a blocked provider. Only the last queued request
        // should start; a sentinel provider would fail the test if ever invoked.
        dispatch_semaphore_t entered = dispatch_semaphore_create(0);
        dispatch_semaphore_t release = dispatch_semaphore_create(0);
        [runner applyRuntimeWithEnabled:YES mode:VXProxyModeManual useNativeXrayTun:NO
                     restoreSystemProxy:NO socksPort:1081 httpPort:8001 logLevel:@"none"
                  serverHostsForTunSync:@[] configDataProvider:^NSData*(NSString *name) {
            dispatch_semaphore_signal(entered);
            dispatch_semaphore_wait(release, DISPATCH_TIME_FOREVER);
            return [@"wait" dataUsingEncoding:NSUTF8StringEncoding];
        }];
        NSCAssert(dispatch_semaphore_wait(entered, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)) == 0, @"No start");
        for (int i = 0; i < 100; ++i) apply(runner, YES, @"sentinel");
        apply(runner, NO, @"");
        dispatch_semaphore_signal(release);
        // Bound failures and retain the runner until cleanup has completed.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            NSLog(@"Lifecycle timeout: %@", runner);
            exit(1);
        });
        [NSRunLoop.mainRunLoop run];
        return 1;
    }
}
