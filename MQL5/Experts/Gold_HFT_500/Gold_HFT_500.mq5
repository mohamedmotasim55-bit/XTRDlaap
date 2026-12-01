//+------------------------------------------------------------------+
//|                                              Gold_HFT_500.mq5    |
//|  Main expert. Wires RiskGuard.mqh and TickEngine.mqh together.    |
//|                                                                   |
//|  Flow of one tick:                                                 |
//|    TickEngine.Update() -> flat-before-unsafe -> time/spread/daily  |
//|    guards -> trailing -> slot and cooldown -> signal -> order.     |
//+------------------------------------------------------------------+
#property version   "1.00"
#property strict
#property description "Gold HFT 500: tick impulse and exhaustion scalper with risk guard."

#include <Trade/Trade.mqh>
#include "RiskGuard.mqh"
#include "TickEngine.mqh"

//--- 01 execution
input int    InpMaxSpreadPoints     = 28;      // Max allowed spread, points
input double InpBaseLot             = 0.01;    // Base lot (fixed when InpUseFixedLot)
input bool   InpUseFixedLot         = true;    // Use InpBaseLot instead of equity scaling
input double InpTakeProfitPoints    = 320.0;    // Take profit, points
input double InpStopLossPoints      = 160.0;   // Initial stop loss, points
input double InpTrailingStartPoints = 130.0;   // Trailing starts, points (0 = off)
input double InpTrailingDistancePoints = 50.0;  // Trailing stop distance behind price, points
input double InpTrailingStepPoints  = 3.0;     // Minimum trailing move, points
input int    InpMaxConcurrentTrades = 6;       // Open positions cap
input int    InpCooldownMs          = 200;     // Milliseconds between entries
input int    InpLossCooldownMs      = 1000;    // Milliseconds after a losing trade
input int    InpLossClusterPauseSec = 30;      // Pause after two consecutive losses, seconds
input bool   InpBuyOnly             = false;   // Long side only
input int    InpMaxHoldSeconds      = 3600;    // Safety time stop, seconds (0 = off)
input double InpBreakevenTriggerPts = 60.0;    // Profit that arms the breakeven lock, points
input double InpBreakevenPlusPts    = 15.0;    // Locked profit once armed, points
input double InpBreakoutOffsetPts   = 5.0;     // Break of the live M1 extreme, points
input double InpMinBarRangePts      = 120.0;   // Minimum live M1 range, points
input double InpMinEmaGapPts        = 60.0;    // Minimum EMA14/EMA50 gap, points
input int    InpMaxPyramidLayers    = 5;       // Extra layers while a wave runs
input double InpPyramidStartPts     = 60.0;    // Profit that allows the first layer, points
input double InpPyramidStepPts      = 30.0;    // Profit step between layers, points

//--- 02 daily goals
input int    InpTargetDailyWins     = 600;     // Daily winning trades target
input double InpDailyProfitTarget   = 60.0;    // Daily profit target, account currency
input double InpMaxDrawdownPct      = 50.0;    // Daily equity drawdown halt, percent

//--- 04 tick engine (optimizable)
input int    InpPullbackPoints      = 18;      // Pullback depth before entry, points (12..30)
input int    InpImpulseMs           = 2500;    // Impulse window, milliseconds (500..4000)
input int    InpFastEmaTicks        = 30;      // Fast tick EMA period (10..60)
input int    InpSlowEmaTicks        = 100;     // Slow tick EMA period (50..200)
input bool   InpReverseOnSignal     = false;   // Fade the micro spike instead of chasing

//--- 03 identity
input ulong  InpMagicNumber         = 500777;  // Magic number
input int    InpDeviationPoints     = 10;      // Max slippage, points

//--- globals
#define STRAT_COUNT 3

ulong      g_magic[STRAT_COUNT];
int        g_stratEntries[STRAT_COUNT];
int        g_stratWins[STRAT_COUNT];
double     g_stratNet[STRAT_COUNT];

int StratIndex(const ulong magic)
{
   for(int i = 0; i < STRAT_COUNT; i++)
      if(magic == g_magic[i]) return i;
   return -1;
}

bool IsOurMagic(const ulong magic) { return StratIndex(magic) >= 0; }

CTrade     g_trade;
CTickEngine g_engine(_Symbol);

