// CustomNotis — SpringBoard part.
// Per-app notification sound, time frame, mute bypass, DND while an app is open, vibration,
// LED flash, "sound only when locked"; blocked words/contacts; fake notifications
// (volume up then quickly volume down); snooze in the Options menu; Options button removal.
//
// Runtime style (no compiled classes, no @"" literals, no ObjC messages to own block literals):
// the on-device toolchain does not sign ObjC isa pointers for arm64e.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AudioToolbox/AudioToolbox.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <Block.h>
#include <notify.h>
#include <dlfcn.h>
#include <time.h>
#include <sys/stat.h>
#include <spawn.h>
#include <sys/wait.h>
#include <pthread.h>

#define S(s) [NSString stringWithUTF8String:(s)]
#define DOMAIN_C "com.supremeinspirit.customnotis"
#define CHANGED_C "com.supremeinspirit.customnotis/changed"
#define FAKE_C "com.supremeinspirit.customnotis/fake"
#define DATA_DIR "/var/jb/var/mobile/Library/CustomNotis"

// ---- private API declarations (declarations only, nothing is compiled into classes) ----
@interface NSObject (CNPrivate)
+ (id)applicationProxyForIdentifier:(id)i;
- (id)entitlements; - (id)bundleVersion; - (id)bundleURL;
- (id)sectionIdentifier; - (id)content; - (id)title; - (id)subtitle; - (id)message;
- (id)sound; - (void)setSound:(id)s; - (id)requestDestinations; - (void)setRequestDestinations:(id)d;
- (id)ringerControl; - (id)_accessibilityFrontMostApplication; - (id)bundleIdentifier;
- (BOOL)isUILocked; + (id)sharedInstance;
- (id)initWithType:(long long)t; - (void)setExternalToneFileURL:(id)u; - (void)setShouldIgnoreRingerSwitch:(BOOL)b;
+ (id)alertWithConfiguration:(id)c; - (void)playWithCompletionHandler:(id)h;
- (BOOL)setFlashlightLevel:(float)l withError:(id *)e; - (void)turnPowerOff; - (float)flashlightLevel;
- (void)setSectionID:(id)s; - (void)setBulletinID:(id)s; - (void)setRecordID:(id)s; - (void)setPublisherBulletinID:(id)s;
- (void)setThreadID:(id)s; - (void)setTitle:(id)s; - (void)setSubtitle:(id)s; - (void)setMessage:(id)s; - (void)setDate:(id)d;
- (void)setPublicationDate:(id)d; - (void)setDefaultAction:(id)a; - (void)setClearable:(BOOL)b; - (void)setShowsMessagePreview:(BOOL)b;
+ (id)actionWithLaunchBundleID:(id)b; - (id)initWithToneAlert:(long long)t; + (long long)bb_toneLibraryAlertTypeForSectionID:(id)s; - (void)publishBulletin:(id)b destinations:(unsigned long long)d;
- (id)request; - (void)withdrawNotificationWithRequest:(id)r; - (id)threadIdentifier;
- (id)actionProvider; - (id)identifier;
+ (id)configurationWithIdentifier:(id)i previewProvider:(id)p actionProvider:(id)a;
- (id)initWithFireDate:(id)d serviceIdentifier:(id)s target:(id)t selector:(SEL)sel userInfo:(id)u;
- (void)setDisableSystemWaking:(BOOL)b; - (void)scheduleInRunLoop:(id)rl; - (id)userInfo;
@end

extern void AudioServicesPlaySystemSoundWithVibration(SystemSoundID, id, NSDictionary *);

static void (*hookMessage)(Class cls, SEL selector, IMP replacement, IMP *original);

// ---- log (only while DATA_DIR/debug exists) ----
static void cnlog(NSString *fmt, ...) {
	static int on = -1;
	if (on < 0) on = access(DATA_DIR "/debug", F_OK) == 0;
	if (!on) return;
	va_list ap; va_start(ap, fmt);
	NSString *line = [[[NSString alloc] initWithFormat:fmt arguments:ap] autorelease];
	va_end(ap);
	FILE *f = fopen(DATA_DIR "/cn.log", "a");
	if (!f) return;
	time_t t = time(NULL); struct tm tm; localtime_r(&t, &tm);
	fprintf(f, "%02d:%02d:%02d %s\n", tm.tm_hour, tm.tm_min, tm.tm_sec, [line UTF8String]);
	fclose(f);
}

// ---- prefs ----
static NSDictionary *gPrefs;

