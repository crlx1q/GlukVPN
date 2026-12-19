"""Check an ARM64 Flutter/Rust APK, without installing or running it."""
from pathlib import Path
import hashlib, re, struct, subprocess, sys, zipfile
apk, tools = map(Path,sys.argv[1:3])
def run(name,*args):
    return subprocess.run([tools/name, *args, apk],capture_output=True,text=True,check=True).stdout
badging=run("aapt2","dump","badging")
assert "name='tech.gluk.glukvpn.rustqa'" in badging
assert "versionName='1.7.0'" in badging
assert re.search(r"(?im)^(?:min)?sdkVersion:'26'",badging) and "targetSdkVersion:'35'" in badging
assert "native-code: 'arm64-v8a'" in badging
assert "application-debuggable" not in badging
with zipfile.ZipFile(apk) as z:
    assert z.testzip() is None
    paths=z.namelist()
    assert "classes.dex" in paths and "assets/flutter_assets/AssetManifest.bin" in paths
    for so in ("libapp.so","libflutter.so","libglukvpn_core.so","libwg-go.so"):
        entry="lib/arm64-v8a/"+so
        assert entry in paths,entry
    libs=[p for p in paths if p.endswith(".so") and p.startswith("lib/")]
    for entry in libs:
        assert entry.startswith("lib/arm64-v8a/"),entry
        data=z.read(entry)
        assert data[:6]==b'\x7fELF\x02\x01',entry
        fields=struct.unpack_from("<HHIQQQIHHHHHH",data,16)
        assert fields[1]==183,entry
        phoff,phentsz,phnum=fields[4],fields[8],fields[9]
        align=[struct.unpack_from("<IIQQQQQQ",data,phoff+i*phentsz)[-1]
               for i in range(phnum)
               if struct.unpack_from("<I",data,phoff+i*phentsz)[0]==1]
        assert align and min(align)>=16384,(entry,align)
        print(entry,len(data),"LOAD min",min(align))
        if entry.endswith("/libglukvpn_core.so"):
            assert all(call in data for call in [b'gluk_abi_v1',b'gluk_rank_v1',
                b'gluk_tunnel_verdict_v1',b'gluk_wg_render_v1'])
    assert not any(x.endswith((".html",".wasm")) and "flutter_assets" in x for x in paths)
    print("Original Flutter Dart AOT code, engine, Rust FFI and WireGuard found.")
run("zipalign","-c","-P","16","4")
sign=run("apksigner","verify","--verbose","--print-certs")
assert re.search(r"APK Signature Scheme v2\): true",sign)
# v2 is valid starting at API 24. The QA app starts at API 26; the
# Gradle debug certificate makes no signature lineage claim.

print("Verified package ID, version, ARM64, 16 KiB ELF/ZIP alignment and an Android v2 signature.")
print("SHA-256",hashlib.sha256(apk.read_bytes()).hexdigest(),apk.stat().st_size)
