//+------------------------------------------------------------------+
//|                                       Gold_MasterQuant_v10.mq5   |
//|      Institutional VWAP + Intra-Bar Sniper + Parabolic Trail     |
//+------------------------------------------------------------------+
#property copyright "Gold Master Quant Engine"
#property version   "10.00"
#property strict


#include <Trade\Trade.mqh>
CTrade trade;


//--- 1. إعدادات إدارة رأس المال واللوت التراكمي المحمي
input double   InpBaseLot          = 0.01;     // حجم العقد الأساسي (لحساب Cent 10$ = 1000 سنت)
input bool     InpUseCompounding   = true;     // تفعيل رفع اللوت التراكمي عند الربح
input double   InpStepUpProfitPct  = 25.0;     // رفع اللوت 0.01 مع كل 25% ربح صافي
input double   InpMaxDailyLossPct  = 12.0;     // صمام أمان: إيقاف التداول لليوم عند خسارة 12%
input ulong    InpMagicNumber      = 101010;   // الرقم السحري للمحرك


//--- 2. إعدادات قنص تمدد الـ 1 دولار داخل الدقيقة
input int      InpMaxSpread        = 30;       // حارس السبريد (30 نقطة كحد أقصى)
input int      InpRubberBandPts    = 65;       // التمدد المطلوب داخل الدقيقة (65 نقطة = 0.65$)
input int      InpSnapBackPts      = 12;       // ارتداد تأكيدي عكس الحركة لإطلاق الزناد (12 نقطة)
input int      InpTickGapFreezePts = 25;       // درع السمّية: تجميد عند قفزة تكة واحدة >= 25 نقطة
input int      InpFreezeDurationSec= 60;       // مدة التجميد بالثواني عند الأخبار المفاجئة


//--- 3. إعدادات الحماية، التعزيز الهرمي، والاستوب المتسارع
input int      InpStopLossPts      = 65;       // وقف الخسارة المبدئي المحكم (65 نقطة)
input int      InpBreakEvenTrigger = 42;       // تفعيل نقطة التعادل عند ربح 42 نقطة
input int      InpBreakEvenLock    = 15;       // تأمين 15 نقطة صافية فوق السبريد
input bool     InpEnablePyramiding = true;     // تفعيل التعزيز المتزامن بعد تأمين الصفقة الأولى
input int      InpPyramidMinGainPts= 50;       // فتح الصفقة الثانية بعد ربح 50 نقطة للأولى


//--- متغيرات الذاكرة والحالة الداخلية
int      hEMA_M15_Fast, hEMA_M15_Slow, hRSI_M1;
double   emaFastM15[], emaSlowM15[], rsiM1[];


datetime currentBarTime   = 0;
double   intraBarHigh     = 0.0;
double   intraBarLow      = 0.0;
double   prevBid          = 0.0;
ulong    toxicFreezeUntil = 0;


//--- متغيرات VWAP اليومي وقياس الرصيد
double   vwapSumPV        = 0.0;
double   vwapSumVol       = 0.0;
int      vwapDay          = -1;
double   initialDeposit   = 0.0;
double   dayStartEquity   = 0.0;
int      trackedDay       = -1;


//+------------------------------------------------------------------+
int OnInit()
{
   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints(20);
   trade.SetAsyncMode(false);


   hEMA_M15_Fast = iMA(_Symbol, PERIOD_M15, 20, 0, MODE_EMA, PRICE_CLOSE);
   hEMA_M15_Slow = iMA(_Symbol, PERIOD_M15, 50, 0, MODE_EMA, PRICE_CLOSE);
   hRSI_M1       = iRSI(_Symbol, PERIOD_M1, 3, PRICE_CLOSE);


   if(hEMA_M15_Fast == INVALID_HANDLE || hEMA_M15_Slow == INVALID_HANDLE || hRSI_M1 == INVALID_HANDLE)
      return(INIT_FAILED);


   ArraySetAsSeries(emaFastM15, true);
   ArraySetAsSeries(emaSlowM15, true);
   ArraySetAsSeries(rsiM1, true);


   initialDeposit = AccountInfoDouble(ACCOUNT_BALANCE);
   EventSetTimer(1);
   return(INIT_SUCCEEDED);
}


