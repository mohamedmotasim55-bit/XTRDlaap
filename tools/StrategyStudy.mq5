//+------------------------------------------------------------------+
//|                                          StrategyStudy.mq5       |
//|  Runs seven entry ideas side by side and records, for each sample |
//|  it takes, the first-passage times to a fixed ladder of upside and |
//|  downside excursions. Sends no orders.                            |
//|  Output: Common\Files\strategy_study.csv                          |
//|  Offline every (target, stop) pair can be replayed per strategy.  |
//+------------------------------------------------------------------+
#property version "1.00"
#property strict

input string InpSymbol        = "XAUUSD.m";
input int    InpStudySeconds  = 600;
input int    InpCooldownSec   = 120;
input int    InpATRPeriod     = 14;

#define STRATS 7
#define LEVELS 8

struct TR { double bid, ask, mid; };
TR   buf[];
int  hd = 0, ct = 0;
string sym = "";
double pt = 0;

int    h_emaF, h_emaS, h_rsi, h_bb, h_atr, h_macd;
int    fh = INVALID_HANDLE;

bool   on[STRATS];
int    sdir[STRATS];
double sentry[STRATS], sspread[STRATS];
datetime sstart[STRATS];
double sup[STRATS][LEVELS], sdn[STRATS][LEVELS];
datetime lastSig[STRATS];
int    nDone[STRATS];

double lvl[LEVELS] = {20, 40, 60, 80, 120, 160, 200, 260};
string sname[STRATS] = {"EMA_X", "RSI_REV", "BB_REV", "ATR_BRK", "MACD", "TICK_IMB", "DONCH"};

//--- tick buffer for the raw-flow strategy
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

bool BarOHLC(int shift, double &o, double &h, double &l, double &c)
{
   MqlRates r[];
   if(CopyRates(sym, PERIOD_M1, shift, 1, r) != 1) return false;
   o = r[0].open; h = r[0].high; l = r[0].low; c = r[0].close;
   return true;
}

void StartStudy(int s, int dir, MqlTick &q, datetime t)
{
   on[s] = true; sdir[s] = dir;
   sentry[s] = (q.bid + q.ask) * 0.5;
   sspread[s] = (q.ask - q.bid) / pt;
   sstart[s] = t;
   lastSig[s] = t;
   for(int i = 0; i < LEVELS; i++) { sup[s][i] = -1; sdn[s][i] = -1; }
}

void FinishStudy(int s, double mid, datetime t)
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

void Track(int s, double mid, datetime t)
{
   int secs = (int)(t - sstart[s]);
   double ex = (sdir[s] > 0 ? mid - sentry[s] : sentry[s] - mid) / pt;
   for(int i = 0; i < LEVELS; i++)
   {
      if(sup[s][i] < 0 && ex >= lvl[i])   sup[s][i] = secs;
      if(sdn[s][i] < 0 && ex <= -lvl[i])  sdn[s][i] = secs;
   }
   if(secs >= InpStudySeconds) FinishStudy(s, mid, t);
}

