//
//  XrayCoreRunner.h
//  V2RayXS
//

#import <Cocoa/Cocoa.h>
#import "sysconf_version.h"
#import "utilities.h"
#import "HelperClient.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, VXProxyMode) {
    VXProxyModePAC = 0,
    VXProxyModeGlobal = 1,
    VXProxyModeManual = 2,
    VXProxyModeTUN = 3,
};

FOUNDATION_EXPORT NSString* const kVXHelperPath;
FOUNDATION_EXPORT const NSInteger kVXWebServerPort;

FOUNDATION_EXPORT NSDictionary* runCommandLineResult(NSString* launchPath, NSArray* arguments);
FOUNDATION_EXPORT NSDictionary* runCommandLineResultWithStdinFD(NSString* launchPath, NSArray* arguments, int stdinFD);
FOUNDATION_EXPORT int runCommandLine(NSString* launchPath, NSArray* arguments);
FOUNDATION_EXPORT pid_t spawnDetachedProcess(NSString* launchPath, NSArray<NSString*>* arguments);

@interface XrayCoreRunner : NSObject

@property (nonatomic, copy, nullable) void (^onCoreStateChanged)(BOOL running);
@property (nonatomic, copy, nullable) void (^onUnexpectedCoreExit)(int exitCode, NSString* message);
@property (nonatomic, copy, nullable) void (^onHelperFailure)(NSString* message);
@property (nonatomic, copy, nullable) void (^onTunStatusChanged)(NSDictionary* _Nullable status);

@property (nonatomic, readonly, getter=isCoreRunning) BOOL coreRunning;
@property (nonatomic, readonly, copy) NSString* logDirectoryPath;
@property (nonatomic, readonly, copy, nullable) NSString* configPreviewURL;
@property (nonatomic, readonly, copy) NSString* pacURL;

+ (instancetype)sharedRunner;

// Helper management
- (BOOL)isHelperHealthy:(NSString* _Nullable * _Nullable)errorMessage;
- (BOOL)helperVersionMatchesCurrent:(NSString* _Nullable * _Nullable)errorMessage;
- (BOOL)ensureHelperInstalledInteractive:(BOOL)force;
- (BOOL)installHelperBinary:(NSString* _Nullable * _Nullable)errorMessage;
- (void)presentHelperFailureAlert:(NSString*)message;

// Core binary & capabilities
- (NSString*)resolvedXrayBinaryPath;
- (BOOL)isUsingCustomCoreBinary;
- (NSString*)customCoreDirectoryPath;
- (NSString*)coreVersionLine;
- (NSString*)coreSemanticVersion;
- (BOOL)isCoreXray;
- (BOOL)coreSupportsNativeTun;
- (BOOL)coreRejectsTLSAllowInsecure;
- (BOOL)coreRejectsLegacyOutboundNesting;
- (BOOL)testConfigurationData:(NSData*)configData output:(NSString* _Nullable * _Nullable)output;
- (NSMutableDictionary*)normalizeRuntimeOutbound:(NSDictionary*)outbound;

// Local PAC & config preview server
- (void)startLocalWebServer;
- (void)updateWebServerWithSocksPort:(NSInteger)socksPort
                            httpPort:(NSInteger)httpPort
                         pacFileName:(NSString*)pacFileName
                   previewConfigData:(nullable NSData*)previewConfigData;
- (NSArray<NSString*>*)availablePacFiles;
- (NSString*)pacDirectoryPath;
- (NSString*)pacFilePathForName:(NSString*)pacFileName;
- (void)revealPacFileInFinder:(NSString*)pacFileName;
- (BOOL)resetPacFileToDefault:(NSString*)pacFileName error:(NSString* _Nullable * _Nullable)errorMessage;

// Runtime lifecycle
- (void)applyRuntimeWithEnabled:(BOOL)enabled
                           mode:(VXProxyMode)mode
               useNativeXrayTun:(BOOL)useNativeXrayTun
             restoreSystemProxy:(BOOL)restoreOnStop
                      socksPort:(NSInteger)socksPort
                       httpPort:(NSInteger)httpPort
                       logLevel:(NSString*)logLevel
          serverHostsForTunSync:(NSArray<NSString*>*)serverHosts
             configDataProvider:(NSData* _Nullable (^)(NSString* _Nullable allocatedTunInterfaceName))configDataProvider;
- (void)stopCoreOnly;
- (void)performTerminationCleanupWithRestoreSystemProxy:(BOOL)restoreSystemProxy;
- (void)reconcileWakeIfNeeded;

// TUN & diagnostics
- (NSString*)availableUtunName;
- (nullable NSDictionary*)currentTunStatus;
- (NSString*)tunStatusSummary;
- (void)probeTunStatus;

// Logs
- (NSString*)readLogFileNamed:(NSString*)fileName maxBytes:(NSUInteger)maxBytes;
- (void)clearLogs;
- (void)appendCoreLogLine:(NSString*)line;

@end

NS_ASSUME_NONNULL_END
