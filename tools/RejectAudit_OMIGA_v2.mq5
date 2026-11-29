//+------------------------------------------------------------------+
//|                                    RejectAudit_OMIGA_v2.mq5      |
//|  DIAGNOSTIC SHADOW of XTRD_OMIGA_HFT_v2.00 — sends no orders.     |
//|  Replays the EA's own decision stack tick by tick: builds the     |
//|  same 5-strategy opportunity, applies the same gates in the same  |
//|  order, and whenever a signal is NOT traded it records the gate   |
//|  plus the hypothetical result of the trade the EA refused         |
//|  (entry at market, SL 80 pts, TP from the same net-target maths,  |
//|  break-even at +0.15 USD to +3 pts, 180 s time exit).              |
//|  Output: Common\Files\reject_audit_omiga.csv                      |
//+------------------------------------------------------------------+
#property version "1.00"
#property strict

input string InpTradeSymbol           = "GBPJPY.m";
input bool   InpEnableTrading         = true;
input double InpMinimumScore          = 58.0;
input double InpMinimumNetEdgeUSD     = 0.03;
input int    InpDecisionCooldownMs    = 350;
input int    InpSameSideCooldownMs    = 500;
input int    InpMinTicks              = 12;
input int    InpFastLookbackTicks     = 6;
input int    InpSlowLookbackTicks     = 24;
input double InpMaxSpreadPoints       = 35.0;
input double InpEstimatedRoundTurnUSD = 0.16;
input double InpCostReferenceLots     = 0.01;
input double InpSlippageReserveUSD    = 0.03;
input double InpMinNetTargetUSD       = 0.30;
input double InpMaxNetTargetUSD       = 1.00;
input double InpStopPoints            = 80.0;
input int    InpMaxHoldingSeconds     = 180;
input double InpBreakEvenTriggerUSD   = 0.15;
input double InpBreakEvenOffsetPoints = 3.0;
input double InpRiskBudgetPercent     = 10.0;
input double InpDailyLossLimitPercent = 50.0;
input double InpPeakDrawdownLimitPct  = 85.0;
input int    InpMaxPositions          = 3;
input double InpMaxLotsPerPosition    = 0.01;
input double InpMaxAggregateLots      = 0.03;

#define TICK_CAP 2048

struct TickPoint { double bid, ask, mid; long time_msc; };
struct Opportunity
{
   int strategy;
   int direction;
   double score;
   double target_net_usd;
   double expected_net_usd;
};

struct Shadow
{
   bool     open;
   int      dir;
   double   lots;
   double   entry;
   double   sl;
   double   tp;
   datetime opened;
   bool     be_done;
   int      cls;        // 0 taken, 1 rejected
   string   gate;
   int      strat;
   double   score;
   datetime sig_time;
};

TickPoint g_ticks[TICK_CAP];
int g_head = 0, g_count = 0;
string g_symbol = "";
double g_point = 0, g_tick_size = 0;
int g_digits = 0;
double g_spread_ema = 0;
long g_last_decision_msc = 0, g_last_buy_msc = 0, g_last_sell_msc = 0;
datetime g_cooldown_until = 0;
double g_day_start_equity = 0, g_peak_equity = 0;
datetime g_day_start = 0;
bool g_halted = false;

Shadow slots[4];        // 0..2 = EA positions, 3 = scoring slot
int    fh = INVALID_HANDLE;

int nTaken = 0, nTakenW = 0;
int nScore = 0, nScoreW = 0;      // no offer reached MinScore / MinEdge
int nSpread = 0, nSpreadW = 0;
int nCooldown = 0, nCooldownW = 0;
int nBudget = 0, nBudgetW = 0;    // min lot risk > budget  (what blocks a $10 account)
int nHalt = 0, nHaltW = 0;
int nSlots = 0, nSlotsW = 0;
double netTaken = 0, netRejected = 0;

//+------------------------------------------------------------------+
double Clamp(double v, double lo, double hi) { return (v < lo ? lo : (v > hi ? hi : v)); }

