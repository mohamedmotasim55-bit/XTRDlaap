//+------------------------------------------------------------------+
//|                                         RejectAudit_v10.mq5      |
//|  DIAGNOSTIC TOOL - sends no orders.                               |
//|  Replays Gold_MasterQuant_v10 tick-by-tick and records every      |
//|  candidate setup (rubber-band + snap-back), why it was blocked,   |
//|  and what the trade would have done under the EA's own exit logic |
//|  (SL 65, BE 42/lock 15, parabolic trail 35/22/15).                |
//|  Output: Common\Files\reject_audit_v10.csv                        |
//+------------------------------------------------------------------+
#property version "1.00"
#property strict

input double InpMaxDailyLossPct   = 12.0;
input int    InpMaxSpread         = 30;
input int    InpRubberBandPts     = 65;
input int    InpSnapBackPts       = 12;
input int    InpTickGapFreezePts  = 25;
input int    InpFreezeDurationSec = 60;
input int    InpStopLossPts       = 65;
input int    InpBreakEvenTrigger  = 42;
input int    InpBreakEvenLock     = 15;

int    hEMA_Fast, hEMA_Slow, hRSI;
double emaF[], emaS[], rsi[];

//--- slot A = behaviour of the EA itself (occupancy reference)
bool     aOpen = false;
int      aDir = 0;
double   aEntry = 0.0, aSL = 0.0;
double   aPeakPts = 0.0;

//--- slot H = hypothetical scoring of a candidate
bool     hOpen = false;
int      hDir = 0, hClass = 0;       // 0 taken, 1 blocked, 2 filtered
string   hGate = "";
double   hEntry = 0.0, hSL = 0.0, hPeakPts = 0.0;
double   hSignalPrice = 0.0;
datetime hSignalTime = 0;

//--- wave / market state (mirrors v10)
datetime curBar = 0;
double   barHigh = 0.0, barLow = 0.0, prevBid = 0.0;
ulong    freezeUntil = 0;
double   vwapPV = 0.0, vwapVol = 0.0;
double   dayEq = 0.0;
int      trackedDay = -1;

//--- counters
int nCand = 0;
int takenN = 0, takenW = 0;
int blockedN = 0, blockedW = 0;
int filteredN = 0, filteredW = 0;
int bSpread = 0, bSession = 0, bFreeze = 0, bBusy = 0, bDaily = 0;
int fBias = 0, fRsi = 0, fBoth = 0;
double sumWin = 0.0, sumLoss = 0.0, takenPts = 0.0, blockedPts = 0.0, filteredPts = 0.0;

int fh = INVALID_HANDLE;

//+------------------------------------------------------------------+
int OnInit()
{
   hEMA_Fast = iMA(_Symbol, PERIOD_M15, 20, 0, MODE_EMA, PRICE_CLOSE);
   hEMA_Slow = iMA(_Symbol, PERIOD_M15, 50, 0, MODE_EMA, PRICE_CLOSE);
   hRSI      = iRSI(_Symbol, PERIOD_M1, 3, PRICE_CLOSE);
   if(hEMA_Fast == INVALID_HANDLE || hEMA_Slow == INVALID_HANDLE || hRSI == INVALID_HANDLE)
      return(INIT_FAILED);
   ArraySetAsSeries(emaF, true);
   ArraySetAsSeries(emaS, true);
   ArraySetAsSeries(rsi, true);

   fh = FileOpen("reject_audit_v10.csv", FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
   if(fh == INVALID_HANDLE) return(INIT_FAILED);
   FileWrite(fh, "time", "dir", "price", "class", "gate", "outcome", "points");
   return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   if(fh != INVALID_HANDLE)
   {
      FileClose(fh);
      PrintFormat("AUDIT candidates=%d | taken=%d win=%d avgPts=%.1f | blocked=%d win=%d avgPts=%.1f "
                  "[spread=%d session=%d freeze=%d busy=%d daily=%d] | filtered=%d win=%d avgPts=%.1f [bias=%d rsi=%d both=%d]",
                  nCand, takenN, takenW, (takenN ? takenPts / takenN : 0.0),
                  blockedN, blockedW, (blockedN ? blockedPts / blockedN : 0.0),
                  bSpread, bSession, bFreeze, bBusy, bDaily,
                  filteredN, filteredW, (filteredN ? filteredPts / filteredN : 0.0),
                  fBias, fRsi, fBoth);
   }
}

//+------------------------------------------------------------------+
bool MarketSafe(const MqlDateTime &dt, long spread)
{
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !AccountInfoInteger(ACCOUNT_TRADE_ALLOWED)) return false;
   if((ENUM_SYMBOL_TRADE_MODE)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_MODE) != SYMBOL_TRADE_MODE_FULL) return false;
   if(spread > InpMaxSpread) return false;
   int mins = dt.hour * 60 + dt.min;
   if(mins >= (23 * 60 + 55) || mins <= (1 * 60 + 5)) return false;
   if(dt.day_of_week == 5 && dt.hour >= 22) return false;
   return true;
}

