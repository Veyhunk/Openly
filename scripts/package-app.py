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
    'LSUIElement': True,
    'NSHighResolutionCapable': True, 'NSAppleEventsUsageDescription': 'Openly 根据你的选择将文件或链接打开到指定窗口，或在终端中打开目录和命令。'
}
safari_group = os.environ.get('OPENLY_SAFARI_APP_GROUP')
signing_identity = os.environ.get('OPENLY_SIGNING_IDENTITY') or '-'
if safari_group:
    if signing_identity == '-':
        raise SystemExit('Safari 的 Openly 原生对接需要 OPENLY_SIGNING_IDENTITY 和同团队的 App Group')
    info['OpenlySafariAppGroup'] = safari_group
info.update({
    'CFBundleURLTypes': [{'CFBundleURLName': 'Web links', 'CFBundleURLSchemes': ['http', 'https', 'openly-route'], 'CFBundleTypeRole': 'Viewer'}],
    'CFBundleDocumentTypes': [{'CFBundleTypeName': 'Files', 'CFBundleTypeRole': 'Viewer', 'LSHandlerRank': 'None', 'LSItemContentTypes': ['public.data', 'public.content'], 'CFBundleTypeExtensions': extensions}]
})
(contents / 'Info.plist').write_bytes(plistlib.dumps(info))
atomic_copy(bin_dir / 'OpenlyBridge', app / 'Contents/MacOS/OpenlyBridge')
shutil.copytree(root / 'BrowserExtension', app / 'Contents/Resources/BrowserExtension', dirs_exist_ok=True)
subprocess.run([sys.executable, str(root / 'scripts/package-browser-extensions.py'),
                str(contents / 'Resources' / 'BrowserExtensions')], check=True)
subprocess.run(['codesign', '--force', '--sign', signing_identity, str(app / 'Contents/MacOS/OpenlyBridge')], check=True)
app_sign_options = []
extension = contents / 'PlugIns' / 'OpenlySafari.appex'
if not safari_group and extension.is_dir():
    shutil.rmtree(extension)
if safari_group:
    extension_contents = extension / 'Contents'
    executable = extension_contents / 'MacOS' / 'OpenlySafari'
    executable.parent.mkdir(parents=True, exist_ok=True)
    shutil.copytree(contents / 'Resources' / 'BrowserExtensions' / 'Safari',
                    extension_contents / 'Resources', dirs_exist_ok=True)
    extension_info = {
        'CFBundleIdentifier': 'com.openly.app.Safari',
        'CFBundleName': 'Openly Safari',
        'CFBundleDisplayName': 'Openly',
        'CFBundleExecutable': 'OpenlySafari',
        'CFBundlePackageType': 'XPC!',
        'CFBundleShortVersionString': version,
        'CFBundleVersion': build,
        'LSMinimumSystemVersion': '14.0',
        'OpenlySafariAppGroup': safari_group,
        'NSExtension': {
            'NSExtensionPointIdentifier': 'com.apple.Safari.web-extension',
            'NSExtensionPrincipalClass': 'SafariWebExtensionHandler'
        }
    }
    (extension_contents / 'Info.plist').write_bytes(plistlib.dumps(extension_info))
    subprocess.run(['swiftc', '-parse-as-library', '-O', '-emit-executable',
                    '-target', os.uname().machine + '-apple-macos14.0',
                    '-Xlinker', '-e', '-Xlinker', '_NSExtensionMain',
                    str(root / 'BridgeHost' / 'BrowserLinkBridge.swift'),
                    str(root / 'SafariExtension' / 'SafariWebExtensionHandler.swift'),
                    '-o', str(executable)], check=True)
    extension_entitlements = root / '.build' / 'safari-extension.entitlements'
    app_entitlements = root / '.build' / 'safari-app.entitlements'
    groups = {'com.apple.security.application-groups': [safari_group]}
    extension_entitlements.write_bytes(plistlib.dumps({**groups, 'com.apple.security.app-sandbox': True}))
    app_entitlements.write_bytes(plistlib.dumps(groups))
    subprocess.run(['codesign', '--force', '--sign', signing_identity, '--entitlements',
                    str(extension_entitlements), str(extension)], check=True)
    app_sign_options = ['--entitlements', str(app_entitlements)]
subprocess.run(['codesign', '--force', '--sign', signing_identity, *app_sign_options, str(app)], check=True)
subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
(root / '.build' / 'openly-signing-identity').write_text(signing_identity + '\n')
print(app)
