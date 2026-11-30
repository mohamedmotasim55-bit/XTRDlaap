import numpy as np, itertools, sys
z=np.load("/tmp/xau_mined_rows.npz")
o,h,l,c=z["bars_o"],z["bars_h"],z["bars_l"],z["bars_c"]
b=z["bar_index"].astype(int); side=z["side"]; win=z["win"]; pnl=z["pnl"]
days=3.96
def ema(x,p):
    a=2/(p+1); out=np.empty_like(x); acc=x[0]
    for i,v in enumerate(x):
        acc+=a*(v-acc); out[i]=acc
    return out
e14,e50=ema(c,14),ema(c,50)
d=np.diff(c,prepend=c[0]); g=np.where(d>0,d,0); ls=np.where(d<0,-d,0)
rs=np.convolve(g,np.ones(7)/7)[:len(c)]/np.maximum(np.convolve(ls,np.ones(7)/7)[:len(c)],1e-9)
rsi=100-100/(1+rs)
F={}
F["rsi"]=rsi[b]
F["ema_gap"]=(e14[b]-e50[b])/0.01
F["trend_aligned"]=np.sign(e14[b]-e50[b])*side
F["pull_from_extreme"]=np.where(side>0,z["dist_high"],z["dist_low"])
F["body_align"]=side*z["body_pts"]
F["pos_side"]=np.where(side>0,z["pos_in_bar"],1-z["pos_in_bar"])
F["run_side"]=side*z["run"]
F["disp1_side"]=side*z["disp_1s"]; F["disp5_side"]=side*z["disp_5s"]; F["disp10_side"]=side*z["disp_10t"]
for k in ("ticks_1s","ticks_5s","spread","bar_range","prev_range","bar_progress","bar_vol","hour"):
    F[k]=z[k]
def st(m):
    p=pnl[m]
    if len(p)<50: return None
    w=p[p>0]; lo=-p[p<=0].sum()
    return dict(n=len(p),wr=100*len(w)/len(p),pf=(w.sum()/lo if lo>0 else 99),net=p.sum())
print("=== per hour (all opportunities) ===")
print(f"{'hour':>4}{'n':>9}{'WR%':>7}{'PF':>6}")
for hh in range(24):
    m=F["hour"]==hh
    s=st(m)
    if s: print(f"{hh:>4}{s['n']:>9}{s['wr']:>7.1f}{s['pf']:>6.2f}")
print("\n=== per side ===")
for sd,lab in ((1,"LONG"),(-1,"SHORT")):
    s=st(side==sd); print(f"{lab:<6} n={s['n']:>8} WR={s['wr']:.1f}% PF={s['pf']:.2f} net={s['net']:+.1f}")
# best rules with n>=150 by PF
def thr(v): return sorted(set(np.round(np.quantile(v,[.02,.05,.1,.15,.2,.3,.4,.5,.6,.7,.8,.85,.9,.95,.98]),3)))
singles=[]
for k,v in F.items():
    for t in thr(v):
        for op in (">=","<="):
            m=v>=t if op==">=" else v<=t
            s=st(m)
            if s: singles.append((s["wr"],s["pf"],f"{k} {op} {t}",m))
singles.sort(key=lambda x:(x[0],x[1]),reverse=True)
beam=[(x[0],x[1],x[2],x[3]) for x in singles[:12]]
allsets=[]
for depth in (2,3):
    nxt=[]
    for wr,pf,name,m in beam:
        for k,v in F.items():
            if k in name: continue
            for t in thr(v)[::2]:
                for op in (">=","<="):
                    mm=v>=t if op==">=" else v<=t
                    s=st(m&mm)
                    if s and s["n"]>=150: nxt.append((s["wr"],s["pf"],f"{name} & {k} {op} {t}",m&mm,s))
    nxt.sort(key=lambda x:(x[1],x[0]),reverse=True)
    beam=[(x[0],x[1],x[2],x[3]) for x in nxt[:10]]
    allsets+=nxt
allsets.sort(key=lambda x:x[1],reverse=True)
print("\n=== top rules with n>=150 ranked by PF ===")
seen=set()
for wr,pf,name,m,s in allsets:
    if name in seen: continue
    seen.add(name)
    print(f"{name:<78} n={s['n']:>5} ({s['n']/days:>4.0f}/d) WR={s['wr']:5.1f}% PF={s['pf']:5.2f} net={s['net']:+8.1f}")
    if len(seen)>=8: break