double NormalizePrice(double p)
{
   if(g_tick_size > 0) p = MathRound(p / g_tick_size) * g_tick_size;
   return NormalizeDouble(p, g_digits);
}
double NormalizeVolumeDown(double v)
{
   double vmin = SymbolInfoDouble(g_symbol, SYMBOL_VOLUME_MIN);
   double vmax = SymbolInfoDouble(g_symbol, SYMBOL_VOLUME_MAX);
   double step = SymbolInfoDouble(g_symbol, SYMBOL_VOLUME_STEP);
   if(vmin <= 0 || vmax <= 0 || step <= 0 || v + 1e-10 < vmin) return 0.0;
   v = MathMin(v, MathMin(vmax, InpMaxLotsPerPosition));
   v = MathFloor(v / step + 1e-9) * step;
   int vd = 2;
   if(step < 0.01) vd = 3;
   return NormalizeDouble(v, vd);
}
double SpreadPoints()
{
   MqlTick q;
   if(!SymbolInfoTick(g_symbol, q) || g_point <= 0) return 1e9;
   return (q.ask - q.bid) / g_point;
}
double EstimateCosts(double lots)
{
   double scale = lots / MathMax(0.000001, InpCostReferenceLots);
   return (InpEstimatedRoundTurnUSD + InpSlippageReserveUSD) * scale;
}
double TargetPrice(ENUM_ORDER_TYPE type, double entry, double lots, double net_target)
{
   double required = net_target + EstimateCosts(lots);
   double lo = 0.0, hi = g_point * 10000.0;
   for(int i = 0; i < 48; i++)
   {
      double d = (lo + hi) * 0.5;
      double close = (type == ORDER_TYPE_BUY ? entry + d : entry - d);
      double p = 0;
      if(!OrderCalcProfit(type, g_symbol, lots, entry, close, p)) return 0;
      if(p < required) lo = d; else hi = d;
   }
   return NormalizePrice(type == ORDER_TYPE_BUY ? entry + hi : entry - hi);
}
void AddTick(MqlTick &q)
{
   g_ticks[g_head].bid = q.bid; g_ticks[g_head].ask = q.ask;
   g_ticks[g_head].mid = (q.bid + q.ask) * 0.5; g_ticks[g_head].time_msc = q.time_msc;
   g_head = (g_head + 1) % TICK_CAP;
   if(g_count < TICK_CAP) g_count++;
   double sp = (q.ask - q.bid) / g_point;
   g_spread_ema = (g_spread_ema <= 0 ? sp : 0.08 * sp + 0.92 * g_spread_ema);
}
TickPoint Ago(int n) { return g_ticks[(g_head - 1 - n + TICK_CAP * 2) % TICK_CAP]; }

bool Features(double &velocity, double &accel, double &eff, double &imbalance, double &range_pts, double &tick_rate)
{
   velocity = accel = eff = imbalance = range_pts = tick_rate = 0;
   if(g_count < InpMinTicks || g_point <= 0) return false;
   int fi = MathMin(g_count - 1, MathMax(2, InpFastLookbackTicks));
   int si = MathMin(g_count - 1, MathMax(fi + 1, InpSlowLookbackTicks));
   TickPoint now = Ago(0), fast = Ago(fi), slow = Ago(si);
   long fast_ms = MathMax(1, (int)(now.time_msc - fast.time_msc));
   long slow_ms = MathMax(1, (int)(now.time_msc - slow.time_msc));
   velocity = ((now.mid - fast.mid) / g_point) / (fast_ms / 1000.0);
   double slow_v = ((now.mid - slow.mid) / g_point) / (slow_ms / 1000.0);
   accel = velocity - slow_v;
   double path = 0, up = 0, down = 0;
   int samples = MathMin(si, 32);
   for(int i = 0; i < samples; i++)
   {
      double d = Ago(i).mid - Ago(i + 1).mid;
      path += MathAbs(d);
      if(d > 0) up += d; else down += -d;
   }
   eff = (path > 0 ? MathAbs(now.mid - slow.mid) / path : 0);
   imbalance = (up + down > 0 ? (up - down) / (up + down) : 0);
   range_pts = path / g_point;
   tick_rate = samples / (slow_ms / 1000.0);
   return true;
}
double EstimateGrossUSD(double lots, double velocity, double target_seconds)
{
   double move_points = MathAbs(velocity) * target_seconds * 0.20;
   move_points = Clamp(move_points, 2.0, InpStopPoints * 0.75);
   double close = SymbolInfoDouble(g_symbol, SYMBOL_BID);
   double p = 0;
   if(!OrderCalcProfit(ORDER_TYPE_BUY, g_symbol, lots, close, close + move_points * g_point, p)) return 0;
   return MathMax(0.0, p);
}
void Offer(Opportunity &best, bool &has, int id, int dir, double score, double gross, double lots)
{
   if(dir == 0 || score < InpMinimumScore) return;
   double net = gross - EstimateCosts(lots);
   if(net < InpMinimumNetEdgeUSD) return;
   if(score > best.score || !has)
   {
      best.strategy = id; best.direction = dir; best.score = score;
      best.expected_net_usd = net;
      best.target_net_usd = Clamp(net, InpMinNetTargetUSD, InpMaxNetTargetUSD);
      has = true;
   }
}
int g_reason = 0;   // 0 signal, 1 spread, 2 score/edge, 3 not enough ticks

