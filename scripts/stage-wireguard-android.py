"""Apply local Android compatibility fixes to the locked original plugin.

Run after flutter pub get in an isolated app copy. Neither the shared package
cache nor the control plane is changed. Re-run flutter pub get afterwards.
"""
from pathlib import Path
import json,os,re,shutil,sys
from urllib.parse import unquote,urlparse

app=Path(sys.argv[1]).resolve()
config=app/'.dart_tool/package_config.json'
packages=json.loads(config.read_text())['packages']
coord=next(p for p in packages if p['name']=='wireguard_flutter')
url=urlparse(coord['rootUri'])
src=Path(unquote(url.path)) if url.scheme=='file' else (config.parent/coord['rootUri']).resolve()
assert re.search(r'^version:\s*0\.1\.3\s*$',(src/'pubspec.yaml').read_text(),re.M),src
dest=app/'staged-plugins/wireguard_flutter'
if dest.exists() and src == dest:
    print("Already configured")
    sys.exit(0)
assert not dest.exists(),"Use a fresh app copy"
shutil.copytree(src,dest)
p=dest/'android/build.gradle'
s=p.read_text()
for old,new in [
    ('compileSdkVersion 31','compileSdkVersion 36'),
    ("ext.kotlin_version = '1.8.10'","ext.kotlin_version = '2.1.0'"),
    ("com.android.tools.build:gradle:7.1.3","com.android.tools.build:gradle:8.9.1"),
    ("com.wireguard.android:tunnel:1.0.20230427","com.wireguard.android:tunnel:1.0.20260102")
]:
    assert s.count(old)==1,old
    s=s.replace(old,new)
p.write_text(s)
p=dest/'android/src/main/kotlin/billion/group/wireguard_flutter/WireguardFlutterPlugin.kt'
s=p.read_text()
s,n=re.subn(r'    override fun onActivityResult\(requestCode:[^\n]+\n.*?    override fun onAttachedToEngine\(','''    private var glukActivityBinding: ActivityPluginBinding? = null

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != PERMISSIONS_REQUEST_CODE) return false
        havePermission = resultCode == Activity.RESULT_OK
        return true
    }

    override fun onAttachedToActivity(activityPluginBinding: ActivityPluginBinding) {
        this.activity = activityPluginBinding.activity as FlutterActivity
        glukActivityBinding = activityPluginBinding
        activityPluginBinding.addActivityResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        onDetachedFromActivity()
    }

    override fun onReattachedToActivityForConfigChanges(activityPluginBinding: ActivityPluginBinding) {
        onAttachedToActivity(activityPluginBinding)
    }

    override fun onDetachedFromActivity() {
        glukActivityBinding?.removeActivityResultListener(this)
        glukActivityBinding = null
        this.activity = null
    }

    override fun onAttachedToEngine(''',s,count=1,flags=re.S)
assert n==1
old='''                    checkPermission()
                    throw Exception("Permissions are not given")'''
assert s.count(old)==1
s=s.replace(old,'''                    checkPermission()
                    if (!havePermission) {
                        throw Exception("Permissions are not given")
                    }''',1)
p.write_text(s)
overrides=app/'pubspec_overrides.yaml'
assert not overrides.exists()
overrides.write_text('dependency_overrides:\n  wireguard_flutter:\n    path: staged-plugins/wireguard_flutter\n')
print("Isolated WireGuard plugin copy prepared; Android VPN consent unchanged.")
