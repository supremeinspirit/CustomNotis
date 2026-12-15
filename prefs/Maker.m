// CustomNotis — Ringtone Maker, My Sounds and the iOS Sounds transfer.
// Included by Prefs.m (same runtime style: runtime classes, no @"" / boxed literals, MRC,
// every block handed to ObjC is Block_copy'd first).
//
// - Sources: Files app (document picker), Voice Memos (group.com.apple.VoiceMemos.shared,
//   CloudRecordings.db), a device folder browser (the paths Filza shows) and the CustomNotis folder.
// - Editor: waveform, start/end handles + 0.1 s steppers, preview of the selection, volume
//   20–200 %, Ringtone (≤ 40 s, GarageBand limit) / Text Tone (≤ 30 s, iOS notification sound limit).
// - Saving decodes anything AVFoundation reads (MP3, M4A, AAC, WAV, CAF, AIFF, FLAC …) and writes
//   AAC in an .m4r file into SOUND_DIR_C, metadata in META_C.
// - iOS Sounds: TLToneManager importTone:metadata:completionBlock: writes the tone into
//   /var/mobile/Media/Purchases + Ringtones.plist, the same store iTunes/GarageBand tones use, so it
//   shows in Settings → Sounds & Haptics. removeImportedToneWithIdentifier: takes it out again.

#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#include <sqlite3.h>

#define META_C "/var/jb/var/mobile/Library/CustomNotis/sounds.plist"
#define WORK_C "/var/jb/var/mobile/Library/CustomNotis/work" // readable by mediaparserd (it parses media for AVFoundation)
#define RING_MAX 40.0
#define TEXT_MAX 30.0

@interface NSObject (CNMakerPrivate)
+ (id)sharedToneManager;
- (void)importTone:(id)data metadata:(id)md completionBlock:(id)block;
- (void)removeImportedToneWithIdentifier:(id)ident;
- (BOOL)toneWithIdentifierIsValid:(id)ident;
- (id)currentToneIdentifierForAlertType:(long long)t;
- (void)setCurrentToneIdentifier:(id)ident forAlertType:(long long)t;
- (id)initForExportingURLs:(id)urls asCopy:(BOOL)c;

- (void)cnSetSource:(id)url edit:(id)file name:(id)name returnTo:(id)vc;
@end


// =====================================================================
// Metadata + helpers
// =====================================================================
static NSSet *audioExtensions(void) {
	return [NSSet setWithObjects:S("m4r"), S("m4a"), S("mp3"), S("caf"), S("wav"), S("aiff"), S("aif"), S("aifc"), S("aac"),
		S("flac"), S("mp4"), S("3gp"), S("amr"), S("au"), S("snd"), nil];
}

static NSMutableDictionary *metaLoad(void) {
	NSMutableDictionary *d = [NSMutableDictionary dictionaryWithContentsOfFile:S(META_C)];
	return d ? d : [NSMutableDictionary dictionary];
}
static void metaSave(NSDictionary *d) {
	[[NSFileManager defaultManager] createDirectoryAtPath:[S(META_C) stringByDeletingLastPathComponent]
		withIntermediateDirectories:YES attributes:nil error:NULL];
	[d writeToFile:S(META_C) atomically:YES];
}
static NSMutableDictionary *metaEntry(NSMutableDictionary *all, NSString *file) {
	NSMutableDictionary *e = [[[all objectForKey:file] mutableCopy] autorelease];
	if (![e isKindOfClass:[NSMutableDictionary class]]) e = [NSMutableDictionary dictionary];
	return e;
}

static NSString *soundPath(NSString *file) { return [S(SOUND_DIR_C) stringByAppendingPathComponent:file]; }

static NSString *workPath(NSString *ext) {
	NSFileManager *fm = [NSFileManager defaultManager];
	[fm createDirectoryAtPath:S(WORK_C) withIntermediateDirectories:YES attributes:nil error:NULL];
	return [S(WORK_C) stringByAppendingPathComponent:[[[NSUUID UUID] UUIDString] stringByAppendingPathExtension:ext]];
}
static void makeReadable(NSString *path) {
	[[NSFileManager defaultManager] setAttributes:[NSDictionary dictionaryWithObject:[NSNumber numberWithShort:0644] forKey:NSFilePosixPermissions]
		ofItemAtPath:path error:NULL];
}

static NSString *displayName(NSString *file) {
	NSString *n = [[metaLoad() objectForKey:file] objectForKey:S("Name")];
	return [n isKindOfClass:[NSString class]] && [n length] ? n : [file stringByDeletingPathExtension];
}

// .m4r is AAC in MP4, but AVFoundation does not map the extension; tell it the type
static AVURLAsset *audioAsset(NSURL *url) {
	NSDictionary *opt = nil;
	if ([[[url pathExtension] lowercaseString] isEqualToString:S("m4r")])
		opt = [NSDictionary dictionaryWithObject:S("audio/mp4") forKey:S("AVURLAssetOverrideMIMETypeKey")];
	return [AVURLAsset URLAssetWithURL:url options:opt];
}

static double audioDuration(NSString *path) {
	AVURLAsset *a = audioAsset([NSURL fileURLWithPath:path]);
	double d = CMTimeGetSeconds([a duration]);
	return isfinite(d) ? d : 0;
}

static NSString *formatTime(double t) {
	if (t < 0) t = 0;
	int m = (int)(t / 60);
	return [NSString stringWithFormat:S("%d:%05.2f"), m, t - m * 60];
}

static NSString *categoryOf(NSString *file, double duration) {
	NSString *c = [[metaLoad() objectForKey:file] objectForKey:S("Category")];
	if ([c isKindOfClass:[NSString class]]) return c;
	return duration > TEXT_MAX ? S("Ringtone") : S("Text Tone");
}

static NSString *safeFileName(NSString *name) {
	NSCharacterSet *bad = [NSCharacterSet characterSetWithCharactersInString:S("/\\:?*\"<>|")];
	NSString *n = [[[name componentsSeparatedByCharactersInSet:bad] componentsJoinedByString:S("-")]
		stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
	if (![n length]) n = S("Tone");
	NSString *f = [n stringByAppendingPathExtension:S("m4r")];
	NSFileManager *fm = [NSFileManager defaultManager];
	for (int i = 2; [fm fileExistsAtPath:soundPath(f)]; i++)
		f = [[NSString stringWithFormat:S("%@ %d"), n, i] stringByAppendingPathExtension:S("m4r")];
	return f;
}

static void showAlert(UIViewController *vc, NSString *title, NSString *msg) {
	UIAlertController *al = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
	[al addAction:[UIAlertAction actionWithTitle:S("OK") style:UIAlertActionStyleCancel handler:nil]];
	[vc presentViewController:al animated:YES completion:nil];
}

static void addAction(UIAlertController *al, NSString *title, UIAlertActionStyle style, void (^handler)(UIAlertAction *)) {
	void (^heap)(UIAlertAction *) = handler ? Block_copy(handler) : NULL;
	[al addAction:[UIAlertAction actionWithTitle:title style:style handler:heap]];
	if (heap) Block_release(heap);
}

static void runAsync(void (^work)(void)) {
	void (^heap)(void) = Block_copy(work);
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), heap);
	Block_release(heap);
}
static void runMain(void (^work)(void)) {
	void (^heap)(void) = Block_copy(work);
	dispatch_async(dispatch_get_main_queue(), heap);
	Block_release(heap);
}

// =====================================================================
// Audio: waveform + export (decode anything → trim → gain → AAC .m4r)
// =====================================================================
static NSDictionary *pcmSettings(double rate, int channels) {
	return [NSDictionary dictionaryWithObjectsAndKeys:
		[NSNumber numberWithUnsignedInt:kAudioFormatLinearPCM], AVFormatIDKey,
		[NSNumber numberWithDouble:rate], AVSampleRateKey,
		[NSNumber numberWithInt:channels], AVNumberOfChannelsKey,
		[NSNumber numberWithInt:16], AVLinearPCMBitDepthKey,
		[NSNumber numberWithBool:NO], AVLinearPCMIsFloatKey,
		[NSNumber numberWithBool:NO], AVLinearPCMIsBigEndianKey,
		[NSNumber numberWithBool:NO], AVLinearPCMIsNonInterleaved, nil];
}

// fills out[0..n) with peak levels 0..1, returns how many buckets got data
static int computePeaks(NSURL *url, double duration, float *out, int n) {
	memset(out, 0, sizeof(float) * n);
	if (duration <= 0) return 0;
	AVURLAsset *asset = audioAsset(url);
	NSArray *tracks = [asset tracksWithMediaType:AVMediaTypeAudio];
	if (![tracks count]) return 0;
	AVAssetReader *r = [AVAssetReader assetReaderWithAsset:asset error:NULL];
	AVAssetReaderAudioMixOutput *o = [AVAssetReaderAudioMixOutput assetReaderAudioMixOutputWithAudioTracks:tracks audioSettings:pcmSettings(8000, 1)];
	if (!r || ![r canAddOutput:o]) return 0;
	[r addOutput:o];
	if (![r startReading]) return 0;
	double perBucket = duration * 8000.0 / n;
	long long pos = 0;
	int used = 0;
	CMSampleBufferRef sb;
	while ((sb = [o copyNextSampleBuffer])) {
		CMBlockBufferRef bb = CMSampleBufferGetDataBuffer(sb);
		size_t len = bb ? CMBlockBufferGetDataLength(bb) : 0;
		if (len) {
			int16_t *buf = malloc(len);
			if (buf && CMBlockBufferCopyDataBytes(bb, 0, len, buf) == kCMBlockBufferNoErr) {
				size_t count = len / 2;
				for (size_t i = 0; i < count; i++, pos++) {
					int b = (int)(pos / perBucket);
					if (b >= n) b = n - 1;
					float v = fabsf(buf[i] / 32768.0f);
					if (v > out[b]) out[b] = v;
					if (b + 1 > used) used = b + 1;
				}
			}
			free(buf);
		}
		CFRelease(sb);
	}
	return used;
}

