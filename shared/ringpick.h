// CustomNotis — which ring a CallKit app uses (shared by SpringBoard and the settings so both agree).
// Needs S() and Foundation. No @"" literals (on-device arm64e toolchain).
#pragma once

// The app's own ring from its bundle (top level, where CXProviderConfiguration.ringtoneSound looks):
// audio named *ringtone* / *ringing* / *incoming* / *ring*, never the caller-side ringback / re-ring /
// busy tones. Discord → call_ringing.mp3, Snapchat → ringtone_full.m4a, WhatsApp → …vc_ringtone_looped…
// No match (Telegram, Signal …) → no ringtoneSound → the iOS ringtone, like the app's real calls.
static int ringScore(NSString *name) {
	NSString *n = [name lowercaseString];
	if ([n rangeOfString:S("ring")].location == NSNotFound) return -1;
	const char *bad[] = {"ringback", "ringing-tone", "rering", "notification", "outgoing", "busy", "hangup", "end_call", "endcall", "dial", NULL};
	for (int i = 0; bad[i]; i++) if ([n rangeOfString:S(bad[i])].location != NSNotFound) return -1;
	int score = 1;
	if ([n rangeOfString:S("ringtone")].location != NSNotFound || [n rangeOfString:S("ringing")].location != NSNotFound
		|| [n rangeOfString:S("incoming")].location != NSNotFound) score += 4;
	if ([n rangeOfString:S("full")].location != NSNotFound || [n rangeOfString:S("loop")].location != NSNotFound) score += 2;
	if ([n rangeOfString:S("short")].location != NSNotFound) score -= 1;
	return score;
}
// apps where the user picks the call ringtone inside the app: read that choice
static NSString *appChosenRing(NSString *bid, NSString *bundle) {
	if (![bid isEqualToString:S("ch.threema.iapp")]) return nil;
	NSFileManager *fm = [NSFileManager defaultManager];
	NSString *base = S("/var/mobile/Containers/Shared/AppGroup");
	for (NSString *g in [fm contentsOfDirectoryAtPath:base error:NULL]) {
		NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:[base stringByAppendingFormat:S("/%@/Library/Preferences/group.ch.threema.plist"), g]];
		NSString *name = [d objectForKey:S("VoIPSound")]; // e.g. threema_best (Threema → Settings → Calls → Ringtone)
		if (![name isKindOfClass:[NSString class]] || ![name length] || [name isEqualToString:S("default")]) continue;
		for (NSString *ext in [NSArray arrayWithObjects:S("caf"), S("mp3"), S("m4a"), nil]) {
			NSString *f = [name stringByAppendingPathExtension:ext];
			if ([fm fileExistsAtPath:[bundle stringByAppendingPathComponent:f]]) return f;
		}
	}
	return nil;
}


static NSSet *ringExtensions(void) {
	return [NSSet setWithObjects:S("caf"), S("mp3"), S("m4a"), S("wav"), S("aiff"), S("aif"), S("m4r"), nil];
}

// file name of the app's own ring in its bundle (nil = the app has none → iOS ringtone)
static NSString *appRingFile(NSString *bid, NSString *bundle) {
	NSString *chosen = appChosenRing(bid, bundle);
	if (chosen) return chosen;
	NSFileManager *fm = [NSFileManager defaultManager];
	NSSet *ext = ringExtensions();
	NSString *pick = nil; int best = -1; unsigned long long bestSize = 0;
	for (NSString *f in [fm contentsOfDirectoryAtPath:bundle error:NULL]) {
		if (![ext containsObject:[[f pathExtension] lowercaseString]]) continue;
		int sc = ringScore(f);
		if (sc < 0) continue;
		unsigned long long size = [[fm attributesOfItemAtPath:[bundle stringByAppendingPathComponent:f] error:NULL] fileSize];
		if (sc > best || (sc == best && size > bestSize)) { best = sc; bestSize = size; pick = f; }
	}
	return pick;
}
