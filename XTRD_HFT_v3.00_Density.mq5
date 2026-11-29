//+------------------------------------------------------------------+
//|                              XTRD_HFT_v3.00_Density.mq5          |
//|  Density experiment: how many trades can the tick stream carry,   |
//|  and what does the spread charge for them? No indicators, no      |
//|  candles — tick imbalance only, fixed 30/30 target-stop, 30 s     |
//|  time exit, up to 5 simultaneous positions, 0.01 lot each.        |
//|  Purpose: measure the ceiling, not to promise profit.             |
//+------------------------------------------------------------------+
#property version "3.00"
#property strict
#include <Trade/Trade.mqh>

input string InpSymbol        = "XAUUSD.m";
input ulong  InpMagic         = 33112026;
input int    InpFastTicks     = 5;
input int    InpTickCooldownMs= 200;
input double InpImbalance     = 0.55;
input double InpTPPoints      = 30.0;
input double InpSLPoints      = 30.0;
input int    InpMaxSeconds    = 30;
input int    InpMaxPositions  = 5;
input double InpLots          = 0.01;

struct TR { double bid, ask, mid; long ms; };
TR   buf[];
int  hd = 0, ct = 0;
string sym = "";
double pt = 0;
int    dg = 0;
CTrade tr;
long   last_ms = 0;
int    fh = INVALID_HANDLE;
int    nEntries = 0, nExits = 0;
double sumSpreadPts = 0;

void Push(MqlTick &q)
{
   buf[hd].bid = q.bid; buf[hd].ask = q.ask; buf[hd].mid = (q.bid + q.ask) * 0.5; buf[hd].ms = q.time_msc;
   hd = (hd + 1) % ArraySize(buf);
   if(ct < ArraySize(buf)) ct++;
}

int OnInit()
{
   sym = InpSymbol;
   if(!SymbolSelect(sym, true)) return INIT_FAILED;
   pt = SymbolInfoDouble(sym, SYMBOL_POINT);
   dg = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   ArrayResize(buf, 256);
   tr.SetExpertMagicNumber(InpMagic);
   tr.SetDeviationInPoints(20);
   tr.SetTypeFillingBySymbol(sym);
   tr.SetAsyncMode(false);
   fh = FileOpen("hft_density.csv", FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
   if(fh != INVALID_HANDLE) FileWrite(fh, "time", "event", "detail");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(fh != INVALID_HANDLE) FileClose(fh);
   PrintFormat("DENSITY entries=%d exits=%d avgSpread=%.1f pts", nEntries, nExits, (nExits ? sumSpreadPts / nExits : 0));
}

int Mine(double &lots)
{
   int n = 0; lots = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || !PositionSelectByTicket(t)) continue;
      if(PositionGetString(POSITION_SYMBOL) != sym || (ulong)PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      n++; lots += PositionGetDouble(POSITION_VOLUME);
   }
   return n;
}

void Manage(MqlTick &q)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || !PositionSelectByTicket(t)) continue;
      if(PositionGetString(POSITION_SYMBOL) != sym || (ulong)PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      ENUM_POSITION_TYPE ptype = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      double open = PositionGetDouble(POSITION_PRICE_OPEN);
      double px = (ptype == POSITION_TYPE_BUY ? q.bid : q.ask);
      double pts = (ptype == POSITION_TYPE_BUY ? px - open : open - px) / pt;
      int age = (int)(TimeCurrent() - (datetime)PositionGetInteger(POSITION_TIME));
      if(pts >= InpTPPoints || pts <= -InpSLPoints || age >= InpMaxSeconds)
      {
         tr.PositionClose(t);
         nExits++;
         if(fh != INVALID_HANDLE)
            FileWrite(fh, TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS), "EXIT",
                      DoubleToString(pts, 1) + " pts age=" + IntegerToString(age) + " profit=" +
                      DoubleToString(PositionGetDouble(POSITION_PROFIT), 2));
      }
   }
}

void OnTick()
{
   MqlTick q;
   if(!SymbolInfoTick(sym, q) || q.bid <= 0 || q.ask <= q.bid) return;
   Push(q);
   Manage(q);

   if(ct < InpFastTicks + 4) return;
   long now = (long)TimeCurrent() * 1000;
   if(now - last_ms < InpTickCooldownMs) return;
   double lots = 0;
   if(Mine(lots) >= InpMaxPositions) return;

   int idx0 = (hd - 1 + ArraySize(buf)) % ArraySize(buf);
   int idx1 = (hd - 1 - InpFastTicks + ArraySize(buf)) % ArraySize(buf);
   double d = (buf[idx0].mid - buf[idx1].mid) / pt;
   double up = 0, dn = 0;
   for(int i = 0; i < InpFastTicks; i++)
   {
      int a = (hd - 1 - i + ArraySize(buf)) % ArraySize(buf);
      int b = (hd - 2 - i + ArraySize(buf)) % ArraySize(buf);
      double dd = buf[a].mid - buf[b].mid;
      if(dd > 0) up += dd; else dn -= dd;
   }
   double tot = up + dn;
   if(tot <= 0 || MathAbs(d) < 1.0) return;
   double imb = (up - dn) / tot;
   if(MathAbs(imb) < InpImbalance) return;
   int dir = (d > 0 ? 1 : -1);
   if(dir * imb <= 0) return;

   double spread = (q.ask - q.bid) / pt;
   sumSpreadPts += spread;
   double sl = (dir > 0 ? q.ask - InpSLPoints * pt : q.bid + InpSLPoints * pt);
   double tp = (dir > 0 ? q.ask + InpTPPoints * pt : q.bid - InpTPPoints * pt);
   bool ok = (dir > 0 ? tr.Buy(InpLots, sym, 0, NormalizeDouble(sl, dg), NormalizeDouble(tp, dg), "HFT")
                      : tr.Sell(InpLots, sym, 0, NormalizeDouble(sl, dg), NormalizeDouble(tp, dg), "HFT"));
   if(ok)
   {
      last_ms = now; nEntries++;
      if(fh != INVALID_HANDLE)
         FileWrite(fh, TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS), "ENTRY",
                   StringFormat("dir=%d spread=%.0f pts", dir, spread));
   }
}
