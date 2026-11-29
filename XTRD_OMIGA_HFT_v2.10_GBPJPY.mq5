//+------------------------------------------------------------------+
//| XTRD_OMIGA_HFT_v2.10_GBPJPY.mq5                                  |
//| Tick-Imbalance Impulse engine - no candle-close dependency        |
//| Research build: validate in MT5 Strategy Tester / demo first.    |
//+------------------------------------------------------------------+
#property strict
#property version "2.10"
#property description "GBPJPY.m tick-driven impulse/imbalance scalper with centralized risk gate."

#include <Trade/Trade.mqh>
CTrade trade;

input group "01 - Symbol / execution"
input string InpSymbol                  = "GBPJPY.m";
input ulong  InpMagic                   = 29112026;
input bool   InpEnableTrading           = false;
input int    InpDeviationPoints         = 20;
input int    InpMaxTickAgeMs            = 5000;

input group "02 - Tick Impulse engine (works before M1 closes)"
input int    InpBufferTicks             = 512;
input int    InpFastWindowTicks         = 8;
input int    InpSlowWindowTicks         = 32;
input int    InpMinTicks                = 40;
input double InpMinImbalance            = 0.62;
input double InpMinEfficiency           = 0.28;
input double InpMinImpulsePoints        = 5.0;
input double InpMinAcceleration         = 0.0;
input int    InpSignalCooldownMs        = 1000;
input double InpMinSignalScore          = 72.0;

input group "03 - Costs / spread"
input double InpMaxSpreadPoints         = 35.0;
input double InpSpreadCostUSD           = 0.16;
input double InpOtherCostUSD            = 0.03;
input double InpCostReferenceLots       = 0.01;
input double InpMinNetTargetUSD         = 0.30;
input double InpMaxNetTargetUSD         = 1.00;

input group "04 - Risk / concurrency"
input double InpRiskBudgetPercent       = 10.0; // Research setting; high risk on a $10 account
input double InpDailyLossLimitPercent   = 10.0;
input double InpPeakDrawdownLimitPct    = 20.0;
input double InpStopPoints              = 80.0;
input int    InpMaxPositions            = 2;
input double InpMaxLotsPerPosition      = 0.01;
input double InpMaxAggregateLots        = 0.02;
input double InpFreeMarginReservePct    = 35.0;
input int    InpMaxHoldingSeconds       = 90;
input double InpBreakEvenTriggerUSD     = 0.18;
input double InpBreakEvenOffsetPoints   = 2.0;
input int    InpLossStreakLimit         = 3;
input int    InpLossCooldownSeconds     = 180;

input group "05 - Diagnostics"
input bool   InpCSVLogging              = true;
input bool   InpVerbose                 = true;

struct TickRec { double bid, ask, mid; long ms; };
TickRec ticks[];
int head=0, count_ticks=0;
string sym="";
double point_size=0, tick_size=0;
int digits_count=0;
long last_entry_ms=0;
datetime day_start=0, cooldown_until=0;
double day_equity=0, peak_equity=0;
int loss_streak=0;
bool halted=false;
string halt_reason="";
int log_handle=INVALID_HANDLE;

double Clamp(double x,double lo,double hi) { return MathMax(lo,MathMin(hi,x)); }