// returns nil on success, else a readable error
static NSString *exportTone(NSURL *src, double start, double end, float gain, NSString *dest) {
	AVURLAsset *asset = audioAsset(src);
	NSArray *tracks = [asset tracksWithMediaType:AVMediaTypeAudio];
	if (![tracks count]) return S("The file has no audio track this iPhone can read.");
	NSError *err = nil;
	AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:&err];
	if (!reader) return [err localizedDescription];
	const double rate = 44100;
	AVAssetReaderAudioMixOutput *out = [AVAssetReaderAudioMixOutput assetReaderAudioMixOutputWithAudioTracks:tracks audioSettings:pcmSettings(rate, 2)];
	if (![reader canAddOutput:out]) return S("This audio format cannot be decoded.");
	[reader addOutput:out];
	if (end > start) [reader setTimeRange:CMTimeRangeMake(CMTimeMakeWithSeconds(start, 44100), CMTimeMakeWithSeconds(end - start, 44100))];

	NSString *tmp = workPath(S("m4a"));
	AVAssetWriter *writer = [AVAssetWriter assetWriterWithURL:[NSURL fileURLWithPath:tmp] fileType:AVFileTypeAppleM4A error:&err];
	if (!writer) return [err localizedDescription];
	[writer setShouldOptimizeForNetworkUse:YES]; // moov atom first, like iTunes tones
	NSDictionary *aac = [NSDictionary dictionaryWithObjectsAndKeys:
		[NSNumber numberWithUnsignedInt:kAudioFormatMPEG4AAC], AVFormatIDKey,
		[NSNumber numberWithDouble:rate], AVSampleRateKey,
		[NSNumber numberWithInt:2], AVNumberOfChannelsKey,
		[NSNumber numberWithInt:192000], AVEncoderBitRateKey, nil];
	AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeAudio outputSettings:aac];
	[input setExpectsMediaDataInRealTime:NO];
	if (![writer canAddInput:input]) return S("The AAC encoder is not available.");
	[writer addInput:input];
	if (![reader startReading]) return [[reader error] localizedDescription] ?: S("Reading the audio failed.");
	if (![writer startWriting]) return [[writer error] localizedDescription] ?: S("Writing the tone failed.");

	double total = (end > start ? end - start : CMTimeGetSeconds([asset duration])) * rate;
	const double fade = 0.012 * rate; // 12 ms fade at both cuts, avoids clicks
	long long frame = 0;
	BOOL started = NO;
	NSString *failure = nil;
	CMSampleBufferRef sb;
	while ((sb = [out copyNextSampleBuffer])) {
		if (!started) { [writer startSessionAtSourceTime:CMSampleBufferGetPresentationTimeStamp(sb)]; started = YES; }
		CMBlockBufferRef bb = CMSampleBufferGetDataBuffer(sb);
		size_t len = bb ? CMBlockBufferGetDataLength(bb) : 0;
		if (len) {
			int16_t *buf = malloc(len);
			if (buf && CMBlockBufferCopyDataBytes(bb, 0, len, buf) == kCMBlockBufferNoErr) {
				size_t frames = len / 4;
				for (size_t i = 0; i < frames; i++, frame++) {
					float g = gain;
					if (frame < fade) g *= frame / fade;
					double left = total - frame;
					if (left < fade) g *= left > 0 ? left / fade : 0;
					for (int c = 0; c < 2; c++) {
						float v = buf[i * 2 + c] * g;
						buf[i * 2 + c] = v > 32767 ? 32767 : v < -32768 ? -32768 : (int16_t)v;
					}
				}
				CMBlockBufferReplaceDataBytes(buf, bb, 0, len);
			}
			free(buf);
		}
		while (![input isReadyForMoreMediaData] && [writer status] == AVAssetWriterStatusWriting) usleep(2000);
		BOOL ok = [input appendSampleBuffer:sb];
		CFRelease(sb);
		if (!ok) { failure = [[writer error] localizedDescription] ?: S("Encoding failed."); break; }
	}
	if (!failure && [reader status] == AVAssetReaderStatusFailed) failure = [[reader error] localizedDescription] ?: S("Reading the audio failed.");
	if (!failure && !started) failure = S("The selection contains no audio.");
	if (failure) { [reader cancelReading]; [writer cancelWriting]; [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL]; return failure; }
	[input markAsFinished];
	dispatch_semaphore_t sem = dispatch_semaphore_create(0);
	void (^done)(void) = ^{ dispatch_semaphore_signal(sem); };
	void (^heap)(void) = Block_copy(done);
	[writer finishWritingWithCompletionHandler:heap];
	Block_release(heap);
	long waited = dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC));
	dispatch_release(sem);
	(void)waited;
	if ([writer status] != AVAssetWriterStatusCompleted) {
		[[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
		return [[writer error] localizedDescription] ?: S("Finishing the tone failed.");
	}
	NSFileManager *fm = [NSFileManager defaultManager];
	[fm createDirectoryAtPath:[dest stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:NULL];
	[fm removeItemAtPath:dest error:NULL];
	if (![fm moveItemAtPath:tmp toPath:dest error:&err]) {
		BOOL copied = [fm copyItemAtPath:tmp toPath:dest error:&err];
		[fm removeItemAtPath:tmp error:NULL];
		if (!copied) return [err localizedDescription];
	}
	makeReadable(dest);
	return nil;
}

// =====================================================================
// iOS Sounds (ToneLibrary)
// =====================================================================
static id toneManager(void) {
	dlopen("/System/Library/PrivateFrameworks/ToneLibrary.framework/ToneLibrary", RTLD_LAZY);
	Class c = objc_getClass("TLToneManager");
	return c ? [c sharedToneManager] : nil;
}

static NSString *iosToneID(NSString *file) {
	NSString *i = [[metaLoad() objectForKey:file] objectForKey:S("iOSTone")];
	if (![i isKindOfClass:[NSString class]] || ![i length]) return nil;
	id tm = toneManager();
	if ([tm respondsToSelector:@selector(toneWithIdentifierIsValid:)] && ![tm toneWithIdentifierIsValid:i]) return nil;
	return i;
}

static void iosRemove(NSString *file) {
	NSString *i = iosToneID(file);
	if (i) [toneManager() removeImportedToneWithIdentifier:i];
	NSMutableDictionary *all = metaLoad();
	NSMutableDictionary *e = metaEntry(all, file);
	[e removeObjectForKey:S("iOSTone")];
	[all setObject:e forKey:file];
	metaSave(all);
}

// imports (or re-imports) the tone; keeps it selected where iOS used the old copy.
// done(nil) on success, done(error) otherwise; called on the main queue.
static void iosImport(NSString *file, void (^done)(NSString *error)) {
	void (^finish)(NSString *) = Block_copy(done);
	runAsync(^{
		id tm = toneManager();
		if (![tm respondsToSelector:@selector(importTone:metadata:completionBlock:)]) {
			runMain(^{ finish(S("ToneLibrary import is not available on this iOS version.")); Block_release(finish); });
			return;
		}
		NSString *path = soundPath(file);
		NSString *ext = [[file pathExtension] lowercaseString];
		NSString *source = path, *tmp = nil;
		if (![ext isEqualToString:S("m4r")] && ![ext isEqualToString:S("m4a")]) {
			// iOS tones are AAC files with .m4r — convert other formats first
			tmp = workPath(S("m4r"));
			NSString *err = exportTone([NSURL fileURLWithPath:path], 0, 0, 1.0, tmp);
			if (err) { runMain(^{ finish(err); Block_release(finish); }); return; }
			source = tmp;
		}
		NSData *data = [NSData dataWithContentsOfFile:source];
		if (tmp) [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
		if (![data length]) { runMain(^{ finish(S("The sound file could not be read.")); Block_release(finish); }); return; }
		double dur = audioDuration(path);
		BOOL ring = [categoryOf(file, dur) isEqualToString:S("Ringtone")];
		NSMutableDictionary *md = [NSMutableDictionary dictionary];
		[md setObject:displayName(file) forKey:S("Name")];
		[md setObject:[NSNumber numberWithLongLong:(long long)llround(dur * 1000)] forKey:S("Total Time")];
		[md setObject:ring ? S("ringtone") : S("tone") forKey:S("Media Kind")];
		[md setObject:[NSNumber numberWithBool:NO] forKey:S("Protected Content")];

		NSString *old = iosToneID(file);
		NSMutableArray *usedFor = [NSMutableArray array];
		if (old) for (long long t = 1; t <= 32; t++)
			if ([[tm currentToneIdentifierForAlertType:t] isEqual:old]) [usedFor addObject:[NSNumber numberWithLongLong:t]];

		void (^completion)(BOOL, NSString *) = ^(BOOL ok, NSString *ident) {
			if (ok && [ident length]) {
				if (old && ![old isEqualToString:ident]) {
					for (NSNumber *t in usedFor) [tm setCurrentToneIdentifier:ident forAlertType:[t longLongValue]];
					[tm removeImportedToneWithIdentifier:old];
				}
				NSMutableDictionary *all = metaLoad();
				NSMutableDictionary *e = metaEntry(all, file);
				[e setObject:ident forKey:S("iOSTone")];
				[all setObject:e forKey:file];
				metaSave(all);
			}
			NSString *msg = ok && [ident length] ? nil : S("iOS refused the tone.");
			runMain(^{ finish(msg); Block_release(finish); });
		};
		void (^heap)(BOOL, NSString *) = Block_copy(completion);
		[tm importTone:data metadata:md completionBlock:heap];
		Block_release(heap);
	});
}

// =====================================================================
// Waveform view
// =====================================================================
#define WAVE_N 240
typedef struct {
	float peaks[WAVE_N];
	int count;
	double duration, start, end, playhead;
	int drag; // 0 start, 1 end
	id owner; // not retained (the maker owns the view)
} Wave;

static Wave *waveState(id view) {
	Ivar iv = class_getInstanceVariable(gWave, "_cnWave");
	return *(Wave **)((char *)view + ivar_getOffset(iv));
}

static id waveInit(id self, SEL _cmd, CGRect frame) {
	struct objc_super sup = { self, class_getSuperclass(gWave) };
	self = ((id (*)(struct objc_super *, SEL, CGRect))objc_msgSendSuper)(&sup, _cmd, frame);
	if (!self) return self;
	Ivar iv = class_getInstanceVariable(gWave, "_cnWave");
	*(Wave **)((char *)self + ivar_getOffset(iv)) = calloc(1, sizeof(Wave));
	waveState(self)->playhead = -1;
	[(UIView *)self setBackgroundColor:[UIColor secondarySystemGroupedBackgroundColor]];
	[[(UIView *)self layer] setCornerRadius:12];
	[(UIView *)self setClipsToBounds:YES];
	UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:sel_registerName("cnPan:")];
	[(UIView *)self addGestureRecognizer:pan];
	[pan release];
	return self;
}

static void waveDealloc(id self, SEL _cmd) {
	free(waveState(self));
	callSuperVoid(self, gWave, _cmd);
}

static void waveDraw(id self, SEL _cmd, CGRect rect) {
	Wave *w = waveState(self);
	CGRect b = [(UIView *)self bounds];
	CGFloat W = b.size.width, H = b.size.height, mid = H / 2;
	if (w->duration <= 0) return;
	CGFloat xs = w->start / w->duration * W, xe = w->end / w->duration * W;
	[[[UIColor systemYellowColor] colorWithAlphaComponent:0.18] setFill];
	UIRectFill(CGRectMake(xs, 0, xe - xs, H));
	CGFloat bar = W / WAVE_N;
	for (int i = 0; i < WAVE_N; i++) {
		CGFloat x = i * bar;
		BOOL inside = x + bar / 2 >= xs && x + bar / 2 <= xe;
		[(inside ? [UIColor labelColor] : [UIColor tertiaryLabelColor]) setFill];
		CGFloat h = MAX(1.5, w->peaks[i] * (H - 16));
		UIRectFill(CGRectMake(x + bar * 0.15, mid - h / 2, MAX(1, bar * 0.7), h));
	}
	[[UIColor systemYellowColor] setFill];
	[[UIBezierPath bezierPathWithRoundedRect:CGRectMake(xs, 0, 5, H) cornerRadius:2.5] fill];
	[[UIBezierPath bezierPathWithRoundedRect:CGRectMake(xe - 5, 0, 5, H) cornerRadius:2.5] fill];
	if (w->playhead >= 0) {
		[[UIColor systemRedColor] setFill];
		UIRectFill(CGRectMake(w->playhead / w->duration * W - 1, 0, 2, H));
	}
}

static void wavePan(id self, SEL _cmd, UIPanGestureRecognizer *g) {
	Wave *w = waveState(self);
	if (w->duration <= 0) return;
	CGFloat W = [(UIView *)self bounds].size.width;
	CGFloat x = [g locationInView:self].x;
	double t = MAX(0, MIN(w->duration, x / W * w->duration));
	if ([g state] == UIGestureRecognizerStateBegan) w->drag = fabs(t - w->start) <= fabs(t - w->end) ? 0 : 1;
	((void (*)(id, SEL, int, double))objc_msgSend)(w->owner, sel_registerName("cnHandle:moved:"), w->drag, t);
}

// =====================================================================
// Editor
// =====================================================================
typedef struct {
	NSURL *src; NSString *editFile, *suggest; UIViewController *returnTo;
	double duration, start, end; float gain; int mode; BOOL busy;
	AVAudioPlayer *player; NSTimer *timer;
	UIView *wave; UILabel *startL, *endL, *lenL, *gainL, *info;
	UIStepper *startS, *endS; UISlider *gainSlider; UISegmentedControl *seg; UIButton *play;
	UIActivityIndicatorView *spin;
} Maker;

static Maker *makerState(id vc) {
	Ivar iv = class_getInstanceVariable(gMaker, "_cnMaker");
	Maker **p = (Maker **)((char *)vc + ivar_getOffset(iv));
	if (!*p) *p = calloc(1, sizeof(Maker));
	return *p;
}

static double makerMax(Maker *m) { return m->mode == 0 ? RING_MAX : TEXT_MAX; }

static void makerSetSource(id self, SEL _cmd, NSURL *url, NSString *editFile, NSString *name, UIViewController *returnTo) {
	Maker *m = makerState(self);
	m->src = [url retain];
	m->editFile = [editFile retain];
	m->suggest = [name retain];
	m->returnTo = returnTo; // stays in the navigation stack below us
	m->gain = 1.0;
}

static void makerStopPlayback(Maker *m) {
	[m->timer invalidate]; [m->timer release]; m->timer = nil;
	[m->player stop];
	[m->play setTitle:S("Play selection") forState:UIControlStateNormal];
	[m->play setImage:[UIImage systemImageNamed:S("play.fill")] forState:UIControlStateNormal];
	if (m->wave) { waveState(m->wave)->playhead = -1; [m->wave setNeedsDisplay]; }
}

static void makerRefresh(Maker *m) {
	Wave *w = m->wave ? waveState(m->wave) : NULL;
	if (w) { w->start = m->start; w->end = m->end; w->duration = m->duration; [m->wave setNeedsDisplay]; }
	[m->startL setText:[NSString stringWithFormat:S("Start  %@"), formatTime(m->start)]];
	[m->endL setText:[NSString stringWithFormat:S("End  %@"), formatTime(m->end)]];
	double len = m->end - m->start;
	[m->lenL setText:[NSString stringWithFormat:S("Length %.2f s of max. %.0f s  ·  file %@"), len, makerMax(m), formatTime(m->duration)]];
	[m->startS setMaximumValue:MAX(0.1, m->duration)]; [m->startS setValue:m->start];
	[m->endS setMaximumValue:MAX(0.1, m->duration)]; [m->endS setValue:m->end];
	[m->gainL setText:m->gain > 1.001 ? [NSString stringWithFormat:S("Volume %.0f %% (the boost above 100 %% is applied when saving)"), m->gain * 100]
		: [NSString stringWithFormat:S("Volume %.0f %%"), m->gain * 100]];
	if (m->player) [m->player setVolume:MIN(1.0, m->gain)];
}

// keeps 0 ≤ start < end ≤ duration and end - start ≤ max; `moved` = which side the user changed
static void makerClamp(Maker *m, int moved) {
	double minLen = MIN(0.3, m->duration), maxLen = MIN(makerMax(m), m->duration);
	m->start = MAX(0, MIN(m->start, m->duration - minLen));
	m->end = MAX(minLen, MIN(m->end, m->duration));
	if (moved == 0) {
		if (m->end - m->start < minLen) m->end = MIN(m->duration, m->start + minLen);
		if (m->end - m->start > maxLen) m->end = m->start + maxLen;
	} else {
		if (m->end - m->start < minLen) m->start = MAX(0, m->end - minLen);
		if (m->end - m->start > maxLen) m->start = m->end - maxLen;
	}
}

static void makerHandleMoved(id self, SEL _cmd, int which, double t) {
	Maker *m = makerState(self);
	if (which == 0) m->start = t; else m->end = t;
	makerClamp(m, which);
	makerRefresh(m);
}

static UILabel *mkLabel(CGFloat size, UIColor *color) {
	UILabel *l = [[[UILabel alloc] init] autorelease];
	[l setFont:[UIFont monospacedDigitSystemFontOfSize:size weight:UIFontWeightRegular]];
	[l setTextColor:color];
	[l setNumberOfLines:0];
	return l;
}

static UIView *rowWith(UIView *a, UIView *b) {
	UIStackView *s = [[[UIStackView alloc] initWithArrangedSubviews:[NSArray arrayWithObjects:a, b, nil]] autorelease];
	[s setAxis:UILayoutConstraintAxisHorizontal];
	[s setAlignment:UIStackViewAlignmentCenter];
	[s setSpacing:12];
	return s;
}

static void makerViewDidLoad(id self, SEL _cmd) {
	callSuperVoid(self, gMaker, _cmd);
	Maker *m = makerState(self);
	UIViewController *vc = self;
	[vc setTitle:m->editFile ? S("Edit Tone") : S("Ringtone Maker")];
	[[vc view] setBackgroundColor:[UIColor systemGroupedBackgroundColor]];
	UIBarButtonItem *cancel = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:sel_registerName("cnCancel:")];
	UIBarButtonItem *save = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemSave target:self action:sel_registerName("cnSave:")];
	[[vc navigationItem] setLeftBarButtonItem:cancel];
	[[vc navigationItem] setRightBarButtonItem:save];
	[[vc navigationItem] setHidesBackButton:YES];
	[cancel release]; [save release];

	UIScrollView *scroll = [[[UIScrollView alloc] init] autorelease];
	[scroll setTranslatesAutoresizingMaskIntoConstraints:NO];
	[scroll setAlwaysBounceVertical:YES];
	[[vc view] addSubview:scroll];
	UIStackView *stack = [[[UIStackView alloc] init] autorelease];
	[stack setAxis:UILayoutConstraintAxisVertical];
	[stack setSpacing:14];
	[stack setTranslatesAutoresizingMaskIntoConstraints:NO];
	[scroll addSubview:stack];
	UILayoutGuide *safe = [[vc view] safeAreaLayoutGuide];
	[NSLayoutConstraint activateConstraints:[NSArray arrayWithObjects:
		[[scroll topAnchor] constraintEqualToAnchor:[safe topAnchor]],
		[[scroll bottomAnchor] constraintEqualToAnchor:[[vc view] bottomAnchor]],
		[[scroll leadingAnchor] constraintEqualToAnchor:[[vc view] leadingAnchor]],
		[[scroll trailingAnchor] constraintEqualToAnchor:[[vc view] trailingAnchor]],
		[[stack topAnchor] constraintEqualToAnchor:[[scroll contentLayoutGuide] topAnchor] constant:16],
		[[stack bottomAnchor] constraintEqualToAnchor:[[scroll contentLayoutGuide] bottomAnchor] constant:-24],
		[[stack leadingAnchor] constraintEqualToAnchor:[safe leadingAnchor] constant:16],
		[[stack trailingAnchor] constraintEqualToAnchor:[safe trailingAnchor] constant:-16], nil]];

	m->info = [mkLabel(15, [UIColor secondaryLabelColor]) retain];
	[m->info setText:[NSString stringWithFormat:S("%@\nLoading…"), [[m->src path] lastPathComponent]]];
	[stack addArrangedSubview:m->info];

	m->seg = [[UISegmentedControl alloc] initWithItems:[NSArray arrayWithObjects:S("Ringtone (max. 40 s)"), S("Text Tone (max. 30 s)"), nil]];
	[m->seg addTarget:self action:sel_registerName("cnMode:") forControlEvents:UIControlEventValueChanged];
	[stack addArrangedSubview:m->seg];

	m->wave = [[gWave alloc] initWithFrame:CGRectMake(0, 0, 0, 0)];
	waveState(m->wave)->owner = self;
	[[[m->wave heightAnchor] constraintEqualToConstant:150] setActive:YES];
	[stack addArrangedSubview:m->wave];
	UILabel *hint = mkLabel(13, [UIColor secondaryLabelColor]);
	[hint setText:S("Drag the yellow handles to choose the part. Use − / + for 0.1 s steps.")];
	[stack addArrangedSubview:hint];

	m->startL = [mkLabel(17, [UIColor labelColor]) retain];
	m->startS = [[UIStepper alloc] init];
	[m->startS setStepValue:0.1]; [m->startS setMinimumValue:0]; [m->startS setAutorepeat:YES];
	[m->startS addTarget:self action:sel_registerName("cnStepStart:") forControlEvents:UIControlEventValueChanged];
	[stack addArrangedSubview:rowWith(m->startL, m->startS)];
	m->endL = [mkLabel(17, [UIColor labelColor]) retain];
	m->endS = [[UIStepper alloc] init];
	[m->endS setStepValue:0.1]; [m->endS setMinimumValue:0]; [m->endS setAutorepeat:YES];
	[m->endS addTarget:self action:sel_registerName("cnStepEnd:") forControlEvents:UIControlEventValueChanged];
	[stack addArrangedSubview:rowWith(m->endL, m->endS)];
	m->lenL = [mkLabel(14, [UIColor secondaryLabelColor]) retain];
	[stack addArrangedSubview:m->lenL];

	m->play = [[UIButton buttonWithType:UIButtonTypeSystem] retain];
	[[m->play titleLabel] setFont:[UIFont systemFontOfSize:17 weight:UIFontWeightSemibold]];
	[m->play addTarget:self action:sel_registerName("cnPlay:") forControlEvents:UIControlEventTouchUpInside];
	[m->play setBackgroundColor:[UIColor secondarySystemGroupedBackgroundColor]];
	[[m->play layer] setCornerRadius:12];
	[[[m->play heightAnchor] constraintEqualToConstant:48] setActive:YES];
	[stack addArrangedSubview:m->play];

	m->gainL = [mkLabel(15, [UIColor labelColor]) retain];
	[stack addArrangedSubview:m->gainL];
	m->gainSlider = [[UISlider alloc] init];
	[m->gainSlider setMinimumValue:0.2]; [m->gainSlider setMaximumValue:2.0]; [m->gainSlider setValue:1.0];
	[m->gainSlider setMinimumValueImage:[UIImage systemImageNamed:S("speaker.fill")]];
	[m->gainSlider setMaximumValueImage:[UIImage systemImageNamed:S("speaker.wave.3.fill")]];
	[m->gainSlider addTarget:self action:sel_registerName("cnGain:") forControlEvents:UIControlEventValueChanged];
	[stack addArrangedSubview:m->gainSlider];

	m->spin = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
	[m->spin setHidesWhenStopped:YES];
	[stack addArrangedSubview:m->spin];

	// load
	m->duration = audioDuration([m->src path]);
	NSString *file = m->editFile;
	if (file) m->mode = [categoryOf(file, m->duration) isEqualToString:S("Ringtone")] ? 0 : 1;
	else m->mode = m->duration > TEXT_MAX ? 0 : 1;
	[m->seg setSelectedSegmentIndex:m->mode];
	m->start = 0;
	m->end = MIN(m->duration, makerMax(m));
	m->player = [[AVAudioPlayer alloc] initWithContentsOfURL:m->src error:NULL];
	[m->player prepareToPlay];
	NSString *ext = [[[m->src path] pathExtension] uppercaseString];
	if (m->duration <= 0 || !m->player) {
		[m->info setText:[NSString stringWithFormat:S("%@\nThis file cannot be read as audio on this iPhone."), [[m->src path] lastPathComponent]]];
		[[[vc navigationItem] rightBarButtonItem] setEnabled:NO];
		[m->play setEnabled:NO];
	} else {
		[m->info setText:[NSString stringWithFormat:S("%@\n%@ · %@ · saved as AAC (.m4r)"), [[m->src path] lastPathComponent], [ext length] ? ext : S("Audio"), formatTime(m->duration)]];
	}
	makerStopPlayback(m);
	makerClamp(m, 1);
	makerRefresh(m);
	if (m->duration > 0) {
		NSURL *src = [[m->src retain] autorelease];
		double dur = m->duration;
		UIView *wave = [[m->wave retain] autorelease];
		[wave retain];
		runAsync(^{
			float *peaks = calloc(WAVE_N, sizeof(float));
			int used = computePeaks(src, dur, peaks, WAVE_N);
			float mx = 0.05f;
			for (int i = 0; i < WAVE_N; i++) if (peaks[i] > mx) mx = peaks[i];
			for (int i = 0; i < WAVE_N; i++) peaks[i] /= mx;
			runMain(^{
				Wave *w = waveState(wave);
				memcpy(w->peaks, peaks, sizeof(float) * WAVE_N);
				w->count = used;
				[wave setNeedsDisplay];
				[wave release];
				free(peaks);
			});
		});
	}
}

