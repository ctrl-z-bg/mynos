"""A batch of profile.py games summed up (res-PROFILE.jsonl, a JSON line a
game): how each ended, what was met or used, the thread, the time.
   python3 summary.py res-speed.jsonl res-explore.jsonl"""
import collections, json, statistics, sys

def main():
    for path in sys.argv[1:]:
        rows = [json.loads(l) for l in open(path) if l.strip().startswith('{')]
        ok = [r for r in rows if 'met' in r]
        n = len(ok)
        if not n:
            print(path, 'no games'); continue
        pc = lambda f: '%3.0f%%' % (100 * sum(1 for r in ok if f(r)) / n)
        med = lambda f: statistics.median([f(r) for r in ok])
        print(f'== {ok[0]["profile"]}: {len(rows)} games, {n} played through')
        print('  labyrinth ended', dict(collections.Counter(r['labyrinth'] for r in ok)))
        print('  game ended     ', dict(collections.Counter(r['escape'] for r in ok)))
        print('  found/used:', ' '.join(f'{k} {pc(lambda r, k=k: r["met"].get(k, 0))}' for k in
              ('tablet', 'honey', 'torch', 'plan', 'ring', 'idol', 'hermes', 'crown', 'sword')))
        print('  scrolls: any', pc(lambda r: r['met']['scrolls']), 'all four', pc(lambda r: r['met']['scrolls'] == 15),
              '| axes med', med(lambda r: r['met']['axes']), '| captives med', med(lambda r: r['met']['captives']))
        print('  thread reached him', pc(lambda r: r['thread_reached']), '| spool left med', med(lambda r: r['spool_left']),
              '| game time med %.1f min' % med(lambda r: r['time'][0] + r['time'][1] / 60))

if __name__ == '__main__':
    main()