void LogMsg(string s) { if(InpVerbose) Print("[OMIGA 2.10] ",s); }
void Csv(string ev,string detail)
{
   if(log_handle==INVALID_HANDLE) return;
   FileWrite(log_handle,TimeToString(TimeCurrent(),TIME_DATE|TIME_SECONDS),ev,sym,detail);
   FileFlush(log_handle);
}
double NPrice(double p)
{
   if(tick_size>0) p=MathRound(p/tick_size)*tick_size;
   return NormalizeDouble(p,digits_count);
}
double NVolume(double v)
{
   double mn=SymbolInfoDouble(sym,SYMBOL_VOLUME_MIN);
   double mx=SymbolInfoDouble(sym,SYMBOL_VOLUME_MAX);
   double st=SymbolInfoDouble(sym,SYMBOL_VOLUME_STEP);
   if(mn<=0 || st<=0 || v+1e-10<mn) return 0;
   v=MathMin(v,MathMin(mx,InpMaxLotsPerPosition));
   v=MathFloor(v/st+1e-9)*st;
   v=NormalizeDouble(v,3);
   if(v+1e-10<mn) return 0;
   return v;
}
bool Quote(MqlTick &q)
{
   if(!SymbolInfoTick(sym,q) || q.bid<=0 || q.ask<=q.bid) return false;
   long now=(long)TimeCurrent()*1000;
   if(q.time_msc>0 && now-q.time_msc>InpMaxTickAgeMs) return false;
   return true;
}
void PushTick(MqlTick &q)
{
   ticks[head].bid=q.bid; ticks[head].ask=q.ask;
   ticks[head].mid=(q.bid+q.ask)*0.5; ticks[head].ms=q.time_msc;
   head=(head+1)%ArraySize(ticks);
   if(count_ticks<ArraySize(ticks)) count_ticks++;
}
TickRec Ago(int n)
{
   int ix=(head-1-n+ArraySize(ticks)*2)%ArraySize(ticks);
   return ticks[ix];
}
double SpreadPts()
{
   MqlTick q;
   if(!SymbolInfoTick(sym,q) || point_size<=0) return 1e9;
   return (q.ask-q.bid)/point_size;
}
double CostUSD(double lots)
{
   return (InpSpreadCostUSD+InpOtherCostUSD)*(lots/MathMax(0.000001,InpCostReferenceLots));
}
bool ProfitCalc(ENUM_ORDER_TYPE type,double lots,double a,double b,double &p)
{
   return OrderCalcProfit(type,sym,lots,a,b,p);
}
int OurPositions(double &lots,double &risk)
{
   int n=0; lots=0; risk=0;
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong t=PositionGetTicket(i);
      if(t==0 || !PositionSelectByTicket(t)) continue;
      if(PositionGetString(POSITION_SYMBOL)!=sym || (ulong)PositionGetInteger(POSITION_MAGIC)!=InpMagic) continue;
      n++;
      double v=PositionGetDouble(POSITION_VOLUME); lots+=v;
      double sl=PositionGetDouble(POSITION_SL);
      if(sl>0)
      {
         ENUM_POSITION_TYPE pt=(ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
         ENUM_ORDER_TYPE ot=(pt==POSITION_TYPE_BUY?ORDER_TYPE_BUY:ORDER_TYPE_SELL);
         double p=0;
         if(ProfitCalc(ot,v,PositionGetDouble(POSITION_PRICE_OPEN),sl,p)) risk+=MathMax(0.0,-p);
      }
   }
   return n;
}
bool DayRiskOK()
{
   double eq=AccountInfoDouble(ACCOUNT_EQUITY);
   if(day_equity<=0) return false;
   if(eq<=day_equity*(1.0-InpDailyLossLimitPercent/100.0)) { halted=true; halt_reason="Daily loss limit"; }
   if(peak_equity>0 && eq<=peak_equity*(1.0-InpPeakDrawdownLimitPct/100.0)) { halted=true; halt_reason="Peak drawdown limit"; }
   return !halted && TimeCurrent()>=cooldown_until;
}
void UpdateEquityLimits()
{
   MqlDateTime dt; TimeToStruct(TimeCurrent(),dt); dt.hour=0; dt.min=0; dt.sec=0;
   datetime today=StructToTime(dt);
   double eq=AccountInfoDouble(ACCOUNT_EQUITY);
   if(today!=day_start)
   {
      day_start=today; day_equity=eq; halted=false; halt_reason="";
      loss_streak=0;
   }
   if(eq>peak_equity) peak_equity=eq;
}
bool TickFeatures(double &imb,double &eff,double &move,double &accel,double &score,int &dir)
{
   imb=eff=move=accel=score=0; dir=0;
   if(count_ticks<MathMax(InpMinTicks,InpSlowWindowTicks+2)) return false;
   int fastN=MathMin(InpFastWindowTicks,count_ticks-1);
   int slowN=MathMin(InpSlowWindowTicks,count_ticks-1);
   TickRec now= Ago(0), fast=Ago(fastN), slow=Ago(slowN);
   double up=0,down=0,path=0;
   for(int i=0;i<slowN;i++)
   {
      double d=Ago(i).mid-Ago(i+1).mid;
      path+=MathAbs(d);
      if(d>0) up+=d; else if(d<0) down-=d;
   }
   double total=up+down;
   if(total<=0 || path<=0) return false;
   imb=(up-down)/total;
   move=(now.mid-slow.mid)/point_size;
   double fastMove=(now.mid-fast.mid)/point_size;
   eff=MathAbs(now.mid-slow.mid)/path;
   double dtFast=MathMax(0.001,(now.ms-fast.ms)/1000.0);
   double dtSlow=MathMax(0.001,(now.ms-slow.ms)/1000.0);
   double vf=fastMove/dtFast, vs=move/dtSlow;
   accel=vf-vs;
   dir=(imb>0?1:-1);
   double aligned=(dir*move>0?1.0:0.0);
   score=40.0+MathAbs(imb)*28.0+eff*18.0+MathMin(14.0,MathAbs(move)*0.8);
   if(!aligned) score-=20.0;
   return true;
}
double TargetPrice(ENUM_ORDER_TYPE type,double entry,double lots,double netUSD)
{
   double needed=netUSD+CostUSD(lots);
   double lo=0,hi=point_size*10000;
   for(int i=0;i<48;i++)
   {
      double d=(lo+hi)*0.5, p=0;
      double close=(type==ORDER_TYPE_BUY?entry+d:entry-d);
      if(!ProfitCalc(type,lots,entry,close,p)) return 0;
      if(p<needed) lo=d; else hi=d;
   }
   return NPrice(type==ORDER_TYPE_BUY?entry+hi:entry-hi);
}
bool TryEntry(int dir,double score,double imb,double eff,double move)
{
   if(!InpEnableTrading || !DayRiskOK() || score<InpMinSignalScore) return false;
   long now=(long)TimeCurrent()*1000;
   if(now-last_entry_ms<InpSignalCooldownMs) return false;
   if(SpreadPts()>InpMaxSpreadPoints) return false;
   MqlTick q; if(!Quote(q)) return false;
   ENUM_ORDER_TYPE type=(dir>0?ORDER_TYPE_BUY:ORDER_TYPE_SELL);
   double entry=(dir>0?q.ask:q.bid);
   double volMin=SymbolInfoDouble(sym,SYMBOL_VOLUME_MIN);
   double lots=NVolume(volMin);
   if(lots<=0) { LogMsg("Rejected: broker minimum volume is above configured lot cap."); return false; }
   double sl=NPrice(dir>0?entry-InpStopPoints*point_size:entry+InpStopPoints*point_size);
   double p=0;
   if(!ProfitCalc(type,lots,entry,sl,p)) return false;
   double risk=MathMax(0.0,-p);
   double openLots=0,openRisk=0;
   int n=OurPositions(openLots,openRisk);
   double eq=AccountInfoDouble(ACCOUNT_EQUITY);
   if(n>=InpMaxPositions || openLots+lots>InpMaxAggregateLots+1e-9) return false;
   if(openRisk+risk>eq*InpRiskBudgetPercent/100.0) return false;
   if(AccountInfoDouble(ACCOUNT_MARGIN_FREE)<=eq*InpFreeMarginReservePct/100.0) return false;

   double target=Clamp(InpMinNetTargetUSD,InpMinNetTargetUSD,InpMaxNetTargetUSD);
   double tp=TargetPrice(type,entry,lots,target);
   if(tp<=0) return false;

   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(InpDeviationPoints);
   trade.SetTypeFillingBySymbol(sym);
   trade.SetAsyncMode(false);
   bool ok=(dir>0?trade.Buy(lots,sym,0,sl,tp,"OMIGA|TickImbalanceImpulse"):
                     trade.Sell(lots,sym,0,sl,tp,"OMIGA|TickImbalanceImpulse"));
   string detail=StringFormat("dir=%d score=%.1f imbalance=%.3f efficiency=%.3f movePts=%.1f lots=%.3f rc=%u %s",
      dir,score,imb,eff,move,lots,trade.ResultRetcode(),trade.ResultRetcodeDescription());
   LogMsg(detail); Csv(ok?"ENTRY":"REJECT",detail);
   if(ok) last_entry_ms=now;
   return ok;
}
void ManagePositions()
{
   MqlTick q; if(!SymbolInfoTick(sym,q)) return;
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong t=PositionGetTicket(i);
      if(t==0 || !PositionSelectByTicket(t)) continue;
      if(PositionGetString(POSITION_SYMBOL)!=sym || (ulong)PositionGetInteger(POSITION_MAGIC)!=InpMagic) continue;
      double profit=PositionGetDouble(POSITION_PROFIT);
      double sl=PositionGetDouble(POSITION_SL), tp=PositionGetDouble(POSITION_TP);
      double open=PositionGetDouble(POSITION_PRICE_OPEN);
      double vol=PositionGetDouble(POSITION_VOLUME);
      ENUM_POSITION_TYPE pt=(ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      int age=(int)(TimeCurrent()-(datetime)PositionGetInteger(POSITION_TIME));
      if(profit>=InpMinNetTargetUSD+CostUSD(vol)) { trade.PositionClose(t); continue; }
      if(age>=InpMaxHoldingSeconds) { trade.PositionClose(t); continue; }
      if(profit>=InpBreakEvenTriggerUSD && sl>0)
      {
         double newSL=NPrice(pt==POSITION_TYPE_BUY?open+InpBreakEvenOffsetPoints*point_size:open-InpBreakEvenOffsetPoints*point_size);
         if((pt==POSITION_TYPE_BUY && newSL>sl)||(pt==POSITION_TYPE_SELL && newSL<sl))
            trade.PositionModify(t,newSL,tp);
      }
   }
}
void OnTradeTransaction(const MqlTradeTransaction &trans,const MqlTradeRequest &req,const MqlTradeResult &res)
{
   if(trans.type!=TRADE_TRANSACTION_DEAL_ADD || trans.deal==0 || !HistoryDealSelect(trans.deal)) return;
   if(HistoryDealGetString(trans.deal,DEAL_SYMBOL)!=sym || (ulong)HistoryDealGetInteger(trans.deal,DEAL_MAGIC)!=InpMagic) return;
   if((ENUM_DEAL_ENTRY)HistoryDealGetInteger(trans.deal,DEAL_ENTRY)!=DEAL_ENTRY_OUT) return;
   double net=HistoryDealGetDouble(trans.deal,DEAL_PROFIT)+HistoryDealGetDouble(trans.deal,DEAL_COMMISSION)+HistoryDealGetDouble(trans.deal,DEAL_SWAP);
   if(net<0) loss_streak++; else if(net>0) loss_streak=0;
   if(loss_streak>=InpLossStreakLimit) cooldown_until=TimeCurrent()+InpLossCooldownSeconds;
   Csv("CLOSE",StringFormat("net=%.2f lossStreak=%d",net,loss_streak));
}
int OnInit()
{
   sym=(InpSymbol==""?_Symbol:InpSymbol);
   if(!SymbolSelect(sym,true)) return INIT_FAILED;
   point_size=SymbolInfoDouble(sym,SYMBOL_POINT);
   tick_size=SymbolInfoDouble(sym,SYMBOL_TRADE_TICK_SIZE);
   digits_count=(int)SymbolInfoInteger(sym,SYMBOL_DIGITS);
   if(point_size<=0 || tick_size<=0) return INIT_FAILED;
   ArrayResize(ticks,MathMax(128,InpBufferTicks));
   ENUM_ACCOUNT_MARGIN_MODE mode=(ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE);
   if(InpMaxPositions>1 && mode!=ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
      LogMsg("WARNING: account is not hedging; simultaneous opposite positions may net.");
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetTypeFillingBySymbol(sym);
   trade.SetAsyncMode(false);
   MqlDateTime dt; TimeToStruct(TimeCurrent(),dt); dt.hour=0; dt.min=0; dt.sec=0;
   day_start=StructToTime(dt);
   day_equity=AccountInfoDouble(ACCOUNT_EQUITY);
   peak_equity=day_equity;
   if(InpCSVLogging)
   {
      log_handle=FileOpen("XTRD_OMIGA_HFT_v2_10.csv",FILE_WRITE|FILE_READ|FILE_CSV|FILE_ANSI|FILE_SHARE_READ);
      if(log_handle!=INVALID_HANDLE) { FileSeek(log_handle,0,SEEK_END); if(FileSize(log_handle)==0) FileWrite(log_handle,"time","event","symbol","detail"); }
   }
   EventSetTimer(1);
   LogMsg("Initialized: "+sym+" | trading="+(InpEnableTrading?"ON":"OFF"));
   LogMsg(StringFormat("minLot=%.3f lotStep=%.3f point=%g spread=%.1f points",
      SymbolInfoDouble(sym,SYMBOL_VOLUME_MIN),SymbolInfoDouble(sym,SYMBOL_VOLUME_STEP),point_size,SpreadPts()));
   return INIT_SUCCEEDED;
}
void OnDeinit(const int reason)
{
   if(log_handle!=INVALID_HANDLE) { FileFlush(log_handle); FileClose(log_handle); }
}
void OnTick()
{
   MqlTick q; if(!Quote(q)) return;
   PushTick(q);
   ManagePositions();
   if(!InpEnableTrading || halted) return;
   double imb,eff,move,accel,score; int dir;
   if(!TickFeatures(imb,eff,move,accel,score,dir)) return;
   if(MathAbs(imb)<InpMinImbalance || eff<InpMinEfficiency || MathAbs(move)<InpMinImpulsePoints) return;
   if(dir*move<=0) return;
   if(InpMinAcceleration>0 && dir*accel<InpMinAcceleration) return;
   TryEntry(dir,score,imb,eff,move);
}
void OnTimer()
{
   UpdateEquityLimits();
   ManagePositions();
   if(halted) Comment("OMIGA HFT v2.10 HALTED: ",halt_reason);
   else Comment("OMIGA HFT v2.10 | ",sym," | ",(InpEnableTrading?"TRADING":"MONITOR"),
      "\nTick buffer: ",count_ticks," | Spread: ",DoubleToString(SpreadPts(),1),
      "\nLoss streak: ",loss_streak," | Equity: ",DoubleToString(AccountInfoDouble(ACCOUNT_EQUITY),2));
}
//+------------------------------------------------------------------+
