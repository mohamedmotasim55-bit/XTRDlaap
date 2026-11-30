//+------------------------------------------------------------------+
//|                                            TickFlowLab.mq5       |
//|  Feature laboratory for the HFT core. Samples the tick stream     |
//|  every InpSampleSec seconds and records 22 flow features plus the |
//|  first-passage times of six up/down levels over InpHorizonSec.    |
//|  No indicator, no candle: bid, ask, mid, tick rate, volatility.   |
//|  Output: Common\Files\tickflow_lab.csv                            |
//+------------------------------------------------------------------+
#property version "1.30"
#property strict

input string InpSymbol      = "XAUUSD.m";
input int    InpSampleSec   = 600;
input int    InpHorizonSec  = 14400;
input double InpMaxSpread   = 40;
input int    InpEventCoolSec = 60;
input double InpBigMult      = 5.0;
input double InpBigMinPts    = 10.0;
input double InpImbThr       = 0.80;
input double InpBurstRatio   = 2.0;

#define MAXT   200000
#define LV     8
#define MAXS   32

struct TK { double mid; long ms; };
TK   buf[];
int  hd = 0, cnt = 0;
string sym = "";
double pt = 0;
int    fh = INVALID_HANDLE;

double lvls[LV] = {200, 400, 600, 800, 1200, 1600, 2000, 2400};

struct SMP
{
   bool     on;
   double   entry;
   datetime t0;
   double   up[LV], dn[LV];
   string   feat;
};
SMP smp[MAXS];

double MidAgoMs(int backMs)
{
   long cut = buf[(hd - 1 + MAXT) % MAXT].ms - backMs;
   for(int i = 0; i < cnt; i++)
   {
      int idx = (hd - 1 - i + MAXT * 2) % MAXT;
      if(buf[idx].ms <= cut) return buf[idx].mid;
   }
   return buf[(hd - cnt + MAXT * 2) % MAXT].mid;
}

void Window(int backMs, double &upSum, double &dnSum, int &n, double &sumAbs,
            double &sumSq, double &maxAbs, int &upCnt, int &dnCnt)
{
   upSum = 0; dnSum = 0; n = 0; sumAbs = 0; sumSq = 0; maxAbs = 0; upCnt = 0; dnCnt = 0;
   long cut = buf[(hd - 1 + MAXT) % MAXT].ms - backMs;
   for(int i = 0; i < cnt - 1; i++)
   {
      int idx  = (hd - 1 - i + MAXT * 2) % MAXT;
      int idx2 = (idx - 1 + MAXT) % MAXT;
      if(buf[idx].ms < cut) break;
      double d = buf[idx].mid - buf[idx2].mid;
      n++;
      if(d > 0) { upSum += d; upCnt++; } else if(d < 0) { dnSum -= d; dnCnt++; }
      sumAbs += MathAbs(d);
      sumSq  += d * d;
      if(MathAbs(d) > maxAbs) maxAbs = MathAbs(d);
   }
}

