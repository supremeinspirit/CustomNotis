// CustomNotis — Settings pane. Everything is built in code with runtime-created classes and
// without @"" literals (on-device arm64e toolchain, see Tweak.m).

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AudioToolbox/AudioToolbox.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <Block.h>
#include <dlfcn.h>
#include <notify.h>

#define S(s) [NSString stringWithUTF8String:(s)]
#define DOMAIN_C "com.supremeinspirit.customnotis"
#define CHANGED_C "com.supremeinspirit.customnotis/changed"
#define FAKE_C "com.supremeinspirit.customnotis/fake"
#define SOUND_DIR_C "/var/jb/Library/Application Support/CustomNotis"

#include "../shared/ringpick.h"

enum { PSGroupCell = 0, PSLinkCell = 1, PSLinkListCell = 2, PSTitleValueCell = 4, PSSwitchCell = 6,
	PSStaticTextCell = 7, PSEditTextCell = 8, PSSegmentCell = 9, PSButtonCell = 13 };

@interface NSObject (CNPrefsPrivate)
- (BOOL)setCategory:(id)c error:(id *)e; - (BOOL)setActive:(BOOL)a error:(id *)e; - (BOOL)setActive:(BOOL)a withOptions:(unsigned long)o error:(id *)e; - (BOOL)isPlaying; - (BOOL)prepareToPlay; - (BOOL)play;
+ (id)preferenceSpecifierNamed:(id)n target:(id)t set:(SEL)s get:(SEL)g detail:(Class)d cell:(long long)c edit:(Class)e;
+ (id)groupSpecifierWithName:(id)n;
- (void)setProperty:(id)v forKey:(id)k; - (id)propertyForKey:(id)k;
- (void)setValues:(id)v titles:(id)t;
- (id)specifier; - (id)name; - (id)applicationID;
- (id)specifierAtIndexPath:(id)ip; - (void)removeSpecifier:(id)s animated:(BOOL)a; - (void)reloadSpecifiers;
- (id)loadSpecifiersFromPlistName:(id)n target:(id)t bundle:(id)b;
+ (id)applicationProxyForIdentifier:(id)i; - (id)localizedName;
+ (id)typeWithIdentifier:(id)i;
- (id)initForOpeningContentTypes:(id)t asCopy:(BOOL)c;
+ (id)stringFromContact:(id)c style:(long long)s;
+ (id)defaultWorkspace; - (id)allInstalledApplications; - (id)applicationIdentifier;
+ (id)sharedToneManager; - (id)currentToneIdentifierForAlertType:(long long)t; - (id)filePathForToneIdentifier:(id)i; - (id)nameForToneIdentifier:(id)i;
+ (long long)bb_toneLibraryAlertTypeForSectionID:(id)s;
- (void)setButtonAction:(SEL)a; - (void)setDetailControllerClass:(Class)c; - (id)bundleURL;
@end

static NSString *domain(void) { return S(DOMAIN_C); }

static id readPref(NSString *key) {
	CFPreferencesAppSynchronize((CFStringRef)domain());
	return [(id)CFPreferencesCopyAppValue((CFStringRef)key, (CFStringRef)domain()) autorelease];
}
static void writePref(NSString *key, id value) {
	CFPreferencesSetAppValue((CFStringRef)key, (CFPropertyListRef)value, (CFStringRef)domain());
	CFPreferencesAppSynchronize((CFStringRef)domain());
	notify_post(CHANGED_C);
}

static NSInteger compareFirst(id a, id b, void *c) { return [[a objectAtIndex:0] localizedCaseInsensitiveCompare:[b objectAtIndex:0]]; }
static NSString *appName(NSString *bid) {
	if (![bid length]) return nil;
	Class p = objc_getClass("LSApplicationProxy");
	id proxy = p ? [p applicationProxyForIdentifier:bid] : nil;
	NSString *n = [proxy localizedName];
	return [n length] ? n : bid;
}

// ---- specifier helpers ----
static Class PSSpec(void) { return objc_getClass("PSSpecifier"); }

static id group(NSString *footer) {
	id g = [PSSpec() groupSpecifierWithName:nil];
	if (footer) [g setProperty:footer forKey:S("footerText")];
	return g;
}

static id prefSpec(id target, NSString *name, NSString *key, long long cell, id def) {
	id s = [PSSpec() preferenceSpecifierNamed:name target:target set:sel_registerName("setPreferenceValue:specifier:")
		get:sel_registerName("readPreferenceValue:") detail:nil cell:cell edit:nil];
	[s setProperty:domain() forKey:S("defaults")];
	[s setProperty:key forKey:S("key")];
	if (def) [s setProperty:def forKey:S("default")];
	[s setProperty:S(CHANGED_C) forKey:S("PostNotification")];
	return s;
}

static id switchSpec(id target, NSString *name, NSString *key, BOOL def) {
	return prefSpec(target, name, key, PSSwitchCell, [NSNumber numberWithBool:def]);
}

static id linkSpec(id target, NSString *name, Class detail) {
	return [PSSpec() preferenceSpecifierNamed:name target:target set:nil get:nil detail:detail cell:PSLinkCell edit:nil];
}

static UIImage *iconImage(const char *symbol, UIColor *bg) {
	CGFloat size = 29;
	UIGraphicsBeginImageContextWithOptions(CGSizeMake(size, size), NO, 0);
	[bg setFill];
	[[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, size, size) cornerRadius:7] fill];
	UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightSemibold];
	UIImage *sym = [[UIImage systemImageNamed:S(symbol) withConfiguration:cfg] imageWithTintColor:[UIColor whiteColor]];
	if (sym) {
		CGSize s = sym.size;
		[sym drawInRect:CGRectMake((size - s.width) / 2, (size - s.height) / 2, s.width, s.height)];
	}
	UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
	UIGraphicsEndImageContext();
	return img;
}

// ---- common: cached _specifiers ----
static NSArray *cachedSpecifiers(id self, NSArray *(*build)(id)) {
	Ivar ivar = class_getInstanceVariable(object_getClass(self), "_specifiers");
	if (!ivar) return build(self);
	NSArray *specs = object_getIvar(self, ivar);
	if (!specs) {
		specs = build(self);
		object_setIvar(self, ivar, [specs retain]); // released by PSListController
	}
	return specs;
}