//+------------------------------------------------------------------+
void OnTick()
{
   MqlTick t;
   if(!SymbolInfoTick(_Symbol, t)) return;
   double point = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   long spread  = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   long stops   = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   double minStopDist = (stops + 5) * point;

   //--- toxicity shield (identical to the EA)
   if(prevBid > 0.0)
   {
      double gap = MathAbs(t.bid - prevBid) / point;
      if(gap >= InpTickGapFreezePts)
      {
         freezeUntil = (ulong)t.time + InpFreezeDurationSec;
         barHigh = t.bid; barLow = t.bid; prevBid = t.bid;
         StepHypo(t, point, minStopDist);
         return;
      }
   }
   prevBid = t.bid;

   MqlDateTime dt;
   TimeToStruct(t.time, dt);
   if(dt.day_of_year != trackedDay)
   {
      trackedDay = dt.day_of_year;
      dayEq = AccountInfoDouble(ACCOUNT_EQUITY);
      vwapPV = 0.0; vwapVol = 0.0;
      barHigh = t.bid; barLow = t.bid;
   }
   double vol = (t.volume > 0) ? (double)t.volume : 1.0;
   double mid = (t.ask + t.bid) * 0.5;
   vwapPV += mid * vol; vwapVol += vol;
   double vwap = (vwapVol > 0.0) ? vwapPV / vwapVol : mid;

   bool dailyStop = (dayEq > 0 && AccountInfoDouble(ACCOUNT_EQUITY) <= dayEq * (1.0 - InpMaxDailyLossPct / 100.0));

   StepReal(t, point, minStopDist);
   StepHypo(t, point, minStopDist);

   if((ulong)t.time < freezeUntil) return;
   if(!MarketSafe(dt, spread)) { barHigh = t.bid; barLow = t.bid; return; }

   datetime bt = iTime(_Symbol, PERIOD_M1, 0);
   if(bt != curBar) { curBar = bt; barHigh = t.bid; barLow = t.bid; }
   if(barHigh == 0.0 || t.bid > barHigh) barHigh = t.bid;
   if(barLow  == 0.0 || t.bid < barLow)  barLow  = t.bid;

   if(CopyBuffer(hEMA_Fast, 0, 0, 2, emaF) < 2) return;
   if(CopyBuffer(hEMA_Slow, 0, 0, 2, emaS) < 2) return;
   if(CopyBuffer(hRSI, 0, 0, 2, rsi) < 2) return;

   bool bull = (emaF[0] > emaS[0] && t.bid > vwap);
   bool bear = (emaF[0] < emaS[0] && t.bid < vwap);

   double drop = (barHigh - t.bid) / point;
   double bnc  = (t.bid - barLow) / point;

   int dir = 0;                 // +1 long candidate, -1 short candidate
   bool longSetup  = (drop >= InpRubberBandPts && bnc >= InpSnapBackPts);
   bool shortSetup = (bnc  >= InpRubberBandPts && drop >= InpSnapBackPts);
   if(longSetup)  dir = 1;
   else if(shortSetup) dir = -1;
   if(dir == 0) return;

   nCand++;
   bool biasOk = (dir > 0) ? bull : bear;
   bool rsiOk  = (dir > 0) ? (rsi[0] <= 15.0) : (rsi[0] >= 85.0);

   //--- execution gates first (spread, session, freeze, daily, occupancy)
   string gate = "";
   if(dailyStop)                 gate = "daily";
   else if(spread > InpMaxSpread) gate = "spread";
   else if(dt.hour * 60 + dt.min >= (23 * 60 + 55) || dt.hour * 60 + dt.min <= (1 * 60 + 5)) gate = "session";
   else if(dt.day_of_week == 5 && dt.hour >= 22) gate = "session";
   else if(aOpen)                gate = "busy";

   if(!biasOk || !rsiOk)
   {
      if(!hOpen)
      {
         string f = (!biasOk && !rsiOk) ? "bias+rsi" : (!biasOk ? "bias" : "rsi");
         if(!biasOk && !rsiOk) fBoth++;
         else if(!biasOk) fBias++;
         else fRsi++;
         OpenHypo(t, point, dir, 2, f, "filtered");
      }
      return;
   }

   if(gate != "")
   {
      if(gate == "spread") bSpread++;
      else if(gate == "session") bSession++;
      else if(gate == "daily") bDaily++;
      else if(gate == "busy") bBusy++;
      if(!hOpen) OpenHypo(t, point, dir, 1, gate, "blocked");
      return;
   }

   //--- the EA trades it
   takenN++;
   aOpen = true; aDir = dir; aEntry = (dir > 0 ? t.ask : t.bid);
   aSL = (dir > 0) ? aEntry - InpStopLossPts * point : aEntry + InpStopLossPts * point;
   aPeakPts = 0.0;
   barHigh = t.bid; barLow = t.bid;       // the EA resets the wave after entry
   if(!hOpen) OpenHypo(t, point, dir, 0, "taken", "taken");
}