int OnInit()
{
   sym = InpSymbol;
   if(!SymbolSelect(sym, true)) return INIT_FAILED;
   pt = SymbolInfoDouble(sym, SYMBOL_POINT);
   if(pt <= 0) return INIT_FAILED;
   ArrayResize(buf, MAXT);
   for(int i = 0; i < MAXS; i++) smp[i].on = false;
   fh = FileOpen("tickflow_ev4h.csv", FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
   if(fh == INVALID_HANDLE) return INIT_FAILED;
   FileWrite(fh, "time,hour,spread,spread_mean,ofi1,ofi5,ofi30,rate1,rate5,rate30,rate_ratio,"
                 "vol5,vol30,vol300,vol_ratio,zlast,updown30,runlen,drift60,drift300,"
                 "pos_range,maxtick30,avgtick,trend_align,"
                 "up200,up400,up600,up800,up1200,up1600,up2000,up2400,dn200,dn400,dn600,dn800,dn1200,dn1600,dn2000,dn2400,end_pts");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(fh != INVALID_HANDLE) FileClose(fh);
}

void Sample(MqlTick &q, datetime now)
{
   int slot = -1;
   for(int i = 0; i < MAXS; i++) if(!smp[i].on) { slot = i; break; }
   if(slot < 0) return;

   double up1, dn1, up5, dn5, up30, dn30, sa1, sa5, sa30, sq1, sq5, sq30, mx1, mx5, mx30;
   int n1, n5, n30, uc1, dc1, uc5, dc5, uc30, dc30;
   Window(1000,  up1,  dn1,  n1,  sa1,  sq1,  mx1,  uc1,  dc1);
   Window(5000,  up5,  dn5,  n5,  sa5,  sq5,  mx5,  uc5,  dc5);
   Window(30000, up30, dn30, n30, sa30, sq30, mx30, uc30, dc30);

   double vol30 = (n30 > 2 ? MathSqrt(sq30 / n30) : 0);
   double vol5  = (n5  > 2 ? MathSqrt(sq5  / n5 ) : 0);
   if(vol30 <= 0) return;

   double mid = (q.bid + q.ask) * 0.5;
   double ofi1  = (up1 - dn1) / vol30;
   double ofi5  = (up5 - dn5) / vol30;
   double ofi30 = (up30 - dn30) / vol30;
   double rate1 = n1, rate5 = n5 / 5.0, rate30 = n30 / 30.0;
   double rateRatio = (rate30 > 0 ? rate5 / rate30 : 0);
   double zlast = (buf[(hd - 1 + MAXT) % MAXT].mid - buf[(hd - 2 + MAXT) % MAXT].mid) / vol30;
   double ud30 = (uc30 + dc30 > 0 ? (double)(uc30 - dc30) / (uc30 + dc30) : 0);

   int runlen = 0, sgn = 0;
   for(int i = 0; i < 200 && i < cnt - 1; i++)
   {
      int i1 = (hd - 1 - i + MAXT * 2) % MAXT;
      int i2 = (i1 - 1 + MAXT) % MAXT;
      double d = buf[i1].mid - buf[i2].mid;
      int s = (d > 0 ? 1 : (d < 0 ? -1 : 0));
      if(s == 0) break;
      if(sgn == 0) sgn = s;
      if(s != sgn) break;
      runlen++;
   }
   runlen *= sgn;

   double drift60  = (mid - MidAgoMs(60000))  / vol30;
   double drift300 = (mid - MidAgoMs(300000)) / vol30;

   double hi = -1e12, lo = 1e12;
   long cut60 = q.time_msc - 60000;
   for(int i = 0; i < cnt; i++)
   {
      int idx = (hd - 1 - i + MAXT * 2) % MAXT;
      if(buf[idx].ms < cut60) break;
      if(buf[idx].mid > hi) hi = buf[idx].mid;
      if(buf[idx].mid < lo) lo = buf[idx].mid;
   }
   double posRange = (hi > lo ? (mid - lo) / (hi - lo) : 0.5);
   double trendAlign = ((drift60 > 0 && drift300 > 0) || (drift60 < 0 && drift300 < 0)) ? 1 : -1;

   smp[slot].on = true;
   smp[slot].entry = mid;
   smp[slot].t0 = now;
   for(int i = 0; i < LV; i++) { smp[slot].up[i] = -1; smp[slot].dn[i] = -1; }

   smp[slot].feat = TimeToString(now, TIME_DATE | TIME_SECONDS) + "," +
                IntegerToString((int)((now / 3600) % 24)) + "," +
                DoubleToString((q.ask - q.bid) / pt, 0) + "," +
                DoubleToString(sa30 / MathMax(n30, 1) / pt, 2) + "," +
                DoubleToString(ofi1, 2) + "," + DoubleToString(ofi5, 2) + "," + DoubleToString(ofi30, 2) + "," +
                DoubleToString(rate1, 1) + "," + DoubleToString(rate5, 1) + "," + DoubleToString(rate30, 1) + "," +
                DoubleToString(rateRatio, 2) + "," +
                DoubleToString(vol5 / pt, 2) + "," + DoubleToString(vol30 / pt, 2) + "," +
                DoubleToString(MathSqrt(sq30 / MathMax(n30, 1)) / pt, 2) + "," +
                DoubleToString(vol5 / vol30, 2) + "," +
                DoubleToString(zlast, 2) + "," + DoubleToString(ud30, 3) + "," +
                IntegerToString(runlen) + "," + DoubleToString(drift60, 2) + "," +
                DoubleToString(drift300, 2) + "," + DoubleToString(posRange, 3) + "," +
                DoubleToString(mx30 / pt, 2) + "," + DoubleToString(sa30 / MathMax(n30, 1) / pt, 2) + "," +
                DoubleToString(trendAlign, 0) + ",";
}

void OnTick()
{
   MqlTick q;
   if(!SymbolInfoTick(sym, q) || q.bid <= 0 || q.ask <= q.bid) return;
   buf[hd].mid = (q.bid + q.ask) * 0.5;
   buf[hd].ms  = q.time_msc;
   hd = (hd + 1) % MAXT;
   if(cnt < MAXT) cnt++;

   datetime now = TimeCurrent();
   double mid = buf[(hd - 1 + MAXT) % MAXT].mid;

   for(int i = 0; i < MAXS; i++)
   {
      if(!smp[i].on) continue;
      double ex = (mid - smp[i].entry) / pt;
      int secs = (int)(now - smp[i].t0);
      for(int k = 0; k < LV; k++)
      {
         if(smp[i].up[k] < 0 && ex >= lvls[k]) smp[i].up[k] = secs;
         if(smp[i].dn[k] < 0 && ex <= -lvls[k]) smp[i].dn[k] = secs;
      }
      if(secs >= InpHorizonSec)
      {
         string line = smp[i].feat;
         for(int k = 0; k < LV; k++) line += DoubleToString(smp[i].up[k], 0) + ",";
         for(int k = 0; k < LV; k++) line += DoubleToString(smp[i].dn[k], 0) + ",";
         line += DoubleToString(ex, 1);
         if(fh != INVALID_HANDLE) FileWrite(fh, line);
         smp[i].on = false;
      }
   }

   static datetime lastSample = 0;
   if(now - lastSample < InpEventCoolSec) return;
   if((q.ask - q.bid) / pt > InpMaxSpread) return;
   if(cnt < 3000) return;

   double up1, dn1, up5, dn5, up30, dn30, sa1, sa5, sa30, sq1, sq5, sq30, mx1, mx5, mx30;
   int n1, n5, n30, uc1, dc1, uc5, dc5, uc30, dc30;
   Window(1000,  up1,  dn1,  n1,  sa1,  sq1,  mx1,  uc1,  dc1);
   Window(5000,  up5,  dn5,  n5,  sa5,  sq5,  mx5,  uc5,  dc5);
   Window(30000, up30, dn30, n30, sa30, sq30, mx30, uc30, dc30);
   if(n30 < 10) return;
   double vol30 = MathSqrt(sq30 / n30);
   if(vol30 <= 0) return;
   double tot = up30 + dn30;
   double imb = (tot > 0 ? (up30 - dn30) / tot : 0);
   double avgTick = sa30 / n30;
   double lastTick = MathAbs(buf[(hd - 1 + MAXT) % MAXT].mid - buf[(hd - 2 + MAXT) % MAXT].mid);
   double tRecent = 0, tBefore = 0;
   for(int i = 0; i < 20 && i < cnt - 1; i++)
   {
      int a = (hd - 1 - i + MAXT * 2) % MAXT;
      int b = (a - 1 + MAXT) % MAXT;
      tRecent += (double)(buf[a].ms - buf[b].ms);
   }
   for(int i = 20; i < 40 && i < cnt - 1; i++)
   {
      int a = (hd - 1 - i + MAXT * 2) % MAXT;
      int b = (a - 1 + MAXT) % MAXT;
      tBefore += (double)(buf[a].ms - buf[b].ms);
   }
   bool big   = (avgTick > 0 && lastTick >= InpBigMult * avgTick && lastTick / pt >= InpBigMinPts);
   bool imbal = (MathAbs(imb) >= InpImbThr);
   bool burst = (tRecent > 0 && tBefore > 0 && (tBefore / tRecent) >= InpBurstRatio && MathAbs(imb) >= 0.6);
   if(!big && !imbal && !burst) return;
   lastSample = now;
   Sample(q, now);
}