static void callSuperVoid(id self, Class cls, SEL sel) {
	struct objc_super sup = { self, class_getSuperclass(cls) };
	((void (*)(struct objc_super *, SEL))objc_msgSendSuper)(&sup, sel);
}
static void callSuperBool(id self, Class cls, SEL sel, BOOL b) {
	struct objc_super sup = { self, class_getSuperclass(cls) };
	((void (*)(struct objc_super *, SEL, BOOL))objc_msgSendSuper)(&sup, sel, b);
}

static Class gRoot, gPage, gApp, gSounds, gList, gTimeCell, gMaker, gWave, gHome, gMine, gPath;

static void addPlusButton(id vc, const char *action) {
	UIBarButtonItem *b = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd target:vc
		action:sel_registerName(action)];
	[[(UIViewController *)vc navigationItem] setRightBarButtonItem:b];
	[b release];
}

// =====================================================================
// Root
// =====================================================================
static NSArray *buildRoot(id self) {
	NSMutableArray *a = [NSMutableArray array];
	id s;

	[a addObject:group(S("Per app: notification sound, incoming call sound, time frame, DND, vibration, LED flash"))];
	s = linkSpec(self, S("Customize Apps"), objc_getClass("ATLApplicationListSubcontrollerController"));
	[s setProperty:S("CNAppController") forKey:S("subcontrollerClass")];
	[s setProperty:[NSNumber numberWithBool:YES] forKey:S("showIdentifiersAsSubtitle")];
	[s setProperty:[NSNumber numberWithBool:YES] forKey:S("useSearchBar")];
	[s setProperty:[NSNumber numberWithBool:YES] forKey:S("includeIdentifiersInSearch")];
	[s setProperty:[NSArray arrayWithObject:[NSDictionary dictionaryWithObject:S("All") forKey:S("sectionType")]] forKey:S("sections")];
	[s setProperty:iconImage("app.badge.fill", [UIColor systemPurpleColor]) forKey:S("iconImage")];
	[a addObject:s];

	[a addObject:group(S("Make ringtones and text tones from your own audio: Files, Voice Memos, Music, device folders"))];
	s = linkSpec(self, S("Ringtone Maker"), gHome);
	[s setProperty:iconImage("waveform.badge.plus", [UIColor systemPinkColor]) forKey:S("iconImage")];
	[a addObject:s];

	[a addObject:group(S("Your sounds: preview, rename, edit, export, delete and Import to iOS Sounds (Settings → Sounds & Haptics)"))];
	s = linkSpec(self, S("My Sounds"), gMine);
	[s setProperty:iconImage("music.note.list", [UIColor systemGreenColor]) forKey:S("iconImage")];
	[a addObject:s];

	[a addObject:group(S("Configure global settings"))];
	s = linkSpec(self, S("Global Settings"), gPage);
	[s setProperty:S("global") forKey:S("cnPage")];
	[s setProperty:iconImage("gearshape.fill", [UIColor systemGrayColor]) forKey:S("iconImage")];
	[a addObject:s];

	[a addObject:group(S("Configure Fake Notifications"))];
	s = linkSpec(self, S("Fake Notifications"), gPage);
	[s setProperty:S("fake") forKey:S("cnPage")];
	[s setProperty:iconImage("theatermasks.fill", [UIColor systemOrangeColor]) forKey:S("iconImage")];
	[a addObject:s];

	[a addObject:group(S("Configure blocked words to block notifications"))];
	s = linkSpec(self, S("Blocked words"), gList);
	[s setProperty:S("BlockedWords") forKey:S("cnList")];
	[s setProperty:iconImage("textformat.abc", [UIColor systemBlueColor]) forKey:S("iconImage")];
	[a addObject:s];

	[a addObject:group(S("Choose which Contacts to block notifications from"))];
	s = linkSpec(self, S("Blocked Contacts"), gList);
	[s setProperty:S("BlockedContacts") forKey:S("cnList")];
	[s setProperty:iconImage("person.crop.circle.badge.xmark", [UIColor systemRedColor]) forKey:S("iconImage")];
	[a addObject:s];
	return a;
}
static NSArray *rootSpecifiers(id self, SEL _cmd) { return cachedSpecifiers(self, buildRoot); }

static NSBundle *ownBundle(id self, SEL _cmd) {
	Dl_info info;
	if (!dladdr((void *)ownBundle, &info) || !info.dli_fname) return nil;
	return [NSBundle bundleWithPath:[S(info.dli_fname) stringByDeletingLastPathComponent]];
}

// =====================================================================
// Pages: Global Settings / Fake Notifications
// =====================================================================
static BOOL appUsesCallKit(NSString *bid);
static void callKitApps(NSMutableArray *ids, NSMutableArray *names) {
	id ws = [objc_getClass("LSApplicationWorkspace") defaultWorkspace];
	NSMutableArray *rows = [NSMutableArray array];
	for (id proxy in [ws allInstalledApplications]) {
		NSString *bid = [proxy applicationIdentifier];
		if (![bid length] || [bid hasPrefix:S("com.apple.")] || !appUsesCallKit(bid)) continue;
		[rows addObject:[NSArray arrayWithObjects:appName(bid), bid, nil]];
	}
	[rows sortUsingFunction:compareFirst context:NULL];
	for (NSArray *r in rows) { [names addObject:[r objectAtIndex:0]]; [ids addObject:[r objectAtIndex:1]]; }
}

