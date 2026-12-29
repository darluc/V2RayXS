//
//  XrayCoreRunner.m
//  V2RayXS
//

#import "XrayCoreRunner.h"
#import "GCDWebServer.h"
#import "GCDWebServerDataResponse.h"
#import "TLSCertSha256.h"
#import "MutableDeepCopying.h"
#import <SystemConfiguration/SystemConfiguration.h>
#import <arpa/inet.h>
#import <fcntl.h>
#import <netdb.h>
#import <signal.h>
#import <spawn.h>
#import <stdarg.h>
#import <sys/event.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/uio.h>
#import <sys/wait.h>
#import <unistd.h>

NSString* const kVXHelperPath = @"/Library/Application Support/V2RayXS/v2rayx_sysconf";
const NSInteger kVXWebServerPort = 8070;

static NSString* const kMinimumSupportedXrayTunVersion = @"26.1.23";
static NSString* const kMinimumRemovedTLSAllowInsecureVersion = @"26.3.27";
static NSString* const kMinimumRemovedLegacyOutboundNestingVersion = @"26.12.22";
static NSString* const kStoredTunLeaseIdKey = @"xrayTunLeaseId";
static NSString* const kStoredTunInterfaceNameKey = @"xrayTunInterfaceName";
static const int kXrayTunFDTarget = 3;

extern char **environ;

static XrayCoreRunner* sSharedRunner = nil;
static pid_t sEmbeddedHelperPID = 0;

static BOOL runnerDebugEnabled(void) {
    return [[[NSProcessInfo processInfo] arguments] containsObject:@"--debug"];
}

static void runnerDebugLog(NSString* format, ...) {
    if (!runnerDebugEnabled()) {
        return;
    }
    va_list args;
    va_start(args, format);
    NSString* message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"[debug] %@", message);
}

static NSArray* helperArgumentsWithOptionalDebug(NSArray* arguments) {
    if (!runnerDebugEnabled() || [arguments containsObject:@"--debug"]) {
        return arguments;
    }
    return [arguments arrayByAddingObject:@"--debug"];
}

static BOOL helperArgumentsManageTunSession(NSArray* arguments) {
    if (arguments.count < 2 || ![arguments[0] isEqual:@"tun"]) {
        return NO;
    }
    NSString* subcommand = arguments[1];
    return [subcommand isEqual:@"start"] || [subcommand isEqual:@"activate"] || [subcommand isEqual:@"stop"] || [subcommand isEqual:@"status"] || [subcommand isEqual:@"deactivate"];
}

static char** buildSpawnCStringArray(NSArray<NSString*>* components) {
    NSUInteger count = components.count;
    char** array = calloc(count + 1, sizeof(char*));
    if (array == NULL) {
        return NULL;
    }
    for (NSUInteger index = 0; index < count; index++) {
        array[index] = strdup([components[index] UTF8String]);
        if (array[index] == NULL) {
            for (NSUInteger cleanupIndex = 0; cleanupIndex < index; cleanupIndex++) {
                free(array[cleanupIndex]);
            }
            free(array);
            return NULL;
        }
    }
    array[count] = NULL;
    return array;
}

static void freeSpawnCStringArray(char** array) {
    if (array == NULL) {
        return;
    }
    for (NSUInteger index = 0; array[index] != NULL; index++) {
        free(array[index]);
    }
    free(array);
}

static NSArray<NSString*>* buildSpawnEnvironmentComponents(NSDictionary<NSString*, NSString*>* overrides) {
    NSMutableDictionary<NSString*, NSString*>* mergedEnvironment = [[[NSProcessInfo processInfo] environment] mutableCopy];
    [mergedEnvironment addEntriesFromDictionary:overrides ?: @{}];
    NSMutableArray<NSString*>* components = [[NSMutableArray alloc] initWithCapacity:mergedEnvironment.count];
    [mergedEnvironment enumerateKeysAndObjectsUsingBlock:^(NSString* key, NSString* obj, BOOL* stop) {
        [components addObject:[NSString stringWithFormat:@"%@=%@", key, obj]];
    }];
    return components;
}

static int spawnProcess(NSString* launchPath,
                        NSArray<NSString*>* arguments,
                        NSDictionary<NSString*, NSString*>* environmentOverrides,
                        int mappedFDSource,
                        int mappedFDTarget,
                        NSString* outputLogPath,
                        pid_t* pidOut) {
    if (launchPath.length == 0 || pidOut == NULL) {
        return EINVAL;
    }

    NSMutableArray<NSString*>* argvComponents = [[NSMutableArray alloc] init];
    [argvComponents addObject:launchPath];
    if (arguments.count > 0) {
        [argvComponents addObjectsFromArray:arguments];
    }
    NSArray<NSString*>* environmentComponents = buildSpawnEnvironmentComponents(environmentOverrides);
    char** argv = buildSpawnCStringArray(argvComponents);
    char** envp = buildSpawnCStringArray(environmentComponents);
    if (argv == NULL || envp == NULL) {
        freeSpawnCStringArray(argv);
        freeSpawnCStringArray(envp);
        return ENOMEM;
    }

    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    if (mappedFDSource >= 0 && mappedFDTarget >= 0) {
        posix_spawn_file_actions_adddup2(&actions, mappedFDSource, mappedFDTarget);
        if (mappedFDSource != mappedFDTarget) {
            posix_spawn_file_actions_addclose(&actions, mappedFDSource);
        }
    }

    posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    const char* outputPath = outputLogPath.length > 0 ? [outputLogPath fileSystemRepresentation] : "/dev/null";
    int outputFlags = outputLogPath.length > 0 ? (O_WRONLY | O_CREAT | O_APPEND) : O_WRONLY;
    posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, outputPath, outputFlags, 0644);
    posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, outputPath, outputFlags, 0644);

    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT);

    int spawnError = posix_spawn(pidOut, [launchPath fileSystemRepresentation], &actions, &attr, argv, envp);
    posix_spawnattr_destroy(&attr);
    posix_spawn_file_actions_destroy(&actions);
    freeSpawnCStringArray(argv);
    freeSpawnCStringArray(envp);
    return spawnError;
}

static NSDictionary* spawnSyncProcess(NSString* launchPath,
                                      NSArray<NSString*>* arguments,
                                      NSDictionary<NSString*, NSString*>* environmentOverrides,
                                      int stdinFD,
                                      void (^pidCallback)(pid_t pid)) {
    if (launchPath.length == 0) {
        return @{@"exitCode": @(-1), @"stdout": @"", @"stderr": @"spawnSyncProcess: empty launch path", @"pid": @(0)};
    }

    NSMutableArray<NSString*>* argvComponents = [[NSMutableArray alloc] init];
    [argvComponents addObject:launchPath];
    if (arguments.count > 0) {
        [argvComponents addObjectsFromArray:arguments];
    }
    NSArray<NSString*>* environmentComponents = buildSpawnEnvironmentComponents(environmentOverrides);
    char** argv = buildSpawnCStringArray(argvComponents);
    char** envp = buildSpawnCStringArray(environmentComponents);
    if (argv == NULL || envp == NULL) {
        freeSpawnCStringArray(argv);
        freeSpawnCStringArray(envp);
        return @{@"exitCode": @(-1), @"stdout": @"", @"stderr": @"spawnSyncProcess: failed to build argv/envp", @"pid": @(0)};
    }

    int stdoutPipe[2] = {-1, -1};
    int stderrPipe[2] = {-1, -1};
    if (pipe(stdoutPipe) != 0 || pipe(stderrPipe) != 0) {
        if (stdoutPipe[0] >= 0) { close(stdoutPipe[0]); close(stdoutPipe[1]); }
        if (stderrPipe[0] >= 0) { close(stderrPipe[0]); close(stderrPipe[1]); }
        freeSpawnCStringArray(argv);
        freeSpawnCStringArray(envp);
        return @{@"exitCode": @(-1), @"stdout": @"", @"stderr": @"spawnSyncProcess: pipe() failed", @"pid": @(0)};
    }

    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);

    if (stdinFD >= 0) {
        posix_spawn_file_actions_adddup2(&actions, stdinFD, STDIN_FILENO);
        if (stdinFD != STDIN_FILENO) {
            posix_spawn_file_actions_addclose(&actions, stdinFD);
        }
    } else {
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    }

    posix_spawn_file_actions_adddup2(&actions, stdoutPipe[1], STDOUT_FILENO);
    posix_spawn_file_actions_addclose(&actions, stdoutPipe[0]);
    posix_spawn_file_actions_addclose(&actions, stdoutPipe[1]);

    posix_spawn_file_actions_adddup2(&actions, stderrPipe[1], STDERR_FILENO);
    posix_spawn_file_actions_addclose(&actions, stderrPipe[0]);
    posix_spawn_file_actions_addclose(&actions, stderrPipe[1]);

    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT);

    pid_t pid = 0;
    int spawnError = posix_spawn(&pid, [launchPath fileSystemRepresentation], &actions, &attr, argv, envp);
    posix_spawnattr_destroy(&attr);
    posix_spawn_file_actions_destroy(&actions);
    freeSpawnCStringArray(argv);
    freeSpawnCStringArray(envp);

    close(stdoutPipe[1]);
    close(stderrPipe[1]);

    if (spawnError != 0) {
        close(stdoutPipe[0]);
        close(stderrPipe[0]);
        NSString* errorString = [NSString stringWithFormat:@"spawnSyncProcess: posix_spawn failed: %s (%d)", strerror(spawnError), spawnError];
        return @{@"exitCode": @(-1), @"stdout": @"", @"stderr": errorString, @"pid": @(0)};
    }

    if (pidCallback != nil) {
        pidCallback(pid);
    }

    NSMutableData* stdoutData = [[NSMutableData alloc] init];
    NSMutableData* stderrData = [[NSMutableData alloc] init];
    char buf[4096];
    ssize_t n;

    while ((n = read(stdoutPipe[0], buf, sizeof(buf))) > 0) {
        [stdoutData appendBytes:buf length:(NSUInteger)n];
    }
    close(stdoutPipe[0]);

    while ((n = read(stderrPipe[0], buf, sizeof(buf))) > 0) {
        [stderrData appendBytes:buf length:(NSUInteger)n];
    }
    close(stderrPipe[0]);

    int status = 0;
    waitpid(pid, &status, 0);
    int exitCode = WIFEXITED(status) ? WEXITSTATUS(status) : -1;
    if (WIFSIGNALED(status)) {
        exitCode = WTERMSIG(status);
    }

    NSString* stdoutString = [[NSString alloc] initWithData:stdoutData encoding:NSUTF8StringEncoding] ?: @"";
    NSString* stderrString = [[NSString alloc] initWithData:stderrData encoding:NSUTF8StringEncoding] ?: @"";

    return @{
        @"exitCode": @(exitCode),
        @"stdout": stdoutString,
        @"stderr": stderrString,
        @"pid": @(pid),
    };
}