bool SelectOpportunity(Opportunity &best)
{
   bool has = false; best.score = -1; g_reason = 3;
   double v, a, e, imb, rng, rate;
   if(!Features(v, a, e, imb, rng, rate)) return false;
   double sp = SpreadPoints();
   if(sp > InpMaxSpreadPoints || (g_spread_ema > 0 && sp > g_spread_ema * 2.5)) { g_reason = 1; return false; }
   int dir = (v >= 0 ? 1 : -1);
   double absV = MathAbs(v);
   double minlot = SymbolInfoDouble(g_symbol, SYMBOL_VOLUME_MIN);
   if(minlot <= 0) return false;

   double score = 42 + MathMin(30, absV * 0.8) + e * 12 + MathAbs(imb) * 8;
   Offer(best, has, 0, dir, score, 0.10 + MathMin(1.2, absV * 0.003), minlot);
   if(rng > 0)
   {
      double s2 = 40 + MathMin(22, rng * 0.35) + (1.0 - e) * 12;
      Offer(best, has, 1, (imb > 0 ? -1 : 1), s2, 0.12 + MathMin(0.8, rng * 0.006), minlot);
   }
   if(e > 0.25 && MathAbs(a) > 0.01)
   {
      double s3 = 43 + e * 18 + MathMin(18, MathAbs(a) * 0.5);
      Offer(best, has, 2, (v > 0 ? 1 : -1), s3, 0.15 + MathMin(0.8, absV * 0.002), minlot);
   }
   if(absV > 0)
   {
      double s4 = 40 + MathMin(25, absV * 0.65) + MathMin(15, MathAbs(a) * 0.3);
      Offer(best, has, 3, dir, s4, 0.15 + MathMin(1.0, absV * 0.0025), minlot);
   }
   if(e < 0.45 && rng > 2)
   {
      double s5 = 45 + (1.0 - e) * 20 + MathMin(10, rng * 0.15);
      Offer(best, has, 4, -dir, s5, 0.12 + MathMin(0.7, rng * 0.004), minlot);
   }
   g_reason = (has ? 0 : 2);
   return has;
}

//+------------------------------------------------------------------+
void CloseShadow(int idx, double px)
{
   Shadow s = slots[idx];
   double prof = 0;
   ENUM_ORDER_TYPE ot = (s.dir > 0 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL);
   if(!OrderCalcProfit(ot, g_symbol, s.lots, s.entry, px, prof)) prof = 0;
   bool win = (prof > 0);
   if(s.cls == 0) { nTaken++; if(win) nTakenW++; netTaken += prof; }
   else
   {
      netRejected += prof;
      if(s.gate == "score")  { nScore++;  if(win) nScoreW++; }
      else if(s.gate == "spread") { nSpread++; if(win) nSpreadW++; }
      else if(s.gate == "cooldown") { nCooldown++; if(win) nCooldownW++; }
      else if(s.gate == "budget") { nBudget++; if(win) nBudgetW++; }
      else if(s.gate == "halt") { nHalt++; if(win) nHaltW++; }
      else { nSlots++; if(win) nSlotsW++; }
   }
   if(fh != INVALID_HANDLE)
      FileWrite(fh, TimeToString(s.sig_time, TIME_DATE | TIME_SECONDS),
                (s.dir > 0 ? "BUY" : "SELL"), IntegerToString(s.strat),
                DoubleToString(s.score, 1),
                (s.cls == 0 ? "taken" : "rejected"), s.gate,
                (win ? "WIN" : "LOSS"), DoubleToString(prof, 2));
   slots[idx].open = false;
}