static void makerViewWillDisappear(id self, SEL _cmd, BOOL animated) {
	callSuperBool(self, gMaker, _cmd, animated);
	makerStopPlayback(makerState(self));
}

static void makerDealloc(id self, SEL _cmd) {
	Maker *m = makerState(self);
	makerStopPlayback(m);
	[m->src release]; [m->editFile release]; [m->suggest release]; [m->player release];
	[m->wave release]; [m->startL release]; [m->endL release]; [m->lenL release]; [m->gainL release]; [m->info release];
	[m->startS release]; [m->endS release]; [m->gainSlider release]; [m->seg release]; [m->play release]; [m->spin release];
	free(m);
	callSuperVoid(self, gMaker, _cmd);
}

static void makerMode(id self, SEL _cmd, UISegmentedControl *s) {
	Maker *m = makerState(self);
	m->mode = (int)[s selectedSegmentIndex];
	makerClamp(m, 1);
	makerRefresh(m);
}
static void makerStepStart(id self, SEL _cmd, UIStepper *s) {
	Maker *m = makerState(self); m->start = [s value]; makerClamp(m, 0); makerRefresh(m);
}
static void makerStepEnd(id self, SEL _cmd, UIStepper *s) {
	Maker *m = makerState(self); m->end = [s value]; makerClamp(m, 1); makerRefresh(m);
}
static void makerGain(id self, SEL _cmd, UISlider *s) {
	Maker *m = makerState(self); m->gain = roundf([s value] * 20) / 20; makerRefresh(m);
}