static NSArray *buildPage(id self) {
	NSString *page = [[self specifier] propertyForKey:S("cnPage")];
	NSMutableArray *a = [NSMutableArray array];
	id s;
	if ([page isEqualToString:S("global")]) {
		[a addObject:group(S("Turn CustomNotis on or off. Changes apply at once, no respring needed."))];
		[a addObject:switchSpec(self, S("Enabled"), S("Enabled"), YES)];
		[a addObject:group(S("Swipe left on a notification, tap Options and pick Snooze with a time. The notification disappears and comes back later."))];
		[a addObject:switchSpec(self, S("Snooze Notifications"), S("Snooze"), YES)];
		[a addObject:group(S("Remove the Options button that shows when you swipe on a notification."))];
		[a addObject:switchSpec(self, S("Remove Option"), S("RemoveOption"), NO)];
	} else if ([page isEqualToString:S("fake")]) {
		[a addObject:group(S("Enable Fake Notifications, it can be triggered by pressing volume up then quickly volume down button in a fast sequence"))];
		[a addObject:switchSpec(self, S("Fake Notifications"), S("FakeOn"), NO)];

		[a addObject:group(S("Choose which app to receive fake notifications from"))];
		NSString *bid = readPref(S("FakeApp"));
		NSString *title = [NSString stringWithFormat:S("Choose your App:  %@"), [bid length] ? appName(bid) : S("Messages")];
		s = [PSSpec() preferenceSpecifierNamed:title target:self set:sel_registerName("setPreferenceValue:specifier:")
			get:sel_registerName("readPreferenceValue:") detail:objc_getClass("ATLApplicationListSelectionController") cell:PSLinkCell edit:nil];
		[s setProperty:S("com.apple.MobileSMS") forKey:S("default")];
		[s setProperty:domain() forKey:S("defaults")];
		[s setProperty:S("FakeApp") forKey:S("key")];
		[s setProperty:S(CHANGED_C) forKey:S("PostNotification")];
		[s setProperty:[NSNumber numberWithBool:YES] forKey:S("useSearchBar")];
		[s setProperty:[NSNumber numberWithBool:YES] forKey:S("showIdentifiersAsSubtitle")];
		[s setProperty:[NSArray arrayWithObject:[NSDictionary dictionaryWithObject:S("All") forKey:S("sectionType")]] forKey:S("sections")];
		[a addObject:s];

		[a addObject:group(S("Type the Contact name to receive notification from"))];
		s = prefSpec(self, S(""), S("FakeSender"), PSEditTextCell, nil);
		[s setProperty:S("Contact name") forKey:S("placeholder")];
		[a addObject:s];

		[a addObject:group(S("Type the message you want"))];
		s = prefSpec(self, S(""), S("FakeMessage"), PSEditTextCell, nil);
		[s setProperty:S("Message") forKey:S("placeholder")];
		[a addObject:s];

		[a addObject:group(S("Shows the fake notification right now (Fake Notifications must be on)."))];
		s = [PSSpec() preferenceSpecifierNamed:S("Show it now") target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
		[s setButtonAction:sel_registerName("cnFakeNow:")];
		[a addObject:s];

		// ---- fake calls ----
		[a addObject:group(S("Fake Calls: a real CallKit call from the app you pick — its name on the call screen, its ringtone or your CustomNotis call sound, answer and hang up like a real call. Trigger: volume down, then quickly volume up. Not saved in Recents."))];
		[a addObject:switchSpec(self, S("Fake Calls"), S("FakeCallOn"), NO)];

		NSMutableArray *callApps = [NSMutableArray array], *callNames = [NSMutableArray array];
		callKitApps(callApps, callNames);
		[a addObject:group(callApps.count ? S("Apps that use CallKit (VoIP) for calls") : S("No app with CallKit calls is installed."))];
		s = prefSpec(self, S("Call from"), S("FakeCallApp"), PSLinkListCell, callApps.count ? [callApps objectAtIndex:0] : nil);
		[s setDetailControllerClass:objc_getClass("PSListItemsController")];
		[s setValues:callApps titles:callNames];
		[a addObject:s];

		[a addObject:group(S("Caller name shown on the call screen"))];
		s = prefSpec(self, S(""), S("FakeCallName"), PSEditTextCell, nil);
		[s setProperty:S("Caller name") forKey:S("placeholder")];
		[a addObject:s];

		[a addObject:group(S("Video call (if the app supports video calls)"))];
		[a addObject:switchSpec(self, S("Video Call"), S("FakeCallVideo"), NO)];

		[a addObject:group(S("Delay before the call comes in — time to lock the phone"))];
		s = prefSpec(self, S(""), S("FakeCallDelay"), PSSegmentCell, [NSNumber numberWithInt:0]);
		[s setValues:[NSArray arrayWithObjects:[NSNumber numberWithInt:0], [NSNumber numberWithInt:5], [NSNumber numberWithInt:10], [NSNumber numberWithInt:30], nil]
			titles:[NSArray arrayWithObjects:S("Now"), S("5 s"), S("10 s"), S("30 s"), nil]];
		[a addObject:s];

		[a addObject:group(S("Starts the fake call (works with the Fake Calls switch off too). Unanswered calls stop after 30 seconds."))];
		s = [PSSpec() preferenceSpecifierNamed:S("Call me now") target:self set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
		[s setButtonAction:sel_registerName("cnFakeCallNow:")];
		[a addObject:s];
	}
	return a;
}
static NSArray *pageSpecifiers(id self, SEL _cmd) { return cachedSpecifiers(self, buildPage); }
static void pageFakeCallNow(id self, SEL _cmd, id spec) {
	[[[UIApplication sharedApplication] keyWindow] endEditing:YES];
	notify_post("com.supremeinspirit.customnotis/fakecall");
}
static void pageFakeNow(id self, SEL _cmd, id spec) {
	[[[UIApplication sharedApplication] keyWindow] endEditing:YES];
	notify_post(FAKE_C);
}
static void pageViewWillAppear(id self, SEL _cmd, BOOL animated) {
	callSuperBool(self, gPage, _cmd, animated);
	if ([[[self specifier] propertyForKey:S("cnPage")] isEqualToString:S("fake")]) [self reloadSpecifiers]; // app name in the link title
}

// =====================================================================
// Per-app page
// =====================================================================
static NSString *appKey(id self, const char *k) { return [NSString stringWithFormat:S("%@.%s"), [self applicationID], k]; }

static NSString *displayName(NSString *file);

// own sounds, iOS alert sounds and — for call sounds — the iOS ringtones
static void soundList(NSMutableArray *values, NSMutableDictionary *titles, BOOL ringtones) {
	NSFileManager *fm = [NSFileManager defaultManager];
	NSSet *ext = [NSSet setWithObjects:S("m4r"), S("m4a"), S("mp3"), S("caf"), S("wav"), S("aiff"), S("aif"), S("aac"), nil];
	NSMutableArray *dirs = [NSMutableArray arrayWithObject:S(SOUND_DIR_C)];
	if (ringtones) [dirs addObject:S("/Library/Ringtones")];
	[dirs addObject:S("/System/Library/Audio/UISounds/New")];
	for (NSString *dir in dirs) {
		BOOL own = [dir isEqualToString:S(SOUND_DIR_C)], ring = [dir isEqualToString:S("/Library/Ringtones")];
		NSArray *files = [[fm contentsOfDirectoryAtPath:dir error:NULL] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
		for (NSString *f in files) {
			if (![ext containsObject:[[f pathExtension] lowercaseString]]) continue;
			NSString *path = [dir stringByAppendingPathComponent:f];
			NSString *base = [[f stringByDeletingPathExtension] stringByReplacingOccurrencesOfString:S("-EncoreInfinitum") withString:S(" (Encore)")];
			[values addObject:path];
			[titles setObject:own ? displayName(f) : [NSString stringWithFormat:ring ? S("%@ (iOS Ringtone)") : S("%@ (iOS)"), base] forKey:path];
		}
	}
}

// spec property cnRingtones = also list the iOS ringtones (call sounds)
static void fillSoundSpecifier(id s) {
	NSMutableArray *values = [NSMutableArray array];
	NSMutableDictionary *titles = [NSMutableDictionary dictionary];
	soundList(values, titles, [[s propertyForKey:S("cnRingtones")] boolValue]);
	NSString *orig = [s propertyForKey:S("cnOriginal")];
	if ([orig length]) { // the tone the app uses right now, on top and marked
		[values removeObject:orig];
		[values insertObject:orig atIndex:0];
		[titles setObject:[s propertyForKey:S("cnOriginalTitle")] forKey:orig];
	}
	NSMutableArray *t = [NSMutableArray array];
	for (id v in values) [t addObject:[titles objectForKey:v]];
	[s setValues:values titles:t];
}

// ---- what the app uses when nothing is changed ----
static id toneMgr(void) {
	dlopen("/System/Library/PrivateFrameworks/ToneLibrary.framework/ToneLibrary", RTLD_LAZY);
	dlopen("/System/Library/PrivateFrameworks/BulletinBoard.framework/BulletinBoard", RTLD_LAZY);
	return [objc_getClass("TLToneManager") sharedToneManager];
}
// notification: the iOS tone of the app's alert type (third-party apps: type 17, "Rebound" on iOS 17)
static NSString *originalNotificationSound(NSString *bid, NSString **title) {
	id tm = toneMgr();
	Class al = objc_getClass("TLAlert");
	long long type = [al respondsToSelector:@selector(bb_toneLibraryAlertTypeForSectionID:)] ? [al bb_toneLibraryAlertTypeForSectionID:bid] : 0;
	if (type <= 0) type = 17;
	id ident = [tm currentToneIdentifierForAlertType:type];
	NSString *path = [tm filePathForToneIdentifier:ident];
	NSString *name = [tm nameForToneIdentifier:ident];
	if (![path length] || ![[NSFileManager defaultManager] isReadableFileAtPath:path]) return nil;
	*title = [NSString stringWithFormat:S("★ Original: %@ (iOS)"), [name length] ? name : [[path lastPathComponent] stringByDeletingPathExtension]];
	return path;
}
// call: the app's own ring (same pick as the fake call) or the iOS ringtone
static NSString *originalCallSound(NSString *bid, NSString *appTitle, NSString **title) {
	Class p = objc_getClass("LSApplicationProxy");
	NSString *bundle = [[[p applicationProxyForIdentifier:bid] bundleURL] path];
	NSString *file = bundle ? appRingFile(bid, bundle) : nil;
	if (file) {
		*title = [NSString stringWithFormat:S("★ Original: %@ (%@)"), [file stringByDeletingPathExtension], appTitle];
		return [bundle stringByAppendingPathComponent:file];
	}
	id tm = toneMgr();
	id ident = [tm currentToneIdentifierForAlertType:1];
	NSString *path = [tm filePathForToneIdentifier:ident];
	if (![path length]) return nil;
	NSString *name = [tm nameForToneIdentifier:ident];
	*title = [NSString stringWithFormat:S("★ Original: %@ (iOS Ringtone)"), [name length] ? name : [[path lastPathComponent] stringByDeletingPathExtension]];
	return path;
}

// sound rows: the checkmark shows what plays now — your sound when its switch is on, else the original.
// Picking the original turns the switch off, picking anything else turns it on.
static void MSet(id spec, const char *setter, const char *getter) {
	SEL st = sel_registerName(setter), gt = sel_registerName(getter);
	Ivar si = class_getInstanceVariable(object_getClass(spec), "setter"), gi = class_getInstanceVariable(object_getClass(spec), "getter");
	if (si) *(SEL *)((char *)spec + ivar_getOffset(si)) = st;
	if (gi) *(SEL *)((char *)spec + ivar_getOffset(gi)) = gt;
}
static id soundGet(id self, SEL _cmd, id spec) {
	NSString *key = [spec propertyForKey:S("key")], *sw = [spec propertyForKey:S("cnSwitchKey")], *orig = [spec propertyForKey:S("cnOriginal")];
	id on = readPref(sw), v = readPref(key);
	if ([on boolValue] && [v isKindOfClass:[NSString class]] && [v length] && [[NSFileManager defaultManager] isReadableFileAtPath:v]) return v;
	return orig;
}
static void soundSet(id self, SEL _cmd, id value, id spec) {
	NSString *key = [spec propertyForKey:S("key")], *sw = [spec propertyForKey:S("cnSwitchKey")], *orig = [spec propertyForKey:S("cnOriginal")];
	BOOL original = !value || [value isEqual:orig];
	if (!original) CFPreferencesSetAppValue((CFStringRef)key, (CFPropertyListRef)value, (CFStringRef)domain());
	writePref(sw, [NSNumber numberWithBool:!original]);
}
static void appViewWillAppear(id self, SEL _cmd, BOOL animated) {
	callSuperBool(self, gApp, _cmd, animated);
	[self reloadSpecifiers]; // switches follow what was picked in the lists
}

// CallKit apps declare the voip background mode (PushKit VoIP pushes must report a CallKit call)
static BOOL appUsesCallKit(NSString *bid) {
	Class p = objc_getClass("LSApplicationProxy");
	id proxy = p ? [p applicationProxyForIdentifier:bid] : nil;
	NSURL *url = [proxy respondsToSelector:@selector(bundleURL)] ? [proxy bundleURL] : nil;
	NSDictionary *info = url ? [NSDictionary dictionaryWithContentsOfFile:[[url path] stringByAppendingPathComponent:S("Info.plist")]] : nil;
	id modes = [info objectForKey:S("UIBackgroundModes")];
	return [modes isKindOfClass:[NSArray class]] && [modes containsObject:S("voip")];
}

static NSArray *buildApp(id self) {
	NSString *name = [[self specifier] name];
	if (![name length]) name = appName([self applicationID]);
	NSMutableArray *a = [NSMutableArray array];
	id s;
	[a addObject:group(S("Enable custom notification sound"))];
	[a addObject:switchSpec(self, S("Enable Custom Sound"), appKey(self, "SoundOn"), NO)];

	[a addObject:group([NSString stringWithFormat:S("Choose an imported custom sound (you can add your own by adding them to %s or with the + button)"), SOUND_DIR_C])];
	s = prefSpec(self, S("Custom Sound"), appKey(self, "Sound"), PSLinkListCell, nil);
	[s setDetailControllerClass:gSounds];
	{
		NSString *t = nil, *o = originalNotificationSound([self applicationID], &t);
		if (o) { [s setProperty:o forKey:S("cnOriginal")]; [s setProperty:t forKey:S("cnOriginalTitle")]; }
		[s setProperty:appKey(self, "SoundOn") forKey:S("cnSwitchKey")];
		MSet(s, "cnSoundSet:specifier:", "cnSoundGet:");
	}
	fillSoundSpecifier(s);
	[a addObject:s];

	if (appUsesCallKit([self applicationID])) {
		[a addObject:group([NSString stringWithFormat:S("Own ringtone for %@ calls: your sounds or any iOS ringtone, independent of the notification sound. Works for fake calls of %@ now; real incoming calls still ring with the app's own tone (not supported yet)."), name, name])];
		[a addObject:switchSpec(self, S("Custom Call Sound"), appKey(self, "CallSoundOn"), NO)];
		s = prefSpec(self, S("Call Sound"), appKey(self, "CallSound"), PSLinkListCell, nil);
		[s setDetailControllerClass:gSounds];
		[s setProperty:[NSNumber numberWithBool:YES] forKey:S("cnRingtones")];
		{
			NSString *t = nil, *o = originalCallSound([self applicationID], name, &t);
			if (o) { [s setProperty:o forKey:S("cnOriginal")]; [s setProperty:t forKey:S("cnOriginalTitle")]; }
			[s setProperty:appKey(self, "CallSoundOn") forKey:S("cnSwitchKey")];
			MSet(s, "cnSoundSet:specifier:", "cnSoundGet:");
		}
		fillSoundSpecifier(s);
		[a addObject:s];
	} else {
		[a addObject:group([NSString stringWithFormat:S("Incoming call sound: not available — %@ does not use CallKit (no VoIP background mode), so iOS never shows its calls as phone calls. If it alerts calls at all, it does so with a notification, which uses the notification sound above."), name])];
	}

	[a addObject:group([NSString stringWithFormat:S("Set a time frame and when you are within that time frame you will not receive notifications from %@"), name])];
	[a addObject:switchSpec(self, S("Enable Time frame"), appKey(self, "TimeOn"), NO)];

	[a addObject:group(S("Choose a start time"))];
	s = prefSpec(self, S(""), appKey(self, "TimeStart"), PSStaticTextCell, [NSNumber numberWithInt:22 * 60]);
	[s setProperty:gTimeCell forKey:S("cellClass")];
	[a addObject:s];

	[a addObject:group(S("Choose an end time"))];
	s = prefSpec(self, S(""), appKey(self, "TimeEnd"), PSStaticTextCell, [NSNumber numberWithInt:7 * 60]);
	[s setProperty:gTimeCell forKey:S("cellClass")];
	[a addObject:s];

	[a addObject:group(S("Enable notification sound even when muted for this app (Custom Sound must be on)"))];
	[a addObject:switchSpec(self, S("Bypass Mute State"), appKey(self, "Bypass"), NO)];

	[a addObject:group([NSString stringWithFormat:S("When %@ is open, you won't get any notifications from other apps"), name])];
	[a addObject:switchSpec(self, S("DND Mode"), appKey(self, "DND"), NO)];

	[a addObject:group([NSString stringWithFormat:S("Make the phone vibrate on ringer when you receive notifications from %@"), name])];
	[a addObject:switchSpec(self, S("Vibrate on ring"), appKey(self, "VibRing"), NO)];

	[a addObject:group([NSString stringWithFormat:S("Make the phone vibrate on mute when you receive notifications from %@"), name])];
	[a addObject:switchSpec(self, S("Vibrate on silent"), appKey(self, "VibSilent"), NO)];

	[a addObject:group([NSString stringWithFormat:S("LED flash when you receive notifications from %@"), name])];
	[a addObject:switchSpec(self, S("LED Flash"), appKey(self, "Flash"), NO)];

	[a addObject:group(S("How many times would you like the LED to flash"))];
	s = prefSpec(self, S(""), appKey(self, "FlashCount"), PSSegmentCell, [NSNumber numberWithInt:1]);
	NSArray *vals = [NSArray arrayWithObjects:[NSNumber numberWithInt:1], [NSNumber numberWithInt:2], [NSNumber numberWithInt:3], nil];
	NSArray *tit = [NSArray arrayWithObjects:S("One"), S("Two"), S("Three"), nil];
	[s setValues:vals titles:tit];
	[a addObject:s];

	[a addObject:group(S("Only Play notification sounds when device is locked"))];
	[a addObject:switchSpec(self, S("Play sound when locked only"), appKey(self, "LockedOnly"), NO)];
	return a;
}
static NSArray *appSpecifiers(id self, SEL _cmd) { return cachedSpecifiers(self, buildApp); }

// =====================================================================
// Sound list (checkmark list + import)
// =====================================================================
static void addStopButton(id vc);
static void previewStop(void);
static void soundsViewDidLoad(id self, SEL _cmd) {
	callSuperVoid(self, gSounds, _cmd);
	addPlusButton(self, "cnImport:");
	addStopButton(self);
}
static void soundsViewWillDisappear(id self, SEL _cmd, BOOL animated) {
	callSuperBool(self, gSounds, _cmd, animated);
	previewStop();
}
static void stopPreviewAction(id self, SEL _cmd, id sender) { previewStop(); }

static void soundsImport(id self, SEL _cmd, id sender) {
	Class picker = objc_getClass("UIDocumentPickerViewController");
	id audio = [objc_getClass("UTType") typeWithIdentifier:S("public.audio")];
	if (!picker || !audio) return;
	id p = [[picker alloc] initForOpeningContentTypes:[NSArray arrayWithObject:audio] asCopy:YES];
	[p setDelegate:self];
	[p setAllowsMultipleSelection:YES];
	[(UIViewController *)self presentViewController:p animated:YES completion:nil];
	[p release];
}

static void soundsPicked(id self, SEL _cmd, id picker, NSArray *urls) {
	NSFileManager *fm = [NSFileManager defaultManager];
	NSString *dir = S(SOUND_DIR_C);
	[fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
	for (NSURL *u in urls) {
		NSString *dest = [dir stringByAppendingPathComponent:[u lastPathComponent]];
		[fm removeItemAtPath:dest error:NULL];
		NSError *err = nil;
		if (![fm copyItemAtURL:u toURL:[NSURL fileURLWithPath:dest] error:&err]) {
			UIAlertController *al = [UIAlertController alertControllerWithTitle:S("Import failed") message:[err localizedDescription]
				preferredStyle:UIAlertControllerStyleAlert];
			[al addAction:[UIAlertAction actionWithTitle:S("OK") style:UIAlertActionStyleCancel handler:nil]];
			[(UIViewController *)self presentViewController:al animated:YES completion:nil];
		}
	}
	fillSoundSpecifier([self specifier]);
	[self reloadSpecifiers];
}

static id gPreview; // AVAudioPlayer
static NSString *gPreviewPath;

// stops the preview and hands the audio back to whatever played before
static void previewStop(void) {
	if (gPreview) { [gPreview stop]; [gPreview release]; gPreview = nil; }
	[gPreviewPath release]; gPreviewPath = nil;
	[(id)[NSClassFromString(S("AVAudioSession")) performSelector:@selector(sharedInstance)] setActive:NO withOptions:1 error:nil]; // NotifyOthersOnDeactivation
}

// tap = play, tapping the playing sound again = stop
static void previewToggle(NSString *path) {
	BOOL same = gPreview && [gPreview isPlaying] && [gPreviewPath isEqualToString:path];
	previewStop();
	if (same) return;
	id session = [NSClassFromString(S("AVAudioSession")) sharedInstance];
	[session setCategory:S("AVAudioSessionCategoryPlayback") error:nil]; // plays with the mute switch on too
	[session setActive:YES error:nil];
	gPreview = [[NSClassFromString(S("AVAudioPlayer")) alloc] initWithContentsOfURL:[NSURL fileURLWithPath:path] error:nil];
	gPreviewPath = [path retain];
	[gPreview prepareToPlay];
	[gPreview play];
}

// stop button next to + (stops any preview)
static void addStopButton(id vc) {
	UINavigationItem *ni = [(UIViewController *)vc navigationItem];
	UIBarButtonItem *stop = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:S("stop.fill")] style:UIBarButtonItemStylePlain
		target:vc action:sel_registerName("cnStopPreview:")];
	NSMutableArray *items = [NSMutableArray array];
	if ([ni rightBarButtonItem]) [items addObject:[ni rightBarButtonItem]];
	[items addObject:stop];
	[ni setRightBarButtonItems:items];
	[stop release];
}

static void soundsDidSelect(id self, SEL _cmd, UITableView *tv, NSIndexPath *ip) {
	struct objc_super sup = { self, class_getSuperclass(gSounds) };
	((void (*)(struct objc_super *, SEL, id, id))objc_msgSendSuper)(&sup, _cmd, tv, ip);
	id spec = [self specifierAtIndexPath:ip];
	id path = [[spec values] firstObject];
	if (![path isKindOfClass:[NSString class]]) path = [spec identifier];
	if (![path isKindOfClass:[NSString class]] || ![path hasPrefix:S("/")]) return;
	previewToggle(path);
}

// =====================================================================
// Time cell (compact time picker, value = minutes after midnight)
// =====================================================================
static const char kPickerKey = 0;

static id timeCellInit(id self, SEL _cmd, long long style, id reuse, id spec) {
	struct objc_super sup = { self, class_getSuperclass(gTimeCell) };
	self = ((id (*)(struct objc_super *, SEL, long long, id, id))objc_msgSendSuper)(&sup, _cmd, style, reuse, spec);
	if (!self) return self;
	UIDatePicker *p = [[UIDatePicker alloc] init];
	p.datePickerMode = UIDatePickerModeTime;
	if ([p respondsToSelector:@selector(setPreferredDatePickerStyle:)]) p.preferredDatePickerStyle = UIDatePickerStyleCompact;
	[p addTarget:self action:sel_registerName("cnTimeChanged:") forControlEvents:UIControlEventValueChanged];
	[[(UITableViewCell *)self contentView] addSubview:p];
	objc_setAssociatedObject(self, &kPickerKey, p, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
	[p release];
	[(UITableViewCell *)self setSelectionStyle:UITableViewCellSelectionStyleNone];
	return self;
}

static void timeCellRefresh(id self, SEL _cmd, id spec) {
	struct objc_super sup = { self, class_getSuperclass(gTimeCell) };
	((void (*)(struct objc_super *, SEL, id))objc_msgSendSuper)(&sup, _cmd, spec);
	UIDatePicker *p = objc_getAssociatedObject(self, &kPickerKey);
	NSString *key = [spec propertyForKey:S("key")];
	id v = key ? readPref(key) : nil;
	if (!v) v = [spec propertyForKey:S("default")];
	int minutes = [v intValue];
	NSCalendar *cal = [NSCalendar currentCalendar];
	NSDate *d = [cal dateBySettingHour:minutes / 60 minute:minutes % 60 second:0 ofDate:[NSDate date] options:0];
	if (d) p.date = d;
	[[(UITableViewCell *)self textLabel] setText:nil];
}

static void timeCellLayout(id self, SEL _cmd) {
	callSuperVoid(self, gTimeCell, _cmd);
	UIDatePicker *p = objc_getAssociatedObject(self, &kPickerKey);
	UIView *cv = [(UITableViewCell *)self contentView];
	[p sizeToFit];
	CGSize sz = p.frame.size;
	p.frame = CGRectMake((cv.bounds.size.width - sz.width) / 2, (cv.bounds.size.height - sz.height) / 2, sz.width, sz.height);
}

static void timeCellChanged(id self, SEL _cmd, UIDatePicker *p) {
	id spec = [self specifier];
	NSString *key = [spec propertyForKey:S("key")];
	if (!key) return;
	NSDateComponents *c = [[NSCalendar currentCalendar] components:NSCalendarUnitHour | NSCalendarUnitMinute fromDate:p.date];
	writePref(key, [NSNumber numberWithInteger:c.hour * 60 + c.minute]);
}

// =====================================================================
// Blocked words / contacts
// =====================================================================
static NSString *listKey(id self) { return [[self specifier] propertyForKey:S("cnList")]; }
static BOOL isContacts(id self) { return [listKey(self) isEqualToString:S("BlockedContacts")]; }

static NSArray *listItems(id self) {
	id a = readPref(listKey(self));
	return [a isKindOfClass:[NSArray class]] ? a : [NSArray array];
}

static NSArray *buildList(id self) {
	NSMutableArray *a = [NSMutableArray array];
	id g = group(isContacts(self) ? S("Notifications whose sender matches one of these names are blocked. Swipe left to remove.")
		: S("Notifications containing one of these words are blocked completely (no banner, no sound). Swipe left to remove."));
	[a addObject:g];
	for (NSString *item in listItems(self)) {
		id s = [PSSpec() preferenceSpecifierNamed:item target:self set:nil get:nil detail:nil cell:PSStaticTextCell edit:nil];
		[s setProperty:item forKey:S("cnItem")];
		[a addObject:s];
	}
	return a;
}
static NSArray *listSpecifiers(id self, SEL _cmd) { return cachedSpecifiers(self, buildList); }

static void listViewDidLoad(id self, SEL _cmd) {
	callSuperVoid(self, gList, _cmd);
	addPlusButton(self, "cnAdd:");
	[(UIViewController *)self setTitle:isContacts(self) ? S("Blocked Contacts") : S("Blocked Words")];
}

static void listAddItem(id self, NSString *item) {
	item = [item stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
	if (![item length]) return;
	NSMutableArray *a = [[listItems(self) mutableCopy] autorelease];
	if ([a containsObject:item]) return;
	[a addObject:item];
	writePref(listKey(self), a);
	[self reloadSpecifiers];
}

static void listAskText(id self) {
	BOOL contacts = isContacts(self);
	UIAlertController *al = [UIAlertController alertControllerWithTitle:contacts ? S("Block contact") : S("Block word")
		message:contacts ? S("Name as it shows in the notification") : nil preferredStyle:UIAlertControllerStyleAlert];
	[al addTextFieldWithConfigurationHandler:nil];
	UIAlertController *alert = al;
	id vc = self;
	void (^add)(UIAlertAction *) = ^(UIAlertAction *x) { listAddItem(vc, [[[alert textFields] firstObject] text]); };
	void (^heap)(UIAlertAction *) = Block_copy(add);
	[al addAction:[UIAlertAction actionWithTitle:S("Cancel") style:UIAlertActionStyleCancel handler:nil]];
	[al addAction:[UIAlertAction actionWithTitle:S("Add") style:UIAlertActionStyleDefault handler:heap]];
	Block_release(heap);
	[(UIViewController *)self presentViewController:al animated:YES completion:nil];
}

static void listPickContact(id self) {
	dlopen("/System/Library/Frameworks/ContactsUI.framework/ContactsUI", RTLD_LAZY);
	Class c = objc_getClass("CNContactPickerViewController");
	if (!c) { listAskText(self); return; }
	id p = [[c alloc] init];
	[p setDelegate:self];
	[(UIViewController *)self presentViewController:p animated:YES completion:nil];
	[p release];
}

static void listContactPicked(id self, SEL _cmd, id picker, id contact) {
	NSString *n = [objc_getClass("CNContactFormatter") stringFromContact:contact style:0];
	listAddItem(self, n);
}

static void listAdd(id self, SEL _cmd, id sender) {
	if (!isContacts(self)) { listAskText(self); return; }
	UIAlertController *al = [UIAlertController alertControllerWithTitle:S("Block contact") message:nil
		preferredStyle:UIAlertControllerStyleActionSheet];
	id vc = self;
	void (^typed)(UIAlertAction *) = ^(UIAlertAction *x) { listAskText(vc); };
	void (^picked)(UIAlertAction *) = ^(UIAlertAction *x) { listPickContact(vc); };
	void (^h1)(UIAlertAction *) = Block_copy(typed);
	void (^h2)(UIAlertAction *) = Block_copy(picked);
	[al addAction:[UIAlertAction actionWithTitle:S("Type a name") style:UIAlertActionStyleDefault handler:h1]];
	[al addAction:[UIAlertAction actionWithTitle:S("Choose from Contacts") style:UIAlertActionStyleDefault handler:h2]];
	[al addAction:[UIAlertAction actionWithTitle:S("Cancel") style:UIAlertActionStyleCancel handler:nil]];
	Block_release(h1); Block_release(h2);
	UIPopoverPresentationController *pop = [al popoverPresentationController];
	if (pop) pop.barButtonItem = [[(UIViewController *)self navigationItem] rightBarButtonItem];
	[(UIViewController *)self presentViewController:al animated:YES completion:nil];
}

static BOOL listCanEdit(id self, SEL _cmd, id tv, NSIndexPath *ip) {
	return [[self specifierAtIndexPath:ip] propertyForKey:S("cnItem")] != nil;
}
static long long listEditStyle(id self, SEL _cmd, id tv, NSIndexPath *ip) {
	return [[self specifierAtIndexPath:ip] propertyForKey:S("cnItem")] ? UITableViewCellEditingStyleDelete : UITableViewCellEditingStyleNone;
}
static void listCommit(id self, SEL _cmd, id tv, long long style, NSIndexPath *ip) {
	if (style != UITableViewCellEditingStyleDelete) return;
	id spec = [self specifierAtIndexPath:ip];
	NSString *item = [spec propertyForKey:S("cnItem")];
	if (!item) return;
	NSMutableArray *a = [[listItems(self) mutableCopy] autorelease];
	[a removeObject:item];
	writePref(listKey(self), a);
	[self removeSpecifier:spec animated:YES];
}

// =====================================================================
// Registration helpers
// =====================================================================
static Class makeClass(const char *superName, const char *name) {
	Class base = objc_getClass(superName);
	if (!base) return nil;
	Class existing = objc_getClass(name);
	if (existing) return existing;
	return objc_allocateClassPair(base, name, 0);
}

#define ADD(cls, sel, imp, types) class_addMethod(cls, sel_registerName(sel), (IMP)(imp), types)

#include "Maker.m"

__attribute__((constructor)) static void registerClasses(void) {
	@autoreleasepool {
		BOOL fresh = !objc_getClass("CNRootListController");
		if (!fresh) return;

		gRoot = makeClass("PSListController", "CNRootListController");
		gPage = makeClass("PSListController", "CNPageController");
		gList = makeClass("PSListController", "CNListController");
		gApp = makeClass("ATLApplicationListSubcontroller", "CNAppController");
		gSounds = makeClass("PSListItemsController", "CNSoundItemsController");
		gTimeCell = makeClass("PSTableCell", "CNTimeCell");
		if (!gRoot || !gPage || !gList || !gSounds || !gTimeCell) return;

		ADD(gRoot, "specifiers", rootSpecifiers, "@16@0:8");
		ADD(gRoot, "bundle", ownBundle, "@16@0:8");
		objc_registerClassPair(gRoot);

		ADD(gPage, "specifiers", pageSpecifiers, "@16@0:8");
		ADD(gPage, "cnFakeNow:", pageFakeNow, "v24@0:8@16");
		ADD(gPage, "cnFakeCallNow:", pageFakeCallNow, "v24@0:8@16");
		ADD(gPage, "viewWillAppear:", pageViewWillAppear, "v20@0:8B16");
		objc_registerClassPair(gPage);

		ADD(gList, "specifiers", listSpecifiers, "@16@0:8");
		ADD(gList, "viewDidLoad", listViewDidLoad, "v16@0:8");
		ADD(gList, "cnAdd:", listAdd, "v24@0:8@16");
		ADD(gList, "tableView:canEditRowAtIndexPath:", listCanEdit, "B32@0:8@16@24");
		ADD(gList, "tableView:editingStyleForRowAtIndexPath:", listEditStyle, "q32@0:8@16@24");
		ADD(gList, "tableView:commitEditingStyle:forRowAtIndexPath:", listCommit, "v40@0:8@16q24@32");
		ADD(gList, "contactPicker:didSelectContact:", listContactPicked, "v32@0:8@16@24");
		Protocol *cp = objc_getProtocol("CNContactPickerDelegate");
		if (cp) class_addProtocol(gList, cp);
		objc_registerClassPair(gList);

		if (gApp) {
			ADD(gApp, "specifiers", appSpecifiers, "@16@0:8");
			ADD(gApp, "cnSoundGet:", soundGet, "@24@0:8@16");
			ADD(gApp, "cnSoundSet:specifier:", soundSet, "v32@0:8@16@24");
			ADD(gApp, "viewWillAppear:", appViewWillAppear, "v20@0:8B16");
			objc_registerClassPair(gApp);
		}

		ADD(gSounds, "viewDidLoad", soundsViewDidLoad, "v16@0:8");
		ADD(gSounds, "cnImport:", soundsImport, "v24@0:8@16");
		ADD(gSounds, "documentPicker:didPickDocumentsAtURLs:", soundsPicked, "v32@0:8@16@24");
		ADD(gSounds, "tableView:didSelectRowAtIndexPath:", soundsDidSelect, "v32@0:8@16@24");
		ADD(gSounds, "viewWillDisappear:", soundsViewWillDisappear, "v20@0:8B16");
		ADD(gSounds, "cnStopPreview:", stopPreviewAction, "v24@0:8@16");
		Protocol *dp = objc_getProtocol("UIDocumentPickerDelegate");
		if (dp) class_addProtocol(gSounds, dp);
		objc_registerClassPair(gSounds);

		registerMakerClasses();

		ADD(gTimeCell, "initWithStyle:reuseIdentifier:specifier:", timeCellInit, "@40@0:8q16@24@32");
		ADD(gTimeCell, "refreshCellContentsWithSpecifier:", timeCellRefresh, "v24@0:8@16");
		ADD(gTimeCell, "layoutSubviews", timeCellLayout, "v16@0:8");
		ADD(gTimeCell, "cnTimeChanged:", timeCellChanged, "v24@0:8@16");
		objc_registerClassPair(gTimeCell);
	}
}