double  g_point   = 0.0;
int     g_digits  = 0;
int     g_dayWins = 0;
datetime g_dayStart = 0;
long    g_lastEntryMs = 0;
datetime g_firstTick = 0;
datetime g_lastTick  = 0;
int     g_entries = 0;

//+------------------------------------------------------------------+
datetime DayStartOf(const datetime t)
{
   MqlDateTime dt;
   TimeToStruct(t, dt);
   return t - (datetime)(dt.hour * 3600 + dt.min * 60 + dt.sec);
}

int CountOurPositions()
{
   int n = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(!IsOurMagic((ulong)PositionGetInteger(POSITION_MAGIC))) continue;
      n++;
   }
   return n;
}

//+------------------------------------------------------------------+
//| Pacing: a loss pauses entries for InpLossCooldownMs so the EA does |
//| not re-enter the same chop, a win resumes after InpCooldownMs.     |
//+------------------------------------------------------------------+
bool EntryCooldownOk(const datetime now)
{
   if(now <= 0) return false;
   datetime from = now - 3600;
   if(!HistorySelect(from, now)) return true;

   datetime lastClose = 0;
   double   lastNet   = 0.0;
   for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
   {
      ulong deal = HistoryDealGetTicket(i);
      if(deal == 0) continue;
      if((ulong)HistoryDealGetInteger(deal, DEAL_MAGIC) != InpMagicNumber) continue;
      if(HistoryDealGetString(deal, DEAL_SYMBOL) != _Symbol) continue;
      long entry = HistoryDealGetInteger(deal, DEAL_ENTRY);
      if(entry != DEAL_ENTRY_OUT && entry != DEAL_ENTRY_OUT_BY) continue;

      lastClose = (datetime)HistoryDealGetInteger(deal, DEAL_TIME);
      lastNet   = HistoryDealGetDouble(deal, DEAL_PROFIT)
                + HistoryDealGetDouble(deal, DEAL_SWAP)
                + HistoryDealGetDouble(deal, DEAL_COMMISSION);
      break;
   }
   if(lastClose == 0) return true;

   long waitMs = (long)(lastNet < 0.0 ? InpLossCooldownMs : InpCooldownMs);
   return ((long)(now - lastClose) * 1000 >= waitMs);
}

//+------------------------------------------------------------------+
int OnInit()
{
   g_point  = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   g_digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   if(g_point <= 0.0) return INIT_FAILED;

   for(int i = 0; i < STRAT_COUNT; i++)
   {
      g_magic[i]        = InpMagicNumber + (ulong)i;
      g_stratEntries[i] = 0;
      g_stratWins[i]    = 0;
      g_stratNet[i]     = 0.0;
   }
   g_trade.SetExpertMagicNumber(g_magic[0]);
   g_trade.SetDeviationInPoints(InpDeviationPoints);
   g_trade.SetTypeFillingBySymbol(_Symbol);
   g_trade.SetAsyncMode(false);

   g_riskGuard.SetSymbol(_Symbol);
   g_riskGuard.SetMagic(InpMagicNumber);
   g_engine.SetSymbol(_Symbol);
   g_engine.SetCooldownMs(0);          // the EA owns the entry cooldown
   g_engine.SetPullback((double)InpPullbackPoints);
   g_engine.SetImpulse((double)InpPullbackPoints, InpImpulseMs);
   g_engine.SetBarEngine(InpBreakoutOffsetPts, InpMinBarRangePts, InpMinEmaGapPts);
   g_engine.SetBarEntries(2, 10);
   g_engine.SetEmaPeriods(InpFastEmaTicks, InpSlowEmaTicks);
   g_engine.SetReverse(InpReverseOnSignal);

   g_dayStart = DayStartOf(TimeTradeServer());
   PrintFormat("Gold_HFT_500 init: symbol=%s point=%.5f spread=%d tp=%.0f sl=%.0f trailStart=%.0f dist=%.0f "
               "slots=%d cooldown=%dms lossCooldown=%dms targetWins=%d targetProfit=%.2f maxDD=%.0f%% magic=%I64u",
               _Symbol, g_point, InpMaxSpreadPoints, InpTakeProfitPoints, InpStopLossPoints,
               InpTrailingStartPoints, InpTrailingDistancePoints, InpMaxConcurrentTrades,
               InpCooldownMs, InpLossCooldownMs, InpTargetDailyWins, InpDailyProfitTarget, InpMaxDrawdownPct,
               InpMagicNumber);
   PrintFormat("broker stops level=%d points, freeze=%d points",
               (int)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL),
               (int)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL));
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   g_engine.ReleaseIndicators();
   for(int i = 0; i < STRAT_COUNT; i++)
      PrintFormat("STRAT_STATS S%d entries=%d wins=%d net=%.2f",
                  i + 1, g_stratEntries[i], g_stratWins[i], g_stratNet[i]);
   PrintFormat("Gold_HFT_500 stop: reason=%d entries=%d dayWins=%d dayProfit=%.2f equity=%.2f",
               reason, g_entries, g_dayWins, g_riskGuard.DayProfit(),
               AccountInfoDouble(ACCOUNT_EQUITY));
}

