//+------------------------------------------------------------------+
//|                                    XTRD_OMIGA_BOT_v12.00.mq5     |
//|  Design per Gold_HFT_Scalping_Bot_Plan.pdf                        |
//|                                                                   |
//|  1. Risk manager    lot from 10-20 % of free margin, equity stop,  |
//|                     equity high-water-mark pause, hard stop-out.   |
//|  2. Session manager regime by server hour: standby, mean           |
//|                     reversion (Asian range), breakout (London),    |
//|                     momentum (New York).                           |
//|  3. Strategies      tick momentum, liquidity sweep reversal,       |
//|                     range breakout, mean reversion, pyramid.       |
//|  4. Exits           target, stop, break-even, trailing.            |
//|  5. Execution       max spread, slippage cap, rollover block,      |
//|                     order retry, reconnect-safe state.             |
//|  Bands and ranges are built from the tick buffer, not indicators.  |
//+------------------------------------------------------------------+
#property version "12.00"
#property strict
#include <Trade/Trade.mqh>

//--- 01 symbol and execution
input string InpSymbol          = "XAUUSD.m";
input ulong  InpMagic           = 12001226;
input int    InpSlippagePoints  = 30;
input double InpMaxSpreadPoints = 35.0;
input int    InpRolloverBlockMin= 10;
input int    InpOrderRetries    = 3;

//--- 02 risk
input double InpMarginUsePct    = 15.0;
input double InpMaxLot          = 0.05;
input int    InpMaxPositions    = 6;
input double InpEquityStopPct   = 25.0;
input double InpHWMDrawdownPct  = 20.0;
input bool   InpHardStopOut     = true;

//--- 03 sessions, server hours
input int    InpAsiaFrom        = 1;
input int    InpAsiaTo          = 9;
input int    InpLondonFrom      = 9;
input int    InpLondonTo        = 15;
input int    InpNYFrom          = 15;
input int    InpNYTo            = 21;

//--- 04 strategy switches
input bool   InpUseMomentum     = true;
input bool   InpUseSweep        = true;
input bool   InpUseBreakout     = true;
input bool   InpUseMeanReversion= true;
input bool   InpUsePyramid      = true;

//--- 05 strategy parameters
input double InpMomTickMult     = 8.0;
input double InpMomMinPoints    = 15.0;
input double InpMomTP           = 200.0;
input double InpMomSL           = 100.0;
input int    InpMomCooldownSec  = 60;

input double InpSweepPoints     = 25.0;
input double InpSweepRetrace    = 8.0;
input double InpSweepTP         = 150.0;
input double InpSweepSL         = 80.0;
input int    InpSweepCooldownSec= 120;

input double InpBreakPoints     = 40.0;
input double InpBreakTP         = 300.0;
input double InpBreakSL         = 120.0;
input int    InpBreakCooldownSec= 180;

input double InpMRZ             = 2.0;
input double InpMRTP            = 120.0;
input double InpMRSL            = 150.0;
input int    InpMRCooldownSec   = 180;

input double InpPyrStepPoints   = 60.0;
input int    InpPyrMaxAdds      = 2;

//--- 06 exits
input double InpBEProfitPoints  = 60.0;
input double InpTrailStartPoints= 120.0;
input double InpTrailPoints     = 60.0;

#define MAXT 200000
struct TK { double mid; long ms; };
TK    buf[];
int   hd = 0, cnt = 0;
string sym = "";
double pt = 0;
int    dg = 0;
CTrade tr;
int    fh = INVALID_HANDLE;

datetime cdMom = 0, cdSweep = 0, cdBreak = 0, cdMR = 0;
double   peakEquity = 0;
bool     halted = false;
int      nTrades = 0;
int      nPyramid = 0;
string   lastError = "";

