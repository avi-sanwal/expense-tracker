#!/usr/bin/env python3
"""Exercise a synthetic offline manual expense on an already booted emulator."""
import re
import subprocess
import sys
import time
import xml.etree.ElementTree as ET
import zipfile

PACKAGE = 'com.expenselog.expense_log_app'


def adb(*args):
    return subprocess.run(['adb', *args], check=True, capture_output=True, text=True).stdout


def nodes():
    adb('shell', 'uiautomator', 'dump', '/sdcard/window.xml')
    return ET.fromstring(adb('shell', 'cat', '/sdcard/window.xml')).iter('node')


def find(label, attempts=12, exact=False):
    for _ in range(attempts):
        for node in nodes():
            values = [node.get('text', ''), node.get('content-desc', '')]
            if any((value == label if exact else label in value) for value in values):
                bounds = re.fullmatch(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', node.get('bounds', ''))
                if bounds:
                    x1, y1, x2, y2 = map(int, bounds.groups())
                    if x2 > x1 and y2 > y1:
                        return ((x1 + x2) // 2, (y1 + y2) // 2)
        time.sleep(1)
    raise RuntimeError(f'Expected UI label not found: {label}')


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
    tap('Skip setup')
    tap('Log', exact=True)
    tap('Merchant / Description')
    adb('shell', 'input', 'text', 'SampleShop')
    tap('Amount')
    adb('shell', 'input', 'text', '123.45')
    adb('shell', 'input', 'keyevent', 'KEYCODE_BACK')
    tap('Save Manual Entry')
    find('SampleShop')
    tap('Reports')
    find('123.45')
    print('PASS: offline setup, manual expense and report amount')


if __name__ == '__main__':
    main()