static int waitForSpawnedProcess(pid_t pid, int* statusOut) {
    int status = 0;
    pid_t waitResult = waitpid(pid, &status, 0);
    if (waitResult < 0) {
        return errno;
    }
    if (statusOut != NULL) {
        *statusOut = status;
    }
    return 0;
}

static int terminateSpawnedProcess(pid_t pid, NSTimeInterval timeout, int* statusOut) {
    if (pid <= 0) {
        return 0;
    }
    kill(pid, SIGTERM);

    int kq = kqueue();
    if (kq < 0) {
        kill(pid, SIGKILL);
        return waitForSpawnedProcess(pid, statusOut);
    }

    struct kevent change;
    EV_SET(&change, pid, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, NULL);

    struct timespec ts;
    ts.tv_sec = (time_t)timeout;
    ts.tv_nsec = (long)((timeout - (time_t)timeout) * 1e9);

    struct kevent event;
    int nev = kevent(kq, &change, 1, &event, 1, &ts);
    close(kq);

    if (nev < 0 && errno == ESRCH) {
        int status = 0;
        pid_t wr = waitpid(pid, &status, WNOHANG);
        if (wr == pid && statusOut != NULL) {
            *statusOut = status;
        }
        return 0;
    }

    if (nev == 0) {
        kill(pid, SIGKILL);
    }

    return waitForSpawnedProcess(pid, statusOut);
}

static int normalizedExitCodeFromWaitStatus(int status) {
    if (WIFEXITED(status)) {
        return WEXITSTATUS(status);
    }
    if (WIFSIGNALED(status)) {
        return WTERMSIG(status);
    }
    return status;
}

pid_t spawnDetachedProcess(NSString* launchPath, NSArray<NSString*>* arguments) {
    if (launchPath.length == 0) {
        return 0;
    }

    NSMutableArray<NSString*>* argvComponents = [[NSMutableArray alloc] init];
    [argvComponents addObject:launchPath];
    if (arguments.count > 0) {
        [argvComponents addObjectsFromArray:arguments];
    }
    char** argv = buildSpawnCStringArray(argvComponents);
    if (argv == NULL) {
        return 0;
    }

    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
    posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);

    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT);

    pid_t pid = 0;
    int spawnError = posix_spawn(&pid, [launchPath fileSystemRepresentation], &actions, &attr, argv, environ);
    posix_spawnattr_destroy(&attr);
    posix_spawn_file_actions_destroy(&actions);
    freeSpawnCStringArray(argv);

    if (spawnError != 0) {
        return 0;
    }
    return pid;
}

NSDictionary* runCommandLineResult(NSString* launchPath, NSArray* arguments) {
    if ([launchPath isEqualToString:kVXHelperPath]) {
        arguments = helperArgumentsWithOptionalDebug(arguments);
    }

    BOOL startsTunSession = helperArgumentsManageTunSession(arguments) && arguments.count > 1 && [arguments[1] isEqual:@"start"];
    NSDictionary* result = spawnSyncProcess(launchPath, arguments, nil, -1,
        (startsTunSession && sEmbeddedHelperPID == 0) ? ^(pid_t pid) {
            sEmbeddedHelperPID = pid;
        } : nil);

    NSString* stdoutString = result[@"stdout"] ?: @"";
    NSString* stderrString = result[@"stderr"] ?: @"";
    if (stdoutString.length > 0 && runnerDebugEnabled()) {
        NSLog(@"%@", stdoutString);
    }
    if (stderrString.length > 0 && runnerDebugEnabled()) {
        NSLog(@"%@", stderrString);
    }

    int exitCode = [result[@"exitCode"] intValue];
    return @{
        @"exitCode": @(exitCode),
        @"stdout": stdoutString,
        @"stderr": stderrString,
    };
}

NSDictionary* runCommandLineResultWithStdinFD(NSString* launchPath, NSArray* arguments, int stdinFD) {
    if ([launchPath isEqualToString:kVXHelperPath]) {
        arguments = helperArgumentsWithOptionalDebug(arguments);
    }
    NSDictionary* result = spawnSyncProcess(launchPath, arguments, nil, stdinFD, nil);
    return @{
        @"exitCode": result[@"exitCode"] ?: @(-1),
        @"stdout": result[@"stdout"] ?: @"",
        @"stderr": result[@"stderr"] ?: @"",
    };
}

int runCommandLine(NSString* launchPath, NSArray* arguments) {
    return [runCommandLineResult(launchPath, arguments)[@"exitCode"] intValue];
}

@interface XrayCoreRunner () {
    GCDWebServer* _webServer;
    HelperClient* _helperClient;
    dispatch_queue_t _taskQueue;
    dispatch_queue_t _coreLoopQueue;
    dispatch_semaphore_t _coreLoopSemaphore;
    dispatch_source_t _pacWatchSource;

    pid_t _coreProcessPID;
    int _coreProcessStatus;
    int _coreTunFD;
    NSString* _coreConfigPath;
    BOOL _coreStopRequested;
    BOOL _coreRunning;

    BOOL _runtimeEnabled;
    VXProxyMode _runtimeMode;
    BOOL _runtimeUseNativeXrayTun;
    BOOL _runtimeRestoreOnStop;
    NSInteger _runtimeSocksPort;
    NSInteger _runtimeHttpPort;
    NSString* _runtimeLogLevel;
    NSArray<NSString*>* _runtimeServerHosts;
    NSData* _Nullable (^_runtimeConfigDataProvider)(NSString* _Nullable allocatedTunInterfaceName);

    NSInteger _webSocksPort;
    NSInteger _webHttpPort;
    NSString* _webPacFileName;
    NSData* _previewConfigData;
    NSString* _previewUUID;

    NSDictionary* _tunSessionStatus;
    BOOL _tunSessionActive;

    NSString* _lastAlertKey;
    NSDate* _lastAlertAt;
    BOOL _alertVisible;

    NSString* _logDirPath;
    NSString* _cachedVersionLine;
    NSString* _cachedVersionPath;
    NSDate* _cachedVersionMtime;
}

@end

@implementation XrayCoreRunner

+ (instancetype)sharedRunner {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sSharedRunner = [[XrayCoreRunner alloc] init];
    });
    return sSharedRunner;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _coreTunFD = -1;
        _runtimeMode = VXProxyModeManual;
        _runtimeSocksPort = 1081;
        _runtimeHttpPort = 8001;
        _runtimeLogLevel = @"warning";
        _runtimeServerHosts = @[];
        _webSocksPort = 1081;
        _webHttpPort = 8001;
        _webPacFileName = @"pac.js";
        _previewUUID = [[NSUUID UUID] UUIDString];

        NSString* logDirName = @"cenmrev.v2rayx.log";
        _logDirPath = [NSTemporaryDirectory() stringByAppendingPathComponent:logDirName];
        [self ensureDirectoriesAndLogs];

        _helperClient = [[HelperClient alloc] initWithHelperPath:kVXHelperPath];
        __weak typeof(self) weakSelf = self;
        _helperClient.helperIssueProvider = ^NSString* {
            NSString* errorMessage = nil;
            [weakSelf isHelperHealthy:&errorMessage];
            return errorMessage;
        };
        _helperClient.failurePresenter = ^(NSString* message) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (strongSelf == nil) {
                return;
            }
            if (strongSelf.onHelperFailure != nil) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    strongSelf.onHelperFailure(message);
                });
            } else {
                [strongSelf presentHelperFailureAlert:message];
            }
        };

        _taskQueue = dispatch_queue_create("com.v2rayxs.task", DISPATCH_QUEUE_CONCURRENT);
        _coreLoopQueue = dispatch_queue_create("com.v2rayxs.coreloop", DISPATCH_QUEUE_SERIAL);
        _coreLoopSemaphore = dispatch_semaphore_create(0);

        [self startCoreLoop];

        [[[NSWorkspace sharedWorkspace] notificationCenter] addObserver:self
                                                               selector:@selector(handleWorkspaceDidWake:)
                                                                   name:NSWorkspaceDidWakeNotification
                                                                 object:nil];
    }
    return self;
}

- (void)dealloc {
    [[[NSWorkspace sharedWorkspace] notificationCenter] removeObserver:self];
    if (_pacWatchSource != nil) {
        dispatch_source_cancel(_pacWatchSource);
        _pacWatchSource = nil;
    }
}

