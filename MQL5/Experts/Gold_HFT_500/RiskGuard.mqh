//+------------------------------------------------------------------+
//|                                                  RiskGuard.mqh   |
//|  Risk and 24/7 protection module for Gold_HFT_500.                |
//|                                                                   |
//|  Rules (see RULES.md): XAUUSD, Standard account, 1:3000.          |
//|  Every function is safe to call on every tick.                    |
//|                                                                   |
//|  Day model: a trading day starts at 00:30 server time. The daily  |
//|  drawdown baseline is re-armed at every new trading day, so a bad  |
//|  day never disables the expert for the rest of the month.          |
//+------------------------------------------------------------------+
#ifndef __RISKGUARD_MQH__
#define __RISKGUARD_MQH__

#include <Trade/Trade.mqh>

//--- rollover shield: 23:50 -> 00:10 server time
#define RG_ROLLOVER_FROM_H  23
#define RG_ROLLOVER_FROM_M  50
#define RG_ROLLOVER_TO_M    10
//--- weekend shield: Friday 23:30 -> Monday 00:10 server time
#define RG_FRIDAY_CLOSE_H   23
#define RG_FRIDAY_CLOSE_M   30
#define RG_MONDAY_OPEN_M    10
//--- trading day boundary
#define RG_DAY_START_MIN    30
//--- hourly pacing: at most this many entries per server hour
#define RG_MAX_TRADES_PER_HOUR 200
//--- first minutes of every hour are the hour-boundary chop cluster
#define RG_HOUR_EDGE_MINUTES 3

//+------------------------------------------------------------------+
class CRiskGuard
{
protected:
   string   m_symbol;
   ulong    m_magic;
   CTrade   m_trade;

   double   m_peakEquity;
   double   m_dailyStartEquity;
   datetime m_dayStart;
   double   m_dayProfit;
   int      m_dayWins;
   bool     m_dayHalted;

   datetime m_hourStart;
   int      m_hourTrades;
   int      m_maxTradesPerHour;

   int      m_consecLosses;
   datetime m_pauseUntil;

   datetime  TradingDayStart(const datetime t) const;

public:
                     CRiskGuard(const string symbol = "", const ulong magic = 0);
   void              SetMagic(const ulong magic);
   void              SetSymbol(const string symbol);

   //--- 1. spread gate
   bool              IsSpreadSafe(const int maxSpreadPoints = 28);

   //--- 2. time gate, 24/7 protection
   bool              IsTradingTimeSafe();

   //--- 3. equity based lot
   double            CalculateDynamicLot(const double riskPercent, const double baseLot);

   //--- 4. daily and equity guards
   bool              CheckDailyAndEquityGuards(const double dailyTargetProfit,
                                               const double maxDrawdownPercent,
                                               const int targetDailyWins);

   //--- 5. emergency flat
   int               CloseAllPositionsIfUnsafe();

   //--- read-only state for the dashboard
   double            DayProfit()         const { return m_dayProfit; }
   int               DayWins()           const { return m_dayWins;   }
   double            PeakEquity()        const { return m_peakEquity;}
   double            DailyStartEquity()  const { return m_dailyStartEquity; }
   bool              DayHalted()         const { return m_dayHalted; }
   void              ResetDay();

   //--- 6. hourly pacing cap
   bool              HourlyPacingOk();
   void              RegisterTrade();
   int               HourTrades()      const { return m_hourTrades; }

   //--- 7. consecutive loss circuit breaker
   void              OnClosedTrade(const double net, const int pauseSec);
   bool              LossClusterOk();
   int               ConsecLosses()    const { return m_consecLosses; }
   datetime          PauseUntil()      const { return m_pauseUntil; }
};

//+------------------------------------------------------------------+
CRiskGuard::CRiskGuard(const string symbol, const ulong magic)
{
   m_symbol           = (symbol == "" ? _Symbol : symbol);
   m_magic            = magic;
   m_peakEquity       = AccountInfoDouble(ACCOUNT_EQUITY);
   m_dailyStartEquity = m_peakEquity;
   m_dayStart         = 0;
   m_dayProfit        = 0.0;
   m_dayWins          = 0;
   m_dayHalted        = false;
   m_hourStart        = 0;
   m_hourTrades       = 0;
   m_maxTradesPerHour = RG_MAX_TRADES_PER_HOUR;
   m_consecLosses     = 0;
   m_pauseUntil       = 0;
   m_trade.SetExpertMagicNumber(magic);
   m_trade.SetDeviationInPoints(30);
   m_trade.SetTypeFillingBySymbol(m_symbol);
   m_trade.SetAsyncMode(false);
}

