//+------------------------------------------------------------------+
//|                             XTRD_HFT_v3.10_TrailDensity.mq5      |
//|  Density + trailing experiment.                                  |
//|  Entry: tick imbalance aligned with a short impulse, impulse size |
//|  expressed as a multiple of the live spread (accuracy lever).     |
//|  Exit : hard stop, optional target, break-even then a trailing     |
//|  stop that only ever moves forward once profit has covered cost.   |
//+------------------------------------------------------------------+
#property version "3.10"
#property strict
#include <Trade/Trade.mqh>

input string InpSymbol           = "XAUUSD.m";
input ulong  InpMagic            = 33102610;
input int    InpFastTicks        = 5;
input int    InpCooldownMs       = 300;
input double InpImbalance        = 0.55;
input double InpImpulseSpreadMul = 1.0;   // impulse must be >= spread * this
input double InpSLPoints         = 50.0;
input double InpTPPoints         = 0.0;   // 0 = no fixed target
input double InpTrailStartPts    = 40.0;  // start trailing once this far in profit
input double InpTrailPts         = 20.0;  // trail distance
input int    InpMaxSeconds       = 300;
input int    InpMaxPositions     = 3;
input double InpLots             = 0.01;
input double InpPullbackFrac     = 0.0;   // 0 = enter at signal; 0.35 = wait for 35% retrace
input int    InpWaitMs           = 20000;

struct TR { double bid, ask, mid; long ms; };
TR   buf[];
int  hd = 0, ct = 0;
string sym = "";
double pt = 0;
int    dg = 0;
double stopsLvl = 0;
CTrade tr;
long   last_ms = 0;
int    fh = INVALID_HANDLE;
int    nEntries = 0, nExits = 0, nTrail = 0, nSkips = 0;
double sumCostPts = 0;

bool   pend = false;
int    pendDir = 0;
double pendRef = 0, pendTarget = 0;
long   pendDeadline = 0;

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
   stopsLvl = (double)SymbolInfoInteger(sym, SYMBOL_TRADE_STOPS_LEVEL) * pt;
   ArrayResize(buf, 256);
   tr.SetExpertMagicNumber(InpMagic);
   tr.SetDeviationInPoints(30);
   tr.SetTypeFillingBySymbol(sym);
   tr.SetAsyncMode(false);
   fh = FileOpen("hft_v310.csv", FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
   if(fh != INVALID_HANDLE) FileWrite(fh, "time", "event", "detail");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(fh != INVALID_HANDLE) FileClose(fh);
   PrintFormat("V310 entries=%d exits=%d trails=%d skipped=%d", nEntries, nExits, nTrail, nSkips);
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

void Manage(MqlTick &q)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || !PositionSelectByTicket(t)) continue;
      if(PositionGetString(POSITION_SYMBOL) != sym || (ulong)PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;

      ENUM_POSITION_TYPE ty = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      double open = PositionGetDouble(POSITION_PRICE_OPEN);
      double sl = PositionGetDouble(POSITION_SL);
      double tp = PositionGetDouble(POSITION_TP);
      int age = (int)(TimeCurrent() - (datetime)PositionGetInteger(POSITION_TIME));
      double px = (ty == POSITION_TYPE_BUY ? q.bid : q.ask);
      double gain = (ty == POSITION_TYPE_BUY ? px - open : open - px) / pt;

      if(gain <= -InpSLPoints || age >= InpMaxSeconds || (InpTPPoints > 0 && gain >= InpTPPoints))
      {
         tr.PositionClose(t);
         nExits++;
         if(fh != INVALID_HANDLE)
            FileWrite(fh, TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS), "EXIT",
                      StringFormat("gain=%.1f age=%d", gain, age));
         continue;
      }
      if(gain >= InpTrailStartPts)
      {
         double newSL = (ty == POSITION_TYPE_BUY ? px - InpTrailPts * pt : px + InpTrailPts * pt);
         newSL = NormalizeDouble(newSL, dg);
         bool better = (ty == POSITION_TYPE_BUY ? newSL > sl + pt * 0.5 : (sl <= 0 || newSL < sl - pt * 0.5));
         bool legal = (ty == POSITION_TYPE_BUY ? (px - newSL) >= stopsLvl + pt : (newSL - px) >= stopsLvl + pt);
         if(better && legal)
         {
            if(tr.PositionModify(t, newSL, tp)) nTrail++;
         }
      }
   }
}

