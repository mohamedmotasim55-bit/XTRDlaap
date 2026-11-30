import pandas as pd, numpy as np, glob, sys
from sklearn.ensemble import HistGradientBoostingClassifier
from sklearn.metrics import roc_auc_score

path = glob.glob("/tmp/lab/*/tickflow_lab.csv")[0]
df = pd.read_csv(path)
df = df[df.end_pts.notna()].reset_index(drop=True)
L = [40,80,120,200,300,400]
COST = 16.0

def outcome(row, tp, sl, d):
    up = [row[f"up{l}"] for l in L]; dn = [row[f"dn{l}"] for l in L]
    tu, td = up[L.index(tp)], dn[L.index(sl)]
    if tu < 0 and td < 0: return row.end_pts * d
    if tu < 0: return -sl
    if td < 0: return tp
    return tp if tu < td else -sl

rows = []
for d, dname in ((1,"long"), (-1,"short")):
    r = pd.DataFrame({
        "dir": d,
        "s_ofi1": df.ofi1*d, "s_ofi5": df.ofi5*d, "s_ofi30": df.ofi30*d,
        "s_ud30": df.updown30*d, "s_runlen": df.runlen*d,
        "s_drift60": df.drift60*d, "s_drift300": df.drift300*d, "s_zlast": df.zlast*d,
        "pos_range": df.pos_range if d==1 else 1-df.pos_range,
        "vol5": df.vol5, "vol30": df.vol30, "vol300": df.vol300, "vol_ratio": df.vol_ratio,
        "rate_ratio": df.rate_ratio, "rate30": df.rate30, "spread": df.spread,
        "hour": df.hour, "trend_align": df.trend_align,
        "time": df.time,
    })
    for tp, sl in ((120,80),(200,120),(300,200),(400,200),(80,80),(200,200)):
        r[f"y_{tp}_{sl}"] = [outcome(df.iloc[i], tp, sl, d) for i in range(len(df))]
    rows.append(r)
D = pd.concat(rows, ignore_index=True)
D["t"] = pd.to_datetime(D.time, format="%Y.%m.%d %H:%M:%S")
D = D.sort_values("t").reset_index(drop=True)
split = int(len(D)*0.7)
tr, te = D.iloc[:split], D.iloc[split:]
print(f"samples={len(D)} train={len(tr)} test={len(te)}")

FEATS = [c for c in D.columns if c not in ("time","t") and not c.startswith("y_")]
for tp, sl in ((120,80),(200,120),(300,200),(400,200),(80,80),(200,200)):
    y = f"y_{tp}_{sl}"
    m = HistGradientBoostingClassifier(max_iter=300, learning_rate=0.06, max_depth=4,
                                       min_samples_leaf=200, random_state=7)
    m.fit(tr[FEATS], (tr[y]-COST > 0).astype(int))
    p = m.predict_proba(te[FEATS])[:,1]
    net = te[y].values - COST
    base = net.mean()
    auc = roc_auc_score((net>0).astype(int), p)
    out = [f"TP{tp}/SL{sl} base={base:+.2f} AUC={auc:.3f}"]
    for q in (0.90, 0.95, 0.98):
        thr = np.quantile(p, q)
        sel = net[p>=thr]
        out.append(f"top{int((1-q)*100)}%: n={len(sel)} EV={sel.mean():+.1f} WR={100*(sel>0).mean():.0f}%")
    print("  ".join(out))