static void makerTick(id self, SEL _cmd, NSTimer *t) {
	Maker *m = makerState(self);
	double now = [m->player currentTime];
	if (![m->player isPlaying] || now >= m->end) { makerStopPlayback(m); return; }
	waveState(m->wave)->playhead = now;
	[m->wave setNeedsDisplay];
}

static void makerPlay(id self, SEL _cmd, id sender) {
	Maker *m = makerState(self);
	if (m->timer) { makerStopPlayback(m); return; }
	id session = [objc_getClass("AVAudioSession") sharedInstance];
	[session setCategory:AVAudioSessionCategoryPlayback error:nil];
	[session setActive:YES error:nil];
	if (gPreview) previewStop();
	[m->player setVolume:MIN(1.0, m->gain)];
	[m->player setCurrentTime:m->start];
	if (![m->player play]) return;
	m->timer = [[NSTimer scheduledTimerWithTimeInterval:0.03 target:self selector:sel_registerName("cnTick:") userInfo:nil repeats:YES] retain];
	[m->play setTitle:S("Stop") forState:UIControlStateNormal];
	[m->play setImage:[UIImage systemImageNamed:S("stop.fill")] forState:UIControlStateNormal];
}

static void makerCancel(id self, SEL _cmd, id sender) {
	Maker *m = makerState(self);
	if (m->busy) return;
	makerStopPlayback(m);
	UINavigationController *nav = [(UIViewController *)self navigationController];
	if (m->returnTo && [[nav viewControllers] containsObject:m->returnTo]) [nav popToViewController:m->returnTo animated:YES];
	else [nav popViewControllerAnimated:YES];
}

