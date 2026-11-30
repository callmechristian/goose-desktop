#!/usr/bin/python3
"""Sample CPU, wakeups and memory of one wallpaper process (read-only).

    measure_process.py PID [SECONDS]            a known pid
    measure_process.py --wallpaper [SECONDS]    the running wallpaper, found by its exact
                                                config file in `quickshell list --all --json`
    --children    add its descendant processes (the motion runtime and cursor helpers)
    --threads N   list the N busiest threads (render threads, GUI thread, ...)

Only /proc is read and `quickshell list` is asked; nothing is signalled and no
IPC reaches the instance. Prints one JSON object:

- cpu_percent_one_core: CPU time over wall time for one core (100 = one core
  busy). It comes from each process's own utime+stime, which keeps the time of
  threads that ended during the sample. With --children the descendants are
  listed again at the end, so helpers that start during the sample count, and
  helpers that end during it count through their parent's cutime+cstime (less
  what they had used before the sample started).
- wakeups_per_s: context switches of the threads (each one is a wakeup or a
  preemption); a thread that ends during the sample is not counted.
- busiest_threads: the per-thread breakdown (threads alive at the end).
"""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import time

WALLPAPER = Path.home() / '.config/xhr1s-backgrounds/qml/shell.qml'
TICK = os.sysconf('SC_CLK_TCK')


def wallpaper_pids():
    """Pids of running Quickshell instances whose config file is exactly the wallpaper's
    (never Quickshell's --path lookup: its index can name another config's instance)."""
    try:
        listed = subprocess.run(['quickshell', 'list', '--all', '--json'], capture_output=True,
                                text=True, timeout=5, stdin=subprocess.DEVNULL).stdout
        instances = json.loads(listed) if listed.strip().startswith('[') else []
    except (OSError, subprocess.SubprocessError, ValueError):
        return []
    wanted = os.path.realpath(WALLPAPER)
    return [item['pid'] for item in instances
            if isinstance(item, dict) and type(item.get('pid')) is int and item['pid'] > 1
            and isinstance(item.get('config_path'), str)
            and os.path.realpath(item['config_path']) == wanted]


def stat_fields(path):
    """(comm, fields after the comm) of a /proc stat file: [state, ppid, ...]; 11-12 are
    utime and stime, 13-14 cutime and cstime, 19 the start time."""
    text = path.read_text()
    return text[text.index('(') + 1:text.rindex(')')], text.rsplit(')', 1)[1].split()


def descendants(pid):
    """Pids below `pid`, from the parent pids in /proc (no thread or kernel option needed)."""
    children = {}
    for entry in Path('/proc').iterdir():
        if entry.name.isdigit():
            try:
                children.setdefault(int(stat_fields(entry / 'stat')[1][1]), []).append(int(entry.name))
            except (OSError, ValueError, IndexError):
                continue
    found, queue = [], [pid]
    while queue:
        for child in children.get(queue.pop(), []):
            if child not in found:
                found.append(child)
                queue.append(child)
    return found


def snapshot(pids):
    """({pid: (start time, own ticks, reaped children's ticks)},
    {(pid, tid): (name, cpu ticks, context switches)}). Each process and each thread is read on
    its own: one that ends meanwhile drops out alone."""
    processes, threads = {}, {}
    for pid in pids:
        try:
            fields = stat_fields(Path(f'/proc/{pid}/stat'))[1]
            if fields[0] == 'Z':
                continue
            processes[pid] = (fields[19], int(fields[11]) + int(fields[12]), int(fields[13]) + int(fields[14]))
            tasks = list(Path(f'/proc/{pid}/task').iterdir())
        except (OSError, ValueError, IndexError):
            continue
        for task in tasks:
            try:
                comm, fields = stat_fields(task / 'stat')
                status = dict(line.split(':', 1) for line in (task / 'status').read_text().splitlines() if ':' in line)
                switches = int(status['voluntary_ctxt_switches']) + int(status['nonvoluntary_ctxt_switches'])
                threads[(pid, int(task.name))] = (comm, int(fields[11]) + int(fields[12]), switches)
            except (OSError, KeyError, ValueError, IndexError):
                continue
    return processes, threads


