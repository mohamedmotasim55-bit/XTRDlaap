//+------------------------------------------------------------------+
//|                                  XTRD_OMIGA_RAW_v9.10.mq5        |
//|  Fast tick scalper for a RAW-spread account.                      |
//|  Signal: a single outsized tick (>= 5x the average tick and >= 10 |
//|  points) - pure order-flow burst, no indicator.                   |
//|  From the 180-day study (run 46380436552, 32,720 samples):        |
//|    BIGTICK TP 400 / SL 150 -> 982 trades/month, +9.2 pts/trade    |
//|    at a 10-point spread, +3.2 pts/trade at a 16-point total cost. |
//|  Exit: target, stop, or the 30-minute horizon.                    |
//+------------------------------------------------------------------+
#property version "9.10"
#property strict
#include <Trade/Trade.mqh>

input string InpSymbol       = "XAUUSD.m";
input ulong  InpMagic        = 99002611;
input double InpLots         = 0.01;
input int    InpMaxPositions = 5;
input int    InpHorizonSec   = 1800;
input int    InpCooldownSec  = 300;
input double InpTPPoints     = 400.0;
input double InpSLPoints     = 150.0;
input double InpBigTickMult  = 5.0;
input double InpBigTickMinPts= 10.0;
input double InpMaxSpreadPts = 18.0;   // raw-account guard
input double InpTrailStartPts= 0.0;
input double InpTrailPts     = 0.0;
input int    InpSessionFrom   = 0;      // server hour inclusive
input int    InpSessionTo     = 12;     // server hour exclusive (Asia + London)

struct TR { double mid; long ms; };
TR   buf[];
int  hd = 0, ct = 0;
string sym = "";
double pt = 0;
int    dg = 0;
CTrade tr;
int    fh = INVALID_HANDLE;
int    nEntries = 0, nHorizon = 0;
datetime lastSig = 0;

int OnInit()
{
   sym = InpSymbol;
   if(!SymbolSelect(sym, true)) return INIT_FAILED;
   pt = SymbolInfoDouble(sym, SYMBOL_POINT);
   dg = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   ArrayResize(buf, 512);
   tr.SetExpertMagicNumber(InpMagic);
   tr.SetDeviationInPoints(50);
   tr.SetTypeFillingBySymbol(sym);
   tr.SetAsyncMode(false);
   fh = FileOpen("raw_v910.csv", FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
   if(fh != INVALID_HANDLE) FileWrite(fh, "time", "event", "detail");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(fh != INVALID_HANDLE) FileClose(fh);
   PrintFormat("V910 entries=%d horizon=%d balance=%.2f", nEntries, nHorizon,
               AccountInfoDouble(ACCOUNT_BALANCE));
}

void Push(double mid, long ms)
{
   buf[hd].mid = mid; buf[hd].ms = ms;
   hd = (hd + 1) % ArraySize(buf);
   if(ct < ArraySize(buf)) ct++;
}
double MidAgo(int n) { return buf[(hd - 1 - n + ArraySize(buf) * 2) % ArraySize(buf)].mid; }

int Mine()
{
   int n = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || !PositionSelectByTicket(t)) continue;
      if(PositionGetString(POSITION_SYMBOL) != sym) continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      n++;
   }
   return n;
}

void Manage(MqlTick &q)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || !PositionSelectByTicket(t)) continue;
      if(PositionGetString(POSITION_SYMBOL) != sym) continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;

      int pdir = ((int)PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY ? 1 : -1);
      double open = PositionGetDouble(POSITION_PRICE_OPEN);
      double curSL = PositionGetDouble(POSITION_SL);
      double profitPts = (pdir > 0 ? q.bid - open : open - q.ask) / pt;
      if(InpTrailStartPts > 0 && InpTrailPts > 0 && profitPts >= InpTrailStartPts)
      {
         double tl = (pdir > 0 ? q.bid - InpTrailPts * pt : q.ask + InpTrailPts * pt);
         if(pdir > 0 ? (tl > curSL) : (tl < curSL || curSL == 0))
            tr.PositionModify(t, NormalizeDouble(tl, dg), PositionGetDouble(POSITION_TP));
      }
      int age = (int)(TimeCurrent() - (datetime)PositionGetInteger(POSITION_TIME));
      if(age >= InpHorizonSec)
      {
         if(tr.PositionClose(t))
         {
            nHorizon++;
            if(fh != INVALID_HANDLE)
               FileWrite(fh, TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS), "HORIZON",
                         DoubleToString(PositionGetDouble(POSITION_PROFIT), 2));
         }
      }
   }
}

void OnTick()
{
   MqlTick q;
   if(!SymbolInfoTick(sym, q) || q.bid <= 0 || q.ask <= q.bid) return;
   Push((q.bid + q.ask) * 0.5, q.time_msc);
   Manage(q);

   if(ct < 64) return;
   double spread = (q.ask - q.bid) / pt;
   if(spread > InpMaxSpreadPts) return;
   if(Mine() >= InpMaxPositions) return;

   int hh = (int)((TimeCurrent() / 3600) % 24);
   if(InpSessionFrom <= InpSessionTo)
   { if(hh < InpSessionFrom || hh >= InpSessionTo) return; }
   else if(hh < InpSessionFrom && hh >= InpSessionTo) return;

   datetime now = TimeCurrent();
   if(now - lastSig < InpCooldownSec) return;

   double sumAbs = 0;
   for(int i = 1; i <= 32; i++) sumAbs += MathAbs(MidAgo(i - 1) - MidAgo(i));
   double avgTick = sumAbs / 32.0;
   double last = MathAbs(MidAgo(0) - MidAgo(1));
   if(avgTick <= 0) return;
   if(last < InpBigTickMult * avgTick || last / pt < InpBigTickMinPts) return;

   int dir = (MidAgo(0) > MidAgo(1) ? 1 : -1);
   double sl = NormalizeDouble(dir > 0 ? q.ask - InpSLPoints * pt : q.bid + InpSLPoints * pt, dg);
   double tp = NormalizeDouble(dir > 0 ? q.ask + InpTPPoints * pt : q.bid - InpTPPoints * pt, dg);
   bool ok = (dir > 0 ? tr.Buy(InpLots, sym, 0, sl, tp, "RAW910")
                      : tr.Sell(InpLots, sym, 0, sl, tp, "RAW910"));
   if(ok)
   {
      nEntries++; lastSig = now;
      if(fh != INVALID_HANDLE)
         FileWrite(fh, TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS), "ENTRY",
                   StringFormat("dir=%d spread=%.0f tick=%.1f", dir, spread, last / pt));
   }
}
