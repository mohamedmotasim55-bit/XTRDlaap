//+------------------------------------------------------------------+
//|                                           Gold_HFT_MicroFlow.mq5 |
//|          High-Frequency Tick Imbalance & Micro-Stop Scalper      |
//+------------------------------------------------------------------+
#property copyright "Gold HFT Engine"
#property version   "3.00"
#property strict


#include <Trade\Trade.mqh>
CTrade trade;


//--- إعدادات التردد العالي والسيولة
input double   InpLotSize           = 0.01;     // حجم العقد
input int      InpMaxSpread         = 28;       // أقصى سبريد مسموح بالنقاط (28 Point = 2.8 Pips)
input int      InpTickWindowSize    = 12;       // عدد التكات الأخيرة لقياس الضغط اللحظي
input int      InpMinSameDirTicks   = 9;        // أقل عدد تكات في نفس الاتجاه (اختلال التوازن)
input double   InpMinImpulsePoints  = 40;       // أقل اندفاع سعري خلال هذه التكات (40 نقطة)


//--- هندسة الأوامر المعلقة الدقيقة (Pending Stop Trap)
input int      InpPendingOffsetPts  = 15;       // مسافة وضع الأمر المعلق أمام السعر
input int      InpPendingLifeSec    = 3;        // عمر الأمر المعلق بالثواني قبل الإلغاء التلقائي


//--- إدارة الصفقة والتغلب على السبريد
input int      InpStopLossPoints    = 60;       // وقف خسارة ضيق (60 نقطة)
input int      InpTakeProfitPoints  = 95;       // هدف أكبر من 3.5× السبريد (95 نقطة)
input int      InpBreakEvenTrigger  = 45;       // تفعيل نقطة التعادل عند ربح 45 نقطة
input int      InpBreakEvenLock     = 15;       // تأمين 15 نقطة صافية فوق السبريد
input int      InpTrailingDist      = 35;       // ملاحقة الربح بمسافة 35 نقطة
input int      InpCooldownMs        = 1500;     // فترة تبريد 1.5 ثانية فقط بين الفرص
input ulong    InpMagicNumber       = 300300;   // الرقم السحري


//--- مصفوفة دائرية (Ring Buffer) فائقة السرعة للتكات
struct MicroTick {
   double bid;
   double ask;
   ulong  time_msc;
};
MicroTick tickRing[128];
int       ringHead  = 0;
int       ringCount = 0;
ulong     lastActionMsc = 0;
ulong     pendingCreatedMsc = 0;


//+------------------------------------------------------------------+
int OnInit()
{
   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints(20);
   trade.SetAsyncMode(false); // تنفيذ فوري متزامن
   return(INIT_SUCCEEDED);
}


//+------------------------------------------------------------------+
void OnTick()
{
   MqlTick latest;
   if(!SymbolInfoTick(_Symbol, latest)) return;


   double point  = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   long   spread = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   long   stopsLevel = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);


   // 1. تخزين التكة في الذاكرة الدائرية بسرعة O(1)
   PushTick(latest);


   // 2. إدارة الصفقات المفتوحة (تأمين السبريد + ملاحقة الربح)
   ManagePositions(latest.ask, latest.bid, point, stopsLevel);


   // 3. إدارة الأوامر المعلقة المنتهية الصلاحية (إلغاء فوري إذا لم تتفعل خلال 3 ثوانٍ)
   CleanExpiredPendingOrders(latest.time_msc);


   // 4. منع تداخل الأوامر في نفس اللحظة
   if(HasActivePositionOrOrder()) return;


   // 5. فلتر التبريد بالملي ثانية (1500ms)
   if(latest.time_msc - lastActionMsc < (ulong)InpCooldownMs) return;


   // 6. بوابة السبريد الصارمة لحماية التردد العالي
   if(spread > InpMaxSpread) return;


   // 7. تحليل اختلال توازن التكات (Tick Imbalance & Velocity)
   if(ringCount < InpTickWindowSize) return;


   int upTicks = 0, downTicks = 0;
   double oldestBid = GetRingTick(InpTickWindowSize - 1).bid;
   double newestBid = GetRingTick(0).bid;
   double netMovePts = (newestBid - oldestBid) / point;


   for(int i = 0; i < InpTickWindowSize - 1; i++)
   {
      double curr = GetRingTick(i).bid;
      double prev = GetRingTick(i + 1).bid;
      if(curr > prev) upTicks++;
      else if(curr < prev) downTicks++;
   }


   double minAllowedDist = MathMax((double)InpPendingOffsetPts, (double)stopsLevel + 5.0);


   //--- إشارة HFT شراء: ضغط تكات صاعد + اندفاع يتجاوز 40 نقطة -> وضع BuyStop
   if(upTicks >= InpMinSameDirTicks && netMovePts >= InpMinImpulsePoints)
   {
      double entryPrice = NormalizeDouble(latest.ask + minAllowedDist * point, _Digits);
      double sl = NormalizeDouble(entryPrice - InpStopLossPoints * point, _Digits);
      double tp = NormalizeDouble(entryPrice + InpTakeProfitPoints * point, _Digits);


      if(trade.BuyStop(InpLotSize, entryPrice, _Symbol, sl, tp, ORDER_TIME_GTC, 0, "HFT_BuyStop"))
      {
         pendingCreatedMsc = latest.time_msc;
         lastActionMsc = latest.time_msc;
      }
   }
   //--- إشارة HFT بيع: ضغط تكات هابط + اندفاع يتجاوز 40 نقطة -> وضع SellStop
   else if(downTicks >= InpMinSameDirTicks && netMovePts <= -InpMinImpulsePoints)
   {
      double entryPrice = NormalizeDouble(latest.bid - minAllowedDist * point, _Digits);
      double sl = NormalizeDouble(entryPrice + InpStopLossPoints * point, _Digits);
      double tp = NormalizeDouble(entryPrice - InpTakeProfitPoints * point, _Digits);


      if(trade.SellStop(InpLotSize, entryPrice, _Symbol, sl, tp, ORDER_TIME_GTC, 0, "HFT_SellStop"))
      {
         pendingCreatedMsc = latest.time_msc;
         lastActionMsc = latest.time_msc;
      }
   }
}


