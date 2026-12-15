// CustomNotis fake call helper. SpringBoard keeps one signed copy per app: code signing identifier =
// the app's bundle id, entitlements = the app's application-identifier/team-identifier, so callservicesd
// files the CallKit call under that app (its name on the call screen, its own ringtone, CustomNotis call sound).
// usage: cnfakecall <bundle id> <caller name> <video 0|1> <delay seconds>   (delay -1 = only register the
// provider configuration, no call: puts the app's own CallKit ringtone entry back after a change)
// Calls are not written to Recents. Unanswered calls end after 30 s, answered ones when you hang up (max 15 min).
#import <Foundation/Foundation.h>
#import <CallKit/CallKit.h>

@interface CNCall : NSObject <CXProviderDelegate>
@property (strong) CXProvider *provider;
@property (strong) NSUUID *uuid;
@property BOOL answered;
@end

static void finish(int code) {
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ exit(code); });
}

@implementation CNCall
- (void)providerDidReset:(CXProvider *)provider { printf("reset\n"); finish(0); }
- (void)provider:(CXProvider *)provider performAnswerCallAction:(CXAnswerCallAction *)action {
	self.answered = YES;
	[action fulfill];
	printf("answered\n");
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(15 * 60 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
		[provider reportCallWithUUID:self.uuid endedAtDate:nil reason:CXCallEndedReasonRemoteEnded];
		finish(0);
	});
}
- (void)provider:(CXProvider *)provider performEndCallAction:(CXEndCallAction *)action {
	[action fulfill];
	printf("ended by user\n");
	finish(0);
}
- (void)provider:(CXProvider *)provider performSetHeldCallAction:(CXSetHeldCallAction *)action { [action fulfill]; }
- (void)provider:(CXProvider *)provider performSetMutedCallAction:(CXSetMutedCallAction *)action { [action fulfill]; }
@end

int main(int argc, char **argv) {
	@autoreleasepool {
		setvbuf(stdout, NULL, _IONBF, 0);
		if (argc < 5) { fprintf(stderr, "usage: %s bundleid name video delay\n", argv[0]); return 1; }
		NSString *name = [NSString stringWithUTF8String:argv[2]];
		BOOL video = atoi(argv[3]) != 0;
		double delay = atof(argv[4]);
		if (delay > 0) [NSThread sleepForTimeInterval:MIN(delay, 120)];
		BOOL registerOnly = delay < 0;

		CXProviderConfiguration *cfg = [[CXProviderConfiguration alloc] init];
		cfg.supportsVideo = video;
		cfg.maximumCallGroups = 1;
		cfg.maximumCallsPerCallGroup = 1;
		cfg.supportedHandleTypes = [NSSet setWithObject:@(CXHandleTypeGeneric)];
		cfg.includesCallsInRecents = NO;
		// the app's own ring, copied next to this helper by SpringBoard (main bundle = this folder)
		NSString *dir = [[NSString stringWithUTF8String:argv[0]] stringByDeletingLastPathComponent];
		NSSet *audio = [NSSet setWithObjects:@"caf", @"mp3", @"m4a", @"wav", @"aiff", @"aif", @"m4r", nil];
		for (NSString *f in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:NULL])
			if ([audio containsObject:f.pathExtension.lowercaseString]) cfg.ringtoneSound = f; // the app's registered ring, same name

		CNCall *call = [CNCall new];
		call.uuid = [NSUUID UUID];
		call.provider = [[CXProvider alloc] initWithConfiguration:cfg];
		[call.provider setDelegate:call queue:nil];
		if (registerOnly) {
			printf("registered%s%s\n", cfg.ringtoneSound ? " with " : " without ringtone", cfg.ringtoneSound ? cfg.ringtoneSound.UTF8String : "");
			dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ exit(0); });
			dispatch_main();
		}

		CXCallUpdate *u = [[CXCallUpdate alloc] init];
		u.remoteHandle = [[CXHandle alloc] initWithType:CXHandleTypeGeneric value:name];
		u.localizedCallerName = name;
		u.hasVideo = video;
		u.supportsHolding = NO;
		u.supportsGrouping = NO;
		u.supportsUngrouping = NO;
		u.supportsDTMF = NO;
		[call.provider reportNewIncomingCallWithUUID:call.uuid update:u completion:^(NSError *error) {
			if (error) { printf("report failed: %s\n", error.description.UTF8String); finish(2); return; }
			printf("ringing\n");
			dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(30 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
				if (call.answered) return;
				[call.provider reportCallWithUUID:call.uuid endedAtDate:nil reason:CXCallEndedReasonUnanswered];
				printf("unanswered\n");
				finish(0);
			});
		}];
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(16 * 60 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ exit(0); });
		dispatch_main();
	}
}
