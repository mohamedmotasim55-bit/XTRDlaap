//+------------------------------------------------------------------+
//|                                          FastScalpStudy.mq5      |
//|  Tick-only scalping study: 6 families, 30-minute horizon,         |
//|  5-minute cooldown, ladder from 40 to 800 points.                 |
//|  Purpose: find a geometry whose risk fits a 10 USD account        |
//|  (stop <= 250 points = 2.5 USD at 0.01 lot).                      |
//|  Output: Common\Files\fast_scalp.csv                              |
//+------------------------------------------------------------------+
#property version "1.00"
#property strict

input string InpSymbol      = "XAUUSD.m";
input int    InpHorizonSec  = 1800;
input int    InpCooldownSec = 300;

#define FAM 6
#define LEVELS 10

struct TR { double mid; long ms; };
TR   buf[];
int  hd = 0, ct = 0;
string sym = "";
double pt = 0;
int    fh = INVALID_HANDLE;

bool   on[FAM];
int    sdir[FAM];
double sentry[FAM], sspread[FAM];
datetime sstart[FAM], lastSig[FAM];
double sup[FAM][LEVELS], sdn[FAM][LEVELS];
int    nDone[FAM];

double lvl[LEVELS] = {40, 60, 80, 100, 150, 200, 300, 400, 600, 800};
string fname[FAM]  = {"IMB", "VELOCITY", "ACCEL", "BURST", "PERSIST", "BIGTICK"};

void Push(double mid, long ms)
{
   buf[hd].mid = mid; buf[hd].ms = ms;
   hd = (hd + 1) % ArraySize(buf);
   if(ct < ArraySize(buf)) ct++;
}
double MidAgo(int n) { return buf[(hd - 1 - n + ArraySize(buf) * 2) % ArraySize(buf)].mid; }
long   MsAgo(int n)  { return buf[(hd - 1 - n + ArraySize(buf) * 2) % ArraySize(buf)].ms; }

void Start(int f, int dir, MqlTick &q, datetime t)
{
   on[f] = true; sdir[f] = dir;
   sentry[f] = (q.bid + q.ask) * 0.5;
   sspread[f] = (q.ask - q.bid) / pt;
   sstart[f] = t; lastSig[f] = t;
   for(int i = 0; i < LEVELS; i++) { sup[f][i] = -1; sdn[f][i] = -1; }
}

void Finish(int f, double mid, datetime t)
{
   double end = (sdir[f] > 0 ? mid - sentry[f] : sentry[f] - mid) / pt;
   if(fh != INVALID_HANDLE)
   {
      string row = TimeToString(sstart[f], TIME_DATE | TIME_SECONDS) + "," + fname[f] + "," +
                   (sdir[f] > 0 ? "BUY" : "SELL") + "," + DoubleToString(sspread[f], 0) + "," +
                   IntegerToString((int)(t - sstart[f])) + ",";
      for(int i = 0; i < LEVELS; i++) row += DoubleToString(sup[f][i], 0) + ",";
      for(int i = 0; i < LEVELS; i++) row += DoubleToString(sdn[f][i], 0) + ",";
      FileWrite(fh, row + DoubleToString(end, 1));
   }
   on[f] = false; nDone[f]++;
}

