//+------------------------------------------------------------------+
//|                                  XTRD_OMIGA_RAW_v9.20.mq5        |
//|  Fast tick scalper with LIMIT entries. A market entry pays the    |
//|  whole spread; a limit at the near touch pays half of it.         |
//|  Signal: outsized tick (>= 5x average tick, >= 10 points),        |
//|  Asia + London window, target 400 / stop 150, 30-minute horizon.  |
//|  Unfilled limits are cancelled after InpPendingSec seconds.       |
//+------------------------------------------------------------------+
#property version "9.20"
#property strict
#include <Trade/Trade.mqh>

input string InpSymbol       = "XAUUSD.m";
input ulong  InpMagic        = 99202611;
input double InpLots         = 0.01;
input int    InpMaxPositions = 5;
input int    InpHorizonSec   = 1800;
input int    InpCooldownSec  = 120;
input double InpTPPoints     = 400.0;
input double InpSLPoints     = 150.0;
input double InpBigTickMult  = 5.0;
input double InpBigTickMinPts= 10.0;
input double InpMaxSpreadPts = 18.0;
input int    InpPendingSec   = 5;
input int    InpSessionFrom  = 0;
input int    InpSessionTo    = 12;

struct TR { double mid; long ms; };
TR   buf[];
int  hd = 0, ct = 0;
string sym = "";
double pt = 0;
int    dg = 0;
CTrade tr;
int    fh = INVALID_HANDLE;
int    nEntries = 0, nHorizon = 0, nExpired = 0;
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
   fh = FileOpen("raw_v920.csv", FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
   if(fh != INVALID_HANDLE) FileWrite(fh, "time", "event", "detail");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(fh != INVALID_HANDLE) FileClose(fh);
   PrintFormat("V920 entries=%d horizon=%d expired=%d balance=%.2f",
               nEntries, nHorizon, nExpired, AccountInfoDouble(ACCOUNT_BALANCE));
}

void Push(double mid, long ms)
{
   buf[hd].mid = mid; buf[hd].ms = ms;
   hd = (hd + 1) % ArraySize(buf);
   if(ct < ArraySize(buf)) ct++;
}
double MidAgo(int n) { return buf[(hd - 1 - n + ArraySize(buf) * 2) % ArraySize(buf)].mid; }

int CountOrders(bool pendingOnly)
{
   int n = 0;
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong t = OrderGetTicket(i);
      if(t == 0 || !OrderSelect(t)) continue;
      if(OrderGetString(ORDER_SYMBOL) != sym) continue;
      if((ulong)OrderGetInteger(ORDER_MAGIC) != InpMagic) continue;
      n++;
   }
   return n;
}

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

void ExpireOrders()
{
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong t = OrderGetTicket(i);
      if(t == 0 || !OrderSelect(t)) continue;
      if(OrderGetString(ORDER_SYMBOL) != sym) continue;
      if((ulong)OrderGetInteger(ORDER_MAGIC) != InpMagic) continue;
      int age = (int)(TimeCurrent() - (datetime)OrderGetInteger(ORDER_TIME_SETUP));
      if(age >= InpPendingSec)
      {
         if(tr.OrderDelete(t)) nExpired++;
      }
   }
}

void Manage(MqlTick &q)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || !PositionSelectByTicket(t)) continue;
      if(PositionGetString(POSITION_SYMBOL) != sym) continue;
      if((ulong)PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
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
   ExpireOrders();
   Manage(q);

   if(ct < 64) return;
   double spread = (q.ask - q.bid) / pt;
   if(spread > InpMaxSpreadPts) return;
   if(Mine() + CountOrders(true) >= InpMaxPositions) return;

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
   double px  = NormalizeDouble(dir > 0 ? q.bid : q.ask, dg);
   double sl  = NormalizeDouble(dir > 0 ? px - InpSLPoints * pt : px + InpSLPoints * pt, dg);
   double tp  = NormalizeDouble(dir > 0 ? px + InpTPPoints * pt : px - InpTPPoints * pt, dg);
   bool ok = (dir > 0 ? tr.BuyLimit(InpLots, px, sym, sl, tp, ORDER_TIME_GTC, 0, "RAW920")
                      : tr.SellLimit(InpLots, px, sym, sl, tp, ORDER_TIME_GTC, 0, "RAW920"));
   if(ok)
   {
      nEntries++; lastSig = now;
      if(fh != INVALID_HANDLE)
         FileWrite(fh, TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS), "LIMIT",
                   StringFormat("dir=%d spread=%.0f tick=%.1f", dir, spread, last / pt));
   }
}