void CRiskGuard::SetMagic(const ulong magic)
{
   m_magic = magic;
   m_trade.SetExpertMagicNumber(magic);
}

void CRiskGuard::SetSymbol(const string symbol)
{
   m_symbol = (symbol == "" ? _Symbol : symbol);
   m_trade.SetTypeFillingBySymbol(m_symbol);
}

void CRiskGuard::ResetDay()
{
   m_dayStart         = 0;
   m_dayProfit        = 0.0;
   m_dayWins          = 0;
   m_dayHalted        = false;
   m_dailyStartEquity = AccountInfoDouble(ACCOUNT_EQUITY);
}

//+------------------------------------------------------------------+
//| A trading day runs from 00:30 to 00:30 server time.               |
//+------------------------------------------------------------------+
datetime CRiskGuard::TradingDayStart(const datetime t) const
{
   MqlDateTime dt;
   TimeToStruct(t, dt);
   datetime midnight = t - (datetime)(dt.hour * 3600 + dt.min * 60 + dt.sec);
   if(dt.hour * 60 + dt.min < RG_DAY_START_MIN)
      return midnight - 86400;
   return midnight;
}

//+------------------------------------------------------------------+
//| 1. Spread gate. True only for 0 < spread <= maxSpreadPoints.      |
//+------------------------------------------------------------------+
bool CRiskGuard::IsSpreadSafe(const int maxSpreadPoints = 28)
{
   if(maxSpreadPoints <= 0) return false;
   MqlTick q;
   if(!SymbolInfoTick(m_symbol, q)) return false;
   double point = SymbolInfoDouble(m_symbol, SYMBOL_POINT);
   if(point <= 0.0 || q.ask <= 0.0 || q.bid <= 0.0) return false;
   double spread = (q.ask - q.bid) / point;
   return (spread > 0.0 && spread <= (double)maxSpreadPoints);
}

//+------------------------------------------------------------------+
//| 2. Time gate on server time.                                      |
//|    Trades 24/5, false only for the rollover and the weekend.      |
//+------------------------------------------------------------------+
bool CRiskGuard::IsTradingTimeSafe()
{
   datetime serverNow = TimeTradeServer();
   if(serverNow <= 0) return false;

   MqlDateTime dt;
   TimeToStruct(serverNow, dt);
   int minutes = dt.hour * 60 + dt.min;

   //--- daily rollover 23:50 -> 00:10
   if(minutes >= RG_ROLLOVER_FROM_H * 60 + RG_ROLLOVER_FROM_M) return false;
   if(minutes < RG_ROLLOVER_TO_M) return false;

   //--- Friday late close -> Monday open
   if(dt.day_of_week == 5 && minutes >= RG_FRIDAY_CLOSE_H * 60 + RG_FRIDAY_CLOSE_M) return false;

   //--- the first minutes of a fresh hour hold the chop clusters that
   //--- the report forensics kept finding, so they are not tradable
   if(dt.min < RG_HOUR_EDGE_MINUTES) return false;
   if(dt.day_of_week == 6) return false;
   if(dt.day_of_week == 0) return false;
   if(dt.day_of_week == 1 && minutes < RG_MONDAY_OPEN_M) return false;

   return true;
}

