//+------------------------------------------------------------------+
//| CompileCheck.mq5 - temporary compile probe for RiskGuard.mqh      |
//| Deleted once the header compiles with 0 errors.                   |
//+------------------------------------------------------------------+
#include "RiskGuard.mqh"

void OnStart()
{
   int    maxSpread  = 26;
   bool   spreadOK   = IsSpreadSafe(maxSpread);
   bool   timeOK     = IsTradingTimeSafe();
   double lot        = CalculateDynamicLot(100.0, 0.01);
   bool   guardsOK   = CheckDailyAndEquityGuards(5.0, 20.0, 500);
   int    closedNow  = CloseAllPositionsIfUnsafe();

   PrintFormat("spreadOK=%d timeOK=%d lot=%.2f guardsOK=%d closed=%d dayWins=%d dayProfit=%.2f",
               (int)spreadOK, (int)timeOK, lot, (int)guardsOK, closedNow,
               g_riskGuard.DayWins(), g_riskGuard.DayProfit());
}
