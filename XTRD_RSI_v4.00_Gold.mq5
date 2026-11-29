//+------------------------------------------------------------------+
//|                                    XTRD_RSI_v4.00_Gold.mq5        |
//|  Built on the only signal that survived the 7-strategy study      |
//|  (run 46301957933): M1 RSI(14) exhaustion reversal.               |
//|  Geometry comes from the study: TP 260 pts, SL 60 pts, 600 s cap. |
//|  Measured gross edge +21.3 pts/trade (95% CI 10.7 .. 32.0).       |
//+------------------------------------------------------------------+
#property version "4.00"
#property strict
#include <Trade/Trade.mqh>

input string InpSymbol        = "XAUUSD.m";
input ulong  InpMagic         = 44002611;
input int    InpRSIPeriod     = 14;
input double InpOversold      = 30.0;
input double InpOverbought    = 70.0;
input double InpTPPoints      = 260.0;
input double InpSLPoints      = 60.0;
input int    InpMaxSeconds    = 600;
input int    InpCooldownSec   = 120;
input int    InpMaxPositions  = 3;
input double InpLots          = 0.01;
input bool   InpLongOnly      = false;
input bool   InpShortOnly     = false;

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
   fh = FileOpen("rsi_v400.csv", FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
   if(fh != INVALID_HANDLE) FileWrite(fh, "time", "event", "detail");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(fh != INVALID_HANDLE) FileClose(fh);
   PrintFormat("RSI400 entries=%d exits=%d", nEntries, nExits);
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
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || !PositionSelectByTicket(t)) continue;
      if(PositionGetString(POSITION_SYMBOL) != sym || (ulong)PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      int age = (int)(TimeCurrent() - (datetime)PositionGetInteger(POSITION_TIME));
      if(age >= InpMaxSeconds)
      {
         double prof = PositionGetDouble(POSITION_PROFIT);
         if(tr.PositionClose(t))
         {
            nExits++;
            if(fh != INVALID_HANDLE)
               FileWrite(fh, TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS), "TIME_EXIT",
                         DoubleToString(prof, 2));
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
   if(r[0] < InpOversold && !InpShortOnly)   dir = 1;
   if(r[0] > InpOverbought && !InpLongOnly)  dir = -1;
   if(dir == 0) return;

   double sl = NormalizeDouble(dir > 0 ? q.ask - InpSLPoints * pt : q.bid + InpSLPoints * pt, dg);
   double tp = NormalizeDouble(dir > 0 ? q.ask + InpTPPoints * pt : q.bid - InpTPPoints * pt, dg);
   bool ok = (dir > 0 ? tr.Buy(InpLots, sym, 0, sl, tp, "RSI400")
                      : tr.Sell(InpLots, sym, 0, sl, tp, "RSI400"));
   if(ok)
   {
      lastSig = TimeCurrent(); nEntries++;
      if(fh != INVALID_HANDLE)
         FileWrite(fh, TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS), "ENTRY",
                   StringFormat("dir=%d rsi=%.1f spread=%.0f", dir, r[0], (q.ask - q.bid) / pt));
   }
}