- (NSString*)logDirectoryPath {
    return _logDirPath;
}

- (BOOL)isCoreRunning {
    return _coreRunning;
}

- (NSString*)pacURL {
    return [NSString stringWithFormat:@"http://127.0.0.1:%ld/proxy.pac", (long)kVXWebServerPort];
}

- (NSString*)configPreviewURL {
    return [NSString stringWithFormat:@"http://127.0.0.1:%ld/config.json?u=%@", (long)kVXWebServerPort, _previewUUID];
}

- (void)ensureDirectoriesAndLogs {
    NSFileManager* fm = [NSFileManager defaultManager];
    NSString* pacDir = [self pacDirectoryPath];
    if (![fm fileExistsAtPath:pacDir]) {
        [fm createDirectoryAtPath:pacDir withIntermediateDirectories:YES attributes:nil error:nil];
    }
    NSString* defaultPacPath = [pacDir stringByAppendingPathComponent:@"pac.js"];
    if (![fm fileExistsAtPath:defaultPacPath]) {
        NSString* bundledSimplePac = [[NSBundle mainBundle] pathForResource:@"simple" ofType:@"pac"];
        if (bundledSimplePac.length > 0) {
            [fm copyItemAtPath:bundledSimplePac toPath:defaultPacPath error:nil];
        }
    }
    [fm createDirectoryAtPath:_logDirPath withIntermediateDirectories:YES attributes:nil error:nil];
    for (NSString* name in @[@"access.log", @"error.log", @"core.log"]) {
        NSString* path = [_logDirPath stringByAppendingPathComponent:name];
        if (![fm fileExistsAtPath:path]) {
            [fm createFileAtPath:path contents:nil attributes:nil];
        }
    }
}

- (void)setCoreRunningState:(BOOL)running {
    if (_coreRunning == running) {
        return;
    }
    _coreRunning = running;
    void (^callback)(BOOL) = self.onCoreStateChanged;
    if (callback != nil) {
        dispatch_async(dispatch_get_main_queue(), ^{
            callback(running);
        });
    }
}

#pragma mark - Helper Management