//+------------------------------------------------------------------+
//| تخزين التكات في مصفوفة دائرية без أي إزاحة للذاكرة                |
//+------------------------------------------------------------------+
void PushTick(const MqlTick &t)
{
   tickRing[ringHead].bid = t.bid;
   tickRing[ringHead].ask = t.ask;
   tickRing[ringHead].time_msc = t.time_msc;
   ringHead = (ringHead + 1) % 128;
   if(ringCount < 128) ringCount++;
}


MicroTick GetRingTick(int indexFromNewest)
{
   int idx = (ringHead - 1 - indexFromNewest + 128) % 128;
   return tickRing[idx];
}


//+------------------------------------------------------------------+
//| إلغاء الأوامر المعلقة التي لم تتفعل خلال 3 ثوانٍ (تجنب الفخاخ)    |
//+------------------------------------------------------------------+
void CleanExpiredPendingOrders(ulong nowMsc)
{
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong ticket = OrderGetTicket(i);
      if(!OrderSelect(ticket)) continue;
      if(OrderGetString(ORDER_SYMBOL) != _Symbol) continue;
      if(OrderGetInteger(ORDER_MAGIC) != InpMagicNumber) continue;


      if(nowMsc - pendingCreatedMsc >= (ulong)(InpPendingLifeSec * 1000))
      {
         trade.OrderDelete(ticket);
         lastActionMsc = nowMsc;
      }
   }
}


//+------------------------------------------------------------------+
//| إدارة الصفقات المفتوحة مع فحص Stops Level                        |
//+------------------------------------------------------------------+
void ManagePositions(double ask, double bid, double point, long stopsLevel)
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
      double currentTP = PositionGetDouble(POSITION_TP);
      long   posType   = PositionGetInteger(POSITION_TYPE);


      if(posType == POSITION_TYPE_BUY)
      {
         double profitPts = (bid - openPrice) / point;
         if(profitPts >= InpBreakEvenTrigger && currentSL < openPrice)
         {
            double newSL = NormalizeDouble(openPrice + InpBreakEvenLock * point, _Digits);
            if(bid - newSL >= minStopDist)
               trade.PositionModify(ticket, newSL, currentTP);
         }
         else if(profitPts > InpBreakEvenTrigger + 15)
         {
            double trailSL = NormalizeDouble(bid - InpTrailingDist * point, _Digits);
            if(trailSL > currentSL + 5 * point && bid - trailSL >= minStopDist)
               trade.PositionModify(ticket, trailSL, currentTP);
         }
      }
      else if(posType == POSITION_TYPE_SELL)
      {
         double profitPts = (openPrice - ask) / point;
         if(profitPts >= InpBreakEvenTrigger && (currentSL > openPrice || currentSL == 0))
         {
            double newSL = NormalizeDouble(openPrice - InpBreakEvenLock * point, _Digits);
            if(newSL - ask >= minStopDist)
               trade.PositionModify(ticket, newSL, currentTP);
         }
         else if(profitPts > InpBreakEvenTrigger + 15)
         {
            double trailSL = NormalizeDouble(ask + InpTrailingDist * point, _Digits);
            if((currentSL == 0 || trailSL < currentSL - 5 * point) && trailSL - ask >= minStopDist)
               trade.PositionModify(ticket, trailSL, currentTP);
         }
      }
   }
}


//+------------------------------------------------------------------+
bool HasActivePositionOrOrder()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket) &&
         PositionGetString(POSITION_SYMBOL) == _Symbol &&
         PositionGetInteger(POSITION_MAGIC) == InpMagicNumber)
         return true;
   }
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong ticket = OrderGetTicket(i);
      if(OrderSelect(ticket) &&
         OrderGetString(ORDER_SYMBOL) == _Symbol &&
         OrderGetInteger(ORDER_MAGIC) == InpMagicNumber)
         return true;
   }
   return false;
}
