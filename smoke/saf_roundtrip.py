#!/usr/bin/env python3
"""Optional, synthetic SAF round trip on a disposable booted Android emulator.

Usage: python3 expense-saf-roundtrip.py /path/to/exact-candidate.apk
The candidate must include the early restore and settings export UI. No backup
is copied to the host or uploaded. The imported baseline script is unchanged.
"""
import importlib.util
from pathlib import Path
import re
import subprocess
import sys
import time
import xml.etree.ElementTree as ET

BASELINE = Path(__file__).resolve().with_name('manual_expense.py')
FILENAME = 'expense-log-backup.json'
DOCUMENT = '/sdcard/Download/' + FILENAME
spec = importlib.util.spec_from_file_location('expense_baseline', BASELINE)
smoke = importlib.util.module_from_spec(spec)
spec.loader.exec_module(smoke)


def matches(node, label):
    return any(label == node.get(key, '') for key in
               ('text', 'content-desc', 'hint', 'hint-text'))


def locate(label, timeout=10):
    until = min(smoke.DEADLINE, time.monotonic() + timeout)
    while time.monotonic() < until:
        try:
            for node in smoke.nodes():
                if matches(node, label):
                    bounds = re.fullmatch(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]',
                                          node.get('bounds', ''))
                    if bounds:
                        x1, y1, x2, y2 = map(int, bounds.groups())
                        if x2 > x1 and y2 > y1:
                            return ((x1 + x2) // 2, (y1 + y2) // 2)
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired, ET.ParseError):
            pass
        time.sleep(0.5)
    raise RuntimeError('Expected UI control unavailable: ' + label)


def tap(label, timeout=10):
    x, y = locate(label, timeout)
    smoke.adb('shell', 'input', 'tap', str(x), str(y))


def tap_when_enabled(label, timeout=20):
    until = min(smoke.DEADLINE, time.monotonic() + timeout)
    while time.monotonic() < until:
        for node in smoke.nodes():
            if matches(node, label) and node.get('enabled') == 'true':
                tap(label, timeout=2)
                return
        time.sleep(0.5)
    raise RuntimeError('Control did not become enabled: ' + label)