- (NSString*)helperInstallSourcePath {
    return [[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"v2rayx_sysconf"];
}

- (NSString*)shellEscapedArgument:(NSString*)argument {
    NSString* escaped = [argument stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"];
    return [NSString stringWithFormat:@"'%@'", escaped];
}

- (NSString*)appleScriptStringLiteral:(NSString*)value {
    NSString* escaped = [value stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"];
    escaped = [escaped stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
    return [NSString stringWithFormat:@"\"%@\"", escaped];
}

- (BOOL)helperBinaryAtPathIsHealthy:(NSString*)helperPath error:(NSString* _Nullable * _Nullable)errorMessage {
    struct stat helperStat;
    if (lstat([helperPath fileSystemRepresentation], &helperStat) != 0) {
        if (errorMessage != NULL) {
            *errorMessage = [NSString stringWithFormat:@"helper binary is missing at %@", helperPath];
        }
        return NO;
    }
    if (!S_ISREG(helperStat.st_mode)) {
        if (errorMessage != NULL) {
            *errorMessage = @"helper path is not a regular file";
        }
        return NO;
    }
    if (helperStat.st_uid != 0) {
        if (errorMessage != NULL) {
            *errorMessage = [NSString stringWithFormat:@"helper owner is %u instead of root", helperStat.st_uid];
        }
        return NO;
    }
    if ((helperStat.st_mode & S_ISUID) == 0) {
        if (errorMessage != NULL) {
            *errorMessage = @"helper is missing the setuid bit";
        }
        return NO;
    }
    if ((helperStat.st_mode & S_IXUSR) == 0) {
        if (errorMessage != NULL) {
            *errorMessage = @"helper is not executable";
        }
        return NO;
    }
    return YES;
}

- (NSString*)helperVersionAtPath:(NSString*)helperPath error:(NSString* _Nullable * _Nullable)errorMessage {
    NSDictionary* result = spawnSyncProcess(helperPath, @[@"-v"], nil, -1, nil);
    int exitCode = [result[@"exitCode"] intValue];
    NSString* stdoutString = result[@"stdout"] ?: @"";
    NSString* stderrString = result[@"stderr"] ?: @"";
    if (exitCode == -1) {
        if (errorMessage != NULL) {
            *errorMessage = stderrString.length > 0 ? stderrString : @"Failed to launch helper for version check";
        }
        return nil;
    }
    if (exitCode != 0) {
        if (errorMessage != NULL) {
            NSString* trimmedStderr = [stderrString stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            *errorMessage = trimmedStderr.length > 0 ? trimmedStderr : [NSString stringWithFormat:@"helper exited with code %d", exitCode];
        }
        return nil;
    }
    return stdoutString;
}

- (BOOL)helperVersionAtPathMatchesCurrentVersion:(NSString*)helperPath error:(NSString* _Nullable * _Nullable)errorMessage {
    NSString* helperVersion = [self helperVersionAtPath:helperPath error:errorMessage];
    if (helperVersion == nil) {
        return NO;
    }
    if (![helperVersion isEqualToString:VERSION]) {
        if (errorMessage != NULL) {
            NSString* trimmedVersion = [helperVersion stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            *errorMessage = [NSString stringWithFormat:@"helper version mismatch at %@: expected `%@`, got `%@`", helperPath, VERSION, trimmedVersion];
        }
        return NO;
    }
    return YES;
}

- (BOOL)isHelperHealthy:(NSString* _Nullable * _Nullable)errorMessage {
    return [self helperBinaryAtPathIsHealthy:kVXHelperPath error:errorMessage];
}

- (BOOL)helperVersionMatchesCurrent:(NSString* _Nullable * _Nullable)errorMessage {
    return [self helperVersionAtPathMatchesCurrentVersion:kVXHelperPath error:errorMessage];
}

- (BOOL)ensureHelperInstalledInteractive:(BOOL)force {
    NSFileManager* fm = [NSFileManager defaultManager];
    NSString* helperError = nil;
    if (!force && [fm fileExistsAtPath:kVXHelperPath] && [self isHelperHealthy:&helperError] && [self helperVersionMatchesCurrent:&helperError]) {
        return YES;
    }
    NSAlert* installAlert = [[NSAlert alloc] init];
    [installAlert addButtonWithTitle:@"Install"];
    [installAlert addButtonWithTitle:@"Quit"];
    NSString* message = @"V2RayXS needs to install its privileged helper to /Library/Application Support/V2RayXS/ so it can switch system proxy and manage TUN routes without prompting every time.";
    if (helperError.length > 0) {
        message = [message stringByAppendingFormat:@"\n\nCurrent issue: %@", helperError];
    }
    installAlert.messageText = @"Install V2RayXS Helper";
    installAlert.informativeText = message;
    if ([installAlert runModal] == NSAlertFirstButtonReturn) {
        if ([self installHelperBinary:&helperError]) {
            return YES;
        }
        if (helperError.length > 0) {
            NSAlert* failureAlert = [[NSAlert alloc] init];
            failureAlert.messageText = @"Failed to install V2RayXS helper";
            failureAlert.informativeText = helperError;
            [failureAlert runModal];
        }
    }
    return NO;
}

- (BOOL)installHelperBinary:(NSString* _Nullable * _Nullable)errorMessage {
    NSString* sourcePath = [self helperInstallSourcePath];
    NSFileManager* fm = [NSFileManager defaultManager];
    NSString* sourceError = nil;
    if (![fm fileExistsAtPath:sourcePath]) {
        if (errorMessage != NULL) {
            *errorMessage = [NSString stringWithFormat:@"Bundled helper is missing at %@", sourcePath];
        }
        return NO;
    }
    if (![self helperVersionAtPathMatchesCurrentVersion:sourcePath error:&sourceError]) {
        if (errorMessage != NULL) {
            *errorMessage = sourceError ?: @"Bundled helper version does not match the application";
        }
        return NO;
    }

    NSString* helperDirectory = [kVXHelperPath stringByDeletingLastPathComponent];
    NSString* tempHelperPath = [helperDirectory stringByAppendingPathComponent:[NSString stringWithFormat:@".%@.tmp", [kVXHelperPath lastPathComponent]]];
    NSString* installCommand = [NSString stringWithFormat:@"/bin/rm -f %@ && /bin/mkdir -p %@ && /usr/bin/install -o root -g admin -m 4755 %@ %@ && /bin/mv -f %@ %@",
                                [self shellEscapedArgument:tempHelperPath],
                                [self shellEscapedArgument:helperDirectory],
                                [self shellEscapedArgument:sourcePath],
                                [self shellEscapedArgument:tempHelperPath],
                                [self shellEscapedArgument:tempHelperPath],
                                [self shellEscapedArgument:kVXHelperPath]];
    NSString* script = [NSString stringWithFormat:@"do shell script %@ with administrator privileges", [self appleScriptStringLiteral:installCommand]];
    NSDictionary* appleScriptError = nil;
    NSAppleScript* appleScript = [[NSAppleScript alloc] initWithSource:script];
    if (![appleScript executeAndReturnError:&appleScriptError]) {
        if (errorMessage != NULL) {
            *errorMessage = appleScriptError[NSAppleScriptErrorMessage] ?: @"Unknown installation error";
        }
        return NO;
    }

    NSString* helperError = nil;
    if (![self isHelperHealthy:&helperError]) {
        if (errorMessage != NULL) {
            *errorMessage = helperError ?: @"Installed helper did not pass validation";
        }
        return NO;
    }
    if (![self helperVersionMatchesCurrent:&helperError]) {
        if (errorMessage != NULL) {
            *errorMessage = helperError ?: @"Installed helper version mismatch";
        }
        return NO;
    }
    return YES;
}

- (void)presentHelperFailureAlert:(NSString*)message {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString* normalized = [[message isKindOfClass:[NSString class]] ? message : @"Unknown helper failure." stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (normalized.length == 0) {
            normalized = @"Unknown helper failure.";
        }
        NSDate* now = [NSDate date];
        if (self->_alertVisible) {
            return;
        }
        if ([self->_lastAlertKey isEqualToString:normalized] && self->_lastAlertAt != nil && [now timeIntervalSinceDate:self->_lastAlertAt] < 15.0) {
            return;
        }
        self->_alertVisible = YES;
        self->_lastAlertKey = normalized;
        self->_lastAlertAt = now;
        NSAlert* alert = [[NSAlert alloc] init];
        alert.messageText = @"V2RayXS helper failed";
        alert.informativeText = normalized;
        [alert addButtonWithTitle:@"OK"];
        [alert runModal];
        self->_alertVisible = NO;
    });
}

#pragma mark - Xray Core Resolution & Validation

- (NSString*)customCoreDirectoryPath {
    return [NSString stringWithFormat:@"%@/Library/Application Support/V2RayXS/xray-core", NSHomeDirectory()];
}

- (BOOL)isUsingCustomCoreBinary {
    NSFileManager* fm = [NSFileManager defaultManager];
    NSString* dir = [self customCoreDirectoryPath];
    for (NSString* name in @[@"xray", @"geoip.dat", @"geosite.dat"]) {
        NSString* fullPath = [dir stringByAppendingPathComponent:name];
        BOOL isDir = YES;
        if (![fm fileExistsAtPath:fullPath isDirectory:&isDir] || isDir) {
            return NO;
        }
    }
    return YES;
}

- (NSString*)resolvedXrayBinaryPath {
    if ([self isUsingCustomCoreBinary]) {
        NSString* customPath = [[self customCoreDirectoryPath] stringByAppendingPathComponent:@"xray"];
        [[NSFileManager defaultManager] setAttributes:@{NSFilePosixPermissions: @(0755)} ofItemAtPath:customPath error:nil];
        return customPath;
    }
    return [[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"xray"];
}

- (NSString*)coreVersionLine {
    NSString* xrayPath = [self resolvedXrayBinaryPath];
    if (xrayPath.length == 0) {
        return @"";
    }
    NSDictionary* attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:xrayPath error:nil];
    NSDate* mtime = attrs[NSFileModificationDate];
    if (_cachedVersionLine != nil && [_cachedVersionPath isEqualToString:xrayPath] &&
        ((_cachedVersionMtime == nil && mtime == nil) || [_cachedVersionMtime isEqualToDate:mtime])) {
        return _cachedVersionLine;
    }
    NSDictionary* result = spawnSyncProcess(xrayPath, @[@"-version"], nil, -1, nil);
    if ([result[@"exitCode"] intValue] != 0) {
        return @"";
    }
    NSString* output = result[@"stdout"] ?: @"";
    NSString* firstLine = [output componentsSeparatedByString:@"\n"].firstObject ?: @"";
    _cachedVersionLine = firstLine;
    _cachedVersionPath = xrayPath;
    _cachedVersionMtime = mtime;
    return firstLine;
}

- (BOOL)isCoreXray {
    NSString* line = [self coreVersionLine];
    return line.length > 0 && [line rangeOfString:@"xray" options:NSCaseInsensitiveSearch].location != NSNotFound;
}

- (NSString*)coreSemanticVersion {
    NSString* line = [self coreVersionLine];
    if (line.length == 0) {
        return @"";
    }
    NSRegularExpression* regex = [NSRegularExpression regularExpressionWithPattern:@"([0-9]+(?:\\.[0-9]+)+)" options:0 error:nil];
    NSTextCheckingResult* match = [regex firstMatchInString:line options:0 range:NSMakeRange(0, line.length)];
    if (match == nil || match.numberOfRanges < 2) {
        return @"";
    }
    return [line substringWithRange:[match rangeAtIndex:1]];
}

- (BOOL)coreSupportsNativeTun {
    if (![self isCoreXray]) {
        return NO;
    }
    NSString* version = [self coreSemanticVersion];
    return version.length > 0 && [version compare:kMinimumSupportedXrayTunVersion options:NSNumericSearch] != NSOrderedAscending;
}

- (BOOL)coreRejectsTLSAllowInsecure {
    if (![self isCoreXray]) {
        return NO;
    }
    NSString* version = [self coreSemanticVersion];
    if (version.length == 0) {
        return YES;
    }
    return [version compare:kMinimumRemovedTLSAllowInsecureVersion options:NSNumericSearch] != NSOrderedAscending;
}

- (BOOL)coreRejectsLegacyOutboundNesting {
    if (![self isCoreXray]) {
        return NO;
    }
    NSString* version = [self coreSemanticVersion];
    if (version.length == 0) {
        return YES;
    }
    return [version compare:kMinimumRemovedLegacyOutboundNestingVersion options:NSNumericSearch] != NSOrderedAscending;
}

- (BOOL)testConfigurationData:(NSData*)configData output:(NSString* _Nullable * _Nullable)output {
    if (configData.length == 0) {
        if (output != NULL) {
            *output = @"Empty configuration data.";
        }
        return NO;
    }
    NSString* xrayPath = [self resolvedXrayBinaryPath];
    NSString* assetDir = [xrayPath stringByDeletingLastPathComponent];
    NSString* tempPath = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"v2rayxs-test-%@.json", [[NSUUID UUID] UUIDString]]];
    NSError* writeError = nil;
    if (![configData writeToFile:tempPath options:NSDataWritingAtomic error:&writeError]) {
        if (output != NULL) {
            *output = writeError.localizedDescription ?: @"Failed to write temporary config file.";
        }
        return NO;
    }

    NSDictionary* result = spawnSyncProcess(xrayPath,
                                            @[@"-test", @"-config", tempPath],
                                            @{@"XRAY_LOCATION_ASSET": assetDir ?: @""},
                                            -1,
                                            nil);
    [[NSFileManager defaultManager] removeItemAtPath:tempPath error:nil];

    int exitCode = [result[@"exitCode"] intValue];
    NSString* stdoutString = result[@"stdout"] ?: @"";
    NSString* stderrString = result[@"stderr"] ?: @"";
    NSMutableString* combined = [[NSMutableString alloc] init];
    if (stdoutString.length > 0) {
        [combined appendString:stdoutString];
    }
    if (stderrString.length > 0) {
        if (combined.length > 0 && ![combined hasSuffix:@"\n"]) {
            [combined appendString:@"\n"];
        }
        [combined appendString:stderrString];
    }
    if (output != NULL) {
        *output = [combined copy];
    }
    return exitCode == 0;
}

- (TLSCertSha256Endpoint*)tlsEndpointForOutbound:(NSDictionary*)outbound
                                      settingName:(NSString*)settingName
                                      tlsSettings:(NSDictionary*)tlsSettings {
    NSDictionary* settings = [outbound[@"settings"] isKindOfClass:[NSDictionary class]] ? outbound[@"settings"] : nil;
    NSArray* vnext = [settings[@"vnext"] isKindOfClass:[NSArray class]] ? settings[@"vnext"] : nil;
    NSDictionary* server = (vnext.count > 0 && [vnext[0] isKindOfClass:[NSDictionary class]]) ? vnext[0] : settings;
    NSString* host = [server[@"address"] isKindOfClass:[NSString class]] ? server[@"address"] : @"";
    NSString* serverName = ([tlsSettings[@"serverName"] isKindOfClass:[NSString class]] && [tlsSettings[@"serverName"] length] > 0)
        ? tlsSettings[@"serverName"]
        : host;

    TLSCertSha256Endpoint* endpoint = [[TLSCertSha256Endpoint alloc] init];
    endpoint.host = host;
    endpoint.port = [server[@"port"] respondsToSelector:@selector(unsignedIntegerValue)] ? [server[@"port"] unsignedIntegerValue] : 0;
    endpoint.serverName = serverName;
    endpoint.security = [settingName isEqualToString:@"xtlsSettings"] ? @"xtls" : @"tls";
    endpoint.outboundTag = [outbound[@"tag"] isKindOfClass:[NSString class]] ? outbound[@"tag"] : @"";
    return endpoint;
}

- (NSMutableDictionary*)runtimeTLSSettingsFromStored:(NSDictionary*)tlsSettings
                                            outbound:(NSDictionary*)outbound
                                         settingName:(NSString*)settingName
                                rejectsAllowInsecure:(BOOL)rejectsAllowInsecure {
    NSMutableDictionary* result = [tlsSettings isKindOfClass:[NSDictionary class]] ? [tlsSettings mutableDeepCopy] : [[NSMutableDictionary alloc] init];
    [result removeObjectForKey:@"autoPinnedPeerCertSha256"];
    [result removeObjectForKey:@"pinnedPeerCertSha256Source"];

    NSString* manualPin = [result[@"pinnedPeerCertSha256"] isKindOfClass:[NSString class]]
        ? [result[@"pinnedPeerCertSha256"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : @"";
    NSString* verifyByName = [result[@"verifyPeerCertByName"] isKindOfClass:[NSString class]]
        ? [result[@"verifyPeerCertByName"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : @"";
    BOOL allowInsecure = [result[@"allowInsecure"] boolValue];

    if (manualPin.length > 0) {
        result[@"pinnedPeerCertSha256"] = manualPin;
    } else {
        [result removeObjectForKey:@"pinnedPeerCertSha256"];
        if (rejectsAllowInsecure && allowInsecure) {
            TLSCertSha256Endpoint* endpoint = [self tlsEndpointForOutbound:outbound settingName:settingName tlsSettings:result];
            TLSCertSha256CacheEntry* entry = [[TLSCertSha256 sharedCache] fetchForEndpoint:endpoint refresh:NO];
            if ([entry hasSha256]) {
                result[@"pinnedPeerCertSha256"] = entry.sha256;
            } else {
                [self appendCoreLogLine:[NSString stringWithFormat:@"WARN: Failed to auto fetch pinnedPeerCertSha256 for outbound \"%@\" %@ with SNI %@: %@",
                                         outbound[@"tag"] ?: @"",
                                         [entry.endpoint displayAddress],
                                         entry.endpoint.serverName ?: @"",
                                         entry.errorMessage ?: @"unknown error"]];
            }
        }
    }

    if (verifyByName.length > 0) {
        result[@"verifyPeerCertByName"] = verifyByName;
    } else {
        [result removeObjectForKey:@"verifyPeerCertByName"];
    }

    if (rejectsAllowInsecure && allowInsecure) {
        [self appendCoreLogLine:[NSString stringWithFormat:@"WARN: TLS allowInsecure removed for outbound \"%@\" %@ (Xray >= 26.3.27).", outbound[@"tag"] ?: @"", settingName ?: @""]];
        [result removeObjectForKey:@"allowInsecure"];
    } else if (!allowInsecure) {
        [result removeObjectForKey:@"allowInsecure"];
    }
    return result;
}

- (NSMutableDictionary*)normalizeRuntimeOutbound:(NSDictionary*)outbound {
    BOOL rejectsLegacyNesting = [self coreRejectsLegacyOutboundNesting];
    BOOL rejectsAllowInsecure = [self coreRejectsTLSAllowInsecure];
    BOOL didDropAdditional = NO;
    NSMutableDictionary* normalized = normalizedOutboundForXrayCore(outbound, rejectsLegacyNesting, &didDropAdditional);
    if (didDropAdditional) {
        [self appendCoreLogLine:[NSString stringWithFormat:@"WARN: Xray 26.12.22+ removed multi-server outbound arrays; using first server entry for outbound \"%@\".", outbound[@"tag"] ?: @""]];
    }

    NSMutableDictionary* streamSettings = [normalized[@"streamSettings"] isKindOfClass:[NSDictionary class]] ? [normalized[@"streamSettings"] mutableDeepCopy] : nil;
    if (streamSettings != nil) {
        NSString* security = [streamSettings[@"security"] isKindOfClass:[NSString class]] ? streamSettings[@"security"] : @"";
        if ([security isEqualToString:@"tls"]) {
            streamSettings[@"tlsSettings"] = [self runtimeTLSSettingsFromStored:streamSettings[@"tlsSettings"]
                                                                       outbound:normalized
                                                                    settingName:@"tlsSettings"
                                                           rejectsAllowInsecure:rejectsAllowInsecure];
        } else if ([security isEqualToString:@"xtls"]) {
            streamSettings[@"xtlsSettings"] = [self runtimeTLSSettingsFromStored:streamSettings[@"xtlsSettings"]
                                                                        outbound:normalized
                                                                     settingName:@"xtlsSettings"
                                                            rejectsAllowInsecure:rejectsAllowInsecure];
        }
        normalized[@"streamSettings"] = normalizedStreamSettingsForXrayForCore(streamSettings, rejectsAllowInsecure);
    }
    return normalized;
}

#pragma mark - Local PAC & Config Server

- (NSString*)pacDirectoryPath {
    return [NSString stringWithFormat:@"%@/Library/Application Support/V2RayXS/pac", NSHomeDirectory()];
}

- (NSString*)pacFilePathForName:(NSString*)pacFileName {
    NSString* cleanName = pacFileName.length > 0 ? pacFileName : @"pac.js";
    return [[self pacDirectoryPath] stringByAppendingPathComponent:cleanName];
}

- (NSArray<NSString*>*)availablePacFiles {
    [self ensureDirectoriesAndLogs];
    NSFileManager* fm = [NSFileManager defaultManager];
    NSArray* subpaths = [fm subpathsAtPath:[self pacDirectoryPath]] ?: @[];
    NSMutableArray<NSString*>* result = [[NSMutableArray alloc] init];
    for (NSString* path in subpaths) {
        if ([[path pathExtension] isEqualToString:@"js"]) {
            [result addObject:path];
        }
    }
    if (result.count == 0) {
        [result addObject:@"pac.js"];
    }
    [result sortUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    return result;
}

- (void)revealPacFileInFinder:(NSString*)pacFileName {
    [self ensureDirectoriesAndLogs];
    NSString* path = [self pacFilePathForName:pacFileName];
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        NSString* simplePac = [[NSBundle mainBundle] pathForResource:@"simple" ofType:@"pac"];
        if (simplePac.length > 0) {
            [[NSFileManager defaultManager] copyItemAtPath:simplePac toPath:path error:nil];
        }
    }
    [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:path]]];
}

- (BOOL)resetPacFileToDefault:(NSString*)pacFileName error:(NSString* _Nullable * _Nullable)errorMessage {
    [self ensureDirectoriesAndLogs];
    NSString* simplePac = [[NSBundle mainBundle] pathForResource:@"simple" ofType:@"pac"];
    if (simplePac.length == 0) {
        if (errorMessage != NULL) {
            *errorMessage = @"Bundled simple.pac template is missing.";
        }
        return NO;
    }
    NSString* pacPath = [self pacFilePathForName:pacFileName];
    NSError* err = nil;
    NSData* data = [NSData dataWithContentsOfFile:simplePac options:0 error:&err];
    if (data == nil || ![data writeToFile:pacPath options:NSDataWritingAtomic error:&err]) {
        if (errorMessage != NULL) {
            *errorMessage = err.localizedDescription ?: @"Failed to reset PAC file.";
        }
        return NO;
    }
    return YES;
}

- (NSData*)renderedPacData {
    NSString* pacPath = [self pacFilePathForName:_webPacFileName];
    NSData* rawPacData = [NSData dataWithContentsOfFile:pacPath];
    if (rawPacData == nil) {
        NSString* simplePac = [[NSBundle mainBundle] pathForResource:@"simple" ofType:@"pac"];
        if (simplePac.length > 0) {
            rawPacData = [NSData dataWithContentsOfFile:simplePac];
        }
    }
    if (rawPacData == nil) {
        return [@"function FindProxyForURL(url, host) { return 'DIRECT'; }" dataUsingEncoding:NSUTF8StringEncoding];
    }
    NSString* pacTemplate = [[NSString alloc] initWithData:rawPacData encoding:NSUTF8StringEncoding];
    if (pacTemplate == nil) {
        return rawPacData;
    }
    NSString* rendered = [pacTemplate stringByReplacingOccurrencesOfString:@"${V2RAYXS_SOCKS}" withString:[@(_webSocksPort) stringValue]];
    rendered = [rendered stringByReplacingOccurrencesOfString:@"${V2RAYXS_HTTP}" withString:[@(_webHttpPort) stringValue]];
    return [rendered dataUsingEncoding:NSUTF8StringEncoding] ?: rawPacData;
}

- (void)startLocalWebServer {
    if (_webServer != nil) {
        return;
    }
    _webServer = [[GCDWebServer alloc] init];
    __weak typeof(self) weakSelf = self;
    [_webServer addHandlerForMethod:@"GET"
                               path:@"/proxy.pac"
                       requestClass:[GCDWebServerRequest class]
                       processBlock:^GCDWebServerResponse*(GCDWebServerRequest* request) {
        return [GCDWebServerDataResponse responseWithData:[weakSelf renderedPacData] contentType:@"application/x-ns-proxy-autoconfig"];
    }];
    [_webServer addHandlerForMethod:@"GET"
                               path:@"/config.json"
                       requestClass:[GCDWebServerRequest class]
                       processBlock:^GCDWebServerResponse*(GCDWebServerRequest* request) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf == nil) {
            return [GCDWebServerResponse responseWithStatusCode:404];
        }
        NSString* uuid = request.query[@"u"];
        if (uuid != nil && [[uuid uppercaseString] isEqualToString:[strongSelf->_previewUUID uppercaseString]]) {
            NSData* data = strongSelf->_previewConfigData ?: [NSData data];
            return [GCDWebServerDataResponse responseWithData:data contentType:@"application/json"];
        }
        return [GCDWebServerResponse responseWithStatusCode:404];
    }];
    NSDictionary* options = @{@"Port": @(kVXWebServerPort), @"BindToLocalhost": @YES};
    [_webServer startWithOptions:options error:nil];
    [self watchPacFileNamed:_webPacFileName];
}

- (void)updateWebServerWithSocksPort:(NSInteger)socksPort
                            httpPort:(NSInteger)httpPort
                         pacFileName:(NSString*)pacFileName
                   previewConfigData:(nullable NSData*)previewConfigData {
    _webSocksPort = socksPort;
    _webHttpPort = httpPort;
    NSString* normalizedPac = pacFileName.length > 0 ? pacFileName : @"pac.js";
    BOOL pacChanged = ![_webPacFileName isEqualToString:normalizedPac];
    _webPacFileName = [normalizedPac copy];
    if (previewConfigData != nil) {
        _previewConfigData = previewConfigData;
    }
    if (pacChanged) {
        [self watchPacFileNamed:_webPacFileName];
    }
}

- (void)watchPacFileNamed:(NSString*)pacFileName {
    if (_pacWatchSource != nil) {
        dispatch_source_cancel(_pacWatchSource);
        _pacWatchSource = nil;
    }
    [self ensureDirectoriesAndLogs];
    NSString* pacPath = [self pacFilePathForName:pacFileName];
    if (![[NSFileManager defaultManager] fileExistsAtPath:pacPath]) {
        NSString* simplePac = [[NSBundle mainBundle] pathForResource:@"simple" ofType:@"pac"];
        if (simplePac.length > 0) {
            [[NSFileManager defaultManager] copyItemAtPath:simplePac toPath:pacPath error:nil];
        }
    }
    int fd = open([pacPath fileSystemRepresentation], O_RDONLY);
    if (fd < 0) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE,
                                                      (uintptr_t)fd,
                                                      DISPATCH_VNODE_WRITE | DISPATCH_VNODE_EXTEND,
                                                      dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0));
    dispatch_source_set_event_handler(source, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf != nil && strongSelf->_runtimeEnabled && strongSelf->_runtimeMode == VXProxyModePAC) {
            [strongSelf applySystemProxyForCurrentMode];
        }
    });
    dispatch_source_set_cancel_handler(source, ^{
        close(fd);
    });
    _pacWatchSource = source;
    dispatch_resume(source);
}

