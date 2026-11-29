//+------------------------------------------------------------------+
//|                                 RejectAudit_OMIGA_v210.mq5       |
//|  DIAGNOSTIC SHADOW of XTRD_OMIGA_HFT_v2.10 — sends no orders.     |
//|  Replays the identical tick-imbalance engine and gate order, then |
//|  scores every refused signal with the EA's own exit logic:         |
//|  SL 80 pts, TP from the $0.30 net target, BE +0.18 USD -> +2 pts,  |
//|  90 s time exit. A virtual equity ledger keeps the daily-loss and  |
//|  peak-drawdown halts faithful.                                    |
//|  Output: Common\Files\reject_audit_omiga210.csv                   |
//+------------------------------------------------------------------+
#property version "1.00"
#property strict

input string InpSymbol                  = "GBPJPY.m";
input double InpStartEquity             = 10.0;
input int    InpBufferTicks             = 512;
input int    InpFastWindowTicks         = 8;
input int    InpSlowWindowTicks         = 32;
input int    InpMinTicks                = 40;
input double InpMinImbalance            = 0.62;
input double InpMinEfficiency           = 0.28;
input double InpMinImpulsePoints        = 5.0;
input int    InpSignalCooldownMs        = 1000;
input double InpMinSignalScore          = 72.0;
input double InpMaxSpreadPoints         = 35.0;
input double InpSpreadCostUSD           = 0.16;
input double InpOtherCostUSD            = 0.03;
input double InpCostReferenceLots       = 0.01;
input double InpMinNetTargetUSD         = 0.30;
input double InpRiskBudgetPercent       = 10.0;
input double InpDailyLossLimitPercent   = 10.0;
input double InpPeakDrawdownLimitPct    = 20.0;
input double InpStopPoints              = 80.0;
input int    InpMaxPositions            = 2;
input double InpMaxLotsPerPosition      = 0.01;
input double InpMaxAggregateLots        = 0.02;
input double InpFreeMarginReservePct    = 35.0;
input int    InpMaxHoldingSeconds       = 90;
input double InpBreakEvenTriggerUSD     = 0.18;
input double InpBreakEvenOffsetPoints   = 2.0;
input int    InpLossStreakLimit         = 3;
input int    InpLossCooldownSeconds     = 180;

struct TickRec { double bid, ask, mid; long ms; };
struct Slot
{
   bool     open;
   int      dir, cls, strat;
   double   lots, entry, sl, tp, score;
   datetime opened, sig_time;
   bool     be_done;
   string   gate;
};

TickRec ticks[];
int head = 0, cnt = 0;
string sym = "";
double point_size = 0, tick_size = 0;
int digits_count = 0;

Slot   slots[3];                  // 0..1 = EA capacity, 2 = scoring slot
long   last_entry_ms = 0;
datetime day_start = 0, cd_until = 0;
double day_equity = 0, peak_equity = 0, virt_eq = 0;
int    loss_streak = 0;
bool   halted = false;

int fh = INVALID_HANDLE;
int nTaken = 0, nTakenW = 0;
double netTaken = 0;
int nScore = 0, nScoreW = 0;      double netScore = 0;
int nSpread = 0, nSpreadW = 0;    double netSpread = 0;
int nCool = 0, nCoolW = 0;        double netCool = 0;
int nBudget = 0, nBudgetW = 0;    double netBudget = 0;
int nHalt = 0, nHaltW = 0;        double netHalt = 0;
int nSlot = 0, nSlotW = 0;        double netSlot = 0;

double Clamp(double x, double lo, double hi) { return MathMax(lo, MathMin(hi, x)); }

double NPrice(double p)
{
   if(tick_size > 0) p = MathRound(p / tick_size) * tick_size;
   return NormalizeDouble(p, digits_count);
}
double NVolume(double v)
{
   double mn = SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN);
   double st = SymbolInfoDouble(sym, SYMBOL_VOLUME_STEP);
   if(mn <= 0 || st <= 0 || v + 1e-10 < mn) return 0;
   v = MathMin(v, InpMaxLotsPerPosition);
   v = MathFloor(v / st + 1e-9) * st;
   return NormalizeDouble(v, 3);
}
double SpreadPts()
{
   MqlTick q;
   if(!SymbolInfoTick(sym, q) || point_size <= 0) return 1e9;
   return (q.ask - q.bid) / point_size;
}
double CostUSD(double lots) { return (InpSpreadCostUSD + InpOtherCostUSD) * (lots / InpCostReferenceLots); }
bool ProfitCalc(ENUM_ORDER_TYPE t, double lots, double a, double b, double &p) { return OrderCalcProfit(t, sym, lots, a, b, p); }