//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   EventKillTimer();
   IndicatorRelease(hEMA_M15_Fast);
   IndicatorRelease(hEMA_M15_Slow);
   IndicatorRelease(hRSI_M1);
}


//+------------------------------------------------------------------+
void OnTimer()
{
   if(!TerminalInfoInteger(TERMINAL_CONNECTED) ||
      (ENUM_SYMBOL_TRADE_MODE)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_MODE) != SYMBOL_TRADE_MODE_FULL)
   {
      intraBarHigh = 0.0;
      intraBarLow  = 0.0;
      prevBid      = 0.0;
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


   // 1. درع سمّية التكات (Tick Toxicity Shield): كشف فجوات الأخبار المفاجئة
   if(prevBid > 0.0)
   {
      double tickGapPts = MathAbs(tick.bid - prevBid) / point;
      if(tickGapPts >= InpTickGapFreezePts)
      {
         toxicFreezeUntil = (ulong)tick.time + InpFreezeDurationSec;
         intraBarHigh = tick.bid;
         intraBarLow  = tick.bid;
         prevBid = tick.bid;
         return;
      }
   }
   prevBid = tick.bid;


   // 2. تحديث اليوم وصمام الأمان اليومي وحساب VWAP اليومي
   MqlDateTime dt;
   TimeToStruct(tick.time, dt);
   if(dt.day_of_year != trackedDay)
   {
      trackedDay     = dt.day_of_year;
      dayStartEquity = AccountInfoDouble(ACCOUNT_EQUITY);
      vwapSumPV      = 0.0;
      vwapSumVol     = 0.0;
      intraBarHigh   = tick.bid;
      intraBarLow    = tick.bid;
   }


   // تحديث VWAP اللحظي
   double tickVol = (tick.volume > 0) ? (double)tick.volume : 1.0;
   double midPrice = (tick.ask + tick.bid) * 0.5;
   vwapSumPV  += midPrice * tickVol;
   vwapSumVol += tickVol;
   double dailyVWAP = (vwapSumVol > 0.0) ? (vwapSumPV / vwapSumVol) : midPrice;


   // إيقاف التداول لبقية اليوم عند بلوغ حد الخسارة اليومي
   if(dayStartEquity > 0 && AccountInfoDouble(ACCOUNT_EQUITY) <= dayStartEquity * (1.0 - InpMaxDailyLossPct / 100.0))
      return;


   // 3. إدارة الصفقات المفتوحة بمنحنى الاستوب المتسارع (Parabolic Trailing)
   int openCount = 0;
   bool firstPosSecured = false;
   int firstPosDirection = 0;
   double firstPosProfitPts = 0.0;


   ManageParabolicPositions(tick.ask, tick.bid, point, stopsLevel,
                            openCount, firstPosSecured, firstPosDirection, firstPosProfitPts);


   // 4. فحص سلامة السوق وفترة التجميد والسبريد
   if((ulong)tick.time < toxicFreezeUntil) return;
   if(!IsMarketSafe(dt, spread))
   {
      intraBarHigh = tick.bid;
      intraBarLow  = tick.bid;
      return;
   }


   // 5. تحديث نبض شمعة الدقيقة الحالية (M1)
   datetime barTime = iTime(_Symbol, PERIOD_M1, 0);
   if(barTime != currentBarTime)
   {
      currentBarTime = barTime;
      intraBarHigh = tick.bid;
      intraBarLow  = tick.bid;
   }
   if(intraBarHigh == 0.0 || tick.bid > intraBarHigh) intraBarHigh = tick.bid;
   if(intraBarLow  == 0.0 || tick.bid < intraBarLow)  intraBarLow  = tick.bid;


   // 6. قراءة بوصلة الاتجاه المؤسسي (M15 EMA + Daily VWAP)
   if(CopyBuffer(hEMA_M15_Fast, 0, 0, 2, emaFastM15) < 2) return;
   if(CopyBuffer(hEMA_M15_Slow, 0, 0, 2, emaSlowM15) < 2) return;
   if(CopyBuffer(hRSI_M1, 0, 0, 2, rsiM1) < 2) return;


   bool bullishBias = (emaFastM15[0] > emaSlowM15[0] && tick.bid > dailyVWAP);
   bool bearishBias = (emaFastM15[0] < emaSlowM15[0] && tick.bid < dailyVWAP);


   double lotToUse = CalculateAdaptiveLot();


   // 7. منطق التعزيز الهرمي الآمن (فتح صفقة ثانية متزامنة فقط بعد تأمين الأولى على صفر مخاطرة)
   if(openCount == 1 && InpEnablePyramiding && firstPosSecured && firstPosProfitPts >= InpPyramidMinGainPts)
   {
      if(firstPosDirection == 1 && bullishBias && rsiM1[0] < 65.0)
      {
         double sl = NormalizeDouble(tick.ask - (InpStopLossPts * 0.7) * point, _Digits);
         trade.Buy(lotToUse, _Symbol, tick.ask, sl, 0, "MQ_Pyramid_Buy");
         return;
      }
      else if(firstPosDirection == -1 && bearishBias && rsiM1[0] > 35.0)
      {
         double sl = NormalizeDouble(tick.bid + (InpStopLossPts * 0.7) * point, _Digits);
         trade.Sell(lotToUse, _Symbol, tick.bid, sl, 0, "MQ_Pyramid_Sell");
         return;
      }
   }


   // منع فتح صفقات جديدة إذا كان هناك صفقة قائمة
   if(openCount > 0) return;


   // 8. قنص تمدد الـ 1 دولار داخل الدقيقة في اتجاه السيولة الكبرى فقط
   double dropFromHigh  = (intraBarHigh - tick.bid) / point;
   double bounceFromLow = (tick.bid - intraBarLow) / point;


   //--- زناد الشراء: الاتجاه العام صاعد + هبوط سريع داخل الدقيقة + تشبع RSI-3 + ارتداد صاعد
   if(bullishBias &&
      dropFromHigh >= InpRubberBandPts &&
      bounceFromLow >= InpSnapBackPts &&
      rsiM1[0] <= 15.0)
   {
      double sl = NormalizeDouble(tick.ask - InpStopLossPts * point, _Digits);
      if(trade.Buy(lotToUse, _Symbol, tick.ask, sl, 0, "MQ_Sniper_Buy"))
      {
         intraBarHigh = tick.bid;
         intraBarLow  = tick.bid;
      }
   }
   //--- زناد البيع: الاتجاه العام هابط + قفزة سريعة داخل الدقيقة + تشبع RSI-3 + ارتداد هابط
   else if(bearishBias &&
           bounceFromLow >= InpRubberBandPts &&
           dropFromHigh >= InpSnapBackPts &&
           rsiM1[0] >= 85.0)
   {
      double sl = NormalizeDouble(tick.bid + InpStopLossPts * point, _Digits);
      if(trade.Sell(lotToUse, _Symbol, tick.bid, sl, 0, "MQ_Sniper_Sell"))
      {
         intraBarHigh = tick.bid;
         intraBarLow  = tick.bid;
      }
   }
}


