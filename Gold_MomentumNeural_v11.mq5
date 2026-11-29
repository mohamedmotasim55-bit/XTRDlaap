//+------------------------------------------------------------------+
//|                                     Gold_MomentumNeural_v11.mq5  |
//|         Momentum Continuation & Neural Eyes Breakout Engine      |
//+------------------------------------------------------------------+
#property copyright "Gold Neural Quant"
#property version   "11.00"
#property strict


#include <Trade\Trade.mqh>
CTrade trade;


//--- إعدادات رأس المال والحماية المرنة
input double   InpBaseLot          = 0.01;     // حجم العقد (10$ Cent = 1000 سنت)
input int      InpMaxSpread        = 32;       // أقصى سبريد مسموح (32 نقطة)
input double   InpDailyLossCapPct  = 35.0;     // سقف خسارة يومي مرن يسمح بالتعافي
input int      InpCooldownSec      = 20;       // فترة تبريد قصيرة بين الصفقات (20 ثانية)
input ulong    InpMagicNumber      = 111111;   // الرقم السحري


//--- إعدادات الأعين التحليلية (Tick Pressure + Micro Breakout)
input int      InpTickWindow       = 15;       // نافذة قياس ضغط التيكات (آخر 15 تكة)
input int      InpMinDominantTicks = 11;       // أقل عدد تيكات مسيطرة في نفس الاتجاه
input int      InpBreakoutBars     = 3;        // كسر قمة/قاع آخر 3 شموع دقيقة (M1)
input int      InpMinImpulsePts    = 35;       // أقل اندفاع سعري خلال نافذة التيكات


//--- هندسة الأهداف والمخاطرة المعكوسة (خسارة صغيرة / ربح كبير)
input int      InpStopLossPts      = 45;       // وقف خسارة ضيق لقطع الكسر الكاذب فوراً
input int      InpBreakEvenTrigger = 40;       // تغطية السبريد وتأمين الصفقة عند +40 نقطة
input int      InpBreakEvenLock    = 15;       // تأمين +15 نقطة ربح صافي
input int      InpTrailingDist     = 35;       // ملاحقة الموجة بمسافة 35 نقطة


//--- مصفوفة دائرية سريعة للتيكات
double   tickBids[];
int      ringHead = 0;
int      ringCount = 0;


//--- مقابض المؤشرات
int      hEMA_Fast, hEMA_Slow, hATR_M1;
double   emaFast[], emaSlow[], atrM1[];


datetime lastTradeTime  = 0;
double   dayStartEquity = 0.0;
int      trackedDay     = -1;


//+------------------------------------------------------------------+
int OnInit()
{
   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints(20);
   trade.SetAsyncMode(false);

   //--- runtime fix: the ring buffer was never allocated (line 113 crashed with
   //    "array out of range" and killed the EA on the first tick)
   ArrayResize(tickBids, 64);
   ArrayInitialize(tickBids, 0.0);


   hEMA_Fast = iMA(_Symbol, PERIOD_M15, 20, 0, MODE_EMA, PRICE_CLOSE);
   hEMA_Slow = iMA(_Symbol, PERIOD_M15, 50, 0, MODE_EMA, PRICE_CLOSE);
   hATR_M1   = iATR(_Symbol, PERIOD_M1, 14);


   if(hEMA_Fast == INVALID_HANDLE || hEMA_Slow == INVALID_HANDLE || hATR_M1 == INVALID_HANDLE)
      return(INIT_FAILED);


   ArraySetAsSeries(emaFast, true);
   ArraySetAsSeries(emaSlow, true);
   ArraySetAsSeries(atrM1, true);


   EventSetTimer(1);
   return(INIT_SUCCEEDED);
}


//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   EventKillTimer();
   IndicatorRelease(hEMA_Fast);
   IndicatorRelease(hEMA_Slow);
   IndicatorRelease(hATR_M1);
}


