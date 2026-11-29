//+------------------------------------------------------------------+
//|                                  Gold24x7_TrailingHarvester.mq5  |
//|                  24/7 Gold Volatility & Micro-Trailing Engine    |
//+------------------------------------------------------------------+
#property copyright "Gold 24/7 Scalper"
#property version   "2.00"
#property strict


#include <Trade\Trade.mqh>
CTrade trade;


//--- إعدادات التشغيل 24/7 والسبريد
input double   InpLotSize          = 0.01;     // حجم العقد
input int      InpMaxSpread        = 220;      // أقصى سبريد مسموح (220 Point = 2.2$ حركة ذهب)
input int      InpCooldownSec      = 15;       // فترة تبريد قصيرة (15 ثانية) بين الصفقات
input ulong    InpMagicNumber      = 998877;   // الرقم السحري للبوت


//--- إعدادات اقتناص الذبذبة (Momentum Breakout)
input double   InpImpulsePoints    = 80;       // حركة 0.80 دولار سريعة لاقتناص بداية الموجة
input int      InpImpulseWindowSec = 5;        // خلال 5 ثوانٍ فقط


//--- هندسة الاستوب المتحرك فقط (بدون TP)
input int      InpInitialSL        = 150;      // وقف خسارة مبدئي للحماية (1.50 دولار)
input int      InpExtraCoverPoints = 15;       // ربح إضافي فوق السبريد لتفعيل نقطة التعادل
input int      InpLockProfitPoints = 5;        // تأمين 5 نقاط ربح صافي عند نقطة التعادل
input int      InpTrailingDistance = 30;       // مسافة ملاحقة الاستوب خلف السعر (0.30 دولار)
input int      InpTrailingStep     = 5;        // تحديث الاستوب كل 5 نقاط حركة (0.05 دولار)


//--- مصفوفة التكات السعرية
struct TickRecord {
   double   bid;
   datetime time;
};
TickRecord ticks[];
datetime lastCloseTime = 0;


//+------------------------------------------------------------------+
int OnInit()
{
   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints(25);
   return(INIT_SUCCEEDED);
}


//+------------------------------------------------------------------+
void OnTick()
{
   double ask   = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid   = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double point = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   long   spread= SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);


   // 1. تسجيل التكة الحالية وتحديث الاستوب المتحرك أولاً بأول (أولوية قصوى)
   StoreTick(bid, TimeCurrent());
   RunDynamicTrailing(ask, bid, point, spread);


   // 2. إذا كانت هناك صفقة مفتوحة، لا تفتح صفقة ثانية
   if(HasOpenPosition()) return;


   // 3. فلتر التبريد السريع (15 ثانية) لمنع الدخول في نفس اللحظة مرتين
   if(TimeCurrent() - lastCloseTime < InpCooldownSec) return;


   // 4. الحارس الآلي للعمل 24/7: إيقاف الدخول تلقائياً إذا اتسع السبريد ليلاً أو وقت الأخبار
   if(spread > InpMaxSpread) return;


   // 5. حماية الهامش الحر
   if(AccountInfoDouble(ACCOUNT_MARGIN_FREE) < 3.0) return;


   // 6. حساب اندفاع السعر خلال آخر 5 ثوانٍ (ركوب الموجة مع اتجاه الذبذبة)
   double movePoints = GetRecentMovePoints(bid, point);


   //--- اندفاع صعودي سريع -> شراء فوري لركوب موجة الـ 1 دولار بدون سقف (TP = 0)
   if(movePoints >= InpImpulsePoints)
   {
      double sl = NormalizeDouble(ask - InpInitialSL * point, _Digits);
      trade.Buy(InpLotSize, _Symbol, ask, sl, 0, "24/7 Impulse Buy");
   }
   //--- اندفاع هبوطي سريع -> بيع فوري لركوب موجة الهبوط بدون سقف (TP = 0)
   else if(movePoints <= -InpImpulsePoints)
   {
      double sl = NormalizeDouble(bid + InpInitialSL * point, _Digits);
      trade.Sell(InpLotSize, _Symbol, bid, sl, 0, "24/7 Impulse Sell");
   }
}