//+------------------------------------------------------------------+
void OpenHypo(const MqlTick &t, double point, int dir, int cls, string gate, string tag)
{
   hOpen = true; hDir = dir; hClass = cls; hGate = gate;
   hEntry = (dir > 0 ? t.ask : t.bid);
   hSL = (dir > 0) ? hEntry - InpStopLossPts * point : hEntry + InpStopLossPts * point;
   hPeakPts = 0.0;
   hSignalPrice = (dir > 0 ? t.ask : t.bid);
   hSignalTime = t.time;
}

//+------------------------------------------------------------------+
void TrailVirtual(int dir, double px, double entry, double &sl, double &peak, double point)
{
   double profit = (dir > 0) ? (px - entry) / point : (entry - px) / point;
   if(profit > peak) peak = profit;
   if(profit >= InpBreakEvenTrigger)
   {
      double be = (dir > 0) ? entry + InpBreakEvenLock * point : entry - InpBreakEvenLock * point;
      if(dir > 0 && sl < be) sl = be;
      if(dir < 0 && (sl > be || sl == 0.0)) sl = be;
   }
   if(profit > InpBreakEvenTrigger)
   {
      double trail = 35.0;
      if(profit >= 120.0) trail = 15.0;
      else if(profit >= 80.0) trail = 22.0;
      double cand = (dir > 0) ? px - trail * point : px + trail * point;
      if(dir > 0 && cand > sl + 5 * point) sl = cand;
      if(dir < 0 && (sl == 0.0 || cand < sl - 5 * point)) sl = cand;
   }
}

//+------------------------------------------------------------------+
void StepReal(const MqlTick &t, double point, double minStopDist)
{
   if(!aOpen) return;
   double px = (aDir > 0) ? t.bid : t.ask;
   TrailVirtual(aDir, px, aEntry, aSL, aPeakPts, point);
   bool hit = (aDir > 0) ? (px <= aSL) : (px >= aSL);
   if(hit) aOpen = false;
}

//+------------------------------------------------------------------+
void StepHypo(const MqlTick &t, double point, double minStopDist)
{
   if(!hOpen) return;
   double px = (hDir > 0) ? t.bid : t.ask;
   TrailVirtual(hDir, px, hEntry, hSL, hPeakPts, point);
   bool hit = (hDir > 0) ? (px <= hSL) : (px >= hSL);
   if(!hit) return;

   double pts = (hDir > 0) ? (px - hEntry) / point : (hEntry - px) / point;
   string outcome = (pts > 0) ? "WIN" : "LOSS";
   if(hClass == 0)      { if(pts > 0) takenW++;    takenPts    += pts; }
   else if(hClass == 1) { if(pts > 0) blockedW++;  blockedPts  += pts; }
   else                 { if(pts > 0) filteredW++; filteredPts += pts; }
   if(pts > 0) sumWin += pts; else sumLoss += pts;

   FileWrite(fh, TimeToString(hSignalTime, TIME_DATE | TIME_SECONDS),
             (hDir > 0 ? "BUY" : "SELL"), DoubleToString(hSignalPrice, 3),
             (hClass == 0 ? "taken" : (hClass == 1 ? "blocked" : "filtered")),
             hGate, outcome, DoubleToString(pts, 1));
   hOpen = false;
}