void PushTick(MqlTick &q)
{
   ticks[head].bid = q.bid; ticks[head].ask = q.ask;
   ticks[head].mid = (q.bid + q.ask) * 0.5; ticks[head].ms = q.time_msc;
   head = (head + 1) % ArraySize(ticks);
   if(cnt < ArraySize(ticks)) cnt++;
}
TickRec Ago(int n) { return ticks[(head - 1 - n + ArraySize(ticks) * 2) % ArraySize(ticks)]; }

bool TickFeatures(double &imb, double &eff, double &move, double &accel, double &score, int &dir)
{
   imb = eff = move = accel = score = 0; dir = 0;
   if(cnt < MathMax(InpMinTicks, InpSlowWindowTicks + 2)) return false;
   int fastN = MathMin(InpFastWindowTicks, cnt - 1);
   int slowN = MathMin(InpSlowWindowTicks, cnt - 1);
   TickRec now = Ago(0), fast = Ago(fastN), slow = Ago(slowN);
   double up = 0, down = 0, path = 0;
   for(int i = 0; i < slowN; i++)
   {
      double d = Ago(i).mid - Ago(i + 1).mid;
      path += MathAbs(d);
      if(d > 0) up += d; else if(d < 0) down -= d;
   }
   double total = up + down;
   if(total <= 0 || path <= 0) return false;
   imb = (up - down) / total;
   move = (now.mid - slow.mid) / point_size;
   double fastMove = (now.mid - fast.mid) / point_size;
   eff = MathAbs(now.mid - slow.mid) / path;
   double dtFast = MathMax(0.001, (now.ms - fast.ms) / 1000.0);
   double dtSlow = MathMax(0.001, (now.ms - slow.ms) / 1000.0);
   accel = fastMove / dtFast - move / dtSlow;
   dir = (imb > 0 ? 1 : -1);
   double aligned = (dir * move > 0 ? 1.0 : 0.0);
   score = 40.0 + MathAbs(imb) * 28.0 + eff * 18.0 + MathMin(14.0, MathAbs(move) * 0.8);
   if(!aligned) score -= 20.0;
   return true;
}
double TargetPrice(ENUM_ORDER_TYPE type, double entry, double lots, double netUSD)
{
   double needed = netUSD + CostUSD(lots);
   double lo = 0, hi = point_size * 10000;
   for(int i = 0; i < 48; i++)
   {
      double d = (lo + hi) * 0.5, p = 0;
      double close = (type == ORDER_TYPE_BUY ? entry + d : entry - d);
      if(!ProfitCalc(type, lots, entry, close, p)) return 0;
      if(p < needed) lo = d; else hi = d;
   }
   return NPrice(type == ORDER_TYPE_BUY ? entry + hi : entry - hi);
}

//+------------------------------------------------------------------+
void CloseSlot(int i, double px)
{
   double prof = 0;
   ENUM_ORDER_TYPE ot = (slots[i].dir > 0 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL);
   if(!ProfitCalc(ot, sym, slots[i].lots, slots[i].entry, px, prof)) prof = 0;
   bool win = (prof > 0);
   if(slots[i].cls == 0)
   {
      nTaken++; if(win) nTakenW++; netTaken += prof;
      virt_eq += prof;
      if(prof < 0) loss_streak++; else loss_streak = 0;
      if(loss_streak >= InpLossStreakLimit) cd_until = TimeCurrent() + InpLossCooldownSeconds;
   }
   else
   {
      string g = slots[i].gate;
      if(g == "score")      { nScore++;  if(win) nScoreW++;  netScore  += prof; }
      else if(g == "spread"){ nSpread++; if(win) nSpreadW++; netSpread += prof; }
      else if(g == "cooldown") { nCool++; if(win) nCoolW++; netCool += prof; }
      else if(g == "budget"){ nBudget++; if(win) nBudgetW++; netBudget += prof; }
      else if(g == "halt")  { nHalt++;   if(win) nHaltW++;   netHalt += prof; }
      else                  { nSlot++;   if(win) nSlotW++;   netSlot += prof; }
   }
   if(fh != INVALID_HANDLE)
      FileWrite(fh, TimeToString(slots[i].sig_time, TIME_DATE | TIME_SECONDS),
                (slots[i].dir > 0 ? "BUY" : "SELL"),
                DoubleToString(slots[i].score, 1),
                (slots[i].cls == 0 ? "taken" : "rejected"), slots[i].gate,
                (win ? "WIN" : "LOSS"), DoubleToString(prof, 2));
   slots[i].open = false;
}