//+------------------------------------------------------------------+
void OnTimer()
{
   if(!TerminalInfoInteger(TERMINAL_CONNECTED))
   {
      ringCount = 0;
      ringHead  = 0;
   }
}


//+------------------------------------------------------------------+
void OnTick()
{
   MqlTick tick;
   if(!SymbolInfoTick(_Symbol, tick)) return;


   double point      = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   long   spread     = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   long   stopsLevel = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);


   // 1. تسجيل التيكة في الذاكرة الدائرية
   tickBids[ringHead] = tick.bid;
   ringHead = (ringHead + 1) % 64;
   if(ringCount < 64) ringCount++;


   // 2. تحديث اليوم وسقف الخسارة اليومي
   MqlDateTime dt;
   TimeToStruct(tick.time, dt);
   if(dt.day_of_year != trackedDay)
   {
      trackedDay     = dt.day_of_year;
      dayStartEquity = AccountInfoDouble(ACCOUNT_EQUITY);
   }
   if(dayStartEquity > 0 && AccountInfoDouble(ACCOUNT_EQUITY) <= dayStartEquity * (1.0 - InpDailyLossCapPct / 100.0))
      return;


   // 3. إدارة الصفقات المفتوحة (تأمين السبريد + ملاحقة الموجة)
   ManageMomentumPositions(tick.ask, tick.bid, point, stopsLevel);


   // 4. فحص الصفقات القائمة والتبريد وحالة السوق
   if(HasOpenPosition()) return;
   if(tick.time - lastTradeTime < InpCooldownSec) return;
   if(!IsMarketOpenAndSafe(dt, spread)) return;
   if(ringCount < InpTickWindow) return;


   // 5. العين الأولى: قياس ضغط وسيطرة التيكات اللحظية (Tick Delta)
   int upTicks = 0, downTicks = 0;
   double oldestBid = tickBids[(ringHead - InpTickWindow + 64) % 64];
   double netMovePts = (tick.bid - oldestBid) / point;


   for(int i = 0; i < InpTickWindow - 1; i++)
   {
      int idxCurr = (ringHead - 1 - i + 64) % 64;
      int idxPrev = (ringHead - 2 - i + 64) % 64;
      if(tickBids[idxCurr] > tickBids[idxPrev]) upTicks++;
      else if(tickBids[idxCurr] < tickBids[idxPrev]) downTicks++;
   }


   // 6. العين الثانية: كسر القمة أو القاع المجهري لآخر 3 دقائق (Micro-Breakout)
   double highestRecent = 0.0, lowestRecent = 999999.0;
   for(int b = 1; b <= InpBreakoutBars; b++)
   {
      double h = iHigh(_Symbol, PERIOD_M1, b);
      double l = iLow(_Symbol, PERIOD_M1, b);
      if(h > highestRecent) highestRecent = h;
      if(l < lowestRecent)  lowestRecent  = l;
   }


   // 7. العين الثالثة والرابعة: طاقة الحركة ATR + اتجاه M15
   if(CopyBuffer(hEMA_Fast, 0, 0, 2, emaFast) < 2) return;
   if(CopyBuffer(hEMA_Slow, 0, 0, 2, emaSlow) < 2) return;
   if(CopyBuffer(hATR_M1, 0, 0, 2, atrM1) < 2) return;


   double atrPts = atrM1[0] / point;
   if(atrPts < spread * 1.4) return; // تجنب السوق الميت تماماً


   // 8. العقل التحليلي المرجّح (Neural Confidence Score)
   int buyScore  = 0;
   int sellScore = 0;


   // نقاط ضغط التيكات (وزن أساسي: 45 نقطة)
   if(upTicks >= InpMinDominantTicks && netMovePts >= InpMinImpulsePts) buyScore += 45;
   if(downTicks >= InpMinDominantTicks && netMovePts <= -InpMinImpulsePts) sellScore += 45;


   // نقاط كسر النطاق المجهري (وزن أساسي: 35 نقطة)
   if(tick.bid > highestRecent) buyScore += 35;
   if(tick.bid < lowestRecent)  sellScore += 35;


   // نقاط توافق الاتجاه العام M15 (وزن داعم: 20 نقطة - لا يمنع الدخول القوي وحده)
   if(emaFast[0] > emaSlow[0]) buyScore += 20;
   if(emaFast[0] < emaSlow[0]) sellScore += 20;


   //--- قرار التنفيذ: الدخول عند بلوغ درجة الثقة 80/100 (ركوب الزخم)
   if(buyScore >= 80)
   {
      double sl = NormalizeDouble(tick.ask - InpStopLossPts * point, _Digits);
      if(trade.Buy(InpBaseLot, _Symbol, tick.ask, sl, 0, "NeuralMom_Buy"))
         lastTradeTime = tick.time;
   }
   else if(sellScore >= 80)
   {
      double sl = NormalizeDouble(tick.bid + InpStopLossPts * point, _Digits);
      if(trade.Sell(InpBaseLot, _Symbol, tick.bid, sl, 0, "NeuralMom_Sell"))
         lastTradeTime = tick.time;
   }
}


