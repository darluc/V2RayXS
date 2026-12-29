//
//  ServerProfile.m
//  V2RayX
//
//  Copyright © 2016年 Cenmrev. All rights reserved.
//

#import "ServerProfile.h"

@implementation ServerProfile

- (ServerProfile*)init {
    self = [super init];
    if (self) {
        [self setProtocol:vmess];
        [self setAddress:@"server.cc"];
        [self setPort:10086];
        [self setUserId:@"00000000-0000-0000-0000-000000000000"];
        [self setUserEncryption:@"none"];
        [self setAlterId:0];
        [self setLevel:0];
        [self setOutboundTag:@"test server"];
        [self setFlow:none_flow];
        [self setSecurity:none_security];
        [self setNetwork:tcp];
        [self setSendThrough:@"0.0.0.0"];
        streamSettings = @{
                                  @"security": @"none",
                                  @"tlsSettings": @{
                                           @"serverName": @"server.cc",
                                           @"alpn": @[@"http/1.1"],
                                           @"allowInsecure": [NSNumber numberWithBool:NO],
                                           @"verifyPeerCertByName": @"",
                                           @"allowInsecureCiphers": [NSNumber numberWithBool:NO]
                                           },
                                    @"xtlsSettings": @{
                                           @"serverName": @"server.cc",
                                           @"alpn": @[@"http/1.1"],
                                           @"allowInsecure": [NSNumber numberWithBool:NO],
                                           @"verifyPeerCertByName": @""
                                           },
                                  @"tcpSettings": @{
                                          @"header": @{
                                                  @"type": @"none"
                                                  }
                                          },
                                  @"kcpSettings": @{
                                          @"mtu": @1350,
                                          @"tti": @20,
                                          @"uplinkCapacity": @5,
                                          @"downlinkCapacity": @20,
                                          @"congestion": [NSNumber numberWithBool:NO],
                                          @"readBufferSize": @1,
                                          @"writeBufferSize": @1
                                          },
                                  @"wsSettings": @{
                                          @"path": @"",
                                          @"headers": @{}
                                          },
                                  @"httpSettings": @{
                                          @"host": @[@""],
                                          @"path": @""
                                          },
                                  @"quicSettings": @{
                                          @"security": @"none",
                                          @"key": @"",
                                          @"header": @{ @"type": @"none" }
                                          },
                                  @"grpcSettings": @{
                                          @"multiMode": [NSNumber numberWithBool:NO],
                                          },
                                  @"httpupgradeSettings": @{
                                          @"path": @"/",
                                          @"host": @""
                                          },
                                  @"xhttpSettings": @{
                                          @"path": @"/",
                                          @"host": @"",
                                          @"mode": @"auto"
                                          },
                                  @"sockopt": @{},
                                  @"realitySettings": @{}
                                   };
         muxSettings = @{
                                @"enabled": [NSNumber numberWithBool:NO],
                                @"concurrency": @8
                                };
    }
    return self;
}

- (NSString*)description {
    return [[self outboundProfile] description];
}

+ (NSArray*)profilesFromJson:(NSDictionary*)outboundJson {
    if (![outboundJson isKindOfClass:[NSDictionary class]]) {
        return @[];
    }
    // this old: || ![outboundJson[@"protocol"] isEqualToString:@"vmess"]
    if (![outboundJson[@"protocol"] isKindOfClass:[NSString class]] || (
                                                                        ![outboundJson[@"protocol"] isEqualToString:@"vmess"] && ![outboundJson[@"protocol"] isEqualToString:@"vless"]         )) {
        return @[];
    }
    NSDictionary* settings = [outboundJson[@"settings"] isKindOfClass:[NSDictionary class]] ? outboundJson[@"settings"] : nil;
    if (settings == nil) {
        return @[];
    }
    NSMutableArray* profiles = [[NSMutableArray alloc] init];
    NSString* sendThrough = nilCoalescing(outboundJson[@"sendThrough"], @"0.0.0.0");
    if ([settings[@"vnext"] isKindOfClass:[NSArray class]]) {
        for (id candidate in settings[@"vnext"]) {
            if (![candidate isKindOfClass:[NSDictionary class]]) {
                continue;
            }
            NSDictionary* vnext = (NSDictionary*)candidate;
            if (![vnext[@"users"] isKindOfClass:[NSArray class]] || [vnext[@"users"] count] == 0) {
                continue;
            }
            if (![vnext[@"users"][0] isKindOfClass:[NSDictionary class]]) {
                continue;
            }
            NSDictionary* user = vnext[@"users"][0];
            ServerProfile* profile = [[ServerProfile alloc] init];
            profile.protocol = searchInArray(outboundJson[@"protocol"], PROTOCOL_LIST);
            profile.address = nilCoalescing(vnext[@"address"], @"127.0.0.1");
            profile.outboundTag = nilCoalescing(outboundJson[@"tag"], @"");
            profile.port = [vnext[@"port"] unsignedIntegerValue];
            profile.userId = nilCoalescing(user[@"id"], @"23ad6b10-8d1a-40f7-8ad0-e3e35cd38287");
            profile.userEncryption = nilCoalescing(user[@"encryption"], @"none");
            profile.alterId = [user[@"alterId"] unsignedIntegerValue];
            profile.level = [user[@"level"] unsignedIntegerValue];
            profile.flow = searchInArray(user[@"flow"], VLESS_FLOW_LIST);
            NSString* securityValue = user[@"security"] != nil ? user[@"security"] : settings[@"security"];
            profile.security = searchInArray(securityValue, VMESS_SECURITY_LIST);
            if ([outboundJson[@"streamSettings"] isKindOfClass:[NSDictionary class]]) {
                profile->streamSettings = outboundJson[@"streamSettings"];
                profile.network = searchInArray(outboundJson[@"streamSettings"][@"network"], NETWORK_LIST);
            }
            if ([outboundJson[@"mux"] isKindOfClass:[NSDictionary class]]) {
                profile->muxSettings = outboundJson[@"mux"];
            }
            profile.sendThrough = sendThrough;
            [profiles addObject:profile];
        }
        return profiles;
    }

    if ([settings[@"address"] isKindOfClass:[NSString class]] && (settings[@"port"] != nil || [settings[@"id"] isKindOfClass:[NSString class]])) {
        ServerProfile* profile = [[ServerProfile alloc] init];
        profile.protocol = searchInArray(outboundJson[@"protocol"], PROTOCOL_LIST);
        profile.address = nilCoalescing(settings[@"address"], @"127.0.0.1");
        profile.outboundTag = nilCoalescing(outboundJson[@"tag"], @"");
        profile.port = [settings[@"port"] unsignedIntegerValue];
        profile.userId = nilCoalescing(settings[@"id"], @"23ad6b10-8d1a-40f7-8ad0-e3e35cd38287");
        profile.userEncryption = nilCoalescing(settings[@"encryption"], @"none");
        profile.alterId = [settings[@"alterId"] unsignedIntegerValue];
        profile.level = [settings[@"level"] unsignedIntegerValue];
        profile.flow = searchInArray(settings[@"flow"], VLESS_FLOW_LIST);
        profile.security = searchInArray(settings[@"security"], VMESS_SECURITY_LIST);
        if ([outboundJson[@"streamSettings"] isKindOfClass:[NSDictionary class]]) {
            profile->streamSettings = outboundJson[@"streamSettings"];
            profile.network = searchInArray(outboundJson[@"streamSettings"][@"network"], NETWORK_LIST);
        }
        if ([outboundJson[@"mux"] isKindOfClass:[NSDictionary class]]) {
            profile->muxSettings = outboundJson[@"mux"];
        }
        profile.sendThrough = sendThrough;
        return @[profile];
    }

    return @[];
}