//+------------------------------------------------------------------+
//| 3. Lot from equity.                                                |
//|    baseLot at 10 USD, plus baseLot for every extra 10 USD, then    |
//|    clamped to the symbol limits and to the free margin.            |
//|    riskPercent = maximum share of free margin the trade may use.   |
//+------------------------------------------------------------------+
double CRiskGuard::CalculateDynamicLot(const double riskPercent, const double baseLot)
{
   double vmin  = SymbolInfoDouble(m_symbol, SYMBOL_VOLUME_MIN);
   double vmax  = SymbolInfoDouble(m_symbol, SYMBOL_VOLUME_MAX);
   double vstep = SymbolInfoDouble(m_symbol, SYMBOL_VOLUME_STEP);
   if(vstep <= 0.0) vstep = 0.01;
   if(vmin <= 0.0)  vmin  = vstep;

   double startLot = (baseLot > 0.0 ? baseLot : vmin);
   double equity   = AccountInfoDouble(ACCOUNT_EQUITY);
   if(equity <= 0.0) return 0.0;

   int steps = (int)MathFloor((equity - 10.0) / 10.0);
   if(steps < 0) steps = 0;
   double raw = startLot * (1.0 + (double)steps);

   double lot = MathFloor(raw / vstep + 1e-8) * vstep;
   if(lot > vmax) lot = vmax;
   if(lot < vmin) return 0.0;

   double freeMargin = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
   double pct = riskPercent;
   if(pct <= 0.0 || pct > 100.0) pct = 100.0;
   double budget = freeMargin * pct / 100.0;
   if(budget <= 0.0) return 0.0;

   double price  = SymbolInfoDouble(m_symbol, SYMBOL_ASK);
   double margin = 0.0;
   while(lot >= vmin - 1e-8)
   {
      if(!OrderCalcMargin(ORDER_TYPE_BUY, m_symbol, lot, price, margin))
         return 0.0;
      if(margin <= budget)
         return NormalizeDouble(lot, 2);
      lot -= vstep;
   }
   return 0.0;
}

//+------------------------------------------------------------------+
//| 4. Daily and equity guards.                                        |
//|    Rebuilds the day counters from closed deals, re-arms the daily  |
//|    drawdown baseline on a new trading day, then returns false when |
//|    the day must stop.                                              |
//+------------------------------------------------------------------+
bool CRiskGuard::CheckDailyAndEquityGuards(const double dailyTargetProfit,
                                           const double maxDrawdownPercent,
                                           const int targetDailyWins)
{
   datetime serverNow = TimeTradeServer();
   if(serverNow <= 0) serverNow = TimeCurrent();

   datetime dayKey = TradingDayStart(serverNow);
   if(dayKey != m_dayStart)
   {
      m_dayStart         = dayKey;
      m_dayProfit        = 0.0;
      m_dayWins          = 0;
      m_dayHalted        = false;
      m_dailyStartEquity = AccountInfoDouble(ACCOUNT_EQUITY);
   }

   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   if(equity > m_peakEquity) m_peakEquity = equity;

   //--- the day is lost: stop until the next trading day
   if(m_dayHalted) return false;

   double profit = 0.0;
   int    wins   = 0;
   if(HistorySelect(m_dayStart, serverNow))
   {
      int total = HistoryDealsTotal();
      for(int i = 0; i < total; i++)
      {
         ulong ticket = HistoryDealGetTicket(i);
         if(ticket == 0) continue;
         long entry = HistoryDealGetInteger(ticket, DEAL_ENTRY);
         if(entry != DEAL_ENTRY_OUT && entry != DEAL_ENTRY_OUT_BY) continue;
         if(m_magic > 0 && (ulong)HistoryDealGetInteger(ticket, DEAL_MAGIC) != m_magic) continue;
         if(HistoryDealGetString(ticket, DEAL_SYMBOL) != m_symbol) continue;
         double p = HistoryDealGetDouble(ticket, DEAL_PROFIT)
                  + HistoryDealGetDouble(ticket, DEAL_SWAP)
                  + HistoryDealGetDouble(ticket, DEAL_COMMISSION);
         profit += p;
         if(p > 0.0) wins++;
      }
   }
   m_dayProfit = profit;
   m_dayWins   = wins;

   //--- daily goals reached: stop for the day
   if(targetDailyWins > 0 && m_dayWins >= targetDailyWins) { m_dayHalted = true; return false; }
   if(dailyTargetProfit > 0.0 && m_dayProfit >= dailyTargetProfit) { m_dayHalted = true; return false; }

   //--- drawdown measured from the equity at the start of this trading day
   if(maxDrawdownPercent > 0.0 && m_dailyStartEquity > 0.0)
   {
      double floorEquity = m_dailyStartEquity * (1.0 - maxDrawdownPercent / 100.0);
      if(equity <= floorEquity)
      {
         m_dayHalted = true;
         PrintFormat("RiskGuard: daily drawdown halt, equity %.2f <= %.2f (%.0f%% of %.2f)",
                     equity, floorEquity, maxDrawdownPercent, m_dailyStartEquity);
         return false;
      }
   }

   return true;
}