//+------------------------------------------------------------------+
//| Trailing: break-even plus once the spread is covered, then a      |
//| stop that follows price and only moves forward by a full step.    |
//+------------------------------------------------------------------+//+------------------------------------------------------------------+
//| Trailing: once the trade is InpTrailingStartPoints in profit the   |
//| stop follows InpTrailingDistancePoints behind price, stepping up   |
//| only when the improvement exceeds InpTrailingStepPoints.           |
//+------------------------------------------------------------------+
void ManageTrailing()
{
   if(InpTrailingStartPoints <= 0.0) return;

   MqlTick q;
   if(!SymbolInfoTick(_Symbol, q)) return;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(!IsOurMagic((ulong)PositionGetInteger(POSITION_MAGIC))) continue;

      int    type  = (int)PositionGetInteger(POSITION_TYPE);
      double open  = PositionGetDouble(POSITION_PRICE_OPEN);
      double sl    = PositionGetDouble(POSITION_SL);
      double tp    = PositionGetDouble(POSITION_TP);
      bool   isBuy = (type == POSITION_TYPE_BUY);
      double profitPts = (isBuy ? (q.bid - open) : (open - q.ask)) / g_point;

      if(profitPts < InpTrailingStartPoints) continue;

      double target;
      if(isBuy)
      {
         target = q.bid - InpTrailingDistancePoints * g_point;
         if(target <= open) continue;                        // never trail under entry
         if(target <= sl) continue;
         if(sl > 0.0 && target - sl < InpTrailingStepPoints * g_point) continue;
         target = NormalizeDouble(target, g_digits);
      }
      else
      {
         target = q.ask + InpTrailingDistancePoints * g_point;
         if(target >= open) continue;
         if(sl > 0.0 && target >= sl) continue;
         if(sl > 0.0 && sl - target < InpTrailingStepPoints * g_point) continue;
         target = NormalizeDouble(target, g_digits);
      }

      g_trade.PositionModify(ticket, target, tp);
   }
}

bool OpenTrade(const int signal);

//+------------------------------------------------------------------+
//| Wave pyramiding: while a formula trade runs in profit, add layers  |
//| of the same size every InpPyramidStepPts, up to the layer cap.     |
//+------------------------------------------------------------------+
void ManagePyramiding()
{
   if(InpMaxPyramidLayers <= 0) return;
   if(CountOurPositions() >= InpMaxConcurrentTrades) return;

   MqlTick q;
   if(!SymbolInfoTick(_Symbol, q)) return;

   int    buys = 0, sells = 0;
   double bestBuy = -1e9, bestSell = -1e9;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(!IsOurMagic((ulong)PositionGetInteger(POSITION_MAGIC))) continue;

      bool   isBuy = ((int)PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
      double open  = PositionGetDouble(POSITION_PRICE_OPEN);
      double pts   = (isBuy ? (q.bid - open) : (open - q.ask)) / g_point;
      if(isBuy) { buys++;  if(pts > bestBuy)  bestBuy = pts; }
      else      { sells++; if(pts > bestSell) bestSell = pts; }
   }

   if(buys > 0 && buys < 1 + InpMaxPyramidLayers &&
      bestBuy >= InpPyramidStartPts + InpPyramidStepPts * (buys - 1))
   {
      if(OpenTrade(1))
         PrintFormat("PYRAMID buy layer=%d bestProfit=%.1f", buys, bestBuy);
      return;
   }

   if(sells > 0 && sells < 1 + InpMaxPyramidLayers &&
      bestSell >= InpPyramidStartPts + InpPyramidStepPts * (sells - 1))
   {
      if(OpenTrade(-1))
         PrintFormat("PYRAMID sell layer=%d bestProfit=%.1f", sells, bestSell);
   }
}