void ManageShadows(MqlTick &q)
{
   for(int i = 0; i < 3; i++)
   {
      if(!slots[i].open) continue;
      double px = (slots[i].dir > 0 ? q.bid : q.ask);
      double prof = 0;
      ENUM_ORDER_TYPE ot = (slots[i].dir > 0 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL);
      OrderCalcProfit(ot, g_symbol, slots[i].lots, slots[i].entry, px, prof);

      if(slots[i].dir > 0 && (px <= slots[i].sl || px >= slots[i].tp)) { CloseShadow(i, px); continue; }
      if(slots[i].dir < 0 && (px >= slots[i].sl || px <= slots[i].tp)) { CloseShadow(i, px); continue; }
      if(prof >= InpMinNetTargetUSD) { CloseShadow(i, px); continue; }
      if((int)(TimeCurrent() - slots[i].opened) >= InpMaxHoldingSeconds) { CloseShadow(i, px); continue; }
      if(!slots[i].be_done && prof >= InpBreakEvenTriggerUSD)
      {
         double be = (slots[i].dir > 0 ? slots[i].entry + InpBreakEvenOffsetPoints * g_point
                                      : slots[i].entry - InpBreakEvenOffsetPoints * g_point);
         be = NormalizePrice(be);
         bool improve = (slots[i].dir > 0 ? be > slots[i].sl : be < slots[i].sl);
         if(improve) { slots[i].sl = be; slots[i].be_done = true; }
      }
   }
}

