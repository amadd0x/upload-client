#!/usr/bin/env python3
"""Model vs reality, per skill, from the read-only HTTP log (never connects to the game).

Usage: tools/damage_report.py [snapshots=1500]

For each damage skill we cast: casts, hits, mean non-crit hit (actual vs the Build
model), and hits per cast (actual vs the model's multi-target guess). The model's
guesses live in scripts/features/build.gd (MULTI_TARGET, AUGMENTS targets).
"""
import json, os, subprocess, sys, collections

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MULT = {"attack": 1.0, "bolt": 1.2, "blast": 1.5, "cleave": 1.3}
TAGS = {"attack": ["meleeDamage"], "bolt": ["projectileDamage"], "blast": ["areaDamage"], "cleave": ["meleeDamage", "areaDamage"]}
AUG_DMG = {"bolt_heavy": 1.5, "blast_heavy": 1.4, "cleave_heavy": 1.4}
TARGETS = {"blast": 2.3, "cleave": 1.5}
AUG_TARGETS = {"bolt_chain": 1.3, "blast_wide": 1.2, "cleave_whirl": 1.2}


def api(*args):
    out = subprocess.run([os.path.join(ROOT, "tools/api.sh"), *args], capture_output=True, text=True, check=True).stdout
    return json.loads(out)


def main():
    n = 1500
    for a in sys.argv[1:]:
        if a.startswith("snapshots="):
            n = int(a.split("=", 1)[1])
    snaps = sorted(api("log", "types=snapshot", f"limit={n}", "desc=1")["entries"], key=lambda e: e["seq"])
    if not snaps:
        print("no snapshots"); return
    casts = collections.Counter()
    hits = collections.defaultdict(list)          # skill -> [(amount, crit)]
    predicted = collections.defaultdict(list)     # skill -> [model mean hit at that moment]
    for e in snaps:
        p = e["payload"]; you = p["you"]; me = you["id"]; st = you["stats"]
        augs = {s["id"]: s.get("augments", []) for s in you["skills"]}
        avg = (st["damageMin"] + st["damageMax"]) / 2
        for ev in p.get("events", []):
            if ev.get("sourceId") != me:
                continue
            sk = ev.get("skillId")
            if ev.get("type") == "skill_used" and sk in MULT:
                casts[sk] += 1
            elif ev.get("type") == "damage" and sk in MULT:
                hits[sk].append((ev["amount"], bool(ev.get("crit"))))
                tag = sum(st.get(k, 0) for k in TAGS[sk])
                aug = 1.0
                for a in augs.get(sk, []):
                    aug *= AUG_DMG.get(a, 1.0)
                predicted[sk].append(avg * MULT[sk] * (1 + tag / 100) * aug)
    span = (snaps[-1]["ts"] - snaps[0]["ts"]) / 1000
    print(f"{len(snaps)} snapshots, {span/60:.1f} min, depth {snaps[-1]['payload'].get('dungeon', {}).get('depth')}")
    print(f"{'skill':8} {'casts':>6} {'hits':>6} {'hit act':>9} {'hit model':>10} {'ratio':>6} {'hits/cast':>10} {'model':>6} {'crit%':>6} {'dmg/s':>8}")
    for sk in MULT:
        h = hits.get(sk, [])
        if not h and not casts[sk]:
            continue
        nc = [a for a, c in h if not c]
        act = sum(nc) / len(nc) if nc else 0
        pred = sum(predicted[sk]) / len(predicted[sk]) if predicted[sk] else 0
        hpc = len(h) / casts[sk] if casts[sk] else float("nan")
        tm = TARGETS.get(sk, 1.0)
        last_augs = snaps[-1]["payload"]["you"]["skills"]
        for s in last_augs:
            if s["id"] == sk:
                for a in s.get("augments", []):
                    tm *= AUG_TARGETS.get(a, 1.0)
        crit = 100 * sum(1 for _, c in h if c) / len(h) if h else 0
        dps = sum(a for a, _ in h) / span if span else 0
        print(f"{sk:8} {casts[sk]:>6} {len(h):>6} {act:>9.0f} {pred:>10.0f} {act/pred if pred else 0:>6.2f} {hpc:>10.2f} {tm:>6.2f} {crit:>6.1f} {dps:>8.0f}")


if __name__ == "__main__":
    main()