//+------------------------------------------------------------------+
//| منحنى الاستوب المتسارع (Parabolic Trailing) لحصد الذيل الكامل     |
//+------------------------------------------------------------------+
void ManageParabolicPositions(double ask, double bid, double point, long stopsLevel,
                              int &openCount, bool &firstSecured, int &firstDir, double &firstProfitPts)
{
   openCount = 0;
   firstSecured = false;
   firstDir = 0;
   firstProfitPts = 0.0;


   double minStopDist = (stopsLevel + 5) * point;


   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(!PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;


      openCount++;
      double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
      double currentSL = PositionGetDouble(POSITION_SL);
      long   posType   = PositionGetInteger(POSITION_TYPE);


      if(posType == POSITION_TYPE_BUY)
      {
         double profitPts = (bid - openPrice) / point;
         if(openCount == 1)
         {
            firstDir = 1;
            firstProfitPts = profitPts;
            if(currentSL >= openPrice) firstSecured = true;
         }


         // المرحلة 1: تغطية السبريد ونقل الاستوب لنقطة الأمان
         if(profitPts >= InpBreakEvenTrigger && currentSL < openPrice)
         {
            double newSL = NormalizeDouble(openPrice + InpBreakEvenLock * point, _Digits);
            if(bid - newSL >= minStopDist)
               trade.PositionModify(ticket, newSL, 0);
         }
         // المرحلة 2: تضييق الاستوب المتسارع كلما زاد الربح
         else if(profitPts > InpBreakEvenTrigger)
         {
            double dynamicTrail = 35.0;
            if(profitPts >= 120.0) dynamicTrail = 15.0;      // خنق السعر لحجز موجة 1.2$+
            else if(profitPts >= 80.0) dynamicTrail = 22.0;  // تضييق متوسط عند 0.80$


            double trailSL = NormalizeDouble(bid - dynamicTrail * point, _Digits);
            if(trailSL > currentSL + 5 * point && bid - trailSL >= minStopDist)
               trade.PositionModify(ticket, trailSL, 0);
         }
      }
      else if(posType == POSITION_TYPE_SELL)
      {
         double profitPts = (openPrice - ask) / point;
         if(openCount == 1)
         {
            firstDir = -1;
            firstProfitPts = profitPts;
            if(currentSL > 0 && currentSL <= openPrice) firstSecured = true;
         }


         if(profitPts >= InpBreakEvenTrigger && (currentSL > openPrice || currentSL == 0))
         {
            double newSL = NormalizeDouble(openPrice - InpBreakEvenLock * point, _Digits);
            if(newSL - ask >= minStopDist)
               trade.PositionModify(ticket, newSL, 0);
         }
         else if(profitPts > InpBreakEvenTrigger)
         {
            double dynamicTrail = 35.0;
            if(profitPts >= 120.0) dynamicTrail = 15.0;
            else if(profitPts >= 80.0) dynamicTrail = 22.0;


            double trailSL = NormalizeDouble(ask + dynamicTrail * point, _Digits);
            if((currentSL == 0 || trailSL < currentSL - 5 * point) && trailSL - ask >= minStopDist)
               trade.PositionModify(ticket, trailSL, 0);
         }
      }
   }
}


//+------------------------------------------------------------------+
//| حساب اللوت التراكمي المحمي مع سقف أمان                           |
//+------------------------------------------------------------------+
double CalculateAdaptiveLot()
{
   double minLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double lotStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);


   double lot = InpBaseLot;


   if(InpUseCompounding && initialDeposit > 0)
   {
      double currentBalance = AccountInfoDouble(ACCOUNT_BALANCE);
      if(currentBalance > initialDeposit)
      {
         double growthPct = ((currentBalance - initialDeposit) / initialDeposit) * 100.0;
         int steps = (int)(growthPct / InpStepUpProfitPct);
         lot = InpBaseLot + (steps * lotStep);
      }
   }


   lot = MathFloor(lot / lotStep) * lotStep;
   if(lot < minLot) lot = minLot;
   if(lot > maxLot) lot = maxLot;
   return NormalizeDouble(lot, 2);
}


//+------------------------------------------------------------------+
bool IsMarketSafe(const MqlDateTime &dt, long spread)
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