#pragma mark - System Proxy & TUN Helpers

- (void)backupSystemProxy {
    SCPreferencesRef prefRef = SCPreferencesCreate(nil, CFSTR("V2RayXS"), nil);
    if (prefRef == NULL) {
        return;
    }
    NSDictionary* sets = (__bridge NSDictionary*)SCPreferencesGetValue(prefRef, kSCPrefNetworkServices);
    if ([sets isKindOfClass:[NSDictionary class]]) {
        NSString* backupPath = [NSString stringWithFormat:@"%@/Library/Application Support/V2RayXS/system_proxy_backup.plist", NSHomeDirectory()];
        [sets writeToURL:[NSURL fileURLWithPath:backupPath] atomically:YES];
    }
    CFRelease(prefRef);
}

- (NSString*)currentTunLeaseIdentifier {
    NSString* leaseId = [[NSUserDefaults standardUserDefaults] objectForKey:kStoredTunLeaseIdKey];
    return [leaseId isKindOfClass:[NSString class]] ? leaseId : nil;
}

- (void)setCurrentTunLeaseIdentifier:(nullable NSString*)leaseId {
    NSUserDefaults* defaults = [NSUserDefaults standardUserDefaults];
    if (leaseId.length > 0) {
        [defaults setObject:leaseId forKey:kStoredTunLeaseIdKey];
    } else {
        [defaults removeObjectForKey:kStoredTunLeaseIdKey];
    }
}