int OnInit()
{
   sym = InpSymbol;
   if(!SymbolSelect(sym, true)) return INIT_FAILED;
   pt = SymbolInfoDouble(sym, SYMBOL_POINT);
   dg = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   if(pt <= 0) return INIT_FAILED;
   ArrayResize(buf, MAXT);
   tr.SetExpertMagicNumber(InpMagic);
   tr.SetDeviationInPoints(InpSlippagePoints);
   tr.SetTypeFillingBySymbol(sym);
   tr.SetAsyncMode(false);
   peakEquity = AccountInfoDouble(ACCOUNT_EQUITY);
   fh = FileOpen("bot_v1200.csv", FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
   if(fh != INVALID_HANDLE) FileWrite(fh, "time", "event", "strategy", "detail", "equity");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(fh != INVALID_HANDLE) FileClose(fh);
   PrintFormat("V1200 trades=%d halted=%d equity=%.2f lastError=%s",
               nTrades, halted, AccountInfoDouble(ACCOUNT_EQUITY), lastError);
}

void Log(string ev, string strat, string detail)
{
   if(fh == INVALID_HANDLE) return;
   FileWrite(fh, TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS), ev, strat, detail,
             DoubleToString(AccountInfoDouble(ACCOUNT_EQUITY), 2));
}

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

void Range(int backMs, double &hi, double &lo, int &n)
{
   hi = -1e12; lo = 1e12; n = 0;
   long cut = buf[(hd - 1 + MAXT) % MAXT].ms - backMs;
   for(int i = 0; i < cnt; i++)
   {
      int idx = (hd - 1 - i + MAXT * 2) % MAXT;
      if(buf[idx].ms < cut) break;
      if(buf[idx].mid > hi) hi = buf[idx].mid;
      if(buf[idx].mid < lo) lo = buf[idx].mid;
      n++;
   }
}

double VolPts(int backMs)
{
   long cut = buf[(hd - 1 + MAXT) % MAXT].ms - backMs;
   double sq = 0; int n = 0;
   for(int i = 0; i < cnt - 1; i++)
   {
      int a = (hd - 1 - i + MAXT * 2) % MAXT;
      int b = (a - 1 + MAXT) % MAXT;
      if(buf[a].ms < cut) break;
      double d = (buf[a].mid - buf[b].mid) / pt;
      sq += d * d; n++;
   }
   return (n > 2 ? MathSqrt(sq / n) : 0);
}

double MeanPts(int backMs)
{
   long cut = buf[(hd - 1 + MAXT) % MAXT].ms - backMs;
   double s = 0; int n = 0;
   for(int i = 0; i < cnt; i++)
   {
      int idx = (hd - 1 - i + MAXT * 2) % MAXT;
      if(buf[idx].ms < cut) break;
      s += buf[idx].mid; n++;
   }
   return (n > 0 ? s / n : buf[(hd - 1 + MAXT) % MAXT].mid);
}

double StdPrice(int backMs)
{
   long cut = buf[(hd - 1 + MAXT) % MAXT].ms - backMs;
   double s = 0, sq = 0; int n = 0;
   for(int i = 0; i < cnt; i++)
   {
      int idx = (hd - 1 - i + MAXT * 2) % MAXT;
      if(buf[idx].ms < cut) break;
      s += buf[idx].mid; sq += buf[idx].mid * buf[idx].mid; n++;
   }
   if(n < 10) return 0;
   double m = s / n;
   double var = sq / n - m * m;
   return (var > 0 ? MathSqrt(var) : 0);
}

int CountPositions(int &dirs)
{
   int n = 0; dirs = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || !PositionSelectByTicket(t)) continue;
      if(PositionGetString(POSITION_SYMBOL) != sym) continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      n++;
      dirs += ((int)PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY ? 1 : -1);
   }
   return n;
}

double LotsFromMargin()
{
   double freeMargin = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
   double budget = freeMargin * InpMarginUsePct / 100.0;
   double marginPerLot = 0;
   double ask = SymbolInfoDouble(sym, SYMBOL_ASK);
   if(!OrderCalcMargin(ORDER_TYPE_BUY, sym, 1.0, ask, marginPerLot) || marginPerLot <= 0)
      return 0;
   double lot = budget / marginPerLot;
   double step = SymbolInfoDouble(sym, SYMBOL_VOLUME_STEP);
   double minLot = SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN);
   lot = MathFloor(lot / step) * step;
   if(lot < minLot) lot = 0;
   if(lot > InpMaxLot) lot = InpMaxLot;
   return NormalizeDouble(lot, 2);
}