static void makerFinish(id self, NSString *name, NSString *existingFile) {
	Maker *m = makerState(self);
	m->busy = YES;
	makerStopPlayback(m);
	[m->spin startAnimating];
	[[(UIViewController *)self navigationItem] rightBarButtonItem].enabled = NO;
	NSString *file = existingFile ? existingFile : safeFileName(name);
	if (existingFile && ![[[file pathExtension] lowercaseString] isEqualToString:S("m4r")]) {
		// an edited MP3/WAV/… becomes an .m4r next to it; the old file goes away below
		file = safeFileName([file stringByDeletingPathExtension]);
	}
	NSString *dest = soundPath(file);
	NSURL *src = [[m->src retain] autorelease];
	double start = m->start, end = m->end;
	float gain = m->gain;
	NSString *category = m->mode == 0 ? S("Ringtone") : S("Text Tone");
	id vc = [self retain];
	NSString *oldFile = [existingFile retain];
	[file retain]; [name retain];
	runAsync(^{
		NSString *err = exportTone(src, start, end, gain, dest);
		runMain(^{
			Maker *mm = makerState(vc);
			mm->busy = NO;
			[mm->spin stopAnimating];
			[[(UIViewController *)vc navigationItem] rightBarButtonItem].enabled = YES;
			if (err) {
				showAlert(vc, S("Saving failed"), err);
			} else {
				NSMutableDictionary *all = metaLoad();
				NSMutableDictionary *e = metaEntry(all, oldFile ? oldFile : file);
				if (oldFile && ![oldFile isEqualToString:file]) {
					[all removeObjectForKey:oldFile];
					[[NSFileManager defaultManager] removeItemAtPath:soundPath(oldFile) error:NULL];
				}
				[e setObject:name forKey:S("Name")];
				[e setObject:category forKey:S("Category")];
				[e setObject:[NSNumber numberWithDouble:end - start] forKey:S("Duration")];
				[e setObject:[NSDate date] forKey:S("Created")];
				[all setObject:e forKey:file];
				metaSave(all);
				notify_post(CHANGED_C);
				BOOL wasInIOS = [[e objectForKey:S("iOSTone")] length] > 0;
				UIViewController *back = mm->returnTo;
				UINavigationController *nav = [(UIViewController *)vc navigationController];
				NSString *msg = [NSString stringWithFormat:S("“%@” is in My Sounds and in every Custom Sound list."), name];
				void (^after)(void) = ^{
					if (back && [[nav viewControllers] containsObject:back]) [nav popToViewController:back animated:YES];
					else [nav popViewControllerAnimated:YES];
					UIViewController *top = back ? back : [nav topViewController];
					if (top) showAlert(top, S("Saved"), msg);
				};
				if (wasInIOS) {
					void (^afterCopy)(void) = Block_copy(after);
					iosImport(file, ^(NSString *ierr) {
						afterCopy();
						if (ierr) { UIViewController *t = back ? back : [nav topViewController]; if (t) showAlert(t, S("iOS Sounds not updated"), ierr); }
						Block_release(afterCopy);
					});
				} else after();
			}
			[vc release]; [oldFile release]; [file release]; [name release];
		});
	});
}

static void makerSave(id self, SEL _cmd, id sender) {
	Maker *m = makerState(self);
	if (m->busy || m->duration <= 0) return;
	if (m->editFile) { makerFinish(self, displayName(m->editFile), m->editFile); return; }
	UIAlertController *al = [UIAlertController alertControllerWithTitle:S("Save tone") message:S("Name shown in CustomNotis and in iOS Sounds")
		preferredStyle:UIAlertControllerStyleAlert];
	NSString *suggest = [m->suggest length] ? m->suggest : [[[m->src path] lastPathComponent] stringByDeletingPathExtension];
	void (^cfg)(UITextField *) = ^(UITextField *tf) { [tf setText:suggest]; [tf setClearButtonMode:UITextFieldViewModeWhileEditing]; };
	void (^cfgHeap)(UITextField *) = Block_copy(cfg);
	[al addTextFieldWithConfigurationHandler:cfgHeap];
	Block_release(cfgHeap);
	id vc = self;
	UIAlertController *alert = al;
	addAction(al, S("Cancel"), UIAlertActionStyleCancel, nil);
	addAction(al, S("Save"), UIAlertActionStyleDefault, ^(UIAlertAction *x) {
		NSString *n = [[[[alert textFields] firstObject] text] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
		makerFinish(vc, [n length] ? n : suggest, nil);
	});
	[(UIViewController *)self presentViewController:al animated:YES completion:nil];
}

static void openMaker(UIViewController *from, NSURL *src, NSString *editFile, NSString *name, UIViewController *returnTo) {
	id m = [[gMaker alloc] init];
	[m cnSetSource:src edit:editFile name:name returnTo:returnTo ? returnTo : from];
	[[from navigationController] pushViewController:m animated:YES];
	[m release];
}

// =====================================================================
// Source lists: device folders (Filza paths) and Voice Memos
// =====================================================================
static const char kItemsKey = 0, kReturnKey = 0, kDirKey = 0, kMusicKey = 0;

static NSString *voiceMemosDir(void) {
	NSString *base = S("/var/mobile/Containers/Shared/AppGroup");
	for (NSString *d in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:base error:NULL]) {
		NSString *dir = [base stringByAppendingPathComponent:d];
		NSDictionary *md = [NSDictionary dictionaryWithContentsOfFile:[dir stringByAppendingPathComponent:S(".com.apple.mobile_container_manager.metadata.plist")]];
		if ([[md objectForKey:S("MCMMetadataIdentifier")] isEqual:S("group.com.apple.VoiceMemos.shared")])
			return [dir stringByAppendingPathComponent:S("Recordings")];
	}
	return nil;
}

static NSArray *voiceMemoItems(void) {
	NSMutableArray *items = [NSMutableArray array];
	NSString *dir = voiceMemosDir();
	if (!dir) return items;
	sqlite3 *db = NULL;
	NSString *dbPath = [NSString stringWithFormat:S("file:%@?mode=ro"), [dir stringByAppendingPathComponent:S("CloudRecordings.db")]];
	if (sqlite3_open_v2([dbPath UTF8String], &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, NULL) != SQLITE_OK) { if (db) sqlite3_close(db); return items; }
	sqlite3_stmt *st = NULL;
	const char *q = "SELECT ZPATH, ZENCRYPTEDTITLE, ZCUSTOMLABEL, ZDURATION FROM ZCLOUDRECORDING WHERE ZPATH IS NOT NULL ORDER BY ZDATE DESC";
	if (sqlite3_prepare_v2(db, q, -1, &st, NULL) == SQLITE_OK) {
		while (sqlite3_step(st) == SQLITE_ROW) {
			const char *p = (const char *)sqlite3_column_text(st, 0);
			const char *t = (const char *)sqlite3_column_text(st, 1);
			const char *l = (const char *)sqlite3_column_text(st, 2);
			double dur = sqlite3_column_double(st, 3);
			if (!p) continue;
			NSString *path = [dir stringByAppendingPathComponent:S(p)];
			if (![[NSFileManager defaultManager] isReadableFileAtPath:path]) continue; // only in iCloud
			NSString *title = t && *t ? S(t) : (l && *l ? S(l) : [S(p) stringByDeletingPathExtension]);
			[items addObject:[NSDictionary dictionaryWithObjectsAndKeys:title, S("t"), formatTime(dur), S("st"), path, S("p"), nil]];
		}
		sqlite3_finalize(st);
	}
	sqlite3_close(db);
	return items;
}