int OnInit()
{
   sym = InpSymbol;
   if(!SymbolSelect(sym, true)) return INIT_FAILED;
   pt = SymbolInfoDouble(sym, SYMBOL_POINT);
   if(pt <= 0) return INIT_FAILED;
   ArrayResize(buf, 512);
   ArrayInitialize(on, false);
   ArrayInitialize(nDone, 0);
   fh = FileOpen("fast_scalp.csv", FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
   if(fh == INVALID_HANDLE) return INIT_FAILED;
   string hdr = "time,family,dir,spread,secs";
   for(int i = 0; i < LEVELS; i++) hdr += ",up" + IntegerToString((int)lvl[i], 0);
   for(int i = 0; i < LEVELS; i++) hdr += ",dn" + IntegerToString((int)lvl[i], 0);
   FileWrite(fh, hdr + ",end_pts");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(fh != INVALID_HANDLE) FileClose(fh);
   string s = "FASTSCALP";
   for(int f = 0; f < FAM; f++) s += StringFormat(" %s=%d", fname[f], nDone[f]);
   Print(s);
}

void OnTick()
{
   MqlTick q;
   if(!SymbolInfoTick(sym, q) || q.bid <= 0 || q.ask <= q.bid) return;
   Push((q.bid + q.ask) * 0.5, q.time_msc);
   double mid = (q.bid + q.ask) * 0.5;
   datetime now = TimeCurrent();

   for(int f = 0; f < FAM; f++)
   {
      if(!on[f]) continue;
      int secs = (int)(now - sstart[f]);
      double ex = (sdir[f] > 0 ? mid - sentry[f] : sentry[f] - mid) / pt;
      for(int i = 0; i < LEVELS; i++)
      {
         if(sup[f][i] < 0 && ex >= lvl[i])  sup[f][i] = secs;
         if(sdn[f][i] < 0 && ex <= -lvl[i]) sdn[f][i] = secs;
      }
      if(secs >= InpHorizonSec) Finish(f, mid, now);
   }

   if(ct < 64) return;
   double spread = (q.ask - q.bid) / pt;
   if(spread > 35) return;

   int N = 32;
   double up = 0, dn = 0, sumAbs = 0;
   for(int i = 0; i < N; i++)
   {
      double d = MidAgo(i) - MidAgo(i + 1);
      sumAbs += MathAbs(d);
      if(d > 0) up += d; else dn -= d;
   }
   double tot = up + dn;
   if(tot <= 0) return;
   double imb = (up - dn) / tot;
   double movePts = (MidAgo(0) - MidAgo(N)) / pt;
   double avgTick = sumAbs / N;
   double v8 = (MidAgo(0) - MidAgo(8)) / pt;
   double vPrev = (MidAgo(8) - MidAgo(16)) / pt;
   double v8sec = (MsAgo(0) - MsAgo(8)) / 1000.0;

   if(!on[0] && now - lastSig[0] >= InpCooldownSec && MathAbs(imb) >= 0.80 && MathAbs(movePts) >= 20)
      Start(0, (imb > 0 ? 1 : -1), q, now);

   if(!on[1] && now - lastSig[1] >= InpCooldownSec && v8sec > 0 && MathAbs(v8) / v8sec >= 6.0)
      Start(1, (v8 > 0 ? 1 : -1), q, now);

   if(!on[2] && now - lastSig[2] >= InpCooldownSec &&
      v8 * vPrev > 0 && MathAbs(v8) > 2.0 * MathAbs(vPrev) && MathAbs(v8) >= 15)
      Start(2, (v8 > 0 ? 1 : -1), q, now);

   if(!on[3] && now - lastSig[3] >= InpCooldownSec)
   {
      double tRecent = (MsAgo(0) - MsAgo(20)) / 1000.0;
      double tBefore = (MsAgo(20) - MsAgo(40)) / 1000.0;
      if(tRecent > 0 && tBefore > 0 && (tBefore / tRecent) >= 2.0 && MathAbs(imb) >= 0.6)
         Start(3, (imb > 0 ? 1 : -1), q, now);
   }

   if(!on[4] && now - lastSig[4] >= InpCooldownSec)
   {
      int sgn = 0; bool run = true;
      for(int i = 0; i < 8; i++)
      {
         double d = MidAgo(i) - MidAgo(i + 1);
         int s = (d > 0 ? 1 : (d < 0 ? -1 : 0));
         if(s == 0 || (sgn != 0 && s != sgn)) { run = false; break; }
         sgn = s;
      }
      if(run && sgn != 0) Start(4, sgn, q, now);
   }

   if(!on[5] && now - lastSig[5] >= InpCooldownSec)
   {
      double last = MathAbs(MidAgo(0) - MidAgo(1));
      if(avgTick > 0 && last >= 5.0 * avgTick && last / pt >= 10.0)
         Start(5, (MidAgo(0) > MidAgo(1) ? 1 : -1), q, now);
   }
}