//+------------------------------------------------------------------+
//| Breakeven lock: once a trade is InpBreakevenTriggerPts in profit   |
//| the stop moves to entry + InpBreakevenPlusPts, so the run to the    |
//| 70 point target can no longer turn into a loss.                     |
//+------------------------------------------------------------------+
void ManageBreakeven()
{
   if(InpBreakevenTriggerPts <= 0.0) return;

   MqlTick q;
   if(!SymbolInfoTick(_Symbol, q)) return;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(!IsOurMagic((ulong)PositionGetInteger(POSITION_MAGIC))) continue;

      int    type  = (int)PositionGetInteger(POSITION_TYPE);
      double open  = PositionGetDouble(POSITION_PRICE_OPEN);
      double sl    = PositionGetDouble(POSITION_SL);
      double tp    = PositionGetDouble(POSITION_TP);
      bool   isBuy = (type == POSITION_TYPE_BUY);
      double profitPts = (isBuy ? (q.bid - open) : (open - q.ask)) / g_point;

      if(profitPts < InpBreakevenTriggerPts) continue;

      double target = NormalizeDouble(isBuy ? open + InpBreakevenPlusPts * g_point
                                            : open - InpBreakevenPlusPts * g_point, g_digits);
      if(isBuy)
      {
         if(sl >= target) continue;
      }
      else
      {
         if(sl > 0.0 && sl <= target) continue;
      }
      g_trade.PositionModify(ticket, target, tp);
   }
}

//+------------------------------------------------------------------+
//| Replicates the 30 s timeout of the tick miner: any position that   |
//| has been open for InpMaxHoldSeconds is closed at market.           |
//+------------------------------------------------------------------+
void CloseStalePositions()
{
   if(InpMaxHoldSeconds <= 0) return;
   datetime now = TimeCurrent();

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(!IsOurMagic((ulong)PositionGetInteger(POSITION_MAGIC))) continue;

      datetime opened = (datetime)PositionGetInteger(POSITION_TIME);
      if(now - opened < (long)InpMaxHoldSeconds) continue;

      if(!g_trade.PositionClose(ticket))
         PrintFormat("TIMESTOP close failed ticket=%I64u retcode=%d", ticket, g_trade.ResultRetcode());
   }
}

//+------------------------------------------------------------------+
bool OpenTrade(const int signal)
{
   if(signal != 1 && signal != -1) return false;
   if(CountOurPositions() >= InpMaxConcurrentTrades) return false;

   double lot = (InpUseFixedLot ? InpBaseLot : CalculateDynamicLot(100.0, InpBaseLot));
   if(lot <= 0.0) return false;

   MqlTick q;
   if(!SymbolInfoTick(_Symbol, q)) return false;

   double price = (signal > 0 ? q.ask : q.bid);

   //--- a stop inside the spread is rejected as 10016 invalid stops, so the
   //--- distance must clear the current spread plus the broker stops level
   double stopsLevel = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   double spreadPts  = (q.ask - q.bid) / g_point;
   double minDist    = spreadPts + stopsLevel + 5.0;
   double slPts      = MathMax(InpStopLossPoints, minDist);
   double tpPts      = MathMax(InpTakeProfitPoints, minDist + 5.0);

   double sl, tp;
   if(signal > 0)
   {
      sl = NormalizeDouble(price - slPts * g_point, g_digits);
      tp = NormalizeDouble(price + tpPts * g_point, g_digits);
   }
   else
   {
      sl = NormalizeDouble(price + slPts * g_point, g_digits);
      tp = NormalizeDouble(price - tpPts * g_point, g_digits);
   }

   int    strat = g_engine.LastStrategy();
   if(strat < 1 || strat > STRAT_COUNT) strat = 1;
   g_trade.SetExpertMagicNumber(g_magic[strat - 1]);
   string tag = "S" + IntegerToString(strat);

   bool ok = (signal > 0 ? g_trade.Buy(lot, _Symbol, 0.0, sl, tp, tag)
                         : g_trade.Sell(lot, _Symbol, 0.0, sl, tp, tag));
   if(ok)
   {
      g_entries++;
      g_stratEntries[strat - 1]++;
      RegisterTrade();
      g_lastEntryMs = g_engine.LastTimeMs();
      PrintFormat("ENTRY %s lot=%.2f price=%.5f sl=%.5f tp=%.5f spread=%.0f rate=%.1f/s wins=%d",
                  (signal > 0 ? "BUY" : "SELL"), lot, price, sl, tp,
                  g_engine.CurrentSpread(), g_engine.TickRate(), g_dayWins);
   }
   else
   {
      PrintFormat("ENTRY FAILED retcode=%d %s", g_trade.ResultRetcode(),
                  g_trade.ResultRetcodeDescription());
   }
   return ok;
}