// downloaded/purchased songs of the Music app; Apple Music downloads (.movpkg, FairPlay) cannot be decoded
static int gProtectedSongs;
static NSArray *musicItems(void) {
	NSMutableArray *items = [NSMutableArray array];
	gProtectedSongs = 0;
	sqlite3 *db = NULL;
	if (sqlite3_open_v2("file:/var/mobile/Media/iTunes_Control/iTunes/MediaLibrary.sqlitedb?mode=ro", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, NULL) != SQLITE_OK) {
		if (db) sqlite3_close(db);
		return items;
	}
	const char *q = "SELECT e.title, b.path, e.location, e.total_time_ms, a.item_artist FROM item_extra e JOIN item i ON i.item_pid = e.item_pid "
		"LEFT JOIN base_location b ON b.base_location_id = i.base_location_id LEFT JOIN item_artist a ON a.item_artist_pid = i.item_artist_pid "
		"WHERE e.location != '' ORDER BY e.title COLLATE NOCASE";
	sqlite3_stmt *st = NULL;
	NSSet *ext = audioExtensions();
	if (sqlite3_prepare_v2(db, q, -1, &st, NULL) == SQLITE_OK) {
		while (sqlite3_step(st) == SQLITE_ROW) {
			const char *t = (const char *)sqlite3_column_text(st, 0), *b = (const char *)sqlite3_column_text(st, 1);
			const char *l = (const char *)sqlite3_column_text(st, 2), *ar = (const char *)sqlite3_column_text(st, 4);
			if (!b || !l) continue;
			NSString *path = [[S("/var/mobile/Media") stringByAppendingPathComponent:S(b)] stringByAppendingPathComponent:S(l)];
			NSString *e = [[path pathExtension] lowercaseString];
			if (![ext containsObject:e] && ![e isEqualToString:S("m4p")]) { gProtectedSongs++; continue; }
			if (![[NSFileManager defaultManager] isReadableFileAtPath:path]) continue;
			if ([[AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:path] options:nil] hasProtectedContent]) { gProtectedSongs++; continue; }
			NSString *sub = formatTime(sqlite3_column_int64(st, 3) / 1000.0);
			if (ar && *ar) sub = [NSString stringWithFormat:S("%s · %@"), ar, sub];
			[items addObject:[NSDictionary dictionaryWithObjectsAndKeys:t ? S(t) : S(l), S("t"), sub, S("st"), path, S("p"), nil]];
		}
		sqlite3_finalize(st);
	}
	sqlite3_close(db);
	return items;
}

static NSArray *folderItems(NSString *dir) {
	NSMutableArray *dirs = [NSMutableArray array], *files = [NSMutableArray array];
	NSFileManager *fm = [NSFileManager defaultManager];
	NSSet *ext = audioExtensions();
	NSArray *names = [[fm contentsOfDirectoryAtPath:dir error:NULL] sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
	for (NSString *n in names) {
		if ([n hasPrefix:S(".")]) continue;
		NSString *p = [dir stringByAppendingPathComponent:n];
		BOOL isDir = NO;
		if (![fm fileExistsAtPath:p isDirectory:&isDir]) continue;
		if (isDir) [dirs addObject:[NSDictionary dictionaryWithObjectsAndKeys:n, S("t"), p, S("p"), [NSNumber numberWithBool:YES], S("d"), nil]];
		else if ([ext containsObject:[[n pathExtension] lowercaseString]]) {
			unsigned long long size = [[fm attributesOfItemAtPath:p error:NULL] fileSize];
			NSString *st = [NSByteCountFormatter stringFromByteCount:(long long)size countStyle:NSByteCountFormatterCountStyleFile];
			[files addObject:[NSDictionary dictionaryWithObjectsAndKeys:n, S("t"), st, S("st"), p, S("p"), nil]];
		}
	}
	[dirs addObjectsFromArray:files];
	return dirs;
}

static NSArray *pathItems(id self) { return objc_getAssociatedObject(self, &kItemsKey); }

static long long pathRows(id self, SEL _cmd, id tv, long long section) {
	NSUInteger n = [pathItems(self) count];
	return n ? n : 1;
}

static id pathCell(id self, SEL _cmd, UITableView *tv, NSIndexPath *ip) {
	UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:S("cnpath")];
	if (!c) c = [[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:S("cnpath")] autorelease];
	NSArray *items = pathItems(self);
	if (![items count]) {
		[[c textLabel] setText:objc_getAssociatedObject(self, &kMusicKey) ? S("No usable songs downloaded") :
			objc_getAssociatedObject(self, &kDirKey) ? S("No folders or audio files here") : S("No Voice Memos on this iPhone")];
		[[c textLabel] setTextColor:[UIColor secondaryLabelColor]];
		[[c detailTextLabel] setText:nil];
		[[c imageView] setImage:nil];
		[c setAccessoryType:UITableViewCellAccessoryNone];
		[c setSelectionStyle:UITableViewCellSelectionStyleNone];
		return c;
	}
	NSDictionary *it = [items objectAtIndex:[ip row]];
	BOOL dir = [[it objectForKey:S("d")] boolValue];
	[[c textLabel] setText:[it objectForKey:S("t")]];
	[[c textLabel] setTextColor:[UIColor labelColor]];
	[[c detailTextLabel] setText:[it objectForKey:S("st")]];
	[[c detailTextLabel] setTextColor:[UIColor secondaryLabelColor]];
	[[c imageView] setImage:[UIImage systemImageNamed:dir ? S("folder.fill") : S("waveform")]];
	[c setAccessoryType:dir ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone];
	[c setSelectionStyle:UITableViewCellSelectionStyleDefault];
	return c;
}

static id pathFooter(id self, SEL _cmd, id tv, long long section) {
	if (!objc_getAssociatedObject(self, &kMusicKey)) return nil;
	return [NSString stringWithFormat:S("Purchased and synced songs that are downloaded on this iPhone. %d Apple Music downloads are copy protected (FairPlay) — iOS does not let any app read their audio, so they are not listed."), gProtectedSongs];
}

static id newPathList(NSString *dir, UIViewController *returnTo);

static void pathSelect(id self, SEL _cmd, UITableView *tv, NSIndexPath *ip) {
	[tv deselectRowAtIndexPath:ip animated:YES];
	NSArray *items = pathItems(self);
	if ([ip row] >= (long long)[items count]) return;
	NSDictionary *it = [items objectAtIndex:[ip row]];
	UIViewController *back = objc_getAssociatedObject(self, &kReturnKey);
	if ([[it objectForKey:S("d")] boolValue]) {
		id next = newPathList([it objectForKey:S("p")], back);
		[[(UIViewController *)self navigationController] pushViewController:next animated:YES];
		[next release];
		return;
	}
	NSString *title = [it objectForKey:S("t")];
	if (!objc_getAssociatedObject(self, &kDirKey)) title = [title stringByReplacingOccurrencesOfString:S("/") withString:S("-")]; // memo / song title
	else title = [title stringByDeletingPathExtension];
	openMaker(self, [NSURL fileURLWithPath:[it objectForKey:S("p")]], nil, title, back);
}

