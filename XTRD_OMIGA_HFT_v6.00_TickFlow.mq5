//+------------------------------------------------------------------+
//|                            XTRD_OMIGA_HFT_v6.00_TickFlow.mq5      |
//|  Integrated tick engine: seven momentum families scored together, |
//|  simultaneous positions, configurable micro targets, trailing,    |
//|  spread guard and per-trade lot. No indicator, no candle.         |
//+------------------------------------------------------------------+
#property version "6.00"
#property strict
#include <Trade/Trade.mqh>

input string InpSymbol        = "XAUUSD.m";
input ulong  InpMagic         = 66002611;
input double InpLots          = 0.01;
input int    InpMaxPositions  = 8;
input int    InpMinScore      = 1;        // agreeing families required (1..7)
input double InpTPPoints      = 120.0;
input double InpSLPoints      = 80.0;
input double InpBEProfitPts   = 0.0;
input double InpTrailStartPts = 0.0;
input double InpTrailPts      = 0.0;
input int    InpMaxSeconds    = 900;
input int    InpCooldownMs    = 1000;
input double InpMaxSpreadPts  = 35.0;
input double InpImpulseSpreadMul = 1.0;   // required move vs spread
input double InpImbThreshold  = 0.80;
input double InpVelThreshold  = 6.0;
input bool   InpUseIMB        = true;
input bool   InpUseVEL        = true;
input bool   InpUseACCEL      = true;
input bool   InpUseBURST      = true;
input bool   InpUsePERSIST    = true;
input bool   InpUseBIGTICK    = true;
input bool   InpUseEXHAUST    = true;
input int    InpSessionFrom    = 0;      // server hour, inclusive (-1 = filter off)
input int    InpSessionTo      = 24;     // server hour, exclusive
input double InpSessionSpreadMul = 1.0;  // widen the impulse gate inside the session

struct TR { double mid; long ms; };
TR   buf[];
int  hd = 0, ct = 0;
string sym = "";
double pt = 0;
int    dg = 0;
CTrade tr;
long   lastEntryMs = 0;
int    fh = INVALID_HANDLE;
int    nEntries = 0, nTimeouts = 0, nSkipped = 0;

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
   fh = FileOpen("tickflow_v600.csv", FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
   if(fh != INVALID_HANDLE) FileWrite(fh, "time", "event", "detail");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(fh != INVALID_HANDLE) FileClose(fh);
   PrintFormat("V600 entries=%d timeouts=%d skipped=%d balance=%.2f",
               nEntries, nTimeouts, nSkipped, AccountInfoDouble(ACCOUNT_BALANCE));
}

void Push(double mid, long ms)
{
   buf[hd].mid = mid; buf[hd].ms = ms;
   hd = (hd + 1) % ArraySize(buf);
   if(ct < ArraySize(buf)) ct++;
}

double MidAgo(int n) { return buf[(hd - 1 - n + ArraySize(buf) * 2) % ArraySize(buf)].mid; }
long   MsAgo(int n)  { return buf[(hd - 1 - n + ArraySize(buf) * 2) % ArraySize(buf)].ms; }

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
      double newSL = curSL;

      if(InpBEProfitPts > 0 && profitPts >= InpBEProfitPts)
      {
         double be = (pdir > 0 ? open + 2 * pt : open - 2 * pt);
         if(pdir > 0 ? (curSL < be) : (curSL > be || curSL == 0)) newSL = be;
      }
      if(InpTrailStartPts > 0 && InpTrailPts > 0 && profitPts >= InpTrailStartPts)
      {
         double tl = (pdir > 0 ? q.bid - InpTrailPts * pt : q.ask + InpTrailPts * pt);
         if(pdir > 0 ? (tl > newSL) : (tl < newSL || newSL == 0)) newSL = tl;
      }
      if(newSL > 0 && newSL != curSL)
         tr.PositionModify(t, NormalizeDouble(newSL, dg), PositionGetDouble(POSITION_TP));

      int age = (int)(TimeCurrent() - (datetime)PositionGetInteger(POSITION_TIME));
      if(age >= InpMaxSeconds)
      {
         if(tr.PositionClose(t))
         {
            nTimeouts++;
            if(fh != INVALID_HANDLE)
               FileWrite(fh, TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS), "TIMEOUT",
                         DoubleToString(PositionGetDouble(POSITION_PROFIT), 2));
         }
      }
   }
}

