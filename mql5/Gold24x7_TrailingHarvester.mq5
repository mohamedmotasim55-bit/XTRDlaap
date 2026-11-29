//+------------------------------------------------------------------+
//|                                  Gold24x7_TrailingHarvester.mq5  |
//|                  24/7 Gold Volatility & Micro-Trailing Engine    |
//|  v2.10 - hardened: stops-level aware, ring buffer, result checks  |
//+------------------------------------------------------------------+
#property copyright "Gold 24/7 Scalper"
#property version   "2.10"
#property description "Impulse + micro-trailing harvester (no TP, trailing exit)"

#include <Trade\Trade.mqh>
CTrade trade;

//--- core
input double   InpLotSize           = 0.01;    // lot size
input int      InpMaxSpread         = 220;     // hard spread ceiling (points)
input double   InpMaxSpreadATR      = 0.45;    // ... and <= 45 % of live M1 ATR
input int      InpCooldownSec       = 15;      // seconds between trades
input ulong    InpMagicNumber       = 998877;
input int      InpSlippagePoints    = 25;

//--- impulse trigger (measured on real ticks, not bar closes)
input double   InpImpulsePoints     = 80;      // 0.80 USD of displacement
input int      InpImpulseWindowSec  = 5;       // ... inside this window

//--- trailing-only geometry (TP = 0)
input int      InpInitialSL         = 150;     // protective stop (1.50 USD)
input int      InpExtraCoverPoints  = 15;      // profit above spread to arm BE
input int      InpLockProfitPoints  = 5;       // net points locked at BE
input int      InpTrailingDistance  = 30;
input int      InpTrailingStep      = 5;

//--- risk guards (v2.10)
input double   InpDailyLossStopPct  = 6.0;     // stop for the day at -6 % of start equity
input int      InpMaxTradesPerDay   = 80;

struct TickRecord { double bid; long ms; };
#define TICK_CAP 4096
TickRecord ticks[TICK_CAP];
int    tickCount = 0;
datetime lastCloseTime = 0;
datetime dayStamp = 0;
double   dayStartEquity = 0.0;
int      tradesToday = 0;
double   strikes = 0.0;                        // consecutive modify failures guard

double   g_point, g_tickSize;
int      g_stopsLevel;

//+------------------------------------------------------------------+
int OnInit()
  {
   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints(InpSlippagePoints);
   trade.SetAsyncMode(false);
   g_point     = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   g_tickSize  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   g_stopsLevel= (int)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   dayStartEquity = AccountInfoDouble(ACCOUNT_EQUITY);
   dayStamp    = DayOf(TimeCurrent());
   return(INIT_SUCCEEDED);
  }

//+------------------------------------------------------------------+
long DayOf(datetime t) { return (long)(t / 86400); }

//+------------------------------------------------------------------+
double NormalizePrice(double price)
  {
   if(g_tickSize <= 0.0) return NormalizeDouble(price, _Digits);
   return NormalizeDouble(MathRound(price / g_tickSize) * g_tickSize, _Digits);
  }

//+------------------------------------------------------------------+
//| Live ATR of the last M1 bars, in points (spread gate input)      |
//+------------------------------------------------------------------+
double LiveAtrPoints()
  {
   double h[], l[];
   if(CopyHigh(_Symbol, PERIOD_M1, 0, 15, h) < 15) return 0.0;
   if(CopyLow(_Symbol, PERIOD_M1, 0, 15, l) < 15) return 0.0;
   double sum = 0.0;
   for(int i = 0; i < 15; i++) sum += (h[i] - l[i]);
   return (sum / 15.0) / g_point;
  }

//+------------------------------------------------------------------+
void OnTick()
  {
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(ask <= 0.0 || bid <= 0.0) return;
   long spread = (long)MathRound((ask - bid) / g_point);

   StoreTick(bid);
   RunDynamicTrailing(ask, bid, spread);

   long today = DayOf(TimeCurrent());
   if(today != dayStamp)
     {
      dayStamp = today;
      dayStartEquity = AccountInfoDouble(ACCOUNT_EQUITY);
      tradesToday = 0;
     }

   if(HasOpenPosition()) return;
   if(TimeCurrent() - lastCloseTime < InpCooldownSec) return;
   if(tradesToday >= InpMaxTradesPerDay) return;

   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   if(InpDailyLossStopPct > 0.0 && equity < dayStartEquity * (1.0 - InpDailyLossStopPct / 100.0))
      return;

   //--- 24/7 spread guard: absolute ceiling AND relative to live volatility
   if(spread > InpMaxSpread) return;
   double atr = LiveAtrPoints();
   if(atr > 0.0 && spread > InpMaxSpreadATR * atr) return;

   if(AccountInfoDouble(ACCOUNT_MARGIN_FREE) < 3.0) return;

   double movePoints = GetRecentMovePoints(bid);
   if(movePoints >= InpImpulsePoints)
     {
      double sl = NormalizePrice(ask - InpInitialSL * g_point);
      if(StopsDistanceOk(ask, sl, true) && trade.Buy(InpLotSize, _Symbol, ask, sl, 0, "24/7 Impulse Buy"))
         tradesToday++;
     }
   else if(movePoints <= -InpImpulsePoints)
     {
      double sl = NormalizePrice(bid + InpInitialSL * g_point);
      if(StopsDistanceOk(bid, sl, false) && trade.Sell(InpLotSize, _Symbol, bid, sl, 0, "24/7 Impulse Sell"))
         tradesToday++;
     }
  }