//+------------------------------------------------------------------+
void ManageMomentumPositions(double ask, double bid, double point, long stopsLevel)
{
   double minStopDist = (stopsLevel + 5) * point;


   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(!PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;


      double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
      double currentSL = PositionGetDouble(POSITION_SL);
      long   posType   = PositionGetInteger(POSITION_TYPE);


      if(posType == POSITION_TYPE_BUY)
      {
         double profitPts = (bid - openPrice) / point;
         if(profitPts >= InpBreakEvenTrigger && currentSL < openPrice)
         {
            double newSL = NormalizeDouble(openPrice + InpBreakEvenLock * point, _Digits);
            if(bid - newSL >= minStopDist)
               trade.PositionModify(ticket, newSL, 0);
         }
         else if(profitPts > InpBreakEvenTrigger + 10)
         {
            double trailSL = NormalizeDouble(bid - InpTrailingDist * point, _Digits);
            if(trailSL > currentSL + 5 * point && bid - trailSL >= minStopDist)
               trade.PositionModify(ticket, trailSL, 0);
         }
      }
      else if(posType == POSITION_TYPE_SELL)
      {
         double profitPts = (openPrice - ask) / point;
         if(profitPts >= InpBreakEvenTrigger && (currentSL > openPrice || currentSL == 0))
         {
            double newSL = NormalizeDouble(openPrice - InpBreakEvenLock * point, _Digits);
            if(newSL - ask >= minStopDist)
               trade.PositionModify(ticket, newSL, 0);
         }
         else if(profitPts > InpBreakEvenTrigger + 10)
         {
            double trailSL = NormalizeDouble(ask + InpTrailingDist * point, _Digits);
            if((currentSL == 0 || trailSL < currentSL - 5 * point) && trailSL - ask >= minStopDist)
               trade.PositionModify(ticket, trailSL, 0);
         }
      }
   }
}


//+------------------------------------------------------------------+
bool IsMarketOpenAndSafe(const MqlDateTime &dt, long spread)
{
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !AccountInfoInteger(ACCOUNT_TRADE_ALLOWED))
      return false;
   if((ENUM_SYMBOL_TRADE_MODE)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_MODE) != SYMBOL_TRADE_MODE_FULL)
      return false;
   if(spread > InpMaxSpread)
      return false;


   int mins = dt.hour * 60 + dt.min;
   if(mins >= (23 * 60 + 55) || mins <= (1 * 60 + 5)) return false;
   if(dt.day_of_week == 5 && dt.hour >= 22) return false;


   return true;
}


//+------------------------------------------------------------------+
bool HasOpenPosition()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
      {
         if(PositionGetString(POSITION_SYMBOL) == _Symbol &&
            PositionGetInteger(POSITION_MAGIC) == InpMagicNumber)
            return true;
      }
   }
   return false;
}