void OpenTrade(int dir, MqlTick &q, double spread);

void OnTick()
{
   MqlTick q;
   if(!SymbolInfoTick(sym, q) || q.bid <= 0 || q.ask <= q.bid) return;
   Push(q);
   Manage(q);

   if(pend)
   {
      double px = (pendDir > 0 ? q.ask : q.bid);
      bool reached = (pendDir > 0 ? px <= pendTarget : px >= pendTarget);
      if(reached)
      {
         double spr = (q.ask - q.bid) / pt;
         pend = false;
         OpenTrade(pendDir, q, spr);
         return;
      }
      if((long)GetTickCount() > pendDeadline) { pend = false; nSkips++; }
      return;
   }

   if(ct < InpFastTicks + 4) return;
   long now = (long)TimeCurrent() * 1000;
   if(now - last_ms < InpCooldownMs) return;
   if(Mine() >= InpMaxPositions) return;

   int i0 = (hd - 1 + ArraySize(buf)) % ArraySize(buf);
   int i1 = (hd - 1 - InpFastTicks + ArraySize(buf)) % ArraySize(buf);
   double impulse = (buf[i0].mid - buf[i1].mid) / pt;
   double up = 0, dn = 0;
   for(int k = 0; k < InpFastTicks; k++)
   {
      int a = (hd - 1 - k + ArraySize(buf)) % ArraySize(buf);
      int b = (hd - 2 - k + ArraySize(buf)) % ArraySize(buf);
      double d = buf[a].mid - buf[b].mid;
      if(d > 0) up += d; else dn -= d;
   }
   double tot = up + dn;
   if(tot <= 0) return;
   double imb = (up - dn) / tot;
   if(MathAbs(imb) < InpImbalance) return;

   double spread = (q.ask - q.bid) / pt;
   if(MathAbs(impulse) < spread * InpImpulseSpreadMul) return;
   int dir = (impulse > 0 ? 1 : -1);
   if(dir * imb <= 0) return;

   if(InpPullbackFrac > 0.0 && !pend)
   {
      pend = true; pendDir = dir;
      pendRef = (dir > 0 ? q.ask : q.bid);
      pendTarget = pendRef - dir * MathAbs(impulse) * InpPullbackFrac * pt;
      pendDeadline = (long)GetTickCount() + InpWaitMs;
      return;
   }
   OpenTrade(dir, q, spread);
}

void OpenTrade(int dir, MqlTick &q, double spread)
{
   double sl = (dir > 0 ? q.ask - InpSLPoints * pt : q.bid + InpSLPoints * pt);
   double tp = 0;
   if(InpTPPoints > 0) tp = (dir > 0 ? q.ask + InpTPPoints * pt : q.bid - InpTPPoints * pt);
   bool ok = (dir > 0 ? tr.Buy(InpLots, sym, 0, NormalizeDouble(sl, dg), NormalizeDouble(tp, dg), "HFT310")
                      : tr.Sell(InpLots, sym, 0, NormalizeDouble(sl, dg), NormalizeDouble(tp, dg), "HFT310"));
   if(ok)
   {
      last_ms = (long)TimeCurrent() * 1000; nEntries++; sumCostPts += spread;
      if(fh != INVALID_HANDLE)
         FileWrite(fh, TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS), "ENTRY",
                   StringFormat("dir=%d spread=%.0f", dir, spread));
   }
}