void Open(int dir, MqlTick &q, double spread, int score)
{
   double sl = NormalizeDouble(dir > 0 ? q.ask - InpSLPoints * pt : q.bid + InpSLPoints * pt, dg);
   double tp = 0;
   if(InpTPPoints > 0)
      tp = NormalizeDouble(dir > 0 ? q.ask + InpTPPoints * pt : q.bid - InpTPPoints * pt, dg);
   bool ok = (dir > 0 ? tr.Buy(InpLots, sym, 0, sl, tp, "TF600")
                      : tr.Sell(InpLots, sym, 0, sl, tp, "TF600"));
   if(ok)
   {
      nEntries++;
      lastEntryMs = q.time_msc;
      if(fh != INVALID_HANDLE)
         FileWrite(fh, TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS), "ENTRY",
                   StringFormat("dir=%d score=%d spread=%.0f", dir, score, spread));
   }
   else nSkipped++;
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
   bool inSession = true;
   if(InpSessionFrom >= 0)
   {
      int hh = (int)((TimeCurrent() / 3600) % 24);
      inSession = (InpSessionFrom <= InpSessionTo
                   ? (hh >= InpSessionFrom && hh < InpSessionTo)
                   : (hh >= InpSessionFrom || hh < InpSessionTo));
      if(!inSession) return;
   }
   if(Mine() >= InpMaxPositions) return;
   if(q.time_msc - lastEntryMs < InpCooldownMs) return;

   //--- shared measurements on the last 32 ticks
   int N = 32;
   double up = 0, dn = 0, sumAbs = 0;
   for(int i = 0; i < N; i++)
   {
      double d = MidAgo(i) - MidAgo(i + 1);
      sumAbs += MathAbs(d);
      if(d > 0) up += d; else dn -= d;
   }
   double tot = up + dn;
   if(tot <= 0) return;
   double imb = (up - dn) / tot;
   double movePts = (MidAgo(0) - MidAgo(N)) / pt;
   double avgTick = sumAbs / N;

   int scoreBuy = 0, scoreSell = 0;

   if(InpUseIMB && MathAbs(imb) >= InpImbThreshold && MathAbs(movePts) >= spread * InpImpulseSpreadMul * InpSessionSpreadMul)
   {
      if(imb > 0) scoreBuy++; else scoreSell++;
   }
   double v8pts = (MidAgo(0) - MidAgo(8)) / pt;
   double v8sec = (MsAgo(0) - MsAgo(8)) / 1000.0;
   if(InpUseVEL && v8sec > 0 && MathAbs(v8pts) / v8sec >= InpVelThreshold)
   {
      if(v8pts > 0) scoreBuy++; else scoreSell++;
   }
   double vPrev = (MidAgo(8) - MidAgo(16)) / pt;
   if(InpUseACCEL && v8pts * vPrev > 0 && MathAbs(v8pts) > 2.0 * MathAbs(vPrev) && MathAbs(v8pts) >= 15)
   {
      if(v8pts > 0) scoreBuy++; else scoreSell++;
   }
   double tRecent = (MsAgo(0) - MsAgo(20)) / 1000.0;
   double tBefore = (MsAgo(20) - MsAgo(40)) / 1000.0;
   if(InpUseBURST && tRecent > 0 && tBefore > 0 && (tBefore / tRecent) >= 2.0 && MathAbs(imb) >= 0.6)
   {
      if(imb > 0) scoreBuy++; else scoreSell++;
   }
   if(InpUsePERSIST)
   {
      int sgn = 0; bool run = true;
      for(int i = 0; i < 8; i++)
      {
         double d = MidAgo(i) - MidAgo(i + 1);
         int s = (d > 0 ? 1 : (d < 0 ? -1 : 0));
         if(s == 0 || (sgn != 0 && s != sgn)) { run = false; break; }
         sgn = s;
      }
      if(run && sgn > 0) scoreBuy++;
      if(run && sgn < 0) scoreSell++;
   }
   if(InpUseBIGTICK)
   {
      double last = MathAbs(MidAgo(0) - MidAgo(1));
      if(avgTick > 0 && last >= 5.0 * avgTick && last / pt >= 10.0)
      {
         if(MidAgo(0) > MidAgo(1)) scoreBuy++; else scoreSell++;
      }
   }
   if(InpUseEXHAUST && v8pts * vPrev > 0 && MathAbs(vPrev) >= 25 && MathAbs(v8pts) < 0.4 * MathAbs(vPrev))
   {
      if(vPrev > 0) scoreSell++; else scoreBuy++;
   }

   if(scoreBuy >= InpMinScore && scoreBuy > scoreSell)  Open(1, q, spread, scoreBuy);
   else if(scoreSell >= InpMinScore && scoreSell > scoreBuy) Open(-1, q, spread, scoreSell);
}
