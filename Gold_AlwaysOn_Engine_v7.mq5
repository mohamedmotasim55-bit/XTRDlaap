//+------------------------------------------------------------------+
//|                                   Gold_AlwaysOn_Engine_v7.mq5    |
//|        24/5 Always-On Intra-Minute Gold Oscillation Engine       |
//+------------------------------------------------------------------+
#property copyright "Gold Always-On Engine"
#property version   "7.00"
#property strict


#include <Trade\Trade.mqh>
CTrade trade;


//--- إعدادات رأس المال وحماية الحساب الصغير
input double   InpLotSize          = 0.01;     // حجم العقد الثابت
input double   InpMaxDailyLossPct  = 15.0;     // إيقاف التداول لبقية اليوم عند خسارة 15%
input ulong    InpMagicNumber      = 700700;   // الرقم السحري للمحرك


//--- إعدادات صيد اهتزازات شمعة الدقيقة (M1)
input int      InpWaveSwingPts     = 35;       // حجم الحركة داخل الدقيقة (35 نقطة)
input int      InpBounceConfirmPts = 8;        // تأكيد بداية الارتداد (8 نقاط)
input int      InpTakeProfitPts    = 38;       // هدف سريع فوق تكلفة الدخول (38 نقطة)
input int      InpStopLossPts      = 45;       // وقف خسارة صارم (45 نقطة)


//--- حارس ساعات التوقف اليومية (بتوقيت السيرفر - Rollover Guard)
input int      InpDeadHourStart    = 23;       // ساعة بدء التوقف الليلي (23:55)
input int      InpDeadMinStart     = 55;
input int      InpDeadHourEnd      = 1;        // ساعة استئناف العمل (01:05)
input int      InpDeadMinEnd       = 5;


//--- متغيرات حالة المحرك الداخلية
datetime currentBarTime   = 0;
double   waveHigh         = 0.0;
double   waveLow          = 0.0;
double   dayStartEquity   = 0.0;
int      trackedDayOfYear = -1;
bool     wasMarketClosed  = false;


//+------------------------------------------------------------------+
//| تهيئة المحرك وتشغيل المؤقت الزمني المستمر (Heartbeat)            |
//+------------------------------------------------------------------+
int OnInit()
{
   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints(20);
   trade.SetAsyncMode(false);


   // تشغيل نبض مراقبة كل 1 ثانية لضمان استمرارية المحرك 24/5
   EventSetTimer(1);
   ResetWaveState(0.0);


   Print("Gold Always-On Engine v7.0 Initialized Successfully.");
   return(INIT_SUCCEEDED);
}


//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   EventKillTimer();
}


//+------------------------------------------------------------------+
//| نبض المحرك المستقل (يعمل كل ثانية حتى أثناء توقف السوق)         |
//+------------------------------------------------------------------+
void OnTimer()
{
   // التحقق من اتصال المنصة بالسيرفر
   if(!TerminalInfoInteger(TERMINAL_CONNECTED))
   {
      wasMarketClosed = true;
      return;
   }


   // فحص حالة تداول الذهب (مفتوح أم مغلق في الويكند/الصيانة)
   ENUM_SYMBOL_TRADE_MODE tradeMode = (ENUM_SYMBOL_TRADE_MODE)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_MODE);
   if(tradeMode != SYMBOL_TRADE_MODE_FULL)
   {
      wasMarketClosed = true;
      return;
   }


   // إذا عاد السوق للعمل للتو بعد إغلاق أو انقطاع، نصفر الذاكرة فوراً
   if(wasMarketClosed)
   {
      MqlTick latest;
      if(SymbolInfoTick(_Symbol, latest))
      {
         ResetWaveState(latest.bid);
         wasMarketClosed = false;
         Print("Market Reopened - Wave State Reset Cleanly.");
      }
   }
}


