//+------------------------------------------------------------------+
//|                                         RejectAudit_v11.mq5      |
//|  DIAGNOSTIC TOOL - sends no orders.                               |
//|  Replays Gold_MomentumNeural_v11 tick-by-tick: every tick-pressure |
//|  candidate (score >= 45) is classified (taken / below threshold /  |
//|  ATR filter / spread / session / cooldown / busy / daily cap) and  |
//|  scored with the EA's own exit logic (SL 45, BE 40 lock 15,        |
//|  trail 35 after +50).                                             |
//|  Output: Common\Files\reject_audit_v11.csv                        |
//+------------------------------------------------------------------+
#property version "1.00"
#property strict

input double InpDailyLossCapPct  = 35.0;
input int    InpMaxSpread        = 32;
input int    InpCooldownSec      = 20;
input int    InpTickWindow       = 15;
input int    InpMinDominantTicks = 11;
input int    InpBreakoutBars     = 3;
input int    InpMinImpulsePts    = 35;
input int    InpStopLossPts      = 45;
input int    InpBreakEvenTrigger = 40;
input int    InpBreakEvenLock    = 15;
input int    InpTrailingDist     = 35;

int    hFast, hSlow, hATR;
double emaF[], emaS[], atr[];

double tickBids[];
int    ringHead = 0, ringCount = 0;

//--- shadow of the EA (occupancy)
bool     aOpen = false;
int      aDir = 0;
double   aEntry = 0.0, aSL = 0.0, aPeak = 0.0;
datetime aLastTrade = 0;

//--- hypothetical scoring slot
bool     hOpen = false;
int      hDir = 0, hClass = 0;
string   hGate = "";
double   hEntry = 0.0, hSL = 0.0, hPeak = 0.0, hPrice = 0.0;
int      hScore = 0;
datetime hTime = 0;

double   dayEq = 0.0;
int      trackedDay = -1;

int nCand = 0;
int takenN = 0, takenW = 0;
int lowScoreN = 0, lowScoreW = 0;
int atrN = 0, atrW = 0;
int spreadN = 0, spreadW = 0;
int sessionN = 0, sessionW = 0;
int coolN = 0, coolW = 0;
int busyN = 0, busyW = 0;
int dailyN = 0, dailyW = 0;
double ptsBy[8];
int    cntBy[8];

int fh = INVALID_HANDLE;