static id newPathList(NSString *dir, UIViewController *returnTo) {
	UITableViewController *t = [(UITableViewController *)[gPath alloc] initWithStyle:UITableViewStyleInsetGrouped];
	objc_setAssociatedObject(t, &kReturnKey, returnTo, OBJC_ASSOCIATION_ASSIGN); // below us in the stack
	if ([dir isEqualToString:S("music:")]) {
		objc_setAssociatedObject(t, &kItemsKey, musicItems(), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
		objc_setAssociatedObject(t, &kMusicKey, S("1"), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
		[t setTitle:S("Music")];
	} else if (dir) {
		objc_setAssociatedObject(t, &kDirKey, dir, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
		objc_setAssociatedObject(t, &kItemsKey, folderItems(dir), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
		[t setTitle:[dir isEqualToString:S("/")] ? S("/") : [dir lastPathComponent]];
	} else {
		objc_setAssociatedObject(t, &kItemsKey, voiceMemoItems(), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
		[t setTitle:S("Voice Memos")];
	}
	return t;
}

// =====================================================================
// Ringtone Maker home (pick the source)
// =====================================================================
static id buttonSpec(id target, NSString *title, const char *action) {
	id s = [PSSpec() preferenceSpecifierNamed:title target:target set:nil get:nil detail:nil cell:PSButtonCell edit:nil];
	[s setButtonAction:sel_registerName(action)];
	return s;
}

static NSArray *buildHome(id self) {
	NSMutableArray *a = [NSMutableArray array];
	[a addObject:group(S("Pick the audio to make a tone from. MP3, M4A, AAC, WAV, CAF, AIFF, FLAC and more are converted to AAC (.m4r) when you save."))];
	id s;
	s = buttonSpec(self, S("Files app"), "cnFromFiles:");
	[s setProperty:iconImage("folder.fill", [UIColor systemBlueColor]) forKey:S("iconImage")];
	[a addObject:s];
	s = buttonSpec(self, S("Voice Memos"), "cnFromMemos:");
	[s setProperty:iconImage("waveform", [UIColor systemRedColor]) forKey:S("iconImage")];
	[a addObject:s];
	s = buttonSpec(self, S("Music (downloaded songs)"), "cnFromMusic:");
	[s setProperty:iconImage("music.note", [UIColor systemPinkColor]) forKey:S("iconImage")];
	[a addObject:s];
	s = buttonSpec(self, S("Device folders (Filza)"), "cnFromDevice:");
	[s setProperty:iconImage("internaldrive.fill", [UIColor systemGrayColor]) forKey:S("iconImage")];
	[a addObject:s];
	s = buttonSpec(self, S("CustomNotis sounds"), "cnFromOwn:");
	[s setProperty:iconImage("music.note.list", [UIColor systemGreenColor]) forKey:S("iconImage")];
	[a addObject:s];
	[a addObject:group(S("Ringtone: up to 40 seconds (the limit GarageBand uses for iPhone ringtones). Text Tone: up to 30 seconds (iOS plays the default sound for longer notification sounds). Device folders starts in /var/mobile — the same paths you see in Filza."))];
	return a;
}
static NSArray *homeSpecifiers(id self, SEL _cmd) { return cachedSpecifiers(self, buildHome); }
static void homeViewDidLoad(id self, SEL _cmd) {
	callSuperVoid(self, gHome, _cmd);
	[(UIViewController *)self setTitle:S("Ringtone Maker")];
}

static void homeFromFiles(id self, SEL _cmd, id spec) {
	Class picker = objc_getClass("UIDocumentPickerViewController");
	id audio = [objc_getClass("UTType") typeWithIdentifier:S("public.audio")];
	if (!picker || !audio) return;
	id p = [[picker alloc] initForOpeningContentTypes:[NSArray arrayWithObject:audio] asCopy:YES];
	[p setDelegate:self];
	[(UIViewController *)self presentViewController:p animated:YES completion:nil];
	[p release];
}
static void homePicked(id self, SEL _cmd, id picker, NSArray *urls) {
	NSURL *u = [urls firstObject];
	if (!u) return;
	// keep our own copy: the picker's inbox copy can disappear
	NSFileManager *fm = [NSFileManager defaultManager];
	NSString *ext = [[u pathExtension] length] ? [u pathExtension] : S("audio");
	for (NSString *old in [fm contentsOfDirectoryAtPath:S(WORK_C) error:NULL]) // earlier picks
		if ([old hasPrefix:S("pick-")]) [fm removeItemAtPath:[S(WORK_C) stringByAppendingPathComponent:old] error:NULL];
	NSString *dest = [[workPath(ext) stringByDeletingLastPathComponent] stringByAppendingPathComponent:
		[[S("pick-") stringByAppendingString:[[NSUUID UUID] UUIDString]] stringByAppendingPathExtension:ext]];
	NSError *err = nil;
	if (![fm copyItemAtURL:u toURL:[NSURL fileURLWithPath:dest] error:&err]) { showAlert(self, S("Import failed"), [err localizedDescription]); return; }
	makeReadable(dest);
	openMaker(self, [NSURL fileURLWithPath:dest], nil, [[u lastPathComponent] stringByDeletingPathExtension], self);
}
static void homeFromMemos(id self, SEL _cmd, id spec) {
	id t = newPathList(nil, self);
	[[(UIViewController *)self navigationController] pushViewController:t animated:YES];
	[t release];
}
static void homeFromMusic(id self, SEL _cmd, id spec) {
	id t = newPathList(S("music:"), self);
	[[(UIViewController *)self navigationController] pushViewController:t animated:YES];
	[t release];
}
static void homeFromDevice(id self, SEL _cmd, id spec) {
	id t = newPathList(S("/var/mobile"), self);
	[[(UIViewController *)self navigationController] pushViewController:t animated:YES];
	[t release];
}
static void homeFromOwn(id self, SEL _cmd, id spec) {
	[[NSFileManager defaultManager] createDirectoryAtPath:S(SOUND_DIR_C) withIntermediateDirectories:YES attributes:nil error:NULL];
	id t = newPathList(S(SOUND_DIR_C), self);
	[[(UIViewController *)self navigationController] pushViewController:t animated:YES];
	[t release];
}

// =====================================================================
// My Sounds
// =====================================================================
static NSInteger compareByName(id a, id b, void *ctx) { return [displayName(a) localizedCaseInsensitiveCompare:displayName(b)]; }
static NSArray *ownSoundFiles(void) {
	NSMutableArray *out = [NSMutableArray array];
	NSSet *ext = audioExtensions();
	for (NSString *f in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:S(SOUND_DIR_C) error:NULL])
		if (![f hasPrefix:S(".")] && [ext containsObject:[[f pathExtension] lowercaseString]]) [out addObject:f];
	return [out sortedArrayUsingFunction:compareByName context:NULL];
}

static double cachedDuration(NSString *file) {
	NSMutableDictionary *all = metaLoad();
	NSDictionary *e = [all objectForKey:file];
	NSNumber *d = [e objectForKey:S("Duration")];
	NSDate *m = [[[NSFileManager defaultManager] attributesOfItemAtPath:soundPath(file) error:NULL] fileModificationDate];
	NSDate *at = [e objectForKey:S("DurationOf")];
	if ([d isKindOfClass:[NSNumber class]] && [at isKindOfClass:[NSDate class]] && [at isEqualToDate:m]) return [d doubleValue];
	double v = audioDuration(soundPath(file));
	NSMutableDictionary *ne = metaEntry(all, file);
	[ne setObject:[NSNumber numberWithDouble:v] forKey:S("Duration")];
	if (m) [ne setObject:m forKey:S("DurationOf")];
	[all setObject:ne forKey:file];
	metaSave(all);
	return v;
}

static NSArray *buildMine(id self) {
	NSMutableArray *a = [NSMutableArray array];
	NSArray *files = ownSoundFiles();
	[a addObject:group(S("Tap a sound for preview, edit, rename, export, delete and Import to iOS Sounds. Imported tones show in Settings → Sounds & Haptics → Ringtone and Text Tone."))];
	if (![files count]) {
		[a addObject:[PSSpec() preferenceSpecifierNamed:S("No sounds yet — tap + to make one") target:self set:nil get:nil detail:nil cell:PSStaticTextCell edit:nil]];
	}
	for (NSString *f in files) {
		id s = [PSSpec() preferenceSpecifierNamed:displayName(f) target:self set:nil get:sel_registerName("cnSoundValue:")
			detail:nil cell:PSTitleValueCell edit:nil];
		[s setProperty:f forKey:S("cnFile")];
		[a addObject:s];
	}
	[a addObject:group([NSString stringWithFormat:S("Folder: %s"), SOUND_DIR_C])];
	return a;
}
static NSArray *mineSpecifiers(id self, SEL _cmd) { return cachedSpecifiers(self, buildMine); }

static id mineValue(id self, SEL _cmd, id spec) {
	NSString *f = [spec propertyForKey:S("cnFile")];
	double d = cachedDuration(f);
	NSString *cat = [categoryOf(f, d) isEqualToString:S("Ringtone")] ? S("Ring") : S("Text");
	return [NSString stringWithFormat:S("%.1f s · %@%@"), d, cat, iosToneID(f) ? S(" · iOS") : S("")];
}

static void mineViewDidLoad(id self, SEL _cmd) {
	callSuperVoid(self, gMine, _cmd);
	[(UIViewController *)self setTitle:S("My Sounds")];
	addPlusButton(self, "cnNew:");
	addStopButton(self);
}
static void mineViewWillDisappear(id self, SEL _cmd, BOOL animated) {
	callSuperBool(self, gMine, _cmd, animated);
	previewStop();
}
static void mineViewWillAppear(id self, SEL _cmd, BOOL animated) {
	callSuperBool(self, gMine, _cmd, animated);
	[self reloadSpecifiers];
}
static void mineNew(id self, SEL _cmd, id sender) {
	id home = [[gHome alloc] init];
	[[(UIViewController *)self navigationController] pushViewController:home animated:YES];
	[home release];
}

static void minePreview(NSString *file) { previewToggle(soundPath(file)); }

static void mineRename(id self, NSString *file) {
	UIAlertController *al = [UIAlertController alertControllerWithTitle:S("Rename") message:nil preferredStyle:UIAlertControllerStyleAlert];
	NSString *cur = displayName(file);
	void (^cfg)(UITextField *) = ^(UITextField *tf) { [tf setText:cur]; [tf setClearButtonMode:UITextFieldViewModeWhileEditing]; };
	void (^cfgHeap)(UITextField *) = Block_copy(cfg);
	[al addTextFieldWithConfigurationHandler:cfgHeap];
	Block_release(cfgHeap);
	UIAlertController *alert = al;
	id vc = self;
	addAction(al, S("Cancel"), UIAlertActionStyleCancel, nil);
	addAction(al, S("Rename"), UIAlertActionStyleDefault, ^(UIAlertAction *x) {
		NSString *n = [[[[alert textFields] firstObject] text] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
		if (![n length]) return;
		NSMutableDictionary *all = metaLoad();
		NSMutableDictionary *e = metaEntry(all, file);
		[e setObject:n forKey:S("Name")];
		[all setObject:e forKey:file];
		metaSave(all);
		[vc reloadSpecifiers];
		if (iosToneID(file)) iosImport(file, ^(NSString *err) { // new name in iOS Sounds too
			if (err) showAlert(vc, S("iOS Sounds not updated"), err);
			[vc reloadSpecifiers];
		});
	});
	[(UIViewController *)self presentViewController:al animated:YES completion:nil];
}

static void mineDelete(id self, NSString *file) {
	UIAlertController *al = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:S("Delete “%@”?"), displayName(file)]
		message:iosToneID(file) ? S("It is also removed from iOS Sounds. Where iOS used it, the default tone plays again.") : nil
		preferredStyle:UIAlertControllerStyleAlert];
	id vc = self;
	addAction(al, S("Cancel"), UIAlertActionStyleCancel, nil);
	addAction(al, S("Delete"), UIAlertActionStyleDestructive, ^(UIAlertAction *x) {
		iosRemove(file);
		[[NSFileManager defaultManager] removeItemAtPath:soundPath(file) error:NULL];
		NSMutableDictionary *all = metaLoad();
		[all removeObjectForKey:file];
		metaSave(all);
		notify_post(CHANGED_C);
		[vc reloadSpecifiers];
	});
	[(UIViewController *)self presentViewController:al animated:YES completion:nil];
}

static void mineExport(id self, NSString *file) {
	Class picker = objc_getClass("UIDocumentPickerViewController");
	id p = [[picker alloc] initForExportingURLs:[NSArray arrayWithObject:[NSURL fileURLWithPath:soundPath(file)]] asCopy:YES];
	if (!p) return;
	[(UIViewController *)self presentViewController:p animated:YES completion:nil];
	[p release];
}

static void mineSelect(id self, SEL _cmd, UITableView *tv, NSIndexPath *ip) {
	[tv deselectRowAtIndexPath:ip animated:YES];
	NSString *file = [[self specifierAtIndexPath:ip] propertyForKey:S("cnFile")];
	if (!file) return;
	double d = cachedDuration(file);
	NSString *cat = categoryOf(file, d);
	BOOL inIOS = iosToneID(file) != nil;
	NSString *msg = [NSString stringWithFormat:S("File: %@\nFormat: %@\nDuration: %@\nCategory: %@\niOS Sounds: %@"), file,
		[[file pathExtension] uppercaseString], formatTime(d), cat, inIOS ? S("imported") : S("not imported")];
	UIAlertController *al = [UIAlertController alertControllerWithTitle:displayName(file) message:msg preferredStyle:UIAlertControllerStyleActionSheet];
	id vc = self;
	BOOL playingThis = gPreview && [gPreview isPlaying] && [gPreviewPath isEqualToString:soundPath(file)];
	addAction(al, playingThis ? S("Stop") : S("Play"), UIAlertActionStyleDefault, ^(UIAlertAction *x) { minePreview(file); });
	addAction(al, S("Edit in Ringtone Maker"), UIAlertActionStyleDefault, ^(UIAlertAction *x) {
		openMaker(vc, [NSURL fileURLWithPath:soundPath(file)], file, displayName(file), vc);
	});
	addAction(al, S("Rename"), UIAlertActionStyleDefault, ^(UIAlertAction *x) { mineRename(vc, file); });
	BOOL ring = [cat isEqualToString:S("Ringtone")];
	addAction(al, ring ? S("Make it a Text Tone") : S("Make it a Ringtone"), UIAlertActionStyleDefault, ^(UIAlertAction *x) {
		NSMutableDictionary *all = metaLoad();
		NSMutableDictionary *e = metaEntry(all, file);
		[e setObject:ring ? S("Text Tone") : S("Ringtone") forKey:S("Category")];
		[all setObject:e forKey:file];
		metaSave(all);
		[vc reloadSpecifiers];
		if (iosToneID(file)) iosImport(file, ^(NSString *err) { if (err) showAlert(vc, S("iOS Sounds not updated"), err); [vc reloadSpecifiers]; });
	});
	if (inIOS) {
		addAction(al, S("Remove from iOS Sounds"), UIAlertActionStyleDefault, ^(UIAlertAction *x) { iosRemove(file); [vc reloadSpecifiers]; });
	} else {
		addAction(al, S("Import to iOS Sounds"), UIAlertActionStyleDefault, ^(UIAlertAction *x) {
			iosImport(file, ^(NSString *err) {
				[vc reloadSpecifiers];
				if (err) showAlert(vc, S("Import failed"), err);
				else showAlert(vc, S("Imported"), [NSString stringWithFormat:S("“%@” is now in Settings → Sounds & Haptics (%@)."), displayName(file),
					ring ? S("Ringtone, and Text Tone → Ringtones") : S("Text Tone, at the top")]);
			});
		});
	}
	addAction(al, S("Export…"), UIAlertActionStyleDefault, ^(UIAlertAction *x) { mineExport(vc, file); });
	addAction(al, S("Delete"), UIAlertActionStyleDestructive, ^(UIAlertAction *x) { mineDelete(vc, file); });
	addAction(al, S("Cancel"), UIAlertActionStyleCancel, nil);
	UIPopoverPresentationController *pop = [al popoverPresentationController];
	if (pop) { UITableViewCell *c = [tv cellForRowAtIndexPath:ip]; pop.sourceView = c; pop.sourceRect = [c bounds]; }
	[(UIViewController *)self presentViewController:al animated:YES completion:nil];
}

// =====================================================================
// Registration (called from Prefs.m's constructor)
// =====================================================================
static void registerMakerClasses(void) {
	gWave = makeClass("UIView", "CNWaveView");
	gMaker = makeClass("UIViewController", "CNMakerController");
	gHome = makeClass("PSListController", "CNMakerHomeController");
	gMine = makeClass("PSListController", "CNMySoundsController");
	gPath = makeClass("UITableViewController", "CNPathListController");
	if (!gWave || !gMaker || !gHome || !gMine || !gPath) return;

	class_addIvar(gWave, "_cnWave", sizeof(void *), 3, "^v");
	ADD(gWave, "initWithFrame:", waveInit, "@48@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16");
	ADD(gWave, "dealloc", waveDealloc, "v16@0:8");
	ADD(gWave, "drawRect:", waveDraw, "v48@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16");
	ADD(gWave, "cnPan:", wavePan, "v24@0:8@16");
	objc_registerClassPair(gWave);

	class_addIvar(gMaker, "_cnMaker", sizeof(void *), 3, "^v");
	ADD(gMaker, "cnSetSource:edit:name:returnTo:", makerSetSource, "v48@0:8@16@24@32@40");
	ADD(gMaker, "viewDidLoad", makerViewDidLoad, "v16@0:8");
	ADD(gMaker, "viewWillDisappear:", makerViewWillDisappear, "v20@0:8B16");
	ADD(gMaker, "dealloc", makerDealloc, "v16@0:8");
	ADD(gMaker, "cnHandle:moved:", makerHandleMoved, "v28@0:8i16d20");
	ADD(gMaker, "cnMode:", makerMode, "v24@0:8@16");
	ADD(gMaker, "cnStepStart:", makerStepStart, "v24@0:8@16");
	ADD(gMaker, "cnStepEnd:", makerStepEnd, "v24@0:8@16");
	ADD(gMaker, "cnGain:", makerGain, "v24@0:8@16");
	ADD(gMaker, "cnTick:", makerTick, "v24@0:8@16");
	ADD(gMaker, "cnPlay:", makerPlay, "v24@0:8@16");
	ADD(gMaker, "cnCancel:", makerCancel, "v24@0:8@16");
	ADD(gMaker, "cnSave:", makerSave, "v24@0:8@16");
	objc_registerClassPair(gMaker);

	ADD(gHome, "specifiers", homeSpecifiers, "@16@0:8");
	ADD(gHome, "viewDidLoad", homeViewDidLoad, "v16@0:8");
	ADD(gHome, "cnFromFiles:", homeFromFiles, "v24@0:8@16");
	ADD(gHome, "cnFromMemos:", homeFromMemos, "v24@0:8@16");
	ADD(gHome, "cnFromDevice:", homeFromDevice, "v24@0:8@16");
	ADD(gHome, "cnFromMusic:", homeFromMusic, "v24@0:8@16");
	ADD(gHome, "cnFromOwn:", homeFromOwn, "v24@0:8@16");
	ADD(gHome, "documentPicker:didPickDocumentsAtURLs:", homePicked, "v32@0:8@16@24");
	Protocol *dp = objc_getProtocol("UIDocumentPickerDelegate");
	if (dp) class_addProtocol(gHome, dp);
	objc_registerClassPair(gHome);

	ADD(gMine, "specifiers", mineSpecifiers, "@16@0:8");
	ADD(gMine, "viewDidLoad", mineViewDidLoad, "v16@0:8");
	ADD(gMine, "viewWillAppear:", mineViewWillAppear, "v20@0:8B16");
	ADD(gMine, "cnNew:", mineNew, "v24@0:8@16");
	ADD(gMine, "viewWillDisappear:", mineViewWillDisappear, "v20@0:8B16");
	ADD(gMine, "cnStopPreview:", stopPreviewAction, "v24@0:8@16");
	ADD(gMine, "cnSoundValue:", mineValue, "@24@0:8@16");
	ADD(gMine, "tableView:didSelectRowAtIndexPath:", mineSelect, "v32@0:8@16@24");
	objc_registerClassPair(gMine);

	ADD(gPath, "tableView:numberOfRowsInSection:", pathRows, "q32@0:8@16q24");
	ADD(gPath, "tableView:cellForRowAtIndexPath:", pathCell, "@32@0:8@16@24");
	ADD(gPath, "tableView:didSelectRowAtIndexPath:", pathSelect, "v32@0:8@16@24");
	ADD(gPath, "tableView:titleForFooterInSection:", pathFooter, "@32@0:8@16q24");
	objc_registerClassPair(gPath);
}