static void loadPrefs(void) {
	CFStringRef domain = (CFStringRef)S(DOMAIN_C);
	CFPreferencesAppSynchronize(domain);
	CFArrayRef keys = CFPreferencesCopyKeyList(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
	NSDictionary *d = nil;
	if (keys) {
		d = (NSDictionary *)CFPreferencesCopyMultiple(keys, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
		CFRelease(keys);
	}
	NSDictionary *old = gPrefs;
	gPrefs = d ? d : [[NSDictionary alloc] init];
	[old release];
}

static id pref(NSString *key) { return [gPrefs objectForKey:key]; }
static BOOL prefBool(NSString *key, BOOL def) { id v = pref(key); return v ? [v boolValue] : def; }
static BOOL appBool(NSString *bid, const char *key) {
	if (!bid) return NO;
	return prefBool([NSString stringWithFormat:S("%@.%s"), bid, key], NO);
}
static id appVal(NSString *bid, const char *key) {
	if (!bid) return nil;
	return pref([NSString stringWithFormat:S("%@.%s"), bid, key]);
}
static BOOL enabled(void) { return prefBool(S("Enabled"), YES); }

// ---- state helpers ----
static BOOL ringerMuted(void) {
	id app = [objc_getClass("UIApplication") sharedApplication];
	id rc = [app respondsToSelector:@selector(ringerControl)] ? [app ringerControl] : nil;
	if (!rc) return NO;
	Ivar iv = class_getInstanceVariable(object_getClass(rc), "_ringerMuted");
	if (!iv) return NO;
	return *(BOOL *)((char *)rc + ivar_getOffset(iv));
}

static BOOL deviceLocked(void) {
	id m = [objc_getClass("SBLockScreenManager") sharedInstance];
	return m ? [m isUILocked] : NO;
}

static NSString *frontmostApp(void) {
	id app = [objc_getClass("UIApplication") sharedApplication];
	if (![app respondsToSelector:@selector(_accessibilityFrontMostApplication)]) return nil;
	return [[app _accessibilityFrontMostApplication] bundleIdentifier];
}

static BOOL containsCI(NSString *hay, NSString *needle) {
	if (![hay isKindOfClass:[NSString class]] || ![needle length]) return NO;
	return [hay rangeOfString:needle options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch].location != NSNotFound;
}

static BOOL inTimeFrame(NSString *bid) {
	if (!appBool(bid, "TimeOn")) return NO;
	id s = appVal(bid, "TimeStart"), e = appVal(bid, "TimeEnd");
	int start = s ? [s intValue] : 22 * 60, end = e ? [e intValue] : 7 * 60; // same defaults as the settings pickers
	time_t t = time(NULL); struct tm tm; localtime_r(&t, &tm);
	int now = tm.tm_hour * 60 + tm.tm_min;
	if (start == end) return NO;
	if (start < end) return now >= start && now < end;
	return now >= start || now < end; // over midnight
}

// ---- vibration / flash / sound ----
static void vibrate(void) {
	NSDictionary *pattern = [NSDictionary dictionaryWithObjectsAndKeys:
		[NSArray arrayWithObjects:[NSNumber numberWithBool:YES], [NSNumber numberWithInt:350], nil], S("VibePattern"),
		[NSNumber numberWithFloat:1.0f], S("Intensity"), nil];
	AudioServicesPlaySystemSoundWithVibration(kSystemSoundID_Vibrate, nil, pattern);
}

static id gFlashlight;
static BOOL gFlashBusy;
static void flashOff(void *ctx) { [gFlashlight turnPowerOff]; if (ctx) gFlashBusy = NO; }
static void flashOn(void *ctx) { [gFlashlight setFlashlightLevel:1.0f withError:NULL]; }

static void ledFlash(int count) {
	if (count < 1) count = 1;
	if (count > 3) count = 3;
	if (!gFlashlight) {
		Class c = objc_getClass("AVFlashlight");
		if (!c) { dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", RTLD_LAZY); c = objc_getClass("AVFlashlight"); }
		if (!c) return;
		gFlashlight = [[c alloc] init];
	}
	// leave a flashlight the user switched on alone
	if (gFlashBusy || [gFlashlight flashlightLevel] > 0.0f) return;
	gFlashBusy = YES;
	for (int i = 0; i < count; i++) {
		int64_t on = (int64_t)(i * 0.30 * NSEC_PER_SEC);
		dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, on), dispatch_get_main_queue(), NULL, flashOn);
		dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, on + (int64_t)(0.12 * NSEC_PER_SEC)), dispatch_get_main_queue(),
			i == count - 1 ? (void *)1 : NULL, flashOff);
	}
}

static NSMutableArray *gAlerts; // keeps playing TLAlerts alive

static BOOL playCustomSound(NSString *path, BOOL ignoreRinger) {
	if (![path length] || access([path fileSystemRepresentation], R_OK) != 0) return NO;
	Class cfgClass = objc_getClass("TLAlertConfiguration"), alertClass = objc_getClass("TLAlert");
	if (!cfgClass || !alertClass) return NO;
	id cfg = [[cfgClass alloc] initWithType:17]; // TLAlertTypeAppNotification
	[cfg setExternalToneFileURL:[NSURL fileURLWithPath:path]];
	[cfg setShouldIgnoreRingerSwitch:ignoreRinger];
	id alert = [alertClass alertWithConfiguration:cfg];
	[cfg release];
	if (!alert) return NO;
	if (!gAlerts) gAlerts = [[NSMutableArray alloc] init];
	[gAlerts addObject:alert];
	while ([gAlerts count] > 6) [gAlerts removeObjectAtIndex:0];
	[alert playWithCompletionHandler:nil];
	return YES;
}