//+------------------------------------------------------------------+
void OnTick()
{
   if(!g_engine.Update()) return;

   datetime now = TimeTradeServer();
   if(now <= 0) now = TimeCurrent();
   if(g_firstTick == 0) g_firstTick = now;
   g_lastTick = now;

   //--- 0. 30 second time stop, before anything can block the loop
   CloseStalePositions();

   //--- 1. flat before an unsafe window, always
   CloseAllPositionsIfUnsafe();

   //--- 2. guards
   if(!IsTradingTimeSafe())     return;
   if(!IsSpreadSafe(InpMaxSpreadPoints)) return;
   if(!CheckDailyAndEquityGuards(InpDailyProfitTarget, InpMaxDrawdownPct, InpTargetDailyWins)) return;
   if(!HourlyPacingOk()) return;
   if(!LossClusterOk()) return;

   //--- 3. manage what is open
   ManageBreakeven();
   ManageTrailing();
   ManagePyramiding();

   //--- 4. capacity and pacing
   if(CountOurPositions() >= InpMaxConcurrentTrades) return;
   long nowMs = g_engine.LastTimeMs();
   if(g_lastEntryMs > 0 && (nowMs - g_lastEntryMs) < (long)InpCooldownMs) return;
   if(!EntryCooldownOk(now)) return;

   //--- 5. signal
   int signal = g_engine.GetTradeSignal();
   if(signal == 0) return;
   if(InpBuyOnly && signal < 0) return;

   OpenTrade(signal);
}

//+------------------------------------------------------------------+
//| Counts closed winning deals of the current server day.            |
//+------------------------------------------------------------------+
void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest    &request,
                        const MqlTradeResult     &result)
{
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD) return;
   ulong deal = trans.deal;
   if(deal == 0 || !HistoryDealSelect(deal)) return;

   int sidx = StratIndex((ulong)HistoryDealGetInteger(deal, DEAL_MAGIC));
   if(sidx < 0) return;
   if(HistoryDealGetString(deal, DEAL_SYMBOL) != _Symbol) return;

   long entry = HistoryDealGetInteger(deal, DEAL_ENTRY);
   if(entry != DEAL_ENTRY_OUT && entry != DEAL_ENTRY_OUT_BY) return;

   double net = HistoryDealGetDouble(deal, DEAL_PROFIT)
              + HistoryDealGetDouble(deal, DEAL_SWAP)
              + HistoryDealGetDouble(deal, DEAL_COMMISSION);

   datetime dealTime = (datetime)HistoryDealGetInteger(deal, DEAL_TIME);
   datetime ds = DayStartOf(dealTime);
   if(ds != g_dayStart)
   {
      g_dayStart = ds;
      g_dayWins  = 0;
   }
   if(net > 0.0) g_dayWins++;
   g_stratNet[sidx] += net;
   if(net > 0.0) g_stratWins[sidx]++;
   OnClosedTrade(net, InpLossClusterPauseSec);
}

//+------------------------------------------------------------------+
//| Fitness: rewards ~600 wins per day, PF > 1.2 and drawdown < 35 %. |
//+------------------------------------------------------------------+
double OnTester()
{
   double trades = TesterStatistics(STAT_TRADES);
   double wins   = TesterStatistics(STAT_PROFIT_TRADES);
   double pf     = TesterStatistics(STAT_PROFIT_FACTOR);
   double dd     = TesterStatistics(STAT_EQUITYDD_PERCENT);

   //--- continuous surface so the GA always has a gradient to climb
   if(pf <= 1.02 || trades < 300.0)
      return pf * 0.01;

   return wins * MathPow(pf, 3.0) * (1.0 - dd / 100.0);
}