//+------------------------------------------------------------------+
//| 6. Hourly pacing. The counter resets at the top of every server    |
//|    hour so a single noisy hour cannot burn the account.            |
//+------------------------------------------------------------------+
bool CRiskGuard::HourlyPacingOk()
{
   datetime serverNow = TimeTradeServer();
   if(serverNow <= 0) serverNow = TimeCurrent();

   MqlDateTime dt;
   TimeToStruct(serverNow, dt);
   datetime hourStart = serverNow - (datetime)(dt.min * 60 + dt.sec);

   if(hourStart != m_hourStart)
   {
      m_hourStart  = hourStart;
      m_hourTrades = 0;
   }
   return (m_hourTrades < m_maxTradesPerHour);
}

void CRiskGuard::RegisterTrade()
{
   HourlyPacingOk();     // refresh the hour window first
   m_hourTrades++;
}

//+------------------------------------------------------------------+
//| 7. Consecutive loss breaker: two losses in a row pause entries.    |
//+------------------------------------------------------------------+
void CRiskGuard::OnClosedTrade(const double net, const int pauseSec)
{
   if(net < 0.0) m_consecLosses++;
   else          m_consecLosses = 0;

   if(m_consecLosses >= 2)
   {
      datetime serverNow = TimeTradeServer();
      if(serverNow <= 0) serverNow = TimeCurrent();
      m_pauseUntil   = serverNow + (datetime)MathMax(0, pauseSec);
      m_consecLosses = 0;
      PrintFormat("RiskGuard: loss cluster, entries paused until %s",
                  TimeToString(m_pauseUntil, TIME_DATE|TIME_MINUTES));
   }
}

bool CRiskGuard::LossClusterOk()
{
   if(m_pauseUntil == 0) return true;
   datetime serverNow = TimeTradeServer();
   if(serverNow <= 0) serverNow = TimeCurrent();
   return (serverNow >= m_pauseUntil);
}

//+------------------------------------------------------------------+
//| 5. Flat before the unsafe window.                                  |
//+------------------------------------------------------------------+
int CRiskGuard::CloseAllPositionsIfUnsafe()
{
   if(IsTradingTimeSafe()) return 0;

   int closed = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != m_symbol) continue;
      if(m_magic > 0 && (ulong)PositionGetInteger(POSITION_MAGIC) != m_magic) continue;
      if(m_trade.PositionClose(ticket))
         closed++;
   }
   if(closed > 0)
      PrintFormat("RiskGuard: closed %d position(s) before an unsafe window", closed);
   return closed;
}

//+------------------------------------------------------------------+
//| Free function front end.                                          |
//| The EA calls these names; the state lives in one guard instance.  |
//+------------------------------------------------------------------+
CRiskGuard g_riskGuard(_Symbol, 0);

bool   IsSpreadSafe(const int maxSpreadPoints = 28)
{ return g_riskGuard.IsSpreadSafe(maxSpreadPoints); }

bool   IsTradingTimeSafe()
{ return g_riskGuard.IsTradingTimeSafe(); }

double CalculateDynamicLot(const double riskPercent, const double baseLot)
{ return g_riskGuard.CalculateDynamicLot(riskPercent, baseLot); }

bool   CheckDailyAndEquityGuards(const double dailyTargetProfit,
                                 const double maxDrawdownPercent,
                                 const int targetDailyWins)
{ return g_riskGuard.CheckDailyAndEquityGuards(dailyTargetProfit, maxDrawdownPercent, targetDailyWins); }

int    CloseAllPositionsIfUnsafe()
{ return g_riskGuard.CloseAllPositionsIfUnsafe(); }

bool   HourlyPacingOk()
{ return g_riskGuard.HourlyPacingOk(); }

void   RegisterTrade()
{ g_riskGuard.RegisterTrade(); }

void   OnClosedTrade(const double net, const int pauseSec)
{ g_riskGuard.OnClosedTrade(net, pauseSec); }

bool   LossClusterOk()
{ return g_riskGuard.LossClusterOk(); }

#endif // __RISKGUARD_MQH__