def cpu_ticks(main, before, after, with_children):
    """CPU ticks the measured processes used between the two snapshots."""
    total = 0
    for pid, (start, own, reaped) in after.items():
        known = before.get(pid)
        if known and known[0] == start:
            total += own - known[1] + (reaped - known[2] if with_children else 0)
        elif pid != main:                          # started during the sample
            total += own + (reaped if with_children else 0)
    if with_children:
        # A descendant that ended was reaped by its (measured) parent, whose reaped ticks now
        # include its whole life: take off what it had used before the sample.
        for pid, (start, own, _) in before.items():
            if pid != main and (pid not in after or after[pid][0] != start):
                total -= own
    return max(0, total)


def rss_kib(pid):
    try:
        for line in Path(f'/proc/{pid}/status').read_text().splitlines():
            if line.startswith('VmRSS:'):
                return int(line.split()[1])
    except OSError:
        pass
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('pid', nargs='?', type=int)
    parser.add_argument('seconds', nargs='?', type=float, default=10)
    parser.add_argument('--wallpaper', action='store_true')
    parser.add_argument('--children', action='store_true')
    parser.add_argument('--threads', type=int, default=4)
    args = parser.parse_args()
    if args.wallpaper:
        if args.pid is not None and args.seconds == 10:    # `--wallpaper 20`: the number is the duration
            args.seconds, args.pid = float(args.pid), None
        found = wallpaper_pids()
        if len(found) != 1:
            raise SystemExit(f'expected one running wallpaper, found {len(found)}')
        args.pid = found[0]
    if args.pid is None or args.pid <= 1:
        raise SystemExit('give a pid or --wallpaper')
    seconds = min(120, max(1, args.seconds))
    proc = Path('/proc') / str(args.pid)
    if proc.stat().st_uid != os.getuid():
        raise SystemExit('Refusing to sample a different user process')

    first = [args.pid] + (descendants(args.pid) if args.children else [])
    before, threads_before = snapshot(first)
    started = time.monotonic()
    time.sleep(seconds)
    last = [args.pid] + (descendants(args.pid) if args.children else [])
    after, threads_after = snapshot(sorted(set(first) | set(last)))
    elapsed = time.monotonic() - started
    if args.pid not in before or args.pid not in after or before[args.pid][0] != after[args.pid][0]:
        raise SystemExit('Process changed during sample')

    per_thread = []
    total_switches = 0
    for key, (name, ticks, switches) in threads_after.items():
        known = threads_before.get(key)
        cpu = ticks - known[1] if known else ticks
        woke = switches - known[2] if known else switches
        total_switches += woke
        per_thread.append((cpu, woke, name, key))
    per_thread.sort(reverse=True)
    status = dict(line.split(':', 1) for line in (proc / 'status').read_text().splitlines() if ':' in line)
    report = {
        'pid': args.pid,
        'processes': len(after),
        'seconds': round(elapsed, 2),
        'cpu_percent_one_core': round(cpu_ticks(args.pid, before, after, args.children) / TICK / elapsed * 100, 3),
        'wakeups_per_s': round(total_switches / elapsed, 1),
        'rss_kib': sum(rss_kib(pid) for pid in after),
        'threads': status['Threads'].strip(),
        'busiest_threads': [{'name': name, 'pid': key[0], 'tid': key[1],
                             'cpu_percent': round(cpu / TICK / elapsed * 100, 3),
                             'wakeups_per_s': round(woke / elapsed, 1)}
                            for cpu, woke, name, key in per_thread[:max(0, args.threads)]],
    }
    print(json.dumps(report))


if __name__ == '__main__':
    sys.exit(main())