int OnInit()
{
   sym = InpSymbol;
   if(!SymbolSelect(sym, true)) return INIT_FAILED;
   pt = SymbolInfoDouble(sym, SYMBOL_POINT);
   if(pt <= 0) return INIT_FAILED;
   ArrayResize(buf, 256);
   ArrayInitialize(on, false);
   ArrayInitialize(nDone, 0);

   h_emaF = iMA(sym, PERIOD_M1, 9, 0, MODE_EMA, PRICE_CLOSE);
   h_emaS = iMA(sym, PERIOD_M1, 21, 0, MODE_EMA, PRICE_CLOSE);
   h_rsi  = iRSI(sym, PERIOD_M1, 14, PRICE_CLOSE);
   h_bb   = iBands(sym, PERIOD_M1, 20, 0, 2.0, PRICE_CLOSE);
   h_atr  = iATR(sym, PERIOD_M1, InpATRPeriod);
   h_macd = iMACD(sym, PERIOD_M1, 12, 26, 9, PRICE_CLOSE);
   if(h_emaF == INVALID_HANDLE || h_emaS == INVALID_HANDLE || h_rsi == INVALID_HANDLE ||
      h_bb == INVALID_HANDLE || h_atr == INVALID_HANDLE || h_macd == INVALID_HANDLE)
      return INIT_FAILED;

   fh = FileOpen("strategy_study.csv", FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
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
   string s = "STRATSTUDY";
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
   for(int s = 0; s < STRATS; s++) if(on[s]) Track(s, mid, now);

   static datetime lastBar = 0;
   datetime barTime = iTime(sym, PERIOD_M1, 0);
   if(barTime == lastBar) return;
   lastBar = barTime;

   double c1, c2, o1, h1, l1, c3, h3, l3;
   if(!BarOHLC(1, o1, h1, l1, c1) || !BarOHLC(2, c2, h3, l3, c3)) return;

   // 0: EMA 9/21 cross
   double f1, s1, f2, s2;
   if(BarVal(h_emaF, 0, 1, f1) && BarVal(h_emaS, 0, 1, s1) &&
      BarVal(h_emaF, 0, 2, f2) && BarVal(h_emaS, 0, 2, s2) && !on[0] &&
      now - lastSig[0] >= InpCooldownSec)
   {
      if(f2 <= s2 && f1 > s1)      StartStudy(0, 1, q, now);
      else if(f2 >= s2 && f1 < s1) StartStudy(0, -1, q, now);
   }
   // 1: RSI reversal
   double r;
   if(!on[1] && now - lastSig[1] >= InpCooldownSec && BarVal(h_rsi, 0, 1, r))
   {
      if(r < 30.0)      StartStudy(1, 1, q, now);
      else if(r > 70.0) StartStudy(1, -1, q, now);
   }
   // 2: Bollinger reversal
   double bl, bu, bm;
   if(!on[2] && now - lastSig[2] >= InpCooldownSec &&
      BarVal(h_bb, 1, 1, bu) && BarVal(h_bb, 2, 1, bl) && BarVal(h_bb, 0, 1, bm))
   {
      if(c1 < bl)      StartStudy(2, 1, q, now);
      else if(c1 > bu) StartStudy(2, -1, q, now);
   }
   // 3: ATR breakout of previous bar
   double atr;
   if(!on[3] && now - lastSig[3] >= InpCooldownSec && BarVal(h_atr, 0, 1, atr) && atr > 0)
   {
      if(c1 > h3 + 0.5 * atr)      StartStudy(3, 1, q, now);
      else if(c1 < l3 - 0.5 * atr) StartStudy(3, -1, q, now);
   }
   // 4: MACD histogram sign flip
   double m1v, m2v;
   if(!on[4] && now - lastSig[4] >= InpCooldownSec && BarVal(h_macd, 2, 1, m1v) && BarVal(h_macd, 2, 2, m2v))
   {
      if(m2v <= 0 && m1v > 0)      StartStudy(4, 1, q, now);
      else if(m2v >= 0 && m1v < 0) StartStudy(4, -1, q, now);
   }
   // 5: raw tick imbalance
   if(!on[5] && ct > 40 && now - lastSig[5] >= InpCooldownSec)
   {
      int n = 10; double up = 0, dn = 0;
      for(int i = 0; i < n; i++)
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
         if(MathAbs(imb) > 0.8) StartStudy(5, (imb > 0 ? 1 : -1), q, now);
      }
   }
   // 6: Donchian 20 breakout
   if(!on[6] && now - lastSig[6] >= InpCooldownSec)
   {
      double hh = -1e18, ll = 1e18;
      for(int k = 2; k <= 21; k++)
      {
         double a1, b1, c2v, d1;
         if(!BarOHLC(k, a1, b1, c2v, d1)) { hh = -1e18; break; }
         hh = MathMax(hh, b1); ll = MathMin(ll, c2v);
      }
      if(hh > -1e17)
      {
         if(c1 > hh)      StartStudy(6, 1, q, now);
         else if(c1 < ll) StartStudy(6, -1, q, now);
      }
   }
}