+ (ServerProfile* _Nullable )readFromAnOutboundDic:(NSDictionary*)outDict {
    NSArray *allProfiles = [self profilesFromJson:outDict];
    if ([allProfiles count] > 0) {
        return allProfiles[0];
    } else {
        return NULL;
    }
}

-(ServerProfile*)deepCopy {
    ServerProfile* aCopy = [[ServerProfile alloc] init];
    aCopy.protocol = self.protocol;
    aCopy.address = [NSString stringWithString:nilCoalescing(self.address, @"")];
    aCopy.port = self.port;
    aCopy.userId = [NSString stringWithString:nilCoalescing(self.userId, @"")];
    aCopy.userEncryption = [NSString stringWithString:nilCoalescing(self.userEncryption, @"none")];
    aCopy.alterId = self.alterId;
    aCopy.level = self.level;
    aCopy.outboundTag = [NSString stringWithString:nilCoalescing(self.outboundTag, @"")];
    aCopy.flow = self.flow;
    aCopy.security = self.security;
    aCopy.network = self.network;
    aCopy.sendThrough = [NSString stringWithString:nilCoalescing(self.sendThrough, @"")];
    aCopy.streamSettings = [NSKeyedUnarchiver unarchiveObjectWithData:[NSKeyedArchiver archivedDataWithRootObject:self.streamSettings]];
    aCopy.muxSettings = [NSKeyedUnarchiver unarchiveObjectWithData:[NSKeyedArchiver archivedDataWithRootObject:self.muxSettings]];
    return aCopy;
}

- (NSMutableDictionary*)outboundProfile {
    NSMutableDictionary* fullStreamSettings = normalizedStreamSettingsForXray(streamSettings);
    fullStreamSettings[@"network"] = NETWORK_LIST[network];
    NSString* trimmedAddress = address != nil ? [address stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] : @"";
    NSString* trimmedUserId = userId != nil ? [userId stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] : @"";
    NSMutableDictionary* settings = [@{
        @"address": trimmedAddress,
        @"port": [NSNumber numberWithUnsignedInteger:port],
        @"id": trimmedUserId,
        @"level": [NSNumber numberWithUnsignedInteger:level],
    } mutableCopy];
    if (protocol == vmess) {
        settings[@"security"] = VMESS_SECURITY_LIST[security];
    } else {
        NSString* flowValue = VLESS_FLOW_LIST[flow];
        if (flowValue.length > 0) {
            settings[@"flow"] = flowValue;
        }
        NSString* trimmedEncryption = [userEncryption isKindOfClass:[NSString class]] ? [userEncryption stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : @"";
        settings[@"encryption"] = trimmedEncryption.length > 0 ? trimmedEncryption : @"none";
    }

    NSMutableDictionary* result = [@{
      @"sendThrough": sendThrough,
      @"tag": nilCoalescing(outboundTag, @""),
      @"protocol": PROTOCOL_LIST[protocol],
      @"settings": settings,
      @"streamSettings": fullStreamSettings,
    } mutableCopy];

    // Only include mux when it is explicitly enabled.
    // VLESS + Reality does not support mux; omitting the entire mux block avoids
    // xray-core config validation errors for that combination.
    if ([muxSettings[@"enabled"] boolValue]) {
        result[@"mux"] = muxSettings;
    }

    return result;
}

@synthesize protocol;
@synthesize address;
@synthesize port;
@synthesize userId;
@synthesize userEncryption;
@synthesize alterId;
@synthesize level;
@synthesize outboundTag;
@synthesize flow;
@synthesize security;
@synthesize network;
@synthesize sendThrough;
@synthesize muxSettings;
@synthesize streamSettings;
@end