//+------------------------------------------------------------------+
int OnInit()
{
   g_symbol = InpTradeSymbol;
   if(!SymbolSelect(g_symbol, true)) return INIT_FAILED;
   g_point = SymbolInfoDouble(g_symbol, SYMBOL_POINT);
   g_tick_size = SymbolInfoDouble(g_symbol, SYMBOL_TRADE_TICK_SIZE);
   g_digits = (int)SymbolInfoInteger(g_symbol, SYMBOL_DIGITS);
   if(g_point <= 0 || g_tick_size <= 0) return INIT_FAILED;

   for(int i = 0; i < 4; i++) slots[i].open = false;
   g_day_start_equity = AccountInfoDouble(ACCOUNT_EQUITY);
   g_peak_equity = g_day_start_equity;
   MqlDateTime dt; TimeToStruct(TimeCurrent(), dt); dt.hour = dt.min = dt.sec = 0;
   g_day_start = StructToTime(dt);

   fh = FileOpen("reject_audit_omiga.csv", FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
   if(fh == INVALID_HANDLE) return INIT_FAILED;
   FileWrite(fh, "time", "dir", "strategy", "score", "class", "gate", "outcome", "usd");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(fh != INVALID_HANDLE) FileClose(fh);
   PrintFormat("AUDIT taken=%d win=%d net=%.2f | rejected: score=%d/%d spread=%d/%d cooldown=%d/%d "
               "budget=%d/%d halt=%d/%d slots=%d/%d | rejected_net=%.2f",
               nTaken, nTakenW, netTaken, nScoreW, nScore, nSpreadW, nSpread, nCooldownW, nCooldown,
               nBudgetW, nBudget, nHaltW, nHalt, nSlotsW, nSlots, netRejected);
}

void OnTick()
{
   MqlTick q;
   if(!SymbolInfoTick(g_symbol, q) || q.bid <= 0 || q.ask <= q.bid) return;
   AddTick(q);

   MqlDateTime dt; TimeToStruct(TimeCurrent(), dt);
   dt.hour = dt.min = dt.sec = 0;
   datetime today = StructToTime(dt);
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   if(g_day_start != today) { g_day_start = today; g_day_start_equity = eq; g_halted = false; }
   if(eq > g_peak_equity) g_peak_equity = eq;
   if(eq <= g_day_start_equity * (1.0 - InpDailyLossLimitPercent / 100.0)) g_halted = true;
   if(g_peak_equity > 0 && eq <= g_peak_equity * (1.0 - InpPeakDrawdownLimitPct / 100.0)) g_halted = true;

   ManageShadows(q);

   Opportunity op;
   bool hasOp = SelectOpportunity(op);
   if(!hasOp)
   {
      if(g_reason == 1 || g_reason == 2)
      {
         if(slots[3].open) return;
         double sp2 = SpreadPoints();
         int dir2 = 1;
         double vv, aa, ee, ii, rr, tt;
         if(Features(vv, aa, ee, ii, rr, tt)) dir2 = (vv >= 0 ? 1 : -1);
         double px0 = (dir2 > 0 ? q.ask : q.bid);
         double sl0 = NormalizePrice(dir2 > 0 ? px0 - InpStopPoints * g_point : px0 + InpStopPoints * g_point);
         double lot0 = NormalizeVolumeDown(SymbolInfoDouble(g_symbol, SYMBOL_VOLUME_MIN));
         double tp0 = TargetPrice(dir2 > 0 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, px0, lot0, InpMinNetTargetUSD);
         if(tp0 <= 0) return;
         slots[3].open = true; slots[3].dir = dir2; slots[3].lots = lot0;
         slots[3].entry = px0; slots[3].sl = sl0; slots[3].tp = tp0;
         slots[3].opened = TimeCurrent(); slots[3].be_done = false;
         slots[3].cls = 1; slots[3].gate = (g_reason == 1 ? "spread" : "score");
         slots[3].strat = -1; slots[3].score = 0; slots[3].sig_time = TimeCurrent();
      }
      return;
   }

   long now = (long)TimeCurrent() * 1000;
   int used = 0;
   for(int i = 0; i < 3; i++) if(slots[i].open) used++;

   ENUM_ORDER_TYPE type = (op.direction > 0 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL);
   double entry = (op.direction > 0 ? q.ask : q.bid);
   double sl = NormalizePrice(op.direction > 0 ? entry - InpStopPoints * g_point : entry + InpStopPoints * g_point);

   double vmin = SymbolInfoDouble(g_symbol, SYMBOL_VOLUME_MIN);
   double p = 0;
   double min_risk = 0;
   if(OrderCalcProfit(type, g_symbol, vmin, entry, sl, p)) min_risk = MathMax(0.0, -p);
   double budget = eq * InpRiskBudgetPercent / 100.0;

   string gate = "";
   if(used >= InpMaxPositions)             gate = "slots";
   else if(g_halted)                       gate = "halt";
   else if(now - g_last_decision_msc < InpDecisionCooldownMs) gate = "cooldown";
   else if(op.direction > 0 && now - g_last_buy_msc < InpSameSideCooldownMs) gate = "cooldown";
   else if(op.direction < 0 && now - g_last_sell_msc < InpSameSideCooldownMs) gate = "cooldown";
   else if(min_risk > budget)              gate = "budget";
   else if(!InpEnableTrading)              gate = "disabled";

   double lots = (gate == "" || gate == "disabled") ? NormalizeVolumeDown(MathMin(vmin, InpMaxLotsPerPosition)) : vmin;
   if(gate == "budget") lots = NormalizeVolumeDown(MathMin(vmin, InpMaxLotsPerPosition));
   if(gate != "slots" && gate != "halt" && gate != "cooldown" && gate != "budget" && gate != "disabled")
      if(used >= InpMaxPositions) gate = "slots";

   double tp = TargetPrice(type, entry, lots, Clamp(op.target_net_usd, InpMinNetTargetUSD, InpMaxNetTargetUSD));
   if(tp <= 0) gate = "score";

   int idx = (gate == "") ? -1 : 3;      // free slot for taken, index 3 for scoring
   if(gate == "")
   {
      for(int i = 0; i < 3; i++) { if(!slots[i].open) { idx = i; break; } }
      if(idx < 0) { gate = "slots"; idx = 3; }
   }

   int cls = (gate == "" ? 0 : 1);
   if(cls == 1 && idx != 3) idx = 3;
   if(slots[idx].open) return;           // scoring slot busy: signal already being evaluated

   slots[idx].open = true; slots[idx].dir = op.direction; slots[idx].lots = lots;
   slots[idx].entry = entry; slots[idx].sl = sl; slots[idx].tp = tp;
   slots[idx].opened = TimeCurrent(); slots[idx].be_done = false;
   slots[idx].cls = cls; slots[idx].gate = gate; slots[idx].strat = op.strategy;
   slots[idx].score = op.score; slots[idx].sig_time = TimeCurrent();

   if(cls == 0) { g_last_decision_msc = now; if(op.direction > 0) g_last_buy_msc = now; else g_last_sell_msc = now; }
}
