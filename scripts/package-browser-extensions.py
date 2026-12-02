#!/usr/bin/env python3
"""Prepare loadable Firefox and Safari WebExtension resource folders."""
import json
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCE = ROOT / 'BrowserExtension'
DESTINATION = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / '.build/browser-extensions'
BACKGROUND = ['site-rules.js', 'extension-api.js', 'browser-targets.js', 'background.js']

for browser in ('Firefox', 'Safari'):
    folder = DESTINATION / browser
    folder.mkdir(parents=True, exist_ok=True)
    manifest = json.loads((SOURCE / 'manifest.json').read_text())
    # The existing bridge page uses Chromium-specific tab groups and profile URLs.
    manifest['permissions'] = [x for x in manifest['permissions'] if x != 'tabGroups']
    del manifest['web_accessible_resources']
    if browser == 'Firefox':
        manifest['optional_permissions'] = ['tabGroups', 'contextualIdentities', 'cookies']
        manifest['background'] = {'scripts': BACKGROUND}
        manifest['browser_specific_settings'] = {
            'gecko': {'id': 'openly-routing@openly.app', 'strict_min_version': '128.0'}
        }
    else:
        manifest['background'] = {'scripts': BACKGROUND, 'persistent': False}
        # Keep Safari's portable DOM path while MAIN-world support is verified.
        manifest['content_scripts'] = manifest['content_scripts'][:1]
    for source in SOURCE.iterdir():
        if source.is_file() and source.name not in ('manifest.json', 'bridge.html', 'bridge.js', 'chromium-worker.js'):
            shutil.copy2(source, folder / source.name)
    (folder / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
