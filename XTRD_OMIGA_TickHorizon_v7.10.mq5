//+------------------------------------------------------------------+
//|                          XTRD_OMIGA_TickHorizon_v7.00.mq5        |
//|  Tick-momentum entries held for four hours. No indicator, no      |
//|  candle: burst-in-tick-rate and raw bid/ask imbalance only.       |
//|  From the 180-day tick horizon study (run 46372100810):           |
//|    BURST  gross +120.7 pts/trade  CI [+4.9, +236.4]               |
//|    IMB    gross +109.3 pts/trade  CI [+1.2, +217.3]               |
//|  Exit: market close at the horizon or the protective stop.        |
//+------------------------------------------------------------------+
#property version "7.10"
#property strict
#include <Trade/Trade.mqh>

input string InpSymbol       = "XAUUSD.m";
input ulong  InpMagic        = 77002611;
input double InpLots         = 0.01;
input int    InpMaxPositions = 6;
input int    InpHorizonSec   = 14400;
input int    InpCooldownSec  = 14400;
input double InpSLPoints     = 1200.0;
input double InpTPPoints     = 0.0;
input double InpTrailStartPts= 0.0;
input double InpTrailPts     = 0.0;
input double InpMaxSpreadPts = 35.0;
input double InpImbThreshold = 0.80;
input double InpBurstRatio   = 2.0;
input bool   InpUseIMB       = true;   // independent stream, own timer
input bool   InpUseBURST     = true;   // independent stream, own timer

struct TR { double mid; long ms; };
TR   buf[];
int  hd = 0, ct = 0;
string sym = "";
double pt = 0;
int    dg = 0;
CTrade tr;
int    fh = INVALID_HANDLE;
int    nEntries = 0, nHorizon = 0;
datetime lastSig[2];
ulong    famMagic[2];

int OnInit()
{
   sym = InpSymbol;
   if(!SymbolSelect(sym, true)) return INIT_FAILED;
   pt = SymbolInfoDouble(sym, SYMBOL_POINT);
   dg = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   ArrayResize(buf, 512);
   famMagic[0] = InpMagic + 1;
   famMagic[1] = InpMagic + 2;
   tr.SetExpertMagicNumber(InpMagic + 1);
   tr.SetDeviationInPoints(50);
   tr.SetTypeFillingBySymbol(sym);
   tr.SetAsyncMode(false);
   fh = FileOpen("tickhorizon_v700.csv", FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
   if(fh != INVALID_HANDLE) FileWrite(fh, "time", "event", "detail");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(fh != INVALID_HANDLE) FileClose(fh);
   PrintFormat("V700 entries=%d horizon_exits=%d balance=%.2f",
               nEntries, nHorizon, AccountInfoDouble(ACCOUNT_BALANCE));
}

void Push(double mid, long ms)
{
   buf[hd].mid = mid; buf[hd].ms = ms;
   hd = (hd + 1) % ArraySize(buf);
   if(ct < ArraySize(buf)) ct++;
}
double MidAgo(int n) { return buf[(hd - 1 - n + ArraySize(buf) * 2) % ArraySize(buf)].mid; }
long   MsAgo(int n)  { return buf[(hd - 1 - n + ArraySize(buf) * 2) % ArraySize(buf)].ms; }

int MineFamily(int fam)
{
   int n = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || !PositionSelectByTicket(t)) continue;
      if(PositionGetString(POSITION_SYMBOL) != sym) continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != famMagic[fam]) continue;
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
      bool ours = false;
      for(int k = 0; k < 2; k++) if((ulong)PositionGetInteger(POSITION_MAGIC) == famMagic[k]) ours = true;
      if(!ours) continue;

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
   if(MineFamily(0) + MineFamily(1) >= InpMaxPositions) return;

   datetime now = TimeCurrent();

   int N = 32;
   double up = 0, dn = 0;
   for(int i = 0; i < N; i++)
   {
      double d = MidAgo(i) - MidAgo(i + 1);
      if(d > 0) up += d; else dn -= d;
   }
   double tot = up + dn;
   if(tot <= 0) return;
   double imb = (up - dn) / tot;

   int dir = 0, fam = -1;
   if(InpUseIMB && now - lastSig[0] >= InpCooldownSec && MineFamily(0) == 0 &&
      MathAbs(imb) >= InpImbThreshold)
   { dir = (imb > 0 ? 1 : -1); fam = 0; }
   if(fam < 0 && InpUseBURST && now - lastSig[1] >= InpCooldownSec && MineFamily(1) == 0)
   {
      double tRecent = (MsAgo(0) - MsAgo(20)) / 1000.0;
      double tBefore = (MsAgo(20) - MsAgo(40)) / 1000.0;
      if(tRecent > 0 && tBefore > 0 && (tBefore / tRecent) >= InpBurstRatio && MathAbs(imb) >= 0.6)
      { dir = (imb > 0 ? 1 : -1); fam = 1; }
   }
   if(dir == 0 || fam < 0) return;
   tr.SetExpertMagicNumber(famMagic[fam]);

   double sl = NormalizeDouble(dir > 0 ? q.ask - InpSLPoints * pt : q.bid + InpSLPoints * pt, dg);
   double tp = 0;
   if(InpTPPoints > 0)
      tp = NormalizeDouble(dir > 0 ? q.ask + InpTPPoints * pt : q.bid - InpTPPoints * pt, dg);

   string cmt = (fam == 0 ? "TH710_IMB" : "TH710_BURST");
   bool ok = (dir > 0 ? tr.Buy(InpLots, sym, 0, sl, tp, cmt)
                      : tr.Sell(InpLots, sym, 0, sl, tp, cmt));
   if(ok)
   {
      nEntries++; lastSig[fam] = now;
      if(fh != INVALID_HANDLE)
         FileWrite(fh, TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS), "ENTRY",
                   StringFormat("dir=%d imb=%.2f spread=%.0f", dir, imb, spread));
   }
}
