"""Line coverage of src/ by tests/ (gcc --coverage + gcov; Nim's --lineDir:on maps C lines back to .nim).

    python tools/coverage.py              # build + run every test instrumented, print a table
    python tools/coverage.py test_config  # only the named test file(s)
    python tools/coverage.py --nobuild    # re-read the results of the last run

Each test gets its own nimcache under %TEMP%/midashigawa_cov; covered lines are unioned
across tests. Modules that no test links are listed and counted as uncovered.
The GUI tests need a Windows desktop session.
"""
import subprocess, glob, os, re, sys, shutil, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__))).replace(chr(92), '/')
BASE = tempfile.gettempdir().replace(chr(92), '/') + '/midashigawa_cov'
OUT = BASE + '/gcov'


def find_gcov():
    nim = shutil.which('nim')
    if nim:   # the gcov that matches Nim's bundled gcc
        cand = os.path.join(os.path.dirname(os.path.dirname(nim)), 'dist', 'mingw64', 'bin', 'gcov.exe')
        if os.path.exists(cand):
            return cand
    return shutil.which('gcov') or 'gcov'


GCOV = find_gcov()
only = [a for a in sys.argv[1:] if not a.startswith('--')]
tests = sorted(os.path.basename(f)[:-4] for f in glob.glob(ROOT + '/tests/test_*.nim'))
if only:
    tests = [t for t in tests if t in only]
executable = {}   # src file -> set of executable lines
covered = {}
for t in tests:
    cache = '%s/%s' % (BASE, t)
    if '--nobuild' not in sys.argv:
        shutil.rmtree(cache, ignore_errors=True)
        os.makedirs(cache, exist_ok=True)
        r = subprocess.run(['nim', 'c', '-r', '-d:debug', '--hints:off', '--app:console', '--lineDir:on',
                            '--path:src', '--path:tests', '--passC:--coverage -O0', '--passL:--coverage',
                            '--nimcache:' + cache, '-o:%s/%s.exe' % (cache, t), 'tests/%s.nim' % t],
                           cwd=ROOT, capture_output=True, text=True)
        print('%-20s exit %d fails %d' % (t, r.returncode, r.stdout.count('[FAIL]')), flush=True)
    out = '%s/%s' % (OUT, t)
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(out)
    for i, o in enumerate(glob.glob(cache + '/*.nim.c.o')):
        sub = '%s/%d' % (out, i)   # one directory per object: gcov names files by basename
        os.makedirs(sub)
        subprocess.run([GCOV, o], cwd=sub, capture_output=True, text=True)
    for g in glob.glob(out + '/*/*.gcov'):
        lines = open(g, encoding='utf-8', errors='replace').read().splitlines()
        src = None
        for l in lines[:3]:
            m = re.match(r'\s*-:\s*0:Source:(.*)', l)
            if m:
                src = m.group(1).replace(chr(92), '/')
        if not src or '/src/midashigawa' not in src:
            continue
        key = 'src/' + src.split('/src/', 1)[1]
        ex = executable.setdefault(key, set())
        cv = covered.setdefault(key, set())
        for l in lines:
            m = re.match(r'\s*([^:]+):\s*(\d+):', l)
            if not m or m.group(2) == '0':
                continue
            c, n = m.group(1).strip(), int(m.group(2))
            if c == '-':
                continue
            ex.add(n)
            if c not in ('#####', '====='):
                cv.add(n)

tot_e = sum(len(v) for v in executable.values())
tot_c = sum(len(covered[k]) for k in executable)
for k in sorted(executable):
    n, c = len(executable[k]), len(covered[k])
    print('%-52s %5.1f%%  %4d/%4d' % (k, 100 * c / n if n else 0, c, n))
print('TOTAL (modules linked into a test): %.1f%%  %d/%d lines' % (100 * tot_c / max(tot_e, 1), tot_c, tot_e))
allsrc = ['src/' + f.replace(chr(92), '/').split('/src/', 1)[1]
          for f in glob.glob(ROOT + '/src/**/*.nim', recursive=True)]
missing = [f for f in allsrc if f not in executable]
loc = 0
for f in missing:
    n = sum(1 for l in open(ROOT + '/' + f, encoding='utf-8') if l.strip() and not l.strip().startswith('#'))
    loc += n
    print('  not linked: %-46s %4d code lines' % (f, n))
print('never linked: %d files, ~%d code lines' % (len(missing), loc))
print('OVERALL (never-linked counted as uncovered): %.1f%%  %d/%d' % (100 * tot_c / (tot_e + loc), tot_c, tot_e + loc))