static id requestWithoutSound(id request) {
	if (![request respondsToSelector:@selector(mutableCopy)]) return request;
	id m = [[request mutableCopy] autorelease];
	if (![m respondsToSelector:@selector(setSound:)]) return request;
	[m setSound:nil];
	return m;
}

static BOOL isAlerting(id request) {
	id dest = [request requestDestinations];
	if (![dest respondsToSelector:@selector(containsObject:)]) return YES;
	return [dest containsObject:S("BulletinDestinationBanner")] || [dest containsObject:S("BulletinDestinationLockScreen")];
}

// ---- filtering at the dispatcher ----
static id gDispatcher;
static void (*origPost)(id, SEL, id);

static NSString *blockReason(id request, NSString *bid) {
	id content = [request respondsToSelector:@selector(content)] ? [request content] : nil;
	NSString *title = [content title], *subtitle = [content subtitle], *message = [content message];
	id words = pref(S("BlockedWords"));
	if (![words isKindOfClass:[NSArray class]]) words = nil;
	for (NSString *w in words) {
		if (![w isKindOfClass:[NSString class]]) continue;
		NSString *word = [w stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
		if (containsCI(title, word) || containsCI(subtitle, word) || containsCI(message, word))
			return [NSString stringWithFormat:S("word '%@'"), word];
	}
	id contacts = pref(S("BlockedContacts"));
	if (![contacts isKindOfClass:[NSArray class]]) contacts = nil;
	for (NSString *c in contacts) {
		if (![c isKindOfClass:[NSString class]]) continue;
		NSString *name = [c stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
		if (containsCI(title, name) || containsCI(subtitle, name))
			return [NSString stringWithFormat:S("contact '%@'"), name];
	}
	if (inTimeFrame(bid)) return S("time frame");
	return nil;
}

static id gLastAlert; // for the debug snooze trigger
static void hookPost(id self, SEL _cmd, id request) {
	gDispatcher = self;
	@try {
		if (enabled() && request) {
			NSString *bid = [request sectionIdentifier];
			NSString *reason = blockReason(request, bid);
			if (reason) {
				cnlog(S("blocked %@ (%@)"), bid, reason);
				return;
			}
			NSString *front = frontmostApp();
			if (front && ![front isEqualToString:bid] && appBool(front, "DND")) {
				// another app's DND mode: no banner, no sound, but keep it in the notification centre
				id m = [[request mutableCopy] autorelease];
				NSMutableSet *dest = [[[m requestDestinations] mutableCopy] autorelease];
				[dest removeObject:S("BulletinDestinationBanner")];
				[m setRequestDestinations:dest];
				[m setSound:nil];
				cnlog(S("quiet %@ (DND of %@)"), bid, front);
				origPost(self, _cmd, m);
				return;
			}
			if (isAlerting(request)) {
				BOOL muted = ringerMuted();
				if ((muted && appBool(bid, "VibSilent")) || (!muted && appBool(bid, "VibRing"))) vibrate();
				if (appBool(bid, "Flash")) {
					id n = appVal(bid, "FlashCount");
					ledFlash(n ? [n intValue] : 1);
				}
			}
			if (isAlerting(request)) cnlog(S("alert %@ sound=%d"), bid, [request sound] != nil);
			if (isAlerting(request)) { [gLastAlert release]; gLastAlert = [request retain]; }
		}
	} @catch (NSException *e) {
		cnlog(S("post exception %@"), e);
	}
	origPost(self, _cmd, request);
}

// ---- sound playback ----
static void (*origPlaySound)(id, SEL, id, id, id);

static void hookPlaySound(id self, SEL _cmd, id request, id destination, id completion) {
	@try {
		if (enabled() && request) {
			NSString *bid = [request sectionIdentifier];
			if (appBool(bid, "LockedOnly") && !deviceLocked()) {
				cnlog(S("sound off for %@ (unlocked)"), bid);
				request = requestWithoutSound(request);
			} else if (appBool(bid, "SoundOn")) {
				NSString *path = appVal(bid, "Sound");
				BOOL bypass = appBool(bid, "Bypass");
				if (playCustomSound(path, bypass)) {
					cnlog(S("custom sound %@ for %@ bypass=%d"), [path lastPathComponent], bid, bypass);
					request = requestWithoutSound(request);
				} else cnlog(S("custom sound missing for %@: %@"), bid, path);
			}
		}
	} @catch (NSException *e) {
		cnlog(S("sound exception %@"), e);
	}
	origPlaySound(self, _cmd, request, destination, completion);
}

// ---- BBServer + fake notifications ----
static id gServer;
static dispatch_queue_t gServerQueue;
static id (*origServerInit)(id, SEL, id);
static id (*origServerInitFull)(id, SEL, id, id, id, id, id, id, id);

static id hookServerInit(id self, SEL _cmd, id queue) {
	self = origServerInit(self, _cmd, queue);
	if (self && !gServer) { gServer = self; gServerQueue = (dispatch_queue_t)queue; if (queue) dispatch_retain(gServerQueue); }
	return self;
}
static id hookServerInitFull(id self, SEL _cmd, id q, id a, id b, id c, id d, id e, id f) {
	self = origServerInitFull(self, _cmd, q, a, b, c, d, e, f);
	if (self && !gServer) { gServer = self; gServerQueue = (dispatch_queue_t)q; if (q) dispatch_retain(gServerQueue); }
	return self;
}

static void publishBulletin(NSString *bid, NSString *title, NSString *subtitle, NSString *message, NSString *thread) {
	Class bc = objc_getClass("BBBulletin");
	if (!gServer || !gServerQueue || !bc || ![bid length]) { cnlog(S("cannot publish (server %p)"), gServer); return; }
	id b = [[bc alloc] init];
	NSString *uuid = [[NSUUID UUID] UUIDString];
	[b setSectionID:bid];
	[b setBulletinID:uuid]; [b setRecordID:uuid]; [b setPublisherBulletinID:uuid];
	if ([thread length]) [b setThreadID:thread];
	[b setTitle:title ? title : S("")];
	if ([subtitle length]) [b setSubtitle:subtitle];
	[b setMessage:message ? message : S("")];
	NSDate *now = [NSDate date];
	[b setDate:now]; [b setPublicationDate:now];
	[b setClearable:YES];
	[b setShowsMessagePreview:YES];
	Class soundClass = objc_getClass("BBSound");
	if (soundClass) {
		long long type = [objc_getClass("TLAlert") bb_toneLibraryAlertTypeForSectionID:bid];
		id sound = [[soundClass alloc] initWithToneAlert:type > 0 ? type : 17];
		[b setSound:sound];
		[sound release];
	}
	id action = [objc_getClass("BBAction") actionWithLaunchBundleID:bid];
	if (action) [b setDefaultAction:action];
	id server = gServer;
	dispatch_async(gServerQueue, ^{
		[server publishBulletin:b destinations:15];
		[b release];
	});
	cnlog(S("published bulletin for %@: %@ / %@"), bid, title, message);
}

static void postFake(void) {
	loadPrefs();
	if (!prefBool(S("FakeOn"), NO)) return;
	NSString *bid = pref(S("FakeApp"));
	if (![bid isKindOfClass:[NSString class]] || ![bid length]) bid = S("com.apple.MobileSMS");
	publishBulletin(bid, pref(S("FakeSender")), nil, pref(S("FakeMessage")), nil);
}

// ---- fake calls ----
// cnfakecall reports a real CallKit call. callservicesd files it under the app whose identity the helper
// carries, so every app gets its own copy: signing identifier = bundle id, entitlements = the app's
// application-identifier + team-identifier, plus the app's own ring file (if the bundle has one).
#define CALL_HELPER_C "/var/jb/usr/libexec/customnotis/cnfakecall"
static int runWait(const char *path, char *const argv[]) {
	pid_t pid;
	extern char **environ;
	if (posix_spawn(&pid, path, NULL, NULL, argv, environ) != 0) return -1;
	int st = 0;
	waitpid(pid, &st, 0);
	return WIFEXITED(st) ? WEXITSTATUS(st) : -1;
}
static void *reapChild(void *p) { int st; waitpid((pid_t)(intptr_t)p, &st, 0); return NULL; }

static NSString *prepareCallHelper(NSString *bid) {
	NSFileManager *fm = [NSFileManager defaultManager];
	Class lsp = objc_getClass("LSApplicationProxy");
	id proxy = lsp ? [lsp applicationProxyForIdentifier:bid] : nil;
	NSDictionary *ents = [proxy respondsToSelector:@selector(entitlements)] ? [proxy entitlements] : nil;
	NSString *appID = [ents objectForKey:S("application-identifier")];
	if (![appID isKindOfClass:[NSString class]]) { cnlog(S("fake call: no application-identifier for %@"), bid); return nil; }
	NSString *dir = [[S(DATA_DIR) stringByAppendingPathComponent:S("fakecall")] stringByAppendingPathComponent:bid];
	NSString *helper = [dir stringByAppendingPathComponent:S("cnfakecall")];
	NSString *stamp = [NSString stringWithFormat:S("%@|%@|%@"), appID, [proxy respondsToSelector:@selector(bundleVersion)] ? [proxy bundleVersion] : S(""),
		[[fm attributesOfItemAtPath:S(CALL_HELPER_C) error:NULL] fileModificationDate]];
	NSString *stampPath = [dir stringByAppendingPathComponent:S("stamp")];
	if ([fm isExecutableFileAtPath:helper] && [[NSString stringWithContentsOfFile:stampPath encoding:NSUTF8StringEncoding error:NULL] isEqualToString:stamp])
		return helper;
	[fm removeItemAtPath:dir error:NULL];
	[fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
	if (![fm copyItemAtPath:S(CALL_HELPER_C) toPath:helper error:NULL]) { cnlog(S("fake call: helper missing")); return nil; }
	NSMutableDictionary *e = [NSMutableDictionary dictionaryWithObject:appID forKey:S("application-identifier")];
	id team = [ents objectForKey:S("com.apple.developer.team-identifier")];
	if ([team isKindOfClass:[NSString class]]) [e setObject:team forKey:S("com.apple.developer.team-identifier")];
	NSString *entPath = [dir stringByAppendingPathComponent:S("ent.plist")];
	[e writeToFile:entPath atomically:YES];
	char sArg[1100], iArg[600];
	snprintf(sArg, sizeof sArg, "-S%s", [entPath fileSystemRepresentation]);
	snprintf(iArg, sizeof iArg, "-I%s", [bid UTF8String]);
	char *argv[] = {"ldid", sArg, iArg, (char *)[helper fileSystemRepresentation], NULL};
	int rc = runWait("/var/jb/usr/bin/ldid", argv);
	if (rc != 0) { cnlog(S("fake call: ldid failed %d"), rc); return nil; }
	[stamp writeToFile:stampPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	return helper;
}

#include "shared/ringpick.h"

static void syncCallRing(NSString *bid, NSString *helper) {
	NSFileManager *fm = [NSFileManager defaultManager];
	NSString *dir = [helper stringByDeletingLastPathComponent];
	Class lsp = objc_getClass("LSApplicationProxy");
	NSString *bundle = [[[lsp applicationProxyForIdentifier:bid] bundleURL] path];
	NSSet *ext = [NSSet setWithObjects:S("caf"), S("mp3"), S("m4a"), S("wav"), S("aiff"), S("aif"), S("m4r"), nil];
	NSString *pick = nil;
	// your Custom Call Sound for this app wins (Customize Apps → app → Custom Call Sound)
	NSString *custom = appBool(bid, "CallSoundOn") ? appVal(bid, "CallSound") : nil;
	if ([custom isKindOfClass:[NSString class]] && [fm isReadableFileAtPath:custom]) {
		NSString *name = [S("custom-") stringByAppendingString:[custom lastPathComponent]];
		for (NSString *f in [fm contentsOfDirectoryAtPath:dir error:NULL])
			if ([ext containsObject:[[f pathExtension] lowercaseString]] && ![f isEqualToString:name]) [fm removeItemAtPath:[dir stringByAppendingPathComponent:f] error:NULL];
		NSString *dest = [dir stringByAppendingPathComponent:name];
		[fm removeItemAtPath:dest error:NULL];
		[fm copyItemAtPath:custom toPath:dest error:NULL];
		cnlog(S("fake call: %@ ring %@ (Custom Call Sound)"), bid, [custom lastPathComponent]);
		return;
	}
	pick = appRingFile(bid, bundle);
	for (NSString *f in [fm contentsOfDirectoryAtPath:dir error:NULL])
		if ([ext containsObject:[[f pathExtension] lowercaseString]] && ![f isEqualToString:pick]) [fm removeItemAtPath:[dir stringByAppendingPathComponent:f] error:NULL];
	if (pick && ![fm fileExistsAtPath:[dir stringByAppendingPathComponent:pick]])
		[fm copyItemAtPath:[bundle stringByAppendingPathComponent:pick] toPath:[dir stringByAppendingPathComponent:pick] error:NULL];
	cnlog(S("fake call: %@ ring %@"), bid, pick ? pick : S("iOS ringtone (no ring file in the app)"));
}

static void startFakeCall(void *ctx) {
	@autoreleasepool {
		loadPrefs();
		NSString *bid = pref(S("FakeCallApp"));
		if (![bid isKindOfClass:[NSString class]] || ![bid length]) { cnlog(S("fake call: no app chosen")); return; }
		NSString *name = pref(S("FakeCallName"));
		if (![name isKindOfClass:[NSString class]] || ![name length]) name = S("Unknown");
		int video = prefBool(S("FakeCallVideo"), NO) ? 1 : 0;
		id d = pref(S("FakeCallDelay"));
		int delay = [d respondsToSelector:@selector(intValue)] ? [d intValue] : 0;
		NSString *helper = prepareCallHelper(bid);
		if (!helper) return;
		syncCallRing(bid, helper);
		char v[4], dl[16];
		snprintf(v, sizeof v, "%d", video); snprintf(dl, sizeof dl, "%d", delay);
		char *argv[] = {(char *)[helper fileSystemRepresentation], (char *)[bid UTF8String], (char *)[name UTF8String], v, dl, NULL};
		pid_t pid;
		extern char **environ;
		int rc = posix_spawn(&pid, argv[0], NULL, NULL, argv, environ);
		cnlog(S("fake call %@ '%@' video=%d delay=%d spawn=%d"), bid, name, video, delay, rc);
		if (rc == 0) { pthread_t t; if (pthread_create(&t, NULL, reapChild, (void *)(intptr_t)pid) == 0) pthread_detach(t); }
	}
}
static void requestFakeCall(void) {
	static CFAbsoluteTime last;
	CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
	if (now - last < 3) return; // one call per tap / trigger
	last = now;
	dispatch_async_f(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), NULL, startFakeCall);
}

// volume up → quickly down = fake notification; volume down → quickly up = fake call (0.6 s)
static CFAbsoluteTime gLastUp, gLastDown;
static void (*origIncrease)(id, SEL);
static void (*origDecrease)(id, SEL);
static void hookIncrease(id self, SEL _cmd) {
	CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
	BOOL trigger = gLastDown > 0 && now - gLastDown < 0.6 && enabled() && prefBool(S("FakeCallOn"), NO);
	gLastDown = 0;
	gLastUp = trigger ? 0 : now;
	origIncrease(self, _cmd);
	if (trigger) requestFakeCall();
}
static void hookDecrease(id self, SEL _cmd) {
	CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
	BOOL trigger = gLastUp > 0 && now - gLastUp < 0.6 && enabled() && prefBool(S("FakeOn"), NO);
	gLastUp = 0;
	gLastDown = trigger ? 0 : now;
	origDecrease(self, _cmd);
	if (trigger) postFake();
}

// ---- snooze ----
static id gTimerTarget;
static NSMutableArray *gTimers;

static NSString *snoozeFile(void) { return S(DATA_DIR "/snoozed.plist"); }

static NSMutableArray *loadSnoozed(void) {
	NSArray *a = [NSArray arrayWithContentsOfFile:snoozeFile()];
	return a ? [[a mutableCopy] autorelease] : [NSMutableArray array];
}
static void saveSnoozed(NSArray *a) {
	mkdir(DATA_DIR, 0755);
	[a writeToFile:snoozeFile() atomically:YES];
}

static void scheduleSnooze(NSDictionary *entry);

static void snoozeFired(id self, SEL _cmd, id timer) {
	NSDictionary *entry = [timer userInfo];
	if (![entry isKindOfClass:[NSDictionary class]]) return;
	NSMutableArray *all = loadSnoozed();
	NSUInteger before = [all count];
	[all removeObject:entry];
	if ([all count] != before) saveSnoozed(all);
	if (gTimers) [gTimers removeObject:timer];
	cnlog(S("snooze over for %@"), [entry objectForKey:S("bid")]);
	publishBulletin([entry objectForKey:S("bid")], [entry objectForKey:S("title")], [entry objectForKey:S("subtitle")],
		[entry objectForKey:S("message")], [entry objectForKey:S("thread")]);
}

static void ensureTimerTarget(void) {
	if (gTimerTarget) return;
	Class cls = objc_getClass("CNSnoozeTarget");
	if (!cls) {
		cls = objc_allocateClassPair([NSObject class], "CNSnoozeTarget", 0);
		class_addMethod(cls, sel_registerName("snoozeFired:"), (IMP)snoozeFired, "v24@0:8@16");
		objc_registerClassPair(cls);
	}
	gTimerTarget = [[cls alloc] init];
	gTimers = [[NSMutableArray alloc] init];
}

static void scheduleSnooze(NSDictionary *entry) {
	ensureTimerTarget();
	NSDate *date = [entry objectForKey:S("date")];
	if (![date isKindOfClass:[NSDate class]]) return;
	if ([date timeIntervalSinceNow] < 1) date = [NSDate dateWithTimeIntervalSinceNow:1];
	Class tc = objc_getClass("PCSimpleTimer");
	if (!tc) {
		dlopen("/System/Library/PrivateFrameworks/PersistentConnection.framework/PersistentConnection", RTLD_LAZY);
		tc = objc_getClass("PCSimpleTimer");
	}
	if (tc) {
		id t = [[tc alloc] initWithFireDate:date serviceIdentifier:S("com.supremeinspirit.customnotis.snooze")
			target:gTimerTarget selector:sel_registerName("snoozeFired:") userInfo:entry];
		[t setDisableSystemWaking:NO];
		[t scheduleInRunLoop:[NSRunLoop mainRunLoop]];
		[gTimers addObject:t];
		[t release];
	} else {
		NSTimer *t = [NSTimer timerWithTimeInterval:[date timeIntervalSinceNow] target:gTimerTarget
			selector:sel_registerName("snoozeFired:") userInfo:entry repeats:NO];
		[[NSRunLoop mainRunLoop] addTimer:t forMode:NSRunLoopCommonModes];
	}
}

static void snoozeRequest(id request, NSTimeInterval seconds) {
	id content = [request content];
	NSMutableDictionary *entry = [NSMutableDictionary dictionary];
	NSString *bid = [request sectionIdentifier];
	if (!bid) return;
	[entry setObject:bid forKey:S("bid")];
	if ([content title]) [entry setObject:[content title] forKey:S("title")];
	if ([content subtitle]) [entry setObject:[content subtitle] forKey:S("subtitle")];
	if ([content message]) [entry setObject:[content message] forKey:S("message")];
	id thread = [request respondsToSelector:@selector(threadIdentifier)] ? [request threadIdentifier] : nil;
	if ([thread isKindOfClass:[NSString class]]) [entry setObject:thread forKey:S("thread")];
	[entry setObject:[NSDate dateWithTimeIntervalSinceNow:seconds] forKey:S("date")];
	NSMutableArray *all = loadSnoozed();
	[all addObject:entry];
	saveSnoozed(all);
	scheduleSnooze(entry);
	if (gDispatcher) [gDispatcher withdrawNotificationWithRequest:request];
	cnlog(S("snoozed %@ for %.0f s"), bid, seconds);
}

static void rescheduleStoredSnoozes(void *ctx) {
	for (NSDictionary *e in loadSnoozed()) scheduleSnooze(e);
}

static NSTimeInterval secondsUntilTomorrowMorning(void) {
	NSCalendar *cal = [NSCalendar currentCalendar];
	NSDate *tomorrow = [cal dateByAddingUnit:NSCalendarUnitDay value:1 toDate:[NSDate date] options:0];
	NSDate *morning = [cal dateBySettingHour:8 minute:0 second:0 ofDate:tomorrow options:0];
	return morning ? [morning timeIntervalSinceNow] : 12 * 3600;
}

static id buildSnoozeMenu(id request) {
	struct { const char *title; double seconds; } items[] = {
		{"15 minutes", 15 * 60}, {"30 minutes", 30 * 60}, {"1 hour", 3600}, {"2 hours", 7200},
		{"4 hours", 4 * 3600}, {"8 hours", 8 * 3600}, {"Tomorrow morning", -1},
	};
	NSMutableArray *actions = [NSMutableArray array];
	for (unsigned i = 0; i < sizeof items / sizeof *items; i++) {
		double secs = items[i].seconds;
		id req = request;
		void (^handler)(id) = ^(id action) {
			snoozeRequest(req, secs > 0 ? secs : secondsUntilTomorrowMorning());
		};
		void (^heap)(id) = Block_copy(handler);
		UIAction *a = [UIAction actionWithTitle:S(items[i].title) image:nil identifier:nil handler:(id)heap];
		Block_release(heap);
		if (a) [actions addObject:a];
	}
	return [UIMenu menuWithTitle:S("Snooze") image:[UIImage systemImageNamed:S("moon.zzz")] identifier:nil
		options:0 children:actions];
}

static id (*origMenuConfig)(id, SEL, id, CGPoint);
static id hookMenuConfig(id self, SEL _cmd, id interaction, CGPoint location) {
	id config = origMenuConfig(self, _cmd, interaction, location);
	@try {
		if (!config || !enabled() || !prefBool(S("Snooze"), YES)) return config;
		id request = [self respondsToSelector:@selector(request)] ? [self request] : nil;
		if (!request) return config;
		id origProvider = [config actionProvider];
		if (origProvider) origProvider = [[origProvider retain] autorelease];
		id keepProvider = origProvider ? (id)Block_copy((void *)origProvider) : nil;
		id req = [request retain];
		UIMenu *(^provider)(NSArray *) = ^UIMenu *(NSArray *suggested) {
			UIMenu *menu = nil;
			if (keepProvider) menu = ((UIMenu *(^)(NSArray *))keepProvider)(suggested);
			NSMutableArray *kids = menu ? [[[menu children] mutableCopy] autorelease] : [NSMutableArray array];
			id snooze = buildSnoozeMenu(req);
			if (snooze) [kids insertObject:snooze atIndex:0];
			if (menu) return [menu menuByReplacingChildren:kids];
			return [UIMenu menuWithTitle:S("") children:kids];
		};
		void *heap = Block_copy((void *)provider);
		id newConfig = [UIContextMenuConfiguration configurationWithIdentifier:[config identifier] previewProvider:nil
			actionProvider:(id)heap];
		Block_release(heap);
		if (newConfig) return newConfig;
	} @catch (NSException *e) {
		cnlog(S("menu exception %@"), e);
	}
	return config;
}

// ---- remove the Options button from the swipe actions ----
static id (*origSwipeActions)(id, SEL, id, unsigned long long);
static BOOL isOptionsAction(id a) {
	NSString *ident = [a respondsToSelector:@selector(identifier)] ? [a identifier] : nil;
	NSString *title = [a respondsToSelector:@selector(title)] ? [a title] : nil;
	if ([ident isKindOfClass:[NSString class]] && containsCI(ident, S("option"))) return YES;
	if ([title isKindOfClass:[NSString class]] && (containsCI(title, S("option")) || containsCI(title, S("Optionen")))) return YES;
	return NO;
}
static id hookSwipeActions(id self, SEL _cmd, id interaction, unsigned long long location) {
	id actions = origSwipeActions(self, _cmd, interaction, location);
	@try {
		static int logged;
		if (logged < 3 && [actions isKindOfClass:[NSArray class]]) {
			logged++;
			for (id a in actions)
				cnlog(S("swipe action %s id=%@ title=%@"), class_getName(object_getClass(a)),
					[a respondsToSelector:@selector(identifier)] ? [a identifier] : nil,
					[a respondsToSelector:@selector(title)] ? [a title] : nil);
		}
		if (enabled() && prefBool(S("RemoveOption"), NO) && [actions isKindOfClass:[NSArray class]]) {
			NSMutableArray *kept = [NSMutableArray array];
			for (id a in actions) if (!isOptionsAction(a)) [kept addObject:a];
			return kept;
		}
	} @catch (NSException *e) {
		cnlog(S("swipe exception %@"), e);
	}
	return actions;
}

// ---- setup ----
static void hook(const char *cls, const char *sel, IMP imp, IMP *orig) {
	Class c = objc_getClass(cls);
	SEL s = sel_registerName(sel);
	if (!c || !class_getInstanceMethod(c, s)) { cnlog(S("missing %s %s"), cls, sel); return; }
	hookMessage(c, s, imp, orig);
}

static void prefsChanged(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef u) { loadPrefs(); }
static void snoozeTestRequested(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef u) {
	if (gLastAlert) snoozeRequest(gLastAlert, 60);
}
static void fakeCallRequested(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef u) { requestFakeCall(); }
static void prepOnly(void *ctx) {
	@autoreleasepool { loadPrefs(); NSString *bid = pref(S("FakeCallApp")); NSString *h = [bid isKindOfClass:[NSString class]] ? prepareCallHelper(bid) : nil; if (h) syncCallRing(bid, h); cnlog(S("prep %@ -> %@"), bid, h); }
}
static void fakeCallPrepRequested(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef u) {
	dispatch_async_f(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), NULL, prepOnly); // debug: prepare without calling
}
static void fakeRequested(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef u) {
	dispatch_async_f(dispatch_get_main_queue(), NULL, (dispatch_function_t)postFake);
}

__attribute__((constructor)) static void init(void) {
	if (access(DATA_DIR "/disabled", F_OK) == 0) return;
	hookMessage = dlsym(RTLD_DEFAULT, "MSHookMessageEx");
	if (!hookMessage) {
		void *h = dlopen("/var/jb/usr/lib/libsubstrate.dylib", RTLD_LAZY);
		if (h) hookMessage = dlsym(h, "MSHookMessageEx");
	}
	if (!hookMessage) return;
	@autoreleasepool {
		loadPrefs();
		dlopen("/System/Library/PrivateFrameworks/ToneLibrary.framework/ToneLibrary", RTLD_LAZY);
		hook("NCNotificationDispatcher", "postNotificationWithRequest:", (IMP)hookPost, (IMP *)&origPost);
		hook("SBNCSoundController", "_playSoundForNotificationRequest:presentingDestination:completion:", (IMP)hookPlaySound, (IMP *)&origPlaySound);
		hook("BBServer", "initWithQueue:", (IMP)hookServerInit, (IMP *)&origServerInit);
		hook("BBServer", "initWithQueue:dataProviderManager:syncService:dismissalSyncCache:observerListener:conduitListener:settingsListener:",
			(IMP)hookServerInitFull, (IMP *)&origServerInitFull);
		hook("SBVolumeControl", "increaseVolume", (IMP)hookIncrease, (IMP *)&origIncrease);
		hook("SBVolumeControl", "decreaseVolume", (IMP)hookDecrease, (IMP *)&origDecrease);
		hook("NCNotificationOptionsMenu", "contextMenuInteraction:configurationForMenuAtLocation:", (IMP)hookMenuConfig, (IMP *)&origMenuConfig);
		hook("NCNotificationListCell", "swipeInteraction:actionsToRevealFromLayoutLocation:", (IMP)hookSwipeActions, (IMP *)&origSwipeActions);
		CFNotificationCenterRef darwin = CFNotificationCenterGetDarwinNotifyCenter();
		CFNotificationCenterAddObserver(darwin, NULL, prefsChanged, (CFStringRef)S(CHANGED_C), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
		CFNotificationCenterAddObserver(darwin, NULL, fakeRequested, (CFStringRef)S(FAKE_C), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
		CFNotificationCenterAddObserver(darwin, NULL, fakeCallPrepRequested, (CFStringRef)S("com.supremeinspirit.customnotis/fakecallprep"), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
		CFNotificationCenterAddObserver(darwin, NULL, fakeCallRequested, (CFStringRef)S("com.supremeinspirit.customnotis/fakecall"), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
		CFNotificationCenterAddObserver(darwin, NULL, snoozeTestRequested, (CFStringRef)S("com.supremeinspirit.customnotis/snoozetest"), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
		// snoozes stored before a respring come back once the bulletin server is up
		dispatch_after_f(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC), dispatch_get_main_queue(), NULL, rescheduleStoredSnoozes);
		cnlog(S("loaded"));
	}
}