void Manage(MqlTick &q)
{
   for(int i = 0; i < 2; i++)
   {
      if(!slots[i].open) continue;
      double px = (slots[i].dir > 0 ? q.bid : q.ask);
      double prof = 0;
      ENUM_ORDER_TYPE ot = (slots[i].dir > 0 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL);
      ProfitCalc(ot, sym, slots[i].lots, slots[i].entry, px, prof);
      if((slots[i].dir > 0 && (px <= slots[i].sl || px >= slots[i].tp)) ||
         (slots[i].dir < 0 && (px >= slots[i].sl || px <= slots[i].tp))) { CloseSlot(i, px); continue; }
      if(prof >= InpMinNetTargetUSD + CostUSD(slots[i].lots)) { CloseSlot(i, px); continue; }
      if((int)(TimeCurrent() - slots[i].opened) >= InpMaxHoldingSeconds) { CloseSlot(i, px); continue; }
      if(!slots[i].be_done && prof >= InpBreakEvenTriggerUSD)
      {
         double be = NPrice(slots[i].dir > 0 ? slots[i].entry + InpBreakEvenOffsetPoints * point_size
                                            : slots[i].entry - InpBreakEvenOffsetPoints * point_size);
         if(slots[i].dir > 0 && be > slots[i].sl) { slots[i].sl = be; slots[i].be_done = true; }
         if(slots[i].dir < 0 && be < slots[i].sl) { slots[i].sl = be; slots[i].be_done = true; }
      }
   }
   if(slots[2].open)
   {
      double px = (slots[2].dir > 0 ? q.bid : q.ask);
      double prof = 0;
      ENUM_ORDER_TYPE ot = (slots[2].dir > 0 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL);
      ProfitCalc(ot, sym, slots[2].lots, slots[2].entry, px, prof);
      if((slots[2].dir > 0 && (px <= slots[2].sl || px >= slots[2].tp)) ||
         (slots[2].dir < 0 && (px >= slots[2].sl || px <= slots[2].tp)) ||
         (int)(TimeCurrent() - slots[2].opened) >= InpMaxHoldingSeconds ||
         prof >= InpMinNetTargetUSD + CostUSD(slots[2].lots))
         CloseSlot(2, px);
   }
}

//+------------------------------------------------------------------+
int OnInit()
{
   sym = InpSymbol;
   if(!SymbolSelect(sym, true)) return INIT_FAILED;
   point_size = SymbolInfoDouble(sym, SYMBOL_POINT);
   tick_size = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_SIZE);
   digits_count = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   if(point_size <= 0 || tick_size <= 0) return INIT_FAILED;
   ArrayResize(ticks, MathMax(128, InpBufferTicks));
   for(int i = 0; i < 3; i++) slots[i].open = false;

   virt_eq = InpStartEquity;
   day_equity = virt_eq; peak_equity = virt_eq;
   MqlDateTime dt; TimeToStruct(TimeCurrent(), dt); dt.hour = dt.min = dt.sec = 0;
   day_start = StructToTime(dt);

   fh = FileOpen("reject_audit_omiga210.csv", FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
   if(fh == INVALID_HANDLE) return INIT_FAILED;
   FileWrite(fh, "time", "dir", "score", "class", "gate", "outcome", "usd");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(fh != INVALID_HANDLE) FileClose(fh);
   PrintFormat("AUDIT210 taken=%d win=%d net=%.2f | score=%d/%d %.2f | spread=%d/%d %.2f | cooldown=%d/%d %.2f | "
               "budget=%d/%d %.2f | halt=%d/%d %.2f | slots=%d/%d %.2f | finalEq=%.2f",
               nTaken, nTakenW, netTaken, nScoreW, nScore, netScore, nSpreadW, nSpread, netSpread,
               nCoolW, nCool, netCool, nBudgetW, nBudget, netBudget, nHaltW, nHalt, netHalt,
               nSlotW, nSlot, netSlot, virt_eq);
}