bool RiskOK()
{
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   double bal = AccountInfoDouble(ACCOUNT_BALANCE);
   if(eq > peakEquity) peakEquity = eq;
   if(bal <= 0) return false;
   double ddFromPeak = (peakEquity > 0 ? (peakEquity - eq) / peakEquity * 100.0 : 0);
   if(ddFromPeak >= InpHWMDrawdownPct) halted = true;
   if(halted && ddFromPeak < InpHWMDrawdownPct * 0.5) halted = false;
   if(halted) return false;
   if(InpHardStopOut && eq < bal * (1.0 - InpEquityStopPct / 100.0)) return false;
   int dirs;
   if(CountPositions(dirs) >= InpMaxPositions) return false;
   return true;
}

bool SpreadOK(double &spread)
{
   MqlTick q;
   if(!SymbolInfoTick(sym, q)) return false;
   spread = (q.ask - q.bid) / pt;
   return (spread <= InpMaxSpreadPoints && spread > 0);
}

bool RolloverBlocked()
{
   MqlDateTime d; TimeToStruct(TimeCurrent(), d);
   int mod = d.hour * 60 + d.min;
   return (mod < InpRolloverBlockMin || mod >= 24 * 60 - InpRolloverBlockMin);
}

int Regime()
{
   MqlDateTime d; TimeToStruct(TimeCurrent(), d);
   int h = d.hour;
   if(h >= InpAsiaFrom && h < InpAsiaTo) return 1;
   if(h >= InpLondonFrom && h < InpLondonTo) return 2;
   if(h >= InpNYFrom && h < InpNYTo) return 3;
   return 0;
}

bool Open(int dir, double lots, double tpPts, double slPts, string strat)
{
   double spread;
   if(!SpreadOK(spread)) return false;
   MqlTick q;
   if(!SymbolInfoTick(sym, q)) return false;
   double price = (dir > 0 ? q.ask : q.bid);
   double sl = NormalizeDouble(dir > 0 ? price - slPts * pt : price + slPts * pt, dg);
   double tp = NormalizeDouble(dir > 0 ? price + tpPts * pt : price - tpPts * pt, dg);
   bool ok = false;
   for(int attempt = 0; attempt < InpOrderRetries && !ok; attempt++)
   {
      ok = (dir > 0 ? tr.Buy(lots, sym, 0, sl, tp, strat)
                    : tr.Sell(lots, sym, 0, sl, tp, strat));
      if(!ok) { lastError = tr.ResultRetcodeDescription(); Sleep(150); }
   }
   if(ok)
   {
      nTrades++;
      Log("ENTRY", strat, StringFormat("dir=%d lots=%.2f spread=%.0f", dir, lots, spread));
   }
   return ok;
}

void ManagePositions()
{
   MqlTick q;
   if(!SymbolInfoTick(sym, q)) return;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || !PositionSelectByTicket(t)) continue;
      if(PositionGetString(POSITION_SYMBOL) != sym) continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      int dir = ((int)PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY ? 1 : -1);
      double open = PositionGetDouble(POSITION_PRICE_OPEN);
      double curSL = PositionGetDouble(POSITION_SL);
      double curTP = PositionGetDouble(POSITION_TP);
      double profitPts = (dir > 0 ? q.bid - open : open - q.ask) / pt;

      if(InpBEProfitPoints > 0 && profitPts >= InpBEProfitPoints && curSL != 0)
      {
         double be = (dir > 0 ? open + 2 * pt : open - 2 * pt);
         if(dir > 0 ? (curSL < be) : (curSL > be))
            tr.PositionModify(t, NormalizeDouble(be, dg), curTP);
      }
      if(InpTrailStartPoints > 0 && profitPts >= InpTrailStartPoints)
      {
         double tl = (dir > 0 ? q.bid - InpTrailPoints * pt : q.ask + InpTrailPoints * pt);
         if(dir > 0 ? (tl > curSL) : (tl < curSL || curSL == 0))
            tr.PositionModify(t, NormalizeDouble(tl, dg), curTP);
      }
      if(InpUsePyramid && profitPts >= InpPyrStepPoints && nPyramid < InpPyrMaxAdds)
      {
         int dirs;
         if(CountPositions(dirs) < InpMaxPositions)
         {
            double lots = LotsFromMargin();
            if(lots > 0)
            {
               double slP = PositionGetDouble(POSITION_SL);
               double tpP = PositionGetDouble(POSITION_TP);
               bool ok = (dir > 0 ? tr.Buy(lots, sym, 0, slP, tpP, "PYRAMID")
                                  : tr.Sell(lots, sym, 0, slP, tpP, "PYRAMID"));
               if(ok) { nPyramid++; Log("PYRAMID", "PYRAMID", StringFormat("dir=%d lots=%.2f", dir, lots)); }
            }
         }
      }
   }
}

