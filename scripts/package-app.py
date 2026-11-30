#!/usr/bin/env python3
"""Create and sign the Openly application bundle."""
import json
import plistlib
import shutil
import subprocess
from pathlib import Path
import sys
import re
import os
import uuid

def atomic_copy(source, target):
    temporary = target.with_name('.' + target.name + '-' + str(uuid.uuid4()))
    shutil.copy2(source, temporary)
    os.replace(temporary, target)

root = Path(__file__).resolve().parent.parent
configuration = sys.argv[1] if len(sys.argv) > 1 else 'release'
if configuration not in ('debug', 'release'):
    raise SystemExit('Configuration must be debug or release')
subprocess.run(['swift', 'build', '-c', configuration], cwd=root, check=True)
bin_dir = Path(subprocess.check_output(['swift', 'build', '-c', configuration, '--show-bin-path'], cwd=root, text=True).strip())
app = root / '.build' / 'Openly.app'
helpers = app / 'Contents' / 'Helpers'
if helpers.exists():
    shutil.rmtree(helpers)
version_source = (root / 'Sources/App/Version.swift').read_text()
version = re.search(r'static let current = "([^"]+)"', version_source).group(1)
build = re.search(r'static let build = "([^"]+)"', version_source).group(1)
description = json.loads((root / 'Sources/Resources/extension_descriptions.json').read_text())
extensions = sorted(set(e for values in description['categories'].values() for e in values))
contents = app / 'Contents'
(contents / 'MacOS').mkdir(parents=True, exist_ok=True)
(contents / 'Resources').mkdir(parents=True, exist_ok=True)
atomic_copy(bin_dir / 'Openly', contents / 'MacOS/Openly')
for resource in (root / 'Sources/Resources').iterdir():
    if resource.is_file(): shutil.copy2(resource, contents / 'Resources' / resource.name)
info = {
    'CFBundleName': 'Openly', 'CFBundleDisplayName': 'Openly',
    'CFBundleIdentifier': 'com.openly.app', 'CFBundleExecutable': 'Openly',
    'CFBundlePackageType': 'APPL', 'CFBundleVersion': build, 'CFBundleShortVersionString': version,
    'CFBundleIconFile': 'AppIcon', 'LSMinimumSystemVersion': '14.0',
    'NSHighResolutionCapable': True, 'NSAppleEventsUsageDescription': 'Openly 根据你的选择将文件或链接打开到指定窗口，或在终端中打开目录和命令。'
}
info.update({
    'CFBundleURLTypes': [{'CFBundleURLName': 'Web links', 'CFBundleURLSchemes': ['http', 'https'], 'CFBundleTypeRole': 'Viewer'}],
    'CFBundleDocumentTypes': [{'CFBundleTypeName': 'Files', 'CFBundleTypeRole': 'Viewer', 'LSHandlerRank': 'None', 'LSItemContentTypes': ['public.data', 'public.content'], 'CFBundleTypeExtensions': extensions}]
})
(contents / 'Info.plist').write_bytes(plistlib.dumps(info))
atomic_copy(bin_dir / 'OpenlyBridge', app / 'Contents/MacOS/OpenlyBridge')
shutil.copytree(root / 'BrowserExtension', app / 'Contents/Resources/BrowserExtension', dirs_exist_ok=True)
signing_identity = os.environ.get('OPENLY_SIGNING_IDENTITY') or '-'
for binary in [app / 'Contents/MacOS/OpenlyBridge', app]:
    subprocess.run(['codesign', '--force', '--sign', signing_identity, str(binary)], check=True)
subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
(root / '.build' / 'openly-signing-identity').write_text(signing_identity + '\n')
print(app)
