"""Adjust the Flutter 3.38 Android scaffold for the existing GlukVPN project."""
from pathlib import Path
import re,sys
d=Path(sys.argv[1])
settings=d/'settings.gradle.kts'
s=settings.read_text()
for pattern, version in [(r'(id\("com.android.application"\) version ")[^"]+', '8.9.1'),
                         (r'(id\("org.jetbrains.kotlin.android"\) version ")[^"]+', '2.1.0')]:
    s,n=re.subn(pattern,lambda m:m[1]+version,s)
    assert n==1,pattern
settings.write_text(s)
wrap=d/'gradle/wrapper/gradle-wrapper.properties'
s=wrap.read_text()
s=re.sub(r'gradle-\d+(?:\.\d+)+-(?:all|bin)\.zip','gradle-8.12-bin.zip',s)
pin='distributionSha256Sum=7a00d51fb93147819aab76024feece20b6b84e420694101f276be952e08bef03'
s=re.sub(r'^distributionSha256Sum=.*\n?', '',s, flags=re.M)
wrap.write_text(s.rstrip()+'\n'+pin+'\n')
app=d/'app/build.gradle.kts'
s=app.read_text()
s=re.sub(r'minSdk = .+',r'minSdk = 26',s)
s=re.sub(r'compileSdk = .+',r'compileSdk = 36',s)
s=re.sub(r'targetSdk = .+',r'targetSdk = 35',s)
# AGP uses the same NDK revision as Flutter 3.38.9 to package and strip
# prebuilt .so files. Dart/Gradle do not compile any Rust source.
s=re.sub(r'ndkVersion = .+',r'ndkVersion = "28.2.13676358"',s)
# Debug-owner signing from the stock scaffold only. Never pass a production
# key to this script. The suffix keeps the user's installed client intact.
mark='applicationId = "tech.gluk.glukvpn"'
assert mark in s
s=s.replace(mark,mark+'\n        applicationIdSuffix = ".rustqa"')
app.write_text(s)
# Prevent route changes in side-by-side test registration. No edits to
# persistent signing, backend addresses, permissions or original Kotlin code.
manifest=d/'app/src/main/AndroidManifest.xml'
m=manifest.read_text()
assert 'android:label="GlukVPN"' in m
manifest.write_text(m.replace('android:label="GlukVPN"','android:label="GlukVPN Rust QA"'))
