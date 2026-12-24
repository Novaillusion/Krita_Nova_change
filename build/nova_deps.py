#!/usr/bin/env python3
"""Krita Nova: KDE's build tooling and prebuilt libraries without KDE's server.

invent.kde.org can refuse GitHub's build machines (error 403). This gets
- krita-deps-management and krita-ci-utilities from KDE's GitHub mirror, at
  fixed commits (KDE's server is the fallback);
- the prebuilt libraries from the "build-deps" release of this repo, made with
  build/get-kde-deps.ps1. They go into KDE's package cache, and the copy of
  Package.py is changed to use only that cache. Without such a release the
  libraries come from KDE's server as before.

Usage: nova_deps.py --platform windows --dest krita-deps-management --cache DIR
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import urllib.error
import urllib.request

TOOLING = [
    ('krita-deps-management', '3e9eb8a143c114aa33520421a67c8edfeef649ee', ''),
    ('krita-ci-utilities', 'b591f0ef834d061329707e8841b97ff6a0b3c48b', 'ci-utilities'),
]
SOURCES = ['https://github.com/KDE/{}.git', 'https://invent.kde.org/packaging/{}.git']
RELEASE_TAG = 'build-deps'
REPOSITORY = os.environ.get('GITHUB_REPOSITORY') or 'Novaillusion/Krita_Nova_change'
API = os.environ.get('GITHUB_API_URL') or 'https://api.github.com'

REGISTRY_START = '        # Now we reach out to the remote registry...\n'
OFFLINE = '''        # Krita Nova: only the packages in the cache (build/nova_deps.py)
        os.environ['KDECI_ALLOW_PACKAGE_OVERRIDE_BY_CACHE'] = '1'
        self.remoteRegistry = None
        return

'''


def fetch_tooling(dest):
    for name, commit, sub in TOOLING:
        path = os.path.join(dest, sub) if sub else dest
        if not os.path.isdir(os.path.join(path, '.git')):
            subprocess.check_call(['git', 'init', '-q', path])
        for source in SOURCES:
            url = source.format(name)
            if subprocess.call(['git', '-C', path, 'fetch', '-q', '--depth=1', url, commit]) == 0:
                break
        else:
            sys.exit(f'## ERROR: could not fetch {name}')
        subprocess.check_call(['git', '-C', path, 'checkout', '-q', '-f', 'FETCH_HEAD'])
        print(f'## {name} {commit[:7]} from {url}')


def release_assets(platform):
    request = urllib.request.Request(f'{API}/repos/{REPOSITORY}/releases/tags/{RELEASE_TAG}')
    request.add_header('Accept', 'application/vnd.github+json')
    if os.environ.get('GITHUB_TOKEN'):
        request.add_header('Authorization', 'Bearer ' + os.environ['GITHUB_TOKEN'])
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            release = json.load(response)
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return []
        raise
    pattern = re.compile(r'deps-' + re.escape(platform) + r'-(\d+)of(\d+)\.tar\.gz')
    found = {}
    total = 0
    for asset in release['assets']:
        match = pattern.fullmatch(asset['name'])
        if match:
            found[int(match.group(1))] = asset
            total = max(total, int(match.group(2)))
    if found and sorted(found) != list(range(1, total + 1)):
        sys.exit(f'## ERROR: the release {RELEASE_TAG} has only parts {sorted(found)} of {total} for {platform}')
    return [found[i] for i in sorted(found)]


def fill_cache(assets, cache):
    os.makedirs(cache, exist_ok=True)
    for asset in assets:
        print(f"## {asset['name']} ({asset['size'] / 1e6:.0f} MB)", flush=True)
        archive = os.path.join(cache, asset['name'])
        with urllib.request.urlopen(asset['browser_download_url'], timeout=300) as response, \
                open(archive, 'wb') as out:
            shutil.copyfileobj(response, out, 1 << 20)
        if os.path.getsize(archive) != asset['size']:
            sys.exit(f"## ERROR: {asset['name']} was not downloaded completely")
        with tarfile.open(archive, 'r:gz') as tar:
            for member in tar:
                name = os.path.basename(member.name)
                if not member.isfile() or not name.endswith(('.tar', '.json')):
                    continue
                with tar.extractfile(member) as source, open(os.path.join(cache, name), 'wb') as out:
                    shutil.copyfileobj(source, out, 1 << 20)
        os.remove(archive)


def use_only_cache(dest):
    path = os.path.join(dest, 'ci-utilities', 'components', 'Package.py')
    with open(path, encoding='utf-8', newline='') as f:
        text = f.read().replace('\r\n', '\n')
    if text.count(REGISTRY_START) != 1:
        sys.exit('## ERROR: Package.py of krita-ci-utilities has changed, update build/nova_deps.py')
    with open(path, 'w', encoding='utf-8', newline='\n') as f:
        f.write(text.replace(REGISTRY_START, OFFLINE + REGISTRY_START))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--platform', required=True)
    parser.add_argument('--dest', required=True)
    parser.add_argument('--cache', required=True)
    args = parser.parse_args()

    fetch_tooling(args.dest)
    assets = release_assets(args.platform)
    if assets:
        fill_cache(assets, args.cache)
        use_only_cache(args.dest)
        print(f'## Libraries for {args.platform}: from the release {RELEASE_TAG}')
    else:
        print(f'## No libraries for {args.platform} in the release {RELEASE_TAG}: using KDE\'s server')


if __name__ == '__main__':
    main()