- (void)updateTunStatusFromPayload:(nullable NSDictionary*)payload {
    NSDictionary* normalized = [payload isKindOfClass:[NSDictionary class]] ? payload : nil;
    _tunSessionStatus = normalized;
    NSString* sessionState = [normalized[@"session"] isKindOfClass:[NSString class]] ? normalized[@"session"] : nil;
    _tunSessionActive = sessionState.length > 0 && ![sessionState isEqualToString:@"inactive"];

    NSString* tunName = [normalized[@"tunName"] isKindOfClass:[NSString class]] ? normalized[@"tunName"] : nil;
    if (tunName.length > 0) {
        [[NSUserDefaults standardUserDefaults] setObject:tunName forKey:kStoredTunInterfaceNameKey];
    }
    NSString* leaseId = [normalized[@"leaseId"] isKindOfClass:[NSString class]] ? normalized[@"leaseId"] : nil;
    [self setCurrentTunLeaseIdentifier:leaseId];

    void (^callback)(NSDictionary* _Nullable) = self.onTunStatusChanged;
    if (callback != nil) {
        dispatch_async(dispatch_get_main_queue(), ^{
            callback(normalized);
        });
    }
}

- (nullable NSDictionary*)currentTunStatus {
    return _tunSessionStatus;
}

- (NSString*)currentTunSessionState {
    NSString* state = [_tunSessionStatus[@"session"] isKindOfClass:[NSString class]] ? _tunSessionStatus[@"session"] : nil;
    return state.length > 0 ? state : @"inactive";
}

- (NSString*)currentTunInterfaceName {
    NSString* tunName = [_tunSessionStatus[@"tunName"] isKindOfClass:[NSString class]] ? _tunSessionStatus[@"tunName"] : nil;
    if (tunName.length > 0) {
        return tunName;
    }
    NSString* stored = [[NSUserDefaults standardUserDefaults] objectForKey:kStoredTunInterfaceNameKey];
    return [stored isKindOfClass:[NSString class]] ? stored : @"";
}

- (BOOL)shouldTreatTunSessionAsActive {
    return ![[self currentTunSessionState] isEqualToString:@"inactive"];
}

- (NSString*)tunStatusSummary {
    NSString* state = [self currentTunSessionState];
    NSString* tunName = [self currentTunInterfaceName];
    NSString* leaseId = [self currentTunLeaseIdentifier];
    NSMutableArray<NSString*>* parts = [[NSMutableArray alloc] init];
    [parts addObject:[NSString stringWithFormat:@"tun: %@", state]];
    if (tunName.length > 0) {
        [parts addObject:[NSString stringWithFormat:@"if=%@", tunName]];
    }
    if (leaseId.length > 0) {
        [parts addObject:[NSString stringWithFormat:@"lease=%@", leaseId]];
    }
    NSString* lastError = [_tunSessionStatus[@"lastError"] isKindOfClass:[NSString class]] ? _tunSessionStatus[@"lastError"] : nil;
    if (lastError.length > 0) {
        [parts addObject:[NSString stringWithFormat:@"error=%@", lastError]];
    }
    return [parts componentsJoinedByString:@" | "];
}

- (void)probeTunStatus {
    NSDictionary* payload = [_helperClient tunStatusWithAction:@"probe tun routing session state"];
    [self updateTunStatusFromPayload:payload];
}

- (NSArray<NSString*>*)existingUtunInterfaces {
    NSDictionary* result = spawnSyncProcess(@"/sbin/ifconfig", @[], nil, -1, nil);
    if ([result[@"exitCode"] intValue] != 0) {
        return @[];
    }
    NSString* output = result[@"stdout"] ?: @"";
    NSMutableArray<NSString*>* interfaces = [[NSMutableArray alloc] init];
    [output enumerateLinesUsingBlock:^(NSString* line, BOOL* stop) {
        NSRange colonRange = [line rangeOfString:@":"];
        if (colonRange.location == NSNotFound) {
            return;
        }
        NSString* name = [line substringToIndex:colonRange.location];
        if ([name hasPrefix:@"utun"]) {
            [interfaces addObject:name];
        }
    }];
    return interfaces;
}

- (NSString*)availableUtunName {
    NSSet<NSString*>* existing = [NSSet setWithArray:[self existingUtunInterfaces]];
    for (NSInteger index = 10; index < 256; index++) {
        NSString* candidate = [NSString stringWithFormat:@"utun%ld", (long)index];
        if (![existing containsObject:candidate]) {
            return candidate;
        }
    }
    return @"utun233";
}

- (BOOL)waitForTunInterfaceNamed:(NSString*)tunName timeout:(NSTimeInterval)timeout {
    if (tunName.length == 0) {
        return NO;
    }
    NSDate* deadline = [NSDate dateWithTimeIntervalSinceNow:MAX(timeout, 0)];
    while ([[NSDate date] compare:deadline] != NSOrderedDescending) {
        if ([[self existingUtunInterfaces] containsObject:tunName]) {
            return YES;
        }
        [NSThread sleepForTimeInterval:0.1];
    }
    return [[self existingUtunInterfaces] containsObject:tunName];
}

- (NSArray<NSString*>*)resolvedIPAddressesFromHosts:(NSArray<NSString*>*)hosts {
    NSMutableOrderedSet<NSString*>* resolved = [[NSMutableOrderedSet alloc] init];
    for (NSString* host in hosts) {
        if (![host isKindOfClass:[NSString class]] || host.length == 0) {
            continue;
        }
        struct addrinfo hints;
        memset(&hints, 0, sizeof(hints));
        hints.ai_family = AF_UNSPEC;
        hints.ai_socktype = SOCK_STREAM;
        hints.ai_flags = AI_ADDRCONFIG;

        struct addrinfo* results = NULL;
        if (getaddrinfo([host UTF8String], NULL, &hints, &results) != 0) {
            continue;
        }
        for (struct addrinfo* cursor = results; cursor != NULL; cursor = cursor->ai_next) {
            char buffer[INET6_ADDRSTRLEN] = {0};
            if (cursor->ai_family == AF_INET) {
                inet_ntop(AF_INET, &((struct sockaddr_in*)cursor->ai_addr)->sin_addr, buffer, sizeof(buffer));
            } else if (cursor->ai_family == AF_INET6) {
                inet_ntop(AF_INET6, &((struct sockaddr_in6*)cursor->ai_addr)->sin6_addr, buffer, sizeof(buffer));
            }
            if (buffer[0] != '\0') {
                [resolved addObject:[NSString stringWithUTF8String:buffer]];
            }
        }
        freeaddrinfo(results);
    }
    return [resolved array];
}

- (void)syncTunWhitelistRoutesWithHosts:(NSArray<NSString*>*)hosts {
    NSArray<NSString*>* ips = [self resolvedIPAddressesFromHosts:hosts ?: @[]];
    if (ips.count > 0) {
        NSString* tempPath = [NSTemporaryDirectory() stringByAppendingPathComponent:@"v2rayxs_tun_whitelist.json"];
        NSData* data = [NSJSONSerialization dataWithJSONObject:ips options:0 error:nil];
        if (data != nil) {
            [data writeToFile:tempPath atomically:YES];
            [_helperClient syncRouteWhitelistAtPath:tempPath action:@"sync tun whitelist routes"];
        }
    } else {
        [_helperClient clearRouteWhitelistWithAction:@"clear tun whitelist routes"];
    }
}