//+------------------------------------------------------------------+
//| محرك التنفيذ اللحظي مع كل تكة سعرية                              |
//+------------------------------------------------------------------+
void OnTick()
{
   MqlTick tick;
   if(!SymbolInfoTick(_Symbol, tick)) return;


   // 1. فحص صمام الأمان اليومي (تحديث الرصيد عند بداية كل يوم تداول جديد)
   MqlDateTime dt;
   TimeToStruct(tick.time, dt);
   if(dt.day_of_year != trackedDayOfYear)
   {
      trackedDayOfYear = dt.day_of_year;
      dayStartEquity   = AccountInfoDouble(ACCOUNT_EQUITY);
      ResetWaveState(tick.bid);
   }


   // إيقاف الدخول لبقية اليوم إذا تم بلوغ حد الخسارة اليومي
   if(dayStartEquity > 0 && AccountInfoDouble(ACCOUNT_EQUITY) <= dayStartEquity * (1.0 - InpMaxDailyLossPct / 100.0))
      return;


   // 2. بوابة السوق وحارس فترة الصيانة الليلية (Rollover Guard)
   if(!IsTradingAllowedNow(dt))
   {
      ResetWaveState(tick.bid);
      return;
   }


   double point = SymbolInfoDouble(_Symbol, SYMBOL_POINT);


   // 3. تحديث شمعة الدقيقة الحالية
   datetime barTime = iTime(_Symbol, PERIOD_M1, 0);
   if(barTime != currentBarTime)
   {
      currentBarTime = barTime;
      ResetWaveState(tick.bid);
   }


   // 4. تتبع قمة وقاع الموجة الحالية داخل الدقيقة
   if(waveHigh == 0.0 || tick.bid > waveHigh) waveHigh = tick.bid;
   if(waveLow  == 0.0 || tick.bid < waveLow)  waveLow  = tick.bid;


   // 5. الانتظار حتى إغلاق الصفقة المفتوحة قبل اقتناص الموجة التالية
   if(HasOpenPosition()) return;


   double dropFromHigh  = (waveHigh - tick.bid) / point;
   double bounceFromLow = (tick.bid - waveLow) / point;


   //--- إشارة شراء: موجة هبوط داخل الدقيقة ثم بداية ارتداد صاعد
   if(dropFromHigh >= InpWaveSwingPts && bounceFromLow >= InpBounceConfirmPts)
   {
      double sl = NormalizeDouble(tick.ask - InpStopLossPts * point, _Digits);
      double tp = NormalizeDouble(tick.ask + InpTakeProfitPts * point, _Digits);
      if(trade.Buy(InpLotSize, _Symbol, tick.ask, sl, tp, "Pulse24x5_Buy"))
      {
         ResetWaveState(tick.bid);
      }
   }
   //--- إشارة بيع: موجة صعود داخل الدقيقة ثم بداية ارتداد هابط
   else if(bounceFromLow >= InpWaveSwingPts && dropFromHigh >= InpBounceConfirmPts)
   {
      double sl = NormalizeDouble(tick.bid + InpStopLossPts * point, _Digits);
      double tp = NormalizeDouble(tick.bid - InpTakeProfitPts * point, _Digits);
      if(trade.Sell(InpLotSize, _Symbol, tick.bid, sl, tp, "Pulse24x5_Sell"))
      {
         ResetWaveState(tick.bid);
      }
   }
}


//+------------------------------------------------------------------+
//| تصفير قمة وقاع الموجة لبدء قياس موجة جديدة داخل نفس الدقيقة      |
//+------------------------------------------------------------------+
void ResetWaveState(double price)
{
   waveHigh = price;
   waveLow  = price;
}


//+------------------------------------------------------------------+
//| التحقق من صلاحية الوقت وحالة السوق (تجنب الإغلاق الليلي والجمعة) |
//+------------------------------------------------------------------+
bool IsTradingAllowedNow(const MqlDateTime &dt)
{
   // التحقق من تفعيل التداول الآلي في المنصة والحساب
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !AccountInfoInteger(ACCOUNT_TRADE_ALLOWED))
      return false;


   ENUM_SYMBOL_TRADE_MODE mode = (ENUM_SYMBOL_TRADE_MODE)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_MODE);
   if(mode != SYMBOL_TRADE_MODE_FULL)
      return false;


   // تجنب فترة الصيانة اليومية (23:55 إلى 01:05 بتوقيت السيرفر)
   int currentMinutes = dt.hour * 60 + dt.min;
   int deadStartMin   = InpDeadHourStart * 60 + InpDeadMinStart;
   int deadEndMin     = InpDeadHourEnd * 60 + InpDeadMinEnd;


   if(currentMinutes >= deadStartMin || currentMinutes <= deadEndMin)
      return false;


   // التوقف مساء الجمعة قبل الإغلاق بساعتين (الساعة 22:00 بتوقيت السيرفر)
   if(dt.day_of_week == 5 && dt.hour >= 22)
      return false;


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
