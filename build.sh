#!/var/jb/bin/sh
# Builds tweak + settings bundle into build/, packs pkg/ into a rootless deb.
set -e
cd "$(dirname "$0")"
VERSION=${VERSION:-0.1}
SDK=/var/jb/theos/sdks/iPhoneOS16.5.sdk
CF="-isysroot $SDK -arch arm64e -arch arm64 -miphoneos-version-min=15.0 -O2 -Wall -Wno-objc-multiple-method-names -Wno-deprecated-declarations -fno-objc-arc"
mkdir -p build
clang $CF -dynamiclib -framework Foundation -framework UIKit -framework AudioToolbox -o build/CustomNotis.dylib Tweak.m
clang $CF -bundle -framework Foundation -framework UIKit -framework AudioToolbox -framework AVFoundation -framework CoreMedia -lsqlite3 /var/jb/Library/Frameworks/AltList.framework/AltList \
	-rpath /var/jb/Library/Frameworks -o build/CustomNotisPrefs prefs/Prefs.m
clang $CF -dynamiclib -framework Foundation -o build/CustomNotisCall.dylib call/Call.m
clang -isysroot $SDK -arch arm64 -miphoneos-version-min=15.0 -O2 -fobjc-arc -framework Foundation -framework CallKit -o build/cnfakecall fakecall/cnfakecall.m
ldid -S build/cnfakecall
ldid -S build/CustomNotis.dylib build/CustomNotisPrefs build/CustomNotisCall.dylib
for f in build/CustomNotis.dylib build/CustomNotisPrefs build/CustomNotisCall.dylib; do
	if otool -arch arm64e -l $f | grep -qE "sectname __(cfstring|objc_classlist|objc_catlist)"; then echo "$f has compiled ObjC constants/classes" >&2; exit 1; fi
done
rm -rf pkg && mkdir -p pkg/DEBIAN pkg/var/jb/Library/MobileSubstrate/DynamicLibraries pkg/var/jb/Library/PreferenceLoader/Preferences \
	pkg/var/jb/Library/PreferenceBundles/CustomNotisPrefs.bundle "pkg/var/jb/Library/Application Support/CustomNotis"
cp build/CustomNotis.dylib CustomNotis.plist pkg/var/jb/Library/MobileSubstrate/DynamicLibraries/ # CustomNotisCall (callservicesd) left out: no working hook point yet
cp prefs/entry.plist pkg/var/jb/Library/PreferenceLoader/Preferences/CustomNotis.plist
B=pkg/var/jb/Library/PreferenceBundles/CustomNotisPrefs.bundle
cp build/CustomNotisPrefs prefs/icon*.png $B/
sed "s/@VERSION@/$VERSION/" prefs/Info.plist > $B/Info.plist
cp sounds/* "pkg/var/jb/Library/Application Support/CustomNotis/" 2>/dev/null || true
sed "s/@VERSION@/$VERSION/" control > pkg/DEBIAN/control
mkdir -p pkg/var/jb/usr/libexec/customnotis && cp build/cnfakecall pkg/var/jb/usr/libexec/customnotis/
cp postinst pkg/DEBIAN/
chmod -R 755 pkg && find pkg -type f \( -name '*.plist' -o -name '*.png' -o -name control \) -exec chmod 644 {} +
dpkg-deb -Zxz --root-owner-group -b pkg CustomNotis_${VERSION}_iphoneos-arm64.deb