def tap_navigation_tab(label):
    until = min(smoke.DEADLINE, time.monotonic() + 10)
    while time.monotonic() < until:
        candidates = []
        for node in smoke.nodes():
            if (node.get('class') != 'android.widget.Button' or
                    node.get('enabled') != 'true' or node.get('clickable') != 'true'):
                continue
            descriptions = (node.get('text', ''), node.get('content-desc', ''))
            if not any(value == label or value.startswith(label + '\n') or
                       value.startswith(label + ',') for value in descriptions):
                continue
            bounds = re.fullmatch(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]',
                                  node.get('bounds', ''))
            if bounds:
                x1, y1, x2, y2 = map(int, bounds.groups())
                if x2 > x1 and y2 > y1:
                    candidates.append(((x1 + x2) // 2, (y1 + y2) // 2))
        if len(candidates) == 1:
            smoke.adb('shell', 'input', 'tap', *(str(v) for v in candidates[0]))
            return
        if len(candidates) > 1:
            raise RuntimeError('Ambiguous navigation tab: ' + label)
        time.sleep(0.5)
    raise RuntimeError('Navigation tab unavailable: ' + label)


def scroll_to(label):
    dimensions = re.search(r'(\d+)x(\d+)', smoke.adb('shell', 'wm', 'size'))
    if not dimensions:
        raise RuntimeError('Could not determine emulator screen size')
    width, height = map(int, dimensions.groups())
    for attempt in range(7):
        try:
            return locate(label, timeout=2)
        except RuntimeError:
            if attempt == 6:
                raise
            smoke.adb('shell', 'input', 'swipe', str(width // 2), str(height * 4 // 5),
                      str(width // 2), str(height // 3), '350')
    raise RuntimeError('Unreachable scroll target: ' + label)


def tap_scrolled(label):
    x, y = scroll_to(label)
    smoke.adb('shell', 'input', 'tap', str(x), str(y))


def require_documents_ui():
    until = min(smoke.DEADLINE, time.monotonic() + 12)
    while time.monotonic() < until:
        focus = smoke.adb('shell', 'dumpsys', 'window')
        if any('documentsui' in line.lower() and 'mCurrentFocus' in line
               for line in focus.splitlines()):
            return
        time.sleep(0.5)
    raise RuntimeError('Android DocumentsUI did not gain focus')


def downloads():
    require_documents_ui()
    # Open the picker navigation drawer; fail explicitly if this system image
    # does not expose the standard accessible navigation labels.
    tap('Show roots', timeout=5)
    tap('Downloads', timeout=8)


def save_document():
    require_documents_ui()
    until = min(smoke.DEADLINE, time.monotonic() + 10)
    while time.monotonic() < until:
        nodes = list(smoke.nodes())
        filename_fields = [node for node in nodes
                           if node.get('class', '').endswith('EditText') and
                           node.get('text', '') == FILENAME]
        buttons = [node for node in nodes
                   if node.get('class') == 'android.widget.Button' and
                   node.get('enabled') == 'true' and node.get('clickable') == 'true' and
                   any(node.get(key, '').strip().casefold() == 'save'
                       for key in ('text', 'content-desc'))]
        if len(filename_fields) == 1 and len(buttons) == 1:
            bounds = re.fullmatch(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]',
                                  buttons[0].get('bounds', ''))
            if bounds:
                x1, y1, x2, y2 = map(int, bounds.groups())
                if x2 > x1 and y2 > y1:
                    smoke.adb('shell', 'input', 'tap', str((x1 + x2) // 2),
                              str((y1 + y2) // 2))
                    return
        if len(filename_fields) > 1 or len(buttons) > 1:
            raise RuntimeError('Ambiguous DocumentsUI save controls')
        time.sleep(0.5)
    raise RuntimeError('Expected DocumentsUI filename and Save button unavailable')


def main():
    smoke.DEADLINE = time.monotonic() + 300
    if not re.fullmatch(r'emulator-\d+', smoke.adb('get-serialno').strip()):
        raise RuntimeError('A single disposable Android emulator is required')
    # Avoid overwriting or deleting any pre-existing user document.
    existing = subprocess.run(['adb', 'shell', 'test', '-e', DOCUMENT],
                              timeout=10, check=False)
    if existing.returncode == 0:
        raise RuntimeError('Synthetic backup destination already exists; use a clean emulator')
    if existing.returncode != 1:
        raise RuntimeError('Could not check the synthetic backup destination')
    smoke.main()
    tap_navigation_tab('Settings')
    tap_scrolled('Save backup file')
    downloads()
    save_document()
    # Require the app's success message AND the file, before clearing app data.
    locate('Backup saved.', timeout=15)
    smoke.adb('shell', 'test', '-s', DOCUMENT)
    print('PASS: synthetic backup exported through DocumentsUI')
    smoke.adb('shell', 'pm', 'clear', smoke.PACKAGE)
    smoke.adb('shell', 'monkey', '-p', smoke.PACKAGE, '1')
    smoke.wait_for_app()
    tap_scrolled('Restore from backup')
    tap('Choose backup to restore')
    downloads()
    tap(FILENAME)
    locate('Restore preview', timeout=20)
    # The complete text includes account/category counts, so check its prefix.
    smoke.find('1 transactions')
    tap_scrolled('Restore and replace')
    locate('Welcome to Expense Log', timeout=30)
    # Skip setup is only acted upon after the restore route has returned.
    tap_when_enabled('Skip setup')
    smoke.find('SampleShop')
    tap_navigation_tab('Reports')
    smoke.find('123.45')
    print('PASS: synthetic backup restored through DocumentsUI and visible in Reports')
    smoke.adb('shell', 'rm', '-f', DOCUMENT)


if __name__ == '__main__':
    try:
        main()
    except (RuntimeError, subprocess.CalledProcessError, subprocess.TimeoutExpired, ET.ParseError) as error:
        print(f'SAF smoke failed: {type(error).__name__}: {error}', file=sys.stderr)
        # Do not save a screenshot or print node text: DocumentsUI may display
        # other filenames even though this test writes only synthetic data.
        try:
            for node in list(smoke.nodes())[:80]:
                print('class={} enabled={} clickable={} bounds={}'.format(
                    node.get('class', ''), node.get('enabled', ''),
                    node.get('clickable', ''), node.get('bounds', '')), file=sys.stderr)
        except (RuntimeError, subprocess.CalledProcessError, subprocess.TimeoutExpired, ET.ParseError):
            print('UI metadata unavailable', file=sys.stderr)
        sys.exit(1)
