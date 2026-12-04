#!/usr/bin/env python3
"""Exercise a synthetic offline manual expense on an already booted emulator."""
import re
import subprocess
import sys
import time
import xml.etree.ElementTree as ET
import zipfile

PACKAGE = 'com.expenselog.expense_log_app'
DUMP = '/data/local/tmp/expense-smoke-window.xml'
DEADLINE = time.monotonic() + 180


def adb(*args):
    remaining = DEADLINE - time.monotonic()
    if remaining <= 0:
        raise RuntimeError('Smoke test timed out')
    return subprocess.run(['adb', *args], check=True, capture_output=True, text=True,
                          timeout=min(15, remaining)).stdout


def nodes():
    adb('shell', 'rm', '-f', DUMP)
    adb('shell', 'uiautomator', 'dump', DUMP)
    return ET.fromstring(adb('shell', 'cat', DUMP)).iter('node')


def find(label, exact=False):
    limit = min(DEADLINE, time.monotonic() + 45)
    dump_failures = 0
    while time.monotonic() < limit:
        try:
            current = nodes()
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired, ET.ParseError):
            dump_failures += 1
            time.sleep(1)
            continue
        for node in current:
            values = [node.get('text', ''), node.get('content-desc', ''),
                      node.get('hint', ''), node.get('hint-text', '')]
            if any((value == label if exact else label in value) for value in values):
                bounds = re.fullmatch(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', node.get('bounds', ''))
                if bounds:
                    x1, y1, x2, y2 = map(int, bounds.groups())
                    if x2 > x1 and y2 > y1:
                        return ((x1 + x2) // 2, (y1 + y2) // 2)
        time.sleep(1)
    raise RuntimeError(f'Expected UI label not found: {label} (UI dump failures: {dump_failures})')


def field(label, index):
    limit = min(DEADLINE, time.monotonic() + 30)
    while time.monotonic() < limit:
        try:
            current = list(nodes())
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired, ET.ParseError):
            time.sleep(1)
            continue
        values = lambda node: [node.get('text', ''), node.get('content-desc', ''),
                               node.get('hint', ''), node.get('hint-text', '')]
        if not any('Log transaction' in value for node in current for value in values(node)):
            time.sleep(1)
            continue
        editable = [node for node in current if node.get('editable') == 'true' or
                    node.get('class', '').endswith('EditText')]
        labeled = [node for node in editable if any(label in value for value in values(node))]
        candidates = labeled if len(labeled) == 1 else (editable[index:index + 1] if len(editable) == 2 else [])
        if len(candidates) == 1:
            bounds = re.fullmatch(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', candidates[0].get('bounds', ''))
            if bounds:
                x1, y1, x2, y2 = map(int, bounds.groups())
                if x2 > x1 and y2 > y1:
                    adb('shell', 'input', 'tap', str((x1 + x2) // 2), str((y1 + y2) // 2))
                    return
        time.sleep(1)
    raise RuntimeError(f'Manual field unavailable: {label}')


def capture_failure():
    try:
        screenshot = subprocess.run(['adb', 'exec-out', 'screencap', '-p'], check=True,
                                    capture_output=True, timeout=10).stdout
        with open('smoke-failure.png', 'wb') as output:
            output.write(screenshot)
        print('Saved synthetic emulator screenshot: smoke-failure.png', file=sys.stderr)
    except (OSError, subprocess.CalledProcessError, subprocess.TimeoutExpired):
        print('Could not capture emulator screenshot', file=sys.stderr)
    try:
        current = list(nodes())
        print('UI node metadata:', file=sys.stderr)
        for node in current[:80]:
            print('class={} editable={} clickable={} bounds={}'.format(
                node.get('class', ''), node.get('editable', ''), node.get('clickable', ''),
                node.get('bounds', '')), file=sys.stderr)
    except (RuntimeError, subprocess.CalledProcessError, subprocess.TimeoutExpired, ET.ParseError):
        print('UI node metadata unavailable', file=sys.stderr)


def wait_for_app():
    limit = min(DEADLINE, time.monotonic() + 45)
    while time.monotonic() < limit:
        try:
            focus = adb('shell', 'dumpsys', 'window')
            if any(PACKAGE in line and ('mCurrentFocus' in line or 'mFocusedApp' in line)
                   for line in focus.splitlines()):
                return
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
            pass
        time.sleep(1)
    raise RuntimeError('App did not gain focus before timeout')


def tap(label, exact=False):
    x, y = find(label, exact=exact)
    adb('shell', 'input', 'tap', str(x), str(y))


def main():
    emulator_abis = adb('shell', 'getprop', 'ro.product.cpu.abilist').strip().split(',')
    with zipfile.ZipFile(sys.argv[1]) as apk:
        flutter_abis = {path.split('/')[1] for path in apk.namelist()
                        if re.fullmatch(r'lib/[^/]+/libflutter\.so', path)}
    if not set(emulator_abis).intersection(flutter_abis):
        raise RuntimeError(f'ABI mismatch: emulator={emulator_abis}, APK Flutter libraries={sorted(flutter_abis)}')
    print(f'ABI compatible: emulator={emulator_abis}, APK Flutter libraries={sorted(flutter_abis)}')
    adb('install', '-r', sys.argv[1])
    adb('shell', 'pm', 'clear', PACKAGE)
    adb('shell', 'svc', 'wifi', 'disable')
    adb('shell', 'svc', 'data', 'disable')
    adb('shell', 'monkey', '-p', PACKAGE, '1')
    wait_for_app()
    time.sleep(2)
    tap('Skip setup')
    tap('Log', exact=True)
    field('Merchant / Description', 0)
    adb('shell', 'input', 'text', 'SampleShop')
    adb('shell', 'input', 'keyevent', 'KEYCODE_BACK')
    field('Amount', 1)
    adb('shell', 'input', 'text', '123.45')
    adb('shell', 'input', 'keyevent', 'KEYCODE_BACK')
    tap('Save Manual Entry')
    find('SampleShop')
    tap('Reports')
    find('123.45')
    print('PASS: offline setup, manual expense and report amount')


if __name__ == '__main__':
    try:
        main()
    except (RuntimeError, subprocess.CalledProcessError, subprocess.TimeoutExpired, ET.ParseError) as error:
        print(f'Smoke failed: {type(error).__name__}: {error}', file=sys.stderr)
        capture_failure()
        sys.exit(1)
