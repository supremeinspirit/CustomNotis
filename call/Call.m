// CustomNotis — incoming call sound per app (loaded only into callservicesd).
// callservicesd plays the ring of CallKit apps from TUCallProvider.ringtoneSoundURL /
// sandboxExtendedRingtoneSoundURL ("From provider, using externalToneFileURL"). When the user picked
// a call sound for the provider's app, both getters return that file instead. Files under /var/jb are
// readable inside callservicesd's sandbox (checked on this device); a missing file keeps the app's own ring.
// Runtime style without @"" literals (on-device arm64e toolchain, see Tweak.m).

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <unistd.h>

#define S(s) [NSString stringWithUTF8String:(s)]
#define DOMAIN_C "com.supremeinspirit.customnotis"
#define CHANGED_C "com.supremeinspirit.customnotis/changed"
#define DATA_DIR "/var/jb/var/mobile/Library/CustomNotis"

@interface NSObject (CNCall)
- (id)bundleIdentifier;
@end

static void (*hookMessage)(Class, SEL, IMP, IMP *);
static NSDictionary *gPrefs;
static NSLock *gLock;

static void loadPrefs(void) {
	CFStringRef dom = (CFStringRef)S(DOMAIN_C);
	CFPreferencesAppSynchronize(dom);
	CFArrayRef keys = CFPreferencesCopyKeyList(dom, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
	NSDictionary *d = nil;
	if (keys) {
		d = [(id)CFPreferencesCopyMultiple(keys, dom, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) autorelease];
		CFRelease(keys);
	}
	[gLock lock];
	[gPrefs release];
	gPrefs = [d retain];
	[gLock unlock];
}

static void prefsChanged(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef u) { loadPrefs(); }

static void cnlog(NSString *fmt, ...) {
	static int debug = -1;
	if (debug < 0) debug = access(DATA_DIR "/debug", F_OK) == 0;
	if (!debug) return;
	va_list ap; va_start(ap, fmt);
	NSString *msg = [[[NSString alloc] initWithFormat:fmt arguments:ap] autorelease];
	va_end(ap);
	NSString *line = [NSString stringWithFormat:S("%@ call: %@\n"), [NSDate date], msg];
	FILE *f = fopen(DATA_DIR "/cn.log", "a");
	if (f) { fputs([line UTF8String], f); fclose(f); }
}

// the file to ring with for this provider, or nil for the app's own ring
__attribute__((unused)) static NSURL *callSoundFor(id provider) {
	NSString *bid = [provider respondsToSelector:@selector(bundleIdentifier)] ? [provider bundleIdentifier] : nil;
	if (![bid isKindOfClass:[NSString class]] || ![bid length]) return nil;
	[gLock lock];
	id on = [[[gPrefs objectForKey:[bid stringByAppendingString:S(".CallSoundOn")]] retain] autorelease];
	id path = [[[gPrefs objectForKey:[bid stringByAppendingString:S(".CallSound")]] retain] autorelease];
	[gLock unlock];
	if (![on respondsToSelector:@selector(boolValue)] || ![on boolValue]) return nil;
	if (![path isKindOfClass:[NSString class]] || access([path fileSystemRepresentation], R_OK) != 0) {
		cnlog(S("%@: call sound missing (%@)"), bid, path);
		return nil;
	}
	return [NSURL fileURLWithPath:path];
}

// DIAG: log provider getter calls (deduplicated) and every alert callservicesd builds
static id (*origRingURL)(id, SEL);
static id (*origSandboxRingURL)(id, SEL);
static void logQuery(id provider, const char *which, id result) {
	static NSString *last; static CFAbsoluteTime lastAt;
	NSString *key = [NSString stringWithFormat:S("%@ %s"), [provider bundleIdentifier], which];
	CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
	[gLock lock]; // the getters run on several queues at once
	BOOL same = [key isEqualToString:last] && now - lastAt < 0.5;
	if (!same) { [last release]; last = [key retain]; lastAt = now; }
	[gLock unlock];
	if (same) return;
	cnlog(S("query %@ = %@"), key, [result lastPathComponent]);
}
static id hookRingURL(id self, SEL _cmd) {
	id r = origRingURL(self, _cmd);
	logQuery(self, "ringtoneSoundURL", r);
	return r;
}
static id hookSandboxRingURL(id self, SEL _cmd) {
	id r = origSandboxRingURL(self, _cmd);
	logQuery(self, "sandboxExtendedRingtoneSoundURL", r);
	return r;
}

@interface NSObject (CNTL)
- (long long)type; - (id)topic; - (id)toneIdentifier; - (id)externalToneFileURL;
@end
static id (*origAlertWith)(id, SEL, id);
static id hookAlertWith(id self, SEL _cmd, id cfg) {
	cnlog(S("alert type=%lld topic=%@ tone=%@ file=%@"), [cfg type], [cfg topic], [cfg toneIdentifier], [[cfg externalToneFileURL] path]);
	return origAlertWith(self, _cmd, cfg);
}
static void (*origSetFile)(id, SEL, id);
static void hookSetFile(id self, SEL _cmd, id url) {
	cnlog(S("setExternalToneFileURL %@ (type %lld)"), [url path], [self type]);
	origSetFile(self, _cmd, url);
}

static void hook(const char *cls, const char *sel, IMP imp, IMP *orig) {
	Class c = objc_getClass(cls);
	SEL s = sel_registerName(sel);
	if (!c || !class_getInstanceMethod(c, s)) { cnlog(S("missing %s %s"), cls, sel); return; }
	hookMessage(c, s, imp, orig);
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
		gLock = [[NSLock alloc] init];
		loadPrefs();
		dlopen("/System/Library/PrivateFrameworks/TelephonyUtilities.framework/TelephonyUtilities", RTLD_LAZY);
		(void)hookRingURL; (void)hookSandboxRingURL; (void)origRingURL; (void)origSandboxRingURL;
		dlopen("/System/Library/PrivateFrameworks/ToneLibrary.framework/ToneLibrary", RTLD_LAZY);
		(void)hookAlertWith; (void)hookSetFile; // diagnostics off: callservicesd died with them
		CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, prefsChanged, (CFStringRef)S(CHANGED_C), NULL,
			CFNotificationSuspensionBehaviorDeliverImmediately);
		if (access(DATA_DIR "/debug", F_OK) == 0) {
			const char *names[] = {"CSDCall", "CSDProviderCall", "CSDProviderCallConfiguration", "TUCallProvider", NULL};
			for (int n = 0; names[n]; n++) {
				Class c = objc_getClass(names[n]);
				unsigned cnt = 0; Method *m = c ? class_copyMethodList(c, &cnt) : NULL;
				for (unsigned i = 0; i < cnt; i++) {
					const char *sel = sel_getName(method_getName(m[i]));
					if (strcasestr(sel, "ringtone") || strcasestr(sel, "tonefile")) cnlog(S("method %s %s"), names[n], sel);
				}
				free(m);
			}
		}
		cnlog(S("loaded"));
	}
}