//+------------------------------------------------------------------+
int OnInit()
{
   hFast = iMA(_Symbol, PERIOD_M15, 20, 0, MODE_EMA, PRICE_CLOSE);
   hSlow = iMA(_Symbol, PERIOD_M15, 50, 0, MODE_EMA, PRICE_CLOSE);
   hATR  = iATR(_Symbol, PERIOD_M1, 14);
   if(hFast == INVALID_HANDLE || hSlow == INVALID_HANDLE || hATR == INVALID_HANDLE) return(INIT_FAILED);
   ArraySetAsSeries(emaF, true);
   ArraySetAsSeries(emaS, true);
   ArraySetAsSeries(atr, true);

   ArrayResize(tickBids, 64);
   ArrayInitialize(tickBids, 0.0);

   fh = FileOpen("reject_audit_v11.csv", FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
   if(fh == INVALID_HANDLE) return(INIT_FAILED);
   FileWrite(fh, "time", "dir", "price", "score", "class", "gate", "outcome", "points");
   return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   if(fh != INVALID_HANDLE)
   {
      FileClose(fh);
      PrintFormat("AUDIT cand=%d taken=%d/%d lowScore=%d/%d atr=%d/%d spread=%d/%d session=%d/%d "
                  "cool=%d/%d busy=%d/%d daily=%d/%d",
                  nCand, takenW, takenN, lowScoreW, lowScoreN, atrW, atrN, spreadW, spreadN,
                  sessionW, sessionN, coolW, coolN, busyW, busyN, dailyW, dailyN);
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
void Trail(int dir, double px, double entry, double &sl, double &peak, double point)
{
   double profit = (dir > 0) ? (px - entry) / point : (entry - px) / point;
   if(profit > peak) peak = profit;
   if(profit >= InpBreakEvenTrigger)
   {
      double be = (dir > 0) ? entry + InpBreakEvenLock * point : entry - InpBreakEvenLock * point;
      if(dir > 0 && sl < be) sl = be;
      if(dir < 0 && (sl > be || sl == 0.0)) sl = be;
   }
   if(profit > InpBreakEvenTrigger + 10)
   {
      double cand = (dir > 0) ? px - InpTrailingDist * point : px + InpTrailingDist * point;
      if(dir > 0 && cand > sl + 5 * point) sl = cand;
      if(dir < 0 && (sl == 0.0 || cand < sl - 5 * point)) sl = cand;
   }
}

//+------------------------------------------------------------------+
void OnTick()
{
   MqlTick t;
   if(!SymbolInfoTick(_Symbol, t)) return;
   double point = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   long spread  = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);

   tickBids[ringHead] = t.bid;
   ringHead = (ringHead + 1) % 64;
   if(ringCount < 64) ringCount++;

   MqlDateTime dt;
   TimeToStruct(t.time, dt);
   if(dt.day_of_year != trackedDay)
   {
      trackedDay = dt.day_of_year;
      dayEq = AccountInfoDouble(ACCOUNT_EQUITY);
   }
   bool dailyCap = (dayEq > 0 && AccountInfoDouble(ACCOUNT_EQUITY) <= dayEq * (1.0 - InpDailyLossCapPct / 100.0));

   StepReal(t, point);
   StepHypo(t, point);

   if(dailyCap) return;
   if(ringCount < InpTickWindow) return;

   int up = 0, down = 0;
   double oldest = tickBids[(ringHead - InpTickWindow + 64) % 64];
   double net = (t.bid - oldest) / point;
   for(int i = 0; i < InpTickWindow - 1; i++)
   {
      double c = tickBids[(ringHead - 1 - i + 64) % 64];
      double p = tickBids[(ringHead - 2 - i + 64) % 64];
      if(c > p) up++;
      else if(c < p) down++;
   }

   double hi = 0.0, lo = 999999.0;
   for(int b = 1; b <= InpBreakoutBars; b++)
   {
      double h = iHigh(_Symbol, PERIOD_M1, b);
      double l = iLow(_Symbol, PERIOD_M1, b);
      if(h > hi) hi = h;
      if(l < lo) lo = l;
   }

   if(CopyBuffer(hFast, 0, 0, 2, emaF) < 2) return;
   if(CopyBuffer(hSlow, 0, 0, 2, emaS) < 2) return;
   if(CopyBuffer(hATR, 0, 0, 2, atr) < 2) return;
   double atrPts = atr[0] / point;
   bool atrOk = (atrPts >= spread * 1.4);

   int buy = 0, sell = 0;
   if(up >= InpMinDominantTicks && net >= InpMinImpulsePts)  buy += 45;
   if(down >= InpMinDominantTicks && net <= -InpMinImpulsePts) sell += 45;
   if(t.bid > hi) buy += 35;
   if(t.bid < lo) sell += 35;
   if(emaF[0] > emaS[0]) buy += 20;
   if(emaF[0] < emaS[0]) sell += 20;

   int score = (buy >= sell) ? buy : sell;
   int dir   = (buy >= sell) ? 1 : -1;
   if(score < 45) return;

   nCand++;

   string gate = "";
   if(!MarketSafe(dt, spread)) gate = (spread > InpMaxSpread) ? "spread" : "session";
   else if(aOpen)                                gate = "busy";
   else if(t.time - aLastTrade < InpCooldownSec) gate = "cooldown";
   else if(!atrOk)                               gate = "atr";
   else if(score < 80)                           gate = "score_low";

   if(gate == "" && score >= 80)
   {
      takenN++;
      aOpen = true; aDir = dir; aEntry = (dir > 0 ? t.ask : t.bid);
      aSL = (dir > 0) ? aEntry - InpStopLossPts * point : aEntry + InpStopLossPts * point;
      aPeak = 0.0; aLastTrade = t.time;
      if(!hOpen) OpenHypo(t, point, dir, 0, "taken", score);
      return;
   }

   if(gate == "score_low")      lowScoreN++;
   else if(gate == "atr")       atrN++;
   else if(gate == "spread")    spreadN++;
   else if(gate == "session")   sessionN++;
   else if(gate == "cooldown")  coolN++;
   else if(gate == "busy")      busyN++;

   if(!hOpen) OpenHypo(t, point, dir, 1, gate, score);
}

//+------------------------------------------------------------------+
void OpenHypo(const MqlTick &t, double point, int dir, int cls, string gate, int score)
{
   hOpen = true; hDir = dir; hClass = cls; hGate = gate;
   hEntry = (dir > 0 ? t.ask : t.bid);
   hSL = (dir > 0) ? hEntry - InpStopLossPts * point : hEntry + InpStopLossPts * point;
   hPeak = 0.0; hPrice = hEntry; hTime = t.time;
   hScore = score;
}

//+------------------------------------------------------------------+
void StepReal(const MqlTick &t, double point)
{
   if(!aOpen) return;
   double px = (aDir > 0) ? t.bid : t.ask;
   Trail(aDir, px, aEntry, aSL, aPeak, point);
   if((aDir > 0 && px <= aSL) || (aDir < 0 && px >= aSL)) { aOpen = false; }
}

//+------------------------------------------------------------------+
void StepHypo(const MqlTick &t, double point)
{
   if(!hOpen) return;
   double px = (hDir > 0) ? t.bid : t.ask;
   Trail(hDir, px, hEntry, hSL, hPeak, point);
   if(!((hDir > 0 && px <= hSL) || (hDir < 0 && px >= hSL))) return;

   double pts = (hDir > 0) ? (px - hEntry) / point : (hEntry - px) / point;
   bool win = (pts > 0);
   if(hClass == 0)      { if(win) takenW++; }
   else if(hGate == "score_low") { if(win) lowScoreW++; }
   else if(hGate == "atr")       { if(win) atrW++; }
   else if(hGate == "spread")    { if(win) spreadW++; }
   else if(hGate == "session")   { if(win) sessionW++; }
   else if(hGate == "cooldown")  { if(win) coolW++; }
   else if(hGate == "busy")      { if(win) busyW++; }

   FileWrite(fh, TimeToString(hTime, TIME_DATE | TIME_SECONDS),
             (hDir > 0 ? "BUY" : "SELL"), DoubleToString(hPrice, 3),
             IntegerToString(hScore),
             (hClass == 0 ? "taken" : "rejected"), hGate,
             (win ? "WIN" : "LOSS"), DoubleToString(pts, 1));
   hOpen = false;
}