- (void)closeEmbeddedHelperOrDeactivateTun {
    if (sEmbeddedHelperPID > 0 && kill(sEmbeddedHelperPID, 0) == 0) {
        NSDictionary* stopResponse = [_helperClient stopTunWithAction:@"stop helper tun session"];
        if (stopResponse == nil) {
            kill(sEmbeddedHelperPID, SIGINT);
            int kq = kqueue();
            if (kq >= 0) {
                struct kevent change;
                EV_SET(&change, sEmbeddedHelperPID, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, NULL);
                struct timespec ts = { .tv_sec = 0, .tv_nsec = 500000000 };
                struct kevent event;
                int nev = kevent(kq, &change, 1, &event, 1, &ts);
                close(kq);
                if (nev == 0 && kill(sEmbeddedHelperPID, 0) == 0) {
                    kill(sEmbeddedHelperPID, SIGTERM);
                }
            } else if (kill(sEmbeddedHelperPID, 0) == 0) {
                kill(sEmbeddedHelperPID, SIGTERM);
            }
        } else {
            [self updateTunStatusFromPayload:nil];
        }
        sEmbeddedHelperPID = 0;
        return;
    }

    if ([self shouldTreatTunSessionAsActive]) {
        NSString* leaseId = [self currentTunLeaseIdentifier];
        NSDictionary* response = [_helperClient deactivateTunWithLeaseId:leaseId action:@"deactivate helper tun session"];
        if (response != nil) {
            [self updateTunStatusFromPayload:nil];
        }
    }
}

- (void)stopTunSessionAndDaemon {
    [self closeEmbeddedHelperOrDeactivateTun];
    NSDictionary* status = [_helperClient helperDaemonStatusWithAction:@"check daemon before stop"];
    if ([[status objectForKey:@"daemon"] isEqualToString:@"available"]) {
        [_helperClient stopHelperDaemonWithAction:@"stop helper daemon"];
    }
}

- (void)activateXrayTunLeaseAfterSpawn:(NSDictionary*)tunFDContext hosts:(NSArray<NSString*>*)hosts {
    NSString* leaseId = [tunFDContext[@"leaseId"] isKindOfClass:[NSString class]] ? tunFDContext[@"leaseId"] : nil;
    if (leaseId.length == 0) {
        return;
    }
    NSString* tunName = [tunFDContext[@"tunName"] isKindOfClass:[NSString class]] ? tunFDContext[@"tunName"] : nil;
    dispatch_async(_taskQueue, ^{
        if (tunName.length > 0) {
            (void)[self waitForTunInterfaceNamed:tunName timeout:5.0];
        }
        NSDictionary* response = [self->_helperClient activateTunLeaseSynchronouslyWithLeaseId:leaseId action:@"activate Xray tun lease after core spawn"];
        if ([response isKindOfClass:[NSDictionary class]]) {
            NSDictionary* payload = [response[@"status"] isKindOfClass:[NSDictionary class]] ? response[@"status"] : response;
            [self updateTunStatusFromPayload:payload];
            [self syncTunWhitelistRoutesWithHosts:hosts];
        }
    });
}

- (void)applySystemProxyForCurrentMode {
    BOOL enabled = _runtimeEnabled;
    VXProxyMode mode = _runtimeMode;
    BOOL useNativeTun = _runtimeUseNativeXrayTun && [self coreSupportsNativeTun];
    BOOL restoreOnStop = _runtimeRestoreOnStop;
    NSInteger socksPort = _runtimeSocksPort;
    NSInteger httpPort = _runtimeHttpPort;
    NSArray<NSString*>* hosts = [_runtimeServerHosts copy] ?: @[];

    dispatch_async(_taskQueue, ^{
        if (!enabled || mode == VXProxyModeManual) {
            if (restoreOnStop) {
                [self->_helperClient restoreSystemProxyWithAction:@"restore system proxy"];
            } else {
                [self->_helperClient disableSystemProxyWithAction:@"disable system proxy"];
            }
            return;
        }
        if (mode == VXProxyModePAC) {
            [self->_helperClient disableSystemProxyWithAction:@"disable system proxy before PAC refresh"];
            [self->_helperClient runJSONCommandWithArguments:@[@"auto"] action:@"apply PAC system proxy"];
            return;
        }
        if (mode == VXProxyModeGlobal) {
            NSArray* args = @[@"global", [NSString stringWithFormat:@"%ld", (long)socksPort], [NSString stringWithFormat:@"%ld", (long)httpPort]];
            [self->_helperClient runJSONCommandWithArguments:args action:@"apply global system proxy"];
            return;
        }
        if (mode == VXProxyModeTUN) {
            if (useNativeTun) {
                [self syncTunWhitelistRoutesWithHosts:hosts];
            } else {
                [self->_helperClient disableSystemProxyWithAction:@"disable system proxy before tun2socks"];
                [self syncTunWhitelistRoutesWithHosts:hosts];
                NSDictionary* resp = [self->_helperClient startEmbeddedTunWithLocalPort:socksPort action:@"start embedded tun2socks"];
                if ([resp isKindOfClass:[NSDictionary class]]) {
                    NSDictionary* payload = [resp[@"status"] isKindOfClass:[NSDictionary class]] ? resp[@"status"] : resp;
                    [self updateTunStatusFromPayload:payload];
                }
            }
        }
    });
}

#pragma mark - Core Subprocess Loop

- (void)startCoreLoop {
    dispatch_async(_coreLoopQueue, ^{
        while (true) {
            dispatch_semaphore_wait(self->_coreLoopSemaphore, DISPATCH_TIME_FOREVER);
            if (!self->_runtimeEnabled) {
                [self setCoreRunningState:NO];
                continue;
            }

            self->_coreProcessPID = 0;
            self->_coreProcessStatus = 0;
            self->_coreTunFD = -1;
            self->_coreConfigPath = nil;
            self->_coreStopRequested = NO;

            BOOL shouldUseNativeTun = self->_runtimeMode == VXProxyModeTUN && self->_runtimeUseNativeXrayTun && [self coreSupportsNativeTun];
            NSDictionary* tunFDContext = nil;
            NSString* allocatedTunName = nil;

            if (shouldUseNativeTun) {
                NSString* preferredTunName = [[NSUserDefaults standardUserDefaults] objectForKey:kStoredTunInterfaceNameKey];
                NSString* tunFDError = nil;
                runnerDebugLog(@"coreLoop preparing tun fd preferred=%@", preferredTunName ?: @"");
                tunFDContext = [self->_helperClient allocateTunFDWithPreferredName:preferredTunName error:&tunFDError];
                if (tunFDContext == nil) {
                    NSString* message = tunFDError ?: @"Failed to prepare tun fd for Xray.";
                    [self appendCoreLogLine:message];
                    [self updateTunStatusFromPayload:nil];
                    if (self.onHelperFailure != nil) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            self.onHelperFailure(message);
                        });
                    }
                    continue;
                }
                allocatedTunName = [tunFDContext[@"tunName"] isKindOfClass:[NSString class]] ? tunFDContext[@"tunName"] : nil;
                if (allocatedTunName.length > 0) {
                    [[NSUserDefaults standardUserDefaults] setObject:allocatedTunName forKey:kStoredTunInterfaceNameKey];
                }
                NSString* leaseId = [tunFDContext[@"leaseId"] isKindOfClass:[NSString class]] ? tunFDContext[@"leaseId"] : nil;
                if (leaseId.length > 0) {
                    [self setCurrentTunLeaseIdentifier:leaseId];
                }
            }

            NSData* configData = self->_runtimeConfigDataProvider != nil ? self->_runtimeConfigDataProvider(allocatedTunName) : nil;
            if (configData.length == 0) {
                NSString* message = @"Failed to build Xray runtime configuration.";
                [self appendCoreLogLine:message];
                if (self.onUnexpectedCoreExit != nil) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        self.onUnexpectedCoreExit(-1, message);
                    });
                }
                continue;
            }

            self->_previewConfigData = configData;
            [self ensureDirectoriesAndLogs];
            NSString* tempConfigPath = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"v2rayxs-xray-%@.json", [[NSUUID UUID] UUIDString]]];
            [configData writeToFile:tempConfigPath atomically:YES];
            self->_coreConfigPath = tempConfigPath;

            NSString* xrayPath = [self resolvedXrayBinaryPath];
            NSString* assetDir = [xrayPath stringByDeletingLastPathComponent];
            NSMutableDictionary* envOverrides = [NSMutableDictionary dictionaryWithObject:(assetDir ?: @"") forKey:@"XRAY_LOCATION_ASSET"];

            if (tunFDContext != nil) {
                int tunFD = [tunFDContext[@"fd"] intValue];
                int flags = fcntl(tunFD, F_GETFD);
                if (flags >= 0) {
                    fcntl(tunFD, F_SETFD, flags & ~FD_CLOEXEC);
                }
                self->_coreTunFD = tunFD;
                envOverrides[@"xray.tun.fd"] = [NSString stringWithFormat:@"%d", kXrayTunFDTarget];
                envOverrides[@"XRAY_TUN_FD"] = [NSString stringWithFormat:@"%d", kXrayTunFDTarget];
            }

            NSString* coreLogPath = [self coreLogPathForCurrentLevel];
            int spawnError = spawnProcess(xrayPath,
                                          @[@"-config", tempConfigPath],
                                          envOverrides,
                                          self->_coreTunFD,
                                          tunFDContext != nil ? kXrayTunFDTarget : -1,
                                          coreLogPath,
                                          &self->_coreProcessPID);
            if (spawnError != 0) {
                if (self->_coreTunFD >= 0) {
                    close(self->_coreTunFD);
                    self->_coreTunFD = -1;
                }
                if (self->_coreConfigPath.length > 0) {
                    [[NSFileManager defaultManager] removeItemAtPath:self->_coreConfigPath error:nil];
                    self->_coreConfigPath = nil;
                }
                NSString* message = [NSString stringWithFormat:@"Failed to start Xray (spawn error %d).", spawnError];
                [self appendCoreLogLine:message];
                [self setCoreRunningState:NO];
                if (self.onUnexpectedCoreExit != nil) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        self.onUnexpectedCoreExit(spawnError, message);
                    });
                }
                continue;
            }

            [self setCoreRunningState:YES];
            runnerDebugLog(@"coreLoop spawned pid=%d mode=%ld tunFD=%d tunName=%@",
                           self->_coreProcessPID, (long)self->_runtimeMode, self->_coreTunFD, allocatedTunName ?: @"");

            if (tunFDContext != nil && self->_runtimeEnabled && self->_runtimeMode == VXProxyModeTUN) {
                [self activateXrayTunLeaseAfterSpawn:tunFDContext hosts:self->_runtimeServerHosts];
            }

            waitForSpawnedProcess(self->_coreProcessPID, &self->_coreProcessStatus);
            int exitCode = normalizedExitCodeFromWaitStatus(self->_coreProcessStatus);

            if (self->_coreTunFD >= 0) {
                close(self->_coreTunFD);
                self->_coreTunFD = -1;
            }
            if (self->_coreConfigPath.length > 0) {
                [[NSFileManager defaultManager] removeItemAtPath:self->_coreConfigPath error:nil];
                self->_coreConfigPath = nil;
            }
            BOOL stoppedByRequest = self->_coreStopRequested;
            self->_coreStopRequested = NO;
            self->_coreProcessPID = 0;
            [self setCoreRunningState:NO];

            if (!stoppedByRequest && exitCode != 0) {
                NSString* message = WIFSIGNALED(self->_coreProcessStatus)
                    ? [NSString stringWithFormat:@"Xray terminated unexpectedly by signal %d.", WTERMSIG(self->_coreProcessStatus)]
                    : [NSString stringWithFormat:@"Xray exited unexpectedly with code %d.", exitCode];
                [self appendCoreLogLine:message];
                if (self.onUnexpectedCoreExit != nil) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        self.onUnexpectedCoreExit(exitCode, message);
                    });
                }
            }
        }
    });
}

