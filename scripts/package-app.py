#!/usr/bin/env python3
"""Create and sign the Openly application bundle."""
import json
import hashlib
import plistlib
import shutil
import subprocess
from tempfile import TemporaryDirectory
from pathlib import Path
import sys
import re
import os
import uuid

def atomic_copy(source, target):
    temporary = target.with_name('.' + target.name + '-' + str(uuid.uuid4()))
    shutil.copy2(source, temporary)
    os.replace(temporary, target)

def copy_app_icon(build_dir, catalog, icon_name):
    compiled_catalog = build_dir / 'Assets.car'
    partial_info = build_dir / 'icon-info.plist'
    if not compiled_catalog.is_file() or not compiled_catalog.stat().st_size or not partial_info.is_file():
        raise SystemExit('图标编译产物需要包含非空的 Assets.car 和 icon-info.plist。')
    with partial_info.open('rb') as file:
        metadata = plistlib.load(file)
    if metadata.get('CFBundleIconName', icon_name) != icon_name:
        raise SystemExit(f'图标编译产物与 {icon_name} 不匹配。')
    atomic_copy(compiled_catalog, catalog)
    return icon_name


def icon_source_digest(icon):
    checksum = hashlib.sha256()
    for path in sorted(icon.rglob('*')):
        if path.is_file() and path.name != '.DS_Store':
            checksum.update(path.relative_to(icon).as_posix().encode() + b'\0')
            checksum.update(hashlib.sha256(path.read_bytes()).digest())
    return checksum.hexdigest()


def compile_app_icon(icon, contents, minimum_system_version):
    catalog = contents / 'Resources' / 'Assets.car'
    cache = contents.parent.parent / 'compiled-openly-icon'
    cache_seed = cache / 'source.sha256'
    source_digest = icon_source_digest(icon)
    external_build = os.environ.get('OPENLY_ICON_BUILD_DIR')
    if external_build:
        source = Path(external_build).expanduser().resolve()
        name = copy_app_icon(source, catalog, icon.stem)
        cache.mkdir(parents=True, exist_ok=True)
        if source != cache.resolve():
            atomic_copy(source / 'Assets.car', cache / 'Assets.car')
            atomic_copy(source / 'icon-info.plist', cache / 'icon-info.plist')
        cache_seed.write_text(source_digest + '\n')
        return name

    if (cache_seed.is_file() and cache_seed.read_text().strip() == source_digest
            and (cache / 'Assets.car').is_file() and (cache / 'icon-info.plist').is_file()):
        return copy_app_icon(cache, catalog, icon.stem)

    if not shutil.which('xcrun'):
        catalog.unlink(missing_ok=True)
        print('Icon Composer: xcrun unavailable. Packaging the macOS bitmap icon.', file=sys.stderr)
        return None

    env = os.environ.copy()
    actool = subprocess.run(['xcrun', '--find', 'actool'], env=env, capture_output=True, text=True)
    full_xcode = Path('/Applications/Xcode.app/Contents/Developer')
    if actool.returncode and 'DEVELOPER_DIR' not in env and full_xcode.is_dir():
        env['DEVELOPER_DIR'] = str(full_xcode)
        actool = subprocess.run(['xcrun', '--find', 'actool'], env=env, capture_output=True, text=True)
    if actool.returncode:
        catalog.unlink(missing_ok=True)
        print('Icon Composer: Xcode actool unavailable. Packaging the macOS bitmap icon.', file=sys.stderr)
        return None

    with TemporaryDirectory(prefix='openly-icon-') as directory:
        output = Path(directory)
        partial_info = output / 'icon-info.plist'
        subprocess.run(
            ['xcrun', 'actool', str(icon), '--compile', str(output), '--app-icon', icon.stem,
             '--platform', 'macosx', '--target-device', 'mac', '--development-region', 'en',
             '--minimum-deployment-target', minimum_system_version,
             '--output-partial-info-plist', str(partial_info)],
            env=env,
            check=True,
        )
        return copy_app_icon(output, catalog, icon.stem)


root = Path(__file__).resolve().parent.parent
configuration = sys.argv[1] if len(sys.argv) > 1 else 'release'
if configuration not in ('debug', 'release'):
    raise SystemExit('Configuration must be debug or release')
# The default Swift Build engine can link with the deployment target as the SDK
# version. Use the native engine so the app adopts the installed SDK appearance.
sdk_path = subprocess.check_output(
    ['xcrun', '--sdk', 'macosx', '--show-sdk-path'], text=True,
).strip()
build_command = ['swift', 'build', '--build-system', 'native', '-c', configuration, '--sdk', sdk_path]
subprocess.run(build_command, cwd=root, check=True)
bin_dir = Path(subprocess.check_output(
    [*build_command, '--show-bin-path'], cwd=root, text=True,
).strip())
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
    'OpenlyConfigurationFormat': 2,
    'CFBundleIconFile': 'OpenlyIcon', 'LSMinimumSystemVersion': '14.0',
    'LSUIElement': True,
    'NSHighResolutionCapable': True, 'NSAppleEventsUsageDescription': 'Openly 根据你的选择将文件或链接打开到指定窗口，或在终端中打开目录和命令。'
}
icon_name = compile_app_icon(root / 'Assets/OpenlyIcon.icon', contents, info['LSMinimumSystemVersion'])
if icon_name:
    info['CFBundleIconName'] = icon_name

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
