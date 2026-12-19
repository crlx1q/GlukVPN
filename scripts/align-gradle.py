"""Use one AGP version in the QA app and its dependency build scripts.

Never changes Kotlin/Java plugin code, plugin credentials, or the global
Pub cache. Works on pinned, freshly resolved plugins in a temporary app.
Run after the WireGuard-specific compatibility script, then repeat pub get.
"""
from pathlib import Path
from urllib.parse import unquote,urlparse
import json,re,shutil,sys

app=Path(sys.argv[1]).resolve()
if not (app/'android_overrides/AndroidManifest.xml').is_file():
    raise SystemExit('Not a staged GlukVPN Android app')
meta=app/'.dart_tool/package_config.json'
packages={p['name']:p['rootUri'] for p in json.loads(meta.read_text())['packages']}
overrides=app/'pubspec_overrides.yaml'
text=overrides.read_text()
assert text.startswith('dependency_overrides:\n') and 'wireguard_flutter:' in text
for name in ('battery_plus','flutter_secure_storage','path_provider_android','url_launcher_android'):
    root=urlparse(packages[name])
    source=Path(unquote(root.path)) if root.scheme=='file' else (meta.parent/packages[name]).resolve()
    target=app/'staged-plugins'/name
    if f'  {name}:' in text:
        assert target.is_dir()
        continue
    assert not target.exists()
    shutil.copytree(source,target)
    f,=list((target/'android').glob('build.gradle*'))
    version,n=re.subn(r'(com\.android\.tools\.build:gradle:)\d+(?:\.\d+)+',r'\g<1>8.9.1',f.read_text())
    assert n==1, f
    f.write_text(version)
    text+=f'  {name}:\n    path: staged-plugins/{name}\n'
    print(name,'AGP buildscript aligned to 8.9.1')
overrides.write_text(text)