- (void)stopCoreOnly {
    if (_coreProcessPID > 0) {
        _coreStopRequested = YES;
        terminateSpawnedProcess(_coreProcessPID, 2.0, &_coreProcessStatus);
        _coreProcessPID = 0;
    }
    if (_coreTunFD >= 0) {
        close(_coreTunFD);
        _coreTunFD = -1;
    }
    if (_coreConfigPath.length > 0) {
        [[NSFileManager defaultManager] removeItemAtPath:_coreConfigPath error:nil];
        _coreConfigPath = nil;
    }
    [self setCoreRunningState:NO];
}

- (void)applyRuntimeWithEnabled:(BOOL)enabled
                           mode:(VXProxyMode)mode
               useNativeXrayTun:(BOOL)useNativeXrayTun
             restoreSystemProxy:(BOOL)restoreOnStop
                      socksPort:(NSInteger)socksPort
                       httpPort:(NSInteger)httpPort
                       logLevel:(NSString*)logLevel
          serverHostsForTunSync:(NSArray<NSString*>*)serverHosts
             configDataProvider:(NSData* _Nullable (^)(NSString* _Nullable allocatedTunInterfaceName))configDataProvider {
    BOOL wasEnabled = _runtimeEnabled;
    VXProxyMode previousMode = _runtimeMode;

    if (enabled && mode != VXProxyModeManual && (!wasEnabled || previousMode == VXProxyModeManual)) {
        [self backupSystemProxy];
    }

    _runtimeEnabled = enabled;
    _runtimeMode = mode;
    _runtimeUseNativeXrayTun = useNativeXrayTun;
    _runtimeRestoreOnStop = restoreOnStop;
    _runtimeSocksPort = socksPort;
    _runtimeHttpPort = httpPort;
    _runtimeLogLevel = logLevel.length > 0 ? [logLevel copy] : @"warning";
    _runtimeServerHosts = [serverHosts copy] ?: @[];
    _runtimeConfigDataProvider = [configDataProvider copy];

    [self stopCoreOnly];
    if (previousMode == VXProxyModeTUN && (!enabled || mode != VXProxyModeTUN)) {
        dispatch_sync(_taskQueue, ^{
            [self stopTunSessionAndDaemon];
        });
    } else if (enabled && mode == VXProxyModeTUN && useNativeXrayTun && [self coreSupportsNativeTun]) {
        if (sEmbeddedHelperPID > 0 && kill(sEmbeddedHelperPID, 0) == 0) {
            dispatch_sync(_taskQueue, ^{
                [self closeEmbeddedHelperOrDeactivateTun];
            });
        }
    }

    if (enabled) {
        dispatch_semaphore_signal(_coreLoopSemaphore);
    }

    if (!(enabled && mode == VXProxyModeTUN && useNativeXrayTun && [self coreSupportsNativeTun])) {
        [self applySystemProxyForCurrentMode];
    } else {
        dispatch_async(_taskQueue, ^{
            [self syncTunWhitelistRoutesWithHosts:self->_runtimeServerHosts];
        });
    }
}

- (void)performTerminationCleanupWithRestoreSystemProxy:(BOOL)restoreSystemProxy {
    if (_coreProcessPID > 0) {
        kill(_coreProcessPID, SIGTERM);
    }
    [self stopTunSessionAndDaemon];
    [self stopCoreOnly];

    if (_runtimeEnabled && _runtimeMode != VXProxyModeManual) {
        if (restoreSystemProxy) {
            [_helperClient restoreSystemProxyWithAction:@"restore system proxy during termination"];
        } else {
            [_helperClient disableSystemProxyWithAction:@"disable system proxy during termination"];
        }
    }

    if (_pacWatchSource != nil) {
        dispatch_source_cancel(_pacWatchSource);
        _pacWatchSource = nil;
    }
    [_webServer stop];
}

- (void)reconcileWakeIfNeeded {
    [self probeTunStatus];
    if (_runtimeEnabled && _runtimeMode == VXProxyModeTUN && _coreProcessPID <= 0 && [self shouldTreatTunSessionAsActive]) {
        [self stopTunSessionAndDaemon];
        [self probeTunStatus];
    }
}

- (void)handleWorkspaceDidWake:(NSNotification*)notification {
    [self reconcileWakeIfNeeded];
    if (_runtimeEnabled) {
        [self applyRuntimeWithEnabled:_runtimeEnabled
                                 mode:_runtimeMode
                     useNativeXrayTun:_runtimeUseNativeXrayTun
                   restoreSystemProxy:_runtimeRestoreOnStop
                            socksPort:_runtimeSocksPort
                             httpPort:_runtimeHttpPort
                             logLevel:_runtimeLogLevel
                serverHostsForTunSync:_runtimeServerHosts
                   configDataProvider:_runtimeConfigDataProvider];
    }
}

#pragma mark - Logs

- (NSString*)coreLogPathForCurrentLevel {
    if (_runtimeLogLevel.length == 0 || [_runtimeLogLevel isEqualToString:@"none"]) {
        return nil;
    }
    [self ensureDirectoriesAndLogs];
    return [_logDirPath stringByAppendingPathComponent:@"core.log"];
}

- (void)appendCoreLogLine:(NSString*)line {
    NSString* path = [self coreLogPathForCurrentLevel];
    if (path.length == 0 || line.length == 0) {
        return;
    }
    NSDateFormatter* formatter = [[NSDateFormatter alloc] init];
    formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    NSString* formatted = [NSString stringWithFormat:@"%@ %@\n", [formatter stringFromDate:[NSDate date]], line];
    NSData* data = [formatted dataUsingEncoding:NSUTF8StringEncoding];
    NSFileHandle* handle = [NSFileHandle fileHandleForWritingAtPath:path];
    if (handle == nil) {
        [data writeToFile:path atomically:YES];
        return;
    }
    [handle seekToEndOfFile];
    [handle writeData:data];
    [handle closeFile];
}

- (NSString*)readLogFileNamed:(NSString*)fileName maxBytes:(NSUInteger)maxBytes {
    [self ensureDirectoriesAndLogs];
    NSString* safeName = fileName.lastPathComponent;
    NSString* path = [_logDirPath stringByAppendingPathComponent:safeName];
    NSFileHandle* handle = [NSFileHandle fileHandleForReadingAtPath:path];
    if (handle == nil) {
        return @"";
    }
    unsigned long long fileSize = [handle seekToEndOfFile];
    unsigned long long offset = (maxBytes > 0 && fileSize > maxBytes) ? (fileSize - maxBytes) : 0;
    [handle seekToFileOffset:offset];
    NSData* data = [handle readDataToEndOfFile];
    [handle closeFile];
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
}

- (void)clearLogs {
    [self ensureDirectoriesAndLogs];
    for (NSString* name in @[@"access.log", @"error.log", @"core.log"]) {
        NSString* path = [_logDirPath stringByAppendingPathComponent:name];
        [[NSData data] writeToFile:path atomically:YES];
    }
}

@end