void OnTick()
{
   MqlTick q;
   if(!SymbolInfoTick(sym, q) || q.bid <= 0 || q.ask <= q.bid) return;
   buf[hd].mid = (q.bid + q.ask) * 0.5;
   buf[hd].ms  = q.time_msc;
   hd = (hd + 1) % MAXT;
   if(cnt < MAXT) cnt++;

   ManagePositions();

   if(cnt < 3000) return;
   if(RolloverBlocked()) return;

   double spread;
   if(!SpreadOK(spread)) return;
   if(!RiskOK()) return;

   double lots = LotsFromMargin();
   if(lots <= 0) return;

   datetime now = TimeCurrent();
   int regime = Regime();
   double mid = buf[(hd - 1 + MAXT) % MAXT].mid;
   double prev = buf[(hd - 2 + MAXT) % MAXT].mid;
   double vol30 = VolPts(30000);
   if(vol30 <= 0) return;

   //--- 1. tick momentum with 30 s flow agreement
   if(InpUseMomentum && (regime == 2 || regime == 3) && now - cdMom >= InpMomCooldownSec)
   {
      double last = MathAbs(mid - prev) / pt;
      double drift30 = (mid - MidAgoMs(30000)) / pt;
      if(last >= InpMomTickMult * vol30 && last >= InpMomMinPoints)
      {
         if(mid > prev && drift30 > 0)
         { if(Open(1, lots, InpMomTP, InpMomSL, "MOMENTUM")) cdMom = now; }
         else if(mid < prev && drift30 < 0)
         { if(Open(-1, lots, InpMomTP, InpMomSL, "MOMENTUM")) cdMom = now; }
      }
   }

   //--- 2. liquidity sweep: the 60 s extreme pokes past the 3 min extreme, then retraces
   if(InpUseSweep && now - cdSweep >= InpSweepCooldownSec)
   {
      double hi60, lo60, hi180, lo180; int n60, n180;
      Range(60000, hi60, lo60, n60);
      Range(180000, hi180, lo180, n180);
      if(n60 > 50 && n180 > 150)
      {
         if((hi60 - hi180) / pt >= InpSweepPoints && (hi60 - mid) / pt >= InpSweepRetrace)
         { if(Open(-1, lots, InpSweepTP, InpSweepSL, "SWEEP")) cdSweep = now; }
         else if((lo180 - lo60) / pt >= InpSweepPoints && (mid - lo60) / pt >= InpSweepRetrace)
         { if(Open(1, lots, InpSweepTP, InpSweepSL, "SWEEP")) cdSweep = now; }
      }
   }

   //--- 3. range breakout of the 15 min range
   if(InpUseBreakout && regime == 2 && now - cdBreak >= InpBreakCooldownSec)
   {
      double hi, lo; int n;
      Range(900000, hi, lo, n);
      if(n > 200 && (hi - lo) / pt > 30)
      {
         if((mid - hi) / pt >= InpBreakPoints)
         { if(Open(1, lots, InpBreakTP, InpBreakSL, "BREAKOUT")) cdBreak = now; }
         else if((lo - mid) / pt >= InpBreakPoints)
         { if(Open(-1, lots, InpBreakTP, InpBreakSL, "BREAKOUT")) cdBreak = now; }
      }
   }

   //--- 4. mean reversion inside the Asian range
   if(InpUseMeanReversion && regime == 1 && now - cdMR >= InpMRCooldownSec)
   {
      double mean = MeanPts(1200000);
      double sd = StdPrice(1200000);
      if(sd > 0)
      {
         double z = (mid - mean) / sd;
         if(z <= -InpMRZ) { if(Open(1, lots, InpMRTP, InpMRSL, "MEANREV")) cdMR = now; }
         else if(z >= InpMRZ) { if(Open(-1, lots, InpMRTP, InpMRSL, "MEANREV")) cdMR = now; }
      }
   }
}
