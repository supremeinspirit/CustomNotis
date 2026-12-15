#include <CoreFoundation/CoreFoundation.h>
#include <stdio.h>
#include <unistd.h>
#include <fcntl.h>
#define C(s) CFStringCreateWithCString(NULL, s, kCFStringEncodingUTF8)
static void wr(const char *dir, const char *msg) {
	char p[512]; snprintf(p, sizeof p, "%s/cnprobe.txt", dir);
	int fd = open(p, O_WRONLY | O_CREAT | O_APPEND, 0644); if (fd < 0) return;
	write(fd, msg, strlen(msg)); close(fd);
}
__attribute__((constructor)) static void probe(void) {
	char msg[1024];
	CFPropertyListRef v = CFPreferencesCopyAppValue(C("FakeOn"), C("com.supremeinspirit.customnotis"));
	int jb = access("/var/jb/Library/Application Support/CustomNotis/hasty.m4r", R_OK);
	int rt = access("/var/mobile/Library/CallServices/Ringtones/02377405-6A9A-4543-8E97-5B75716807D2-call_ringing.mp3", R_OK);
	snprintf(msg, sizeof msg, "pid %d uid %d pref=%s jbread=%d ringread=%d\n", getpid(), getuid(), v ? "yes" : "no", jb, rt);
	const char *dirs[] = {"/var/mobile/Library/CallServices", "/var/mobile/Library/CallServices/Ringtones", "/var/mobile/Library/Caches", "/var/tmp", "/var/mobile/tmp", NULL};
	for (int i = 0; dirs[i]; i++) wr(dirs[i], msg);
}
