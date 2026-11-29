//+------------------------------------------------------------------+
//|                                              HorizonStudy.mq5    |
//|  Same three signals that showed a gross edge, but sampled over a  |
//|  four-hour horizon on a wider ladder. Tests the only lever that    |
//|  can beat a fixed 26-point cost: a bigger average move.           |
//|  Non-overlapping samples per strategy. Sends no orders.           |
//|  Output: Common\Files\horizon_study.csv                           |
//+------------------------------------------------------------------+
#property version "1.00"
#property strict

input string InpSymbol       = "XAUUSD.m";
input int    InpHorizonSec   = 14400;   // 4 hours
input int    InpCooldownSec  = 14400;

#define STRATS 3
#define LEVELS 8

struct TR { double bid, ask, mid; };
TR   buf[];
int  hd = 0, ct = 0;
string sym = "";
double pt = 0;

int    h_rsi, h_bb;
int    fh = INVALID_HANDLE;
bool   on[STRATS];
int    sdir[STRATS];
double sentry[STRATS], sspread[STRATS];
datetime sstart[STRATS], lastSig[STRATS];
double sup[STRATS][LEVELS], sdn[STRATS][LEVELS];
int    nDone[STRATS];

double lvl[LEVELS] = {100, 200, 400, 600, 800, 1200, 1600, 2400};
string sname[STRATS] = {"RSI_REV", "BB_REV", "TICK_IMB"};

void Push(MqlTick &q)
{
   buf[hd].bid = q.bid; buf[hd].ask = q.ask; buf[hd].mid = (q.bid + q.ask) * 0.5;
   hd = (hd + 1) % ArraySize(buf);
   if(ct < ArraySize(buf)) ct++;
}

bool BarVal(int handle, int buffer, int shift, double &v)
{
   double a[];
   if(CopyBuffer(handle, buffer, shift, 1, a) != 1) return false;
   v = a[0];
   return true;
}

void Start(int s, int dir, MqlTick &q, datetime t)
{
   on[s] = true; sdir[s] = dir;
   sentry[s] = (q.bid + q.ask) * 0.5;
   sspread[s] = (q.ask - q.bid) / pt;
   sstart[s] = t; lastSig[s] = t;
   for(int i = 0; i < LEVELS; i++) { sup[s][i] = -1; sdn[s][i] = -1; }
}

void Finish(int s, double mid, datetime t)
{
   double end = (sdir[s] > 0 ? mid - sentry[s] : sentry[s] - mid) / pt;
   if(fh != INVALID_HANDLE)
   {
      string row = TimeToString(sstart[s], TIME_DATE | TIME_SECONDS) + "," + sname[s] + "," +
                   (sdir[s] > 0 ? "BUY" : "SELL") + "," + DoubleToString(sspread[s], 0) + "," +
                   IntegerToString((int)(t - sstart[s])) + ",";
      for(int i = 0; i < LEVELS; i++) row += DoubleToString(sup[s][i], 0) + ",";
      for(int i = 0; i < LEVELS; i++) row += DoubleToString(sdn[s][i], 0) + ",";
      FileWrite(fh, row + DoubleToString(end, 1));
   }
   on[s] = false; nDone[s]++;
}

int OnInit()
{
   sym = InpSymbol;
   if(!SymbolSelect(sym, true)) return INIT_FAILED;
   pt = SymbolInfoDouble(sym, SYMBOL_POINT);
   ArrayResize(buf, 256);
   ArrayInitialize(on, false);
   ArrayInitialize(nDone, 0);
   h_rsi = iRSI(sym, PERIOD_M1, 14, PRICE_CLOSE);
   h_bb  = iBands(sym, PERIOD_M1, 20, 0, 2.0, PRICE_CLOSE);
   if(h_rsi == INVALID_HANDLE || h_bb == INVALID_HANDLE) return INIT_FAILED;
   fh = FileOpen("horizon_study.csv", FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
   if(fh == INVALID_HANDLE) return INIT_FAILED;
   string hdr = "time,strat,dir,spread,secs";
   for(int i = 0; i < LEVELS; i++) hdr += ",up" + IntegerToString((int)lvl[i], 0);
   for(int i = 0; i < LEVELS; i++) hdr += ",dn" + IntegerToString((int)lvl[i], 0);
   FileWrite(fh, hdr + ",end_pts");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(fh != INVALID_HANDLE) FileClose(fh);
   string s = "HORIZON";
   for(int i = 0; i < STRATS; i++) s += StringFormat(" %s=%d", sname[i], nDone[i]);
   Print(s);
}

void OnTick()
{
   MqlTick q;
   if(!SymbolInfoTick(sym, q) || q.bid <= 0 || q.ask <= q.bid) return;
   Push(q);
   double mid = (q.bid + q.ask) * 0.5;
   datetime now = TimeCurrent();

   for(int s = 0; s < STRATS; s++)
   {
      if(!on[s]) continue;
      int secs = (int)(now - sstart[s]);
      double ex = (sdir[s] > 0 ? mid - sentry[s] : sentry[s] - mid) / pt;
      for(int i = 0; i < LEVELS; i++)
      {
         if(sup[s][i] < 0 && ex >= lvl[i])  sup[s][i] = secs;
         if(sdn[s][i] < 0 && ex <= -lvl[i]) sdn[s][i] = secs;
      }
      if(secs >= InpHorizonSec) Finish(s, mid, now);
   }

   static datetime lastBar = 0;
   datetime bt = iTime(sym, PERIOD_M1, 0);
   if(bt == lastBar) return;
   lastBar = bt;

   double r, bu, bl;
   if(!on[0] && now - lastSig[0] >= InpCooldownSec && BarVal(h_rsi, 0, 1, r))
   {
      if(r < 30.0) Start(0, 1, q, now);
      else if(r > 70.0) Start(0, -1, q, now);
   }
   if(!on[1] && now - lastSig[1] >= InpCooldownSec)
   {
      MqlRates rr[];
      if(CopyRates(sym, PERIOD_M1, 1, 1, rr) == 1 && BarVal(h_bb, 1, 1, bu) && BarVal(h_bb, 2, 1, bl))
      {
         if(rr[0].close < bl)      Start(1, 1, q, now);
         else if(rr[0].close > bu) Start(1, -1, q, now);
      }
   }
   if(!on[2] && ct > 40 && now - lastSig[2] >= InpCooldownSec)
   {
      double up = 0, dn = 0;
      for(int i = 0; i < 10; i++)
      {
         int a = (hd - 1 - i + ArraySize(buf)) % ArraySize(buf);
         int b = (hd - 2 - i + ArraySize(buf)) % ArraySize(buf);
         double d = buf[a].mid - buf[b].mid;
         if(d > 0) up += d; else dn -= d;
      }
      double tot = up + dn;
      if(tot > 0)
      {
         double imb = (up - dn) / tot;
         if(MathAbs(imb) > 0.8) Start(2, (imb > 0 ? 1 : -1), q, now);
      }
   }
}
