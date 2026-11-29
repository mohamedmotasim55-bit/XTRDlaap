//+------------------------------------------------------------------+
//|                                    XTRD_RSI_v5.00_Horizon.mq5     |
//|  Long-horizon configuration from the 180-day study (run 46308012055)|
//|  M1 RSI(14) exhaustion, target and stop 800 points, four-hour cap, |
//|  one entry per four hours. Gross edge +62.6 pts/trade, 95 % CI     |
//|  [+2.0, +123.3]; +36.6 pts after the 26-point spread.              |
//+------------------------------------------------------------------+
#property version "5.00"
#property strict
#include <Trade/Trade.mqh>

input string InpSymbol       = "XAUUSD.m";
input ulong  InpMagic        = 55002611;
input int    InpRSIPeriod    = 14;
input double InpOversold     = 30.0;
input double InpOverbought   = 70.0;
input double InpTPPoints     = 800.0;
input double InpSLPoints     = 800.0;
input int    InpMaxSeconds   = 14400;
input int    InpCooldownSec  = 14400;
input int    InpMaxPositions = 1;
input double InpLots         = 0.01;
input double InpBEProfitPts  = 0.0;    // move stop to entry at this profit (0 = off)
input double InpTrailStartPts= 0.0;    // start trailing at this profit (0 = off)
input double InpTrailPts     = 0.0;    // trail distance

string sym = "";
double pt = 0;
int    dg = 0;
int    hRSI = INVALID_HANDLE;
CTrade tr;
datetime lastBar = 0, lastSig = 0;
int fh = INVALID_HANDLE;
int nEntries = 0, nExits = 0;

int OnInit()
{
   sym = InpSymbol;
   if(!SymbolSelect(sym, true)) return INIT_FAILED;
   pt = SymbolInfoDouble(sym, SYMBOL_POINT);
   dg = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   hRSI = iRSI(sym, PERIOD_M1, InpRSIPeriod, PRICE_CLOSE);
   if(hRSI == INVALID_HANDLE) return INIT_FAILED;
   tr.SetExpertMagicNumber(InpMagic);
   tr.SetDeviationInPoints(30);
   tr.SetTypeFillingBySymbol(sym);
   tr.SetAsyncMode(false);
   fh = FileOpen("rsi_v500.csv", FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
   if(fh != INVALID_HANDLE) FileWrite(fh, "time", "event", "detail");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(fh != INVALID_HANDLE) FileClose(fh);
   PrintFormat("RSI500 entries=%d exits=%d balance=%.2f", nEntries, nExits, AccountInfoDouble(ACCOUNT_BALANCE));
}

int Mine()
{
   int n = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || !PositionSelectByTicket(t)) continue;
      if(PositionGetString(POSITION_SYMBOL) != sym || (ulong)PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      n++;
   }
   return n;
}

void Manage()
{
   MqlTick q;
   if(!SymbolInfoTick(sym, q)) return;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || !PositionSelectByTicket(t)) continue;
      if(PositionGetString(POSITION_SYMBOL) != sym || (ulong)PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      int pdir = (int)PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY ? 1 : -1;
      double open = PositionGetDouble(POSITION_PRICE_OPEN);
      double curSL = PositionGetDouble(POSITION_SL);
      double profitPts = (pdir > 0 ? q.bid - open : open - q.ask) / pt;
      double newSL = curSL;
      if(InpBEProfitPts > 0 && profitPts >= InpBEProfitPts)
      {
         double be = (pdir > 0 ? open + 2 * pt : open - 2 * pt);
         if(pdir > 0 ? (curSL < be) : (curSL > be || curSL == 0)) newSL = be;
      }
      if(InpTrailStartPts > 0 && InpTrailPts > 0 && profitPts >= InpTrailStartPts)
      {
         double tr2 = (pdir > 0 ? q.bid - InpTrailPts * pt : q.ask + InpTrailPts * pt);
         if(pdir > 0 ? (tr2 > newSL) : (tr2 < newSL || newSL == 0)) newSL = tr2;
      }
      if(newSL != curSL && newSL > 0)
         tr.PositionModify(t, NormalizeDouble(newSL, dg), PositionGetDouble(POSITION_TP));
      int age = (int)(TimeCurrent() - (datetime)PositionGetInteger(POSITION_TIME));
      if(age >= InpMaxSeconds)
      {
         if(tr.PositionClose(t))
         {
            nExits++;
            if(fh != INVALID_HANDLE)
               FileWrite(fh, TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS), "TIME_EXIT",
                         DoubleToString(PositionGetDouble(POSITION_PROFIT), 2));
         }
      }
   }
}

void OnTick()
{
   MqlTick q;
   if(!SymbolInfoTick(sym, q) || q.bid <= 0 || q.ask <= q.bid) return;
   Manage();

   datetime bt = iTime(sym, PERIOD_M1, 0);
   if(bt == lastBar) return;
   lastBar = bt;
   if(TimeCurrent() - lastSig < InpCooldownSec) return;
   if(Mine() >= InpMaxPositions) return;

   double r[];
   if(CopyBuffer(hRSI, 0, 1, 1, r) != 1) return;
   int dir = 0;
   if(r[0] < InpOversold)  dir = 1;
   if(r[0] > InpOverbought) dir = -1;
   if(dir == 0) return;

   double sl = NormalizeDouble(dir > 0 ? q.ask - InpSLPoints * pt : q.bid + InpSLPoints * pt, dg);
   double tp = NormalizeDouble(dir > 0 ? q.ask + InpTPPoints * pt : q.bid - InpTPPoints * pt, dg);
   bool ok = (dir > 0 ? tr.Buy(InpLots, sym, 0, sl, tp, "RSI500")
                      : tr.Sell(InpLots, sym, 0, sl, tp, "RSI500"));
   if(ok)
   {
      lastSig = TimeCurrent(); nEntries++;
      if(fh != INVALID_HANDLE)
         FileWrite(fh, TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS), "ENTRY",
                   StringFormat("dir=%d rsi=%.1f spread=%.0f", dir, r[0], (q.ask - q.bid) / pt));
   }
}
