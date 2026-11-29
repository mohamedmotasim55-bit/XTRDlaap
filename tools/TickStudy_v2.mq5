//+------------------------------------------------------------------+
//|                                          TickStudy_v2.mq5        |
//|  Eight purely tick-based entry families, measured side by side.   |
//|  No indicators, no candles: only the raw bid/ask flow.            |
//|  For every signal taken it stores the first-passage times to a    |
//|  ladder of upside/downside excursions, so all 64 (target, stop)   |
//|  pairs are replayable per family. Sends no orders.                |
//|  Output: Common\Files\tick_study.csv                              |
//+------------------------------------------------------------------+
#property version "2.00"
#property strict

input string InpSymbol      = "XAUUSD.m";
input int    InpStudySec    = 600;
input int    InpCooldownSec = 60;

#define FAM 8
#define LEVELS 8

struct TR { double bid, ask, mid; long ms; };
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

double lvl[LEVELS] = {20, 40, 60, 80, 120, 160, 200, 260};
string fname[FAM]  = {"IMB_80", "IMB_90", "VELOCITY", "ACCEL", "BURST",
                      "PERSIST", "BIGTICK", "EXHAUST"};

void Push(MqlTick &q)
{
   buf[hd].bid = q.bid; buf[hd].ask = q.ask;
   buf[hd].mid = (q.bid + q.ask) * 0.5; buf[hd].ms = q.time_msc;
   hd = (hd + 1) % ArraySize(buf);
   if(ct < ArraySize(buf)) ct++;
}

TR Ago(int n) { return buf[(hd - 1 - n + ArraySize(buf) * 2) % ArraySize(buf)]; }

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

bool Ready(int f, datetime now) { return (!on[f] && now - lastSig[f] >= InpCooldownSec); }

int OnInit()
{
   sym = InpSymbol;
   if(!SymbolSelect(sym, true)) return INIT_FAILED;
   pt = SymbolInfoDouble(sym, SYMBOL_POINT);
   if(pt <= 0) return INIT_FAILED;
   ArrayResize(buf, 512);
   ArrayInitialize(on, false);
   ArrayInitialize(nDone, 0);
   fh = FileOpen("tick_study.csv", FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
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
   string s = "TICKSTUDY";
   for(int f = 0; f < FAM; f++) s += StringFormat(" %s=%d", fname[f], nDone[f]);
   Print(s);
}

void OnTick()
{
   MqlTick q;
   if(!SymbolInfoTick(sym, q) || q.bid <= 0 || q.ask <= q.bid) return;
   Push(q);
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
      if(secs >= InpStudySec) Finish(f, mid, now);
   }

   if(ct < 64) return;

   //--- shared measurements over the last 32 ticks
   int N = 32;
   double up = 0, dn = 0, sumAbs = 0;
   for(int i = 0; i < N; i++)
   {
      double d = Ago(i).mid - Ago(i + 1).mid;
      sumAbs += MathAbs(d);
      if(d > 0) up += d; else dn -= d;
   }
   double tot = up + dn;
   if(tot <= 0) return;
   double imb = (up - dn) / tot;
   double movePts = (Ago(0).mid - Ago(N).mid) / pt;
   double avgTick = sumAbs / N;

   //--- 0/1: plain imbalance, two thresholds
   if(Ready(0, now) && MathAbs(imb) >= 0.80 && MathAbs(movePts) >= 20)
      Start(0, (imb > 0 ? 1 : -1), q, now);
   if(Ready(1, now) && MathAbs(imb) >= 0.92 && MathAbs(movePts) >= 20)
      Start(1, (imb > 0 ? 1 : -1), q, now);

   //--- 2: velocity in points per second over the last 8 ticks
   if(Ready(2, now))
   {
      double v = MathAbs(Ago(0).mid - Ago(8).mid) / pt;
      double secs = (Ago(0).ms - Ago(8).ms) / 1000.0;
      if(secs > 0 && v / secs >= 6.0)
         Start(2, (Ago(0).mid > Ago(8).mid ? 1 : -1), q, now);
   }
   //--- 3: acceleration, current 8-tick speed vs previous 8-tick speed
   if(Ready(3, now))
   {
      double v1 = (Ago(0).mid - Ago(8).mid) / pt;
      double v2 = (Ago(8).mid - Ago(16).mid) / pt;
      if(v1 * v2 > 0 && MathAbs(v1) > 2.0 * MathAbs(v2) && MathAbs(v1) >= 15)
         Start(3, (v1 > 0 ? 1 : -1), q, now);
   }
   //--- 4: burst in tick rate, direction from imbalance
   if(Ready(4, now))
   {
      double tRecent = (Ago(0).ms - Ago(20).ms) / 1000.0;
      double tBefore = (Ago(20).ms - Ago(40).ms) / 1000.0;
      if(tRecent > 0 && tBefore > 0 && (tBefore / tRecent) >= 2.0 && MathAbs(imb) >= 0.6)
         Start(4, (imb > 0 ? 1 : -1), q, now);
   }
   //--- 5: persistence, 8 consecutive ticks in one direction
   if(Ready(5, now))
   {
      int sgn = 0; bool okRun = true;
      for(int i = 0; i < 8; i++)
      {
         double d = Ago(i).mid - Ago(i + 1).mid;
         int s = (d > 0 ? 1 : (d < 0 ? -1 : 0));
         if(s == 0 || (sgn != 0 && s != sgn)) { okRun = false; break; }
         sgn = s;
      }
      if(okRun && sgn != 0) Start(5, sgn, q, now);
   }
   //--- 6: single outsized tick (5x the average tick size)
   if(Ready(6, now))
   {
      double last = MathAbs(Ago(0).mid - Ago(1).mid);
      if(avgTick > 0 && last >= 5.0 * avgTick && last / pt >= 10.0)
         Start(6, (Ago(0).mid > Ago(1).mid ? 1 : -1), q, now);
   }
   //--- 7: exhaustion, big move then deceleration
   if(Ready(7, now))
   {
      double v1 = (Ago(0).mid - Ago(8).mid) / pt;
      double v2 = (Ago(8).mid - Ago(16).mid) / pt;
      if(v1 * v2 > 0 && MathAbs(v2) >= 25 && MathAbs(v1) < 0.4 * MathAbs(v2))
         Start(7, (v2 > 0 ? 1 : -1), q, now);
   }
}