//+------------------------------------------------------------------+
//| هندسة الاستوب المتحرك الذكي المرتبط بالسبريد اللحظي              |
//+------------------------------------------------------------------+
void RunDynamicTrailing(double ask, double bid, double point, long currentSpread)
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(!PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;


      double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
      double currentSL = PositionGetDouble(POSITION_SL);
      long   posType   = PositionGetInteger(POSITION_TYPE);


      // المسافة المطلوبة لتغطية السبريد + ربح بسيط
      double breakEvenTrigger = (currentSpread + InpExtraCoverPoints) * point;


      if(posType == POSITION_TYPE_BUY)
      {
         double profitDist = bid - openPrice;


         // المرحلة 1: تغطية السبريد ونقل الاستوب لنقطة الأمان فوراً
         if(profitDist >= breakEvenTrigger && currentSL < openPrice)
         {
            double safeSL = NormalizeDouble(openPrice + InpLockProfitPoints * point, _Digits);
            trade.PositionModify(ticket, safeSL, 0);
         }
         // المرحلة 2: الملاحقة اللصيقة بالتكة لحصد كل ذبذبة
         else if(profitDist > breakEvenTrigger)
         {
            double targetSL = NormalizeDouble(bid - InpTrailingDistance * point, _Digits);
            if(targetSL - currentSL >= InpTrailingStep * point)
            {
               trade.PositionModify(ticket, targetSL, 0);
            }
         }
      }
      else if(posType == POSITION_TYPE_SELL)
      {
         double profitDist = openPrice - ask;


         // المرحلة 1: تغطية السبريد ونقل الاستوب لنقطة الأمان فوراً
         if(profitDist >= breakEvenTrigger && (currentSL > openPrice || currentSL == 0))
         {
            double safeSL = NormalizeDouble(openPrice - InpLockProfitPoints * point, _Digits);
            trade.PositionModify(ticket, safeSL, 0);
         }
         // المرحلة 2: الملاحقة اللصيقة بالتكة لحصد كل ذبذبة
         else if(profitDist > breakEvenTrigger)
         {
            double targetSL = NormalizeDouble(ask + InpTrailingDistance * point, _Digits);
            if(currentSL == 0 || (currentSL - targetSL >= InpTrailingStep * point))
            {
               trade.PositionModify(ticket, targetSL, 0);
            }
         }
      }
   }
}


//+------------------------------------------------------------------+
void StoreTick(double bid, datetime now)
{
   int sz = ArraySize(ticks);
   ArrayResize(ticks, sz + 1);
   ticks[sz].bid  = bid;
   ticks[sz].time = now;


   int cut = 0;
   for(int i = 0; i < ArraySize(ticks); i++)
   {
      if(now - ticks[i].time > InpImpulseWindowSec) cut++;
      else break;
   }
   if(cut > 0) ArrayRemove(ticks, 0, cut);
}


//+------------------------------------------------------------------+
double GetRecentMovePoints(double currentBid, double point)
{
   if(ArraySize(ticks) < 2) return 0.0;
   return (currentBid - ticks[0].bid) / point;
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


//+------------------------------------------------------------------+
//| تسجيل وقت إغلاق آخر صفقة لتفعيل التبريد السريع                   |
//+------------------------------------------------------------------+
void OnTradeTransaction(const MqlTradeTransaction& trans,
                        const MqlTradeRequest& request,
                        const MqlTradeResult& result)
{
   if(trans.type == TRADE_TRANSACTION_DEAL_ADD)
   {
      if(HistoryDealSelect(trans.deal))
      {
         if(HistoryDealGetInteger(trans.deal, DEAL_MAGIC) == InpMagicNumber &&
            HistoryDealGetInteger(trans.deal, DEAL_ENTRY) == DEAL_ENTRY_OUT)
         {
            lastCloseTime = TimeCurrent();
         }
      }
   }
}