void OnTick()
{
   MqlTick q;
   if(!SymbolInfoTick(sym, q) || q.bid <= 0 || q.ask <= q.bid) return;
   PushTick(q);
   Manage(q);

   double imb, eff, move, accel, score;
   int dir;
   if(!TickFeatures(imb, eff, move, accel, score, dir)) return;

   MqlDateTime dt; TimeToStruct(TimeCurrent(), dt); dt.hour = dt.min = dt.sec = 0;
   datetime today = StructToTime(dt);
   if(today != day_start) { day_start = today; day_equity = virt_eq; halted = false; loss_streak = 0; }
   if(virt_eq > peak_equity) peak_equity = virt_eq;
   if(virt_eq <= day_equity * (1.0 - InpDailyLossLimitPercent / 100.0)) halted = true;
   if(peak_equity > 0 && virt_eq <= peak_equity * (1.0 - InpPeakDrawdownLimitPct / 100.0)) halted = true;

   string gate = "";
   if(MathAbs(imb) < InpMinImbalance || eff < InpMinEfficiency || MathAbs(move) < InpMinImpulsePoints || dir * move <= 0)
      return;                                        // not a candidate at all
   if(score < InpMinSignalScore)                 gate = "score";
   else if(halted || TimeCurrent() < cd_until)    gate = "halt";
   else if(SpreadPts() > InpMaxSpreadPoints)      gate = "spread";
   else
   {
      long now = (long)TimeCurrent() * 1000;
      int used = 0; double lots_open = 0;
      for(int i = 0; i < 2; i++) { if(slots[i].open) { used++; lots_open += slots[i].lots; } }
      double vmin = SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN);
      double lots = NVolume(vmin);
      double entry = (dir > 0 ? q.ask : q.bid);
      double sl = NPrice(dir > 0 ? entry - InpStopPoints * point_size : entry + InpStopPoints * point_size);
      double p = 0, risk = 0;
      if(ProfitCalc(dir > 0 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, sym, lots, entry, sl, p)) risk = MathMax(0.0, -p);

      if(now - last_entry_ms < InpSignalCooldownMs)      gate = "cooldown";
      else if(used >= InpMaxPositions)                   gate = "slots";
      else if(lots_open + lots > InpMaxAggregateLots + 1e-9) gate = "slots";
      else if(risk > virt_eq * InpRiskBudgetPercent / 100.0) gate = "budget";
   }

   if(gate == "" )
   {
      for(int i = 0; i < 2; i++) if(!slots[i].open) { OpenAt(i, q, dir, score, 0, ""); return; }
      gate = "slots";
   }
   if(slots[2].open) return;
   OpenAt(2, q, dir, score, 1, gate);
}

void OpenAt(int i, MqlTick &q, int dir, double score, int cls, string gate)
{
   double vmin = SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN);
   double lots = NVolume(vmin);
   if(lots <= 0) return;
   ENUM_ORDER_TYPE type = (dir > 0 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL);
   double entry = (dir > 0 ? q.ask : q.bid);
   double tp = TargetPrice(type, entry, lots, InpMinNetTargetUSD);
   if(tp <= 0) return;
   slots[i].open = true; slots[i].dir = dir; slots[i].lots = lots; slots[i].entry = entry;
   slots[i].sl = NPrice(dir > 0 ? entry - InpStopPoints * point_size : entry + InpStopPoints * point_size);
   slots[i].tp = tp; slots[i].opened = TimeCurrent(); slots[i].be_done = false;
   slots[i].cls = cls; slots[i].gate = gate; slots[i].score = score; slots[i].sig_time = TimeCurrent();
   if(cls == 0) last_entry_ms = (long)TimeCurrent() * 1000;
}