//+------------------------------------------------------------------+
bool StopsDistanceOk(double price, double sl, bool isBuy)
  {
   double minDist = g_stopsLevel * g_point;
   if(isBuy)  return (price - sl) >= minDist;
   return (sl - price) >= minDist;
  }

//+------------------------------------------------------------------+
void RunDynamicTrailing(double ask, double bid, long currentSpread)
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;

      double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
      double currentSL = PositionGetDouble(POSITION_SL);
      long   posType   = PositionGetInteger(POSITION_TYPE);
      double beTrigger = (currentSpread + InpExtraCoverPoints) * g_point;

      if(posType == POSITION_TYPE_BUY)
        {
         double profitDist = bid - openPrice;
         if(profitDist >= beTrigger && currentSL < openPrice)
           {
            ModifySafe(ticket, NormalizePrice(openPrice + InpLockProfitPoints * g_point), ask, true);
           }
         else if(profitDist > beTrigger)
           {
            double targetSL = NormalizePrice(bid - InpTrailingDistance * g_point);
            if(targetSL - currentSL >= InpTrailingStep * g_point && currentSL >= openPrice)
               ModifySafe(ticket, targetSL, ask, true);
           }
        }
      else if(posType == POSITION_TYPE_SELL)
        {
         double profitDist = openPrice - ask;
         if(profitDist >= beTrigger && (currentSL > openPrice || currentSL == 0.0))
           {
            ModifySafe(ticket, NormalizePrice(openPrice - InpLockProfitPoints * g_point), bid, false);
           }
         else if(profitDist > beTrigger)
           {
            double targetSL = NormalizePrice(ask + InpTrailingDistance * g_point);
            if((currentSL == 0.0 || currentSL - targetSL >= InpTrailingStep * g_point)
               && (currentSL == 0.0 || currentSL <= openPrice))
               ModifySafe(ticket, targetSL, bid, false);
           }
        }
     }
  }

//+------------------------------------------------------------------+
void ModifySafe(ulong ticket, double sl, double market, bool isBuy)
  {
   if(!StopsDistanceOk(market, sl, isBuy)) return;
   if(!trade.PositionModify(ticket, sl, PositionGetDouble(POSITION_TP)))
     {
      strikes += 1.0;
      if(strikes > 5.0)
        {
         PrintFormat("PositionModify keeps failing (%s) - stops/tick size mismatch",
                     trade.ResultRetcodeDescription());
         strikes = 0.0;
        }
     }
   else strikes = 0.0;
  }

//+------------------------------------------------------------------+
void StoreTick(double bid)
  {
   long now = (long)TimeCurrent();
   if(tickCount < TICK_CAP)
     {
      ticks[tickCount].bid = bid;
      ticks[tickCount].ms  = now;
      tickCount++;
     }
   else
     {
      // shift-left ring, avoids ArrayRemove shifting the whole buffer per tick
      for(int i = 1; i < TICK_CAP; i++) ticks[i - 1] = ticks[i];
      ticks[TICK_CAP - 1].bid = bid;
      ticks[TICK_CAP - 1].ms  = now;
     }
   int keep = 0;
   while(keep < tickCount && now - ticks[keep].ms > InpImpulseWindowSec) keep++;
   if(keep > 0 && keep < tickCount)
     {
      for(int i = keep; i < tickCount; i++) ticks[i - keep] = ticks[i];
      tickCount -= keep;
     }
   else if(keep >= tickCount && tickCount > 0)
     {
      ticks[0] = ticks[tickCount - 1];
      tickCount = 1;
     }
  }

//+------------------------------------------------------------------+
double GetRecentMovePoints(double currentBid)
  {
   if(tickCount < 2) return 0.0;
   return (currentBid - ticks[0].bid) / g_point;
  }

//+------------------------------------------------------------------+
bool HasOpenPosition()
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) == _Symbol &&
         PositionGetInteger(POSITION_MAGIC) == InpMagicNumber) return true;
     }
   return false;
  }

//+------------------------------------------------------------------+
void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
  {
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD) return;
   if(!HistoryDealSelect(trans.deal)) return;
   if(HistoryDealGetInteger(trans.deal, DEAL_MAGIC) == InpMagicNumber &&
      HistoryDealGetInteger(trans.deal, DEAL_ENTRY) == DEAL_ENTRY_OUT)
      lastCloseTime = TimeCurrent();
  }

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   PrintFormat("24x7 harvester stopped (reason %d), trades today %d", reason, tradesToday);
  }
