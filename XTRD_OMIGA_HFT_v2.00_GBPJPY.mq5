//+------------------------------------------------------------------+
//| XTRD OMIGA HFT v2.00 - GBPJPY.m                                  |
//| Central Intelligence / multi-strategy retail micro-scalping EA   |
//| IMPORTANT: Research build. Demo-test and compile in MetaEditor.   |
//+------------------------------------------------------------------+
#property strict
#property version   "2.00"
#property description "Centralized GBPJPY.m micro-scalping EA with independent signal engines, risk gate, concurrent positions and recovery checks."

#include <Trade/Trade.mqh>
CTrade trade;

//--- compile fix: MQL5 has no Clamp(); the EA calls it in 3 places
double Clamp(double v,double lo,double hi) { return (v<lo?lo:(v>hi?hi:v)); }

//----------------------------- INPUTS -------------------------------
input group "01 - Symbol and execution"
input string InpTradeSymbol             = "GBPJPY.m";
input ulong  InpMagic                   = 29112026;
input bool   InpEnableTrading           = false; // Enable only after compile + demo validation
input bool   InpRequireHedging           = true;
input bool   InpAllowBuy                = true;
input bool   InpAllowSell               = true;
input int    InpDeviationPoints         = 20;
input int    InpMaxTickAgeMs            = 5000;

input group "02 - Central Intelligence"
input bool   InpMomentumEnabled         = true;
input bool   InpSweepEnabled            = true;
input bool   InpPullbackEnabled         = true;
input bool   InpBurstEnabled            = true;
input bool   InpMeanReversionEnabled    = true;
input double InpMinimumScore            = 58.0;
input double InpMinimumNetEdgeUSD       = 0.03;
input int    InpDecisionCooldownMs      = 350;
input int    InpSameSideCooldownMs      = 500;
input int    InpMinTicks                = 12;
input int    InpFastLookbackTicks       = 6;
input int    InpSlowLookbackTicks       = 24;

input group "03 - Spread and estimated costs"
input double InpMaxSpreadPoints         = 35.0;
input double InpEstimatedRoundTurnUSD   = 0.16; // User estimate; verify from deal history
input double InpCostReferenceLots       = 0.01;
input double InpSlippageReserveUSD      = 0.03;

input group "04 - Targets, stops and holding time"
input double InpMinNetTargetUSD         = 0.30;
input double InpMaxNetTargetUSD         = 1.00;
input double InpStopPoints              = 80.0;
input int    InpMaxHoldingSeconds       = 180;
input double InpBreakEvenTriggerUSD     = 0.15;
input double InpBreakEvenOffsetPoints   = 3.0;
input bool   InpExitOnOppositeSignal    = true;

input group "05 - Capital and concurrency"
input double InpRiskBudgetPercent       = 0.50; // Aggregate open risk budget (% equity)
input double InpDailyLossLimitPercent   = 2.0;
input double InpPeakDrawdownLimitPct    = 5.0;
input int    InpMaxPositions            = 3;
input int    InpMaxPendingOrders        = 0;    // Market execution in this first build
input double InpMaxLotsPerPosition      = 0.01;
input double InpMaxAggregateLots        = 0.03;
input double InpFreeMarginReservePct    = 35.0;
input int    InpLossStreakLimit         = 5;
input int    InpLossCooldownSeconds     = 120;

input group "06 - Reliability and logs"
input int    InpTimerMs                 = 250;
input int    InpReconcileSeconds        = 2;
input bool   InpCSVLogging              = true;
input bool   InpVerbose                 = true;

//----------------------------- CONSTANTS ----------------------------
#define TICK_CAP 2048
#define STRATEGY_COUNT 5

enum StrategyId { STRAT_MOMENTUM=0, STRAT_SWEEP=1, STRAT_PULLBACK=2, STRAT_BURST=3, STRAT_MEANREV=4 };
struct TickPoint { double bid, ask, mid; long time_msc; };
struct Opportunity
{
   int strategy;
   int direction;             // +1 BUY, -1 SELL
   double score;
   double target_net_usd;
   double expected_net_usd;
   string reason;
};

TickPoint g_ticks[TICK_CAP];
int g_head=0, g_count=0;
string g_symbol="";
double g_point=0, g_tick_size=0;
int g_digits=0;
double g_spread_ema=0;
long g_last_decision_msc=0, g_last_buy_msc=0, g_last_sell_msc=0;
datetime g_day_start=0, g_last_reconcile=0, g_cooldown_until=0;
double g_day_start_equity=0, g_peak_equity=0;
int g_loss_streak=0;
bool g_halted=false;
string g_halt_reason="";
int g_log=INVALID_HANDLE;

//----------------------------- HELPERS ------------------------------
void Log(string message)
{
   if(InpVerbose) Print("[OMIGA HFT 2.00] ",message);
}
void Csv(string event_name,string detail)
{
   if(g_log==INVALID_HANDLE) return;
   FileWrite(g_log,TimeToString(TimeCurrent(),TIME_DATE|TIME_SECONDS),event_name,g_symbol,detail);
   FileFlush(g_log);
}
double NormalizePrice(double price)
{
   if(g_tick_size>0) price=MathRound(price/g_tick_size)*g_tick_size;
   return NormalizeDouble(price,g_digits);
}
double NormalizeVolumeDown(double volume)
{
   double vmin=SymbolInfoDouble(g_symbol,SYMBOL_VOLUME_MIN);
   double vmax=SymbolInfoDouble(g_symbol,SYMBOL_VOLUME_MAX);
   double step=SymbolInfoDouble(g_symbol,SYMBOL_VOLUME_STEP);
   if(vmin<=0 || vmax<=0 || step<=0 || volume+1e-10<vmin) return 0.0;
   volume=MathMin(volume,MathMin(vmax,InpMaxLotsPerPosition));
   volume=MathFloor(volume/step+1e-9)*step;
   int vd=2;
   if(step<0.01) vd=3;
   if(step<0.001) vd=4;
   volume=NormalizeDouble(volume,vd);
   if(volume+1e-10<vmin) return 0.0;
   return volume;
}
bool FreshQuote(MqlTick &q)
{
   if(!SymbolInfoTick(g_symbol,q) || q.bid<=0 || q.ask<=q.bid) return false;
   if(q.time_msc>0)
   {
      long now=(long)TimeCurrent()*1000;
      if(now-q.time_msc>InpMaxTickAgeMs) return false;
   }
   return true;
}
void AddTick(MqlTick &q)
{
   g_ticks[g_head].bid=q.bid;
   g_ticks[g_head].ask=q.ask;
   g_ticks[g_head].mid=(q.bid+q.ask)*0.5;
   g_ticks[g_head].time_msc=q.time_msc;
   g_head=(g_head+1)%TICK_CAP;
   if(g_count<TICK_CAP) g_count++;
   double sp=(q.ask-q.bid)/g_point;
   if(g_spread_ema<=0) g_spread_ema=sp;
   else g_spread_ema=0.08*sp+0.92*g_spread_ema;
}
TickPoint Ago(int n)
{
   int idx=(g_head-1-n+TICK_CAP*2)%TICK_CAP;
   return g_ticks[idx];
}
double SpreadPoints()
{
   MqlTick q;
   if(!SymbolInfoTick(g_symbol,q) || g_point<=0) return 1e9;
   return (q.ask-q.bid)/g_point;
}
double EstimateCosts(double lots)
{
   double scale=lots/MathMax(0.000001,InpCostReferenceLots);
   return (InpEstimatedRoundTurnUSD+InpSlippageReserveUSD)*scale;
}
bool CalcProfit(ENUM_ORDER_TYPE type,double lots,double open_price,double close_price,double &profit)
{
   return OrderCalcProfit(type,g_symbol,lots,open_price,close_price,profit);
}
double TargetPrice(ENUM_ORDER_TYPE type,double entry,double lots,double net_target)
{
   double required=net_target+EstimateCosts(lots);
   double lo=0.0, hi=g_point*10000.0;
   for(int i=0;i<48;i++)
   {
      double d=(lo+hi)*0.5;
      double close=(type==ORDER_TYPE_BUY?entry+d:entry-d);
      double p=0;
      if(!CalcProfit(type,lots,entry,close,p)) return 0;
      if(p<required) lo=d; else hi=d;
   }
   return NormalizePrice(type==ORDER_TYPE_BUY?entry+hi:entry-hi);
}
bool CalcStop(ENUM_ORDER_TYPE type,double entry,double lots,double &sl,double &risk)
{
   double d=InpStopPoints*g_point;
   sl=NormalizePrice(type==ORDER_TYPE_BUY?entry-d:entry+d);
   double p=0;
   if(!CalcProfit(type,lots,entry,sl,p)) return false;
   risk=MathMax(0.0,-p);
   return true;
}
int CountOurPositions(double &lots,double &risk)
{
   int count=0; lots=0; risk=0;
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong ticket=PositionGetTicket(i);
      if(ticket==0 || !PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL)!=g_symbol ||
         (ulong)PositionGetInteger(POSITION_MAGIC)!=InpMagic) continue;
      count++;
      double vol=PositionGetDouble(POSITION_VOLUME);
      lots+=vol;
      double sl=PositionGetDouble(POSITION_SL);
      if(sl>0)
      {
         ENUM_POSITION_TYPE pt=(ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
         ENUM_ORDER_TYPE ot=(pt==POSITION_TYPE_BUY?ORDER_TYPE_BUY:ORDER_TYPE_SELL);
         double p=0;
         if(CalcProfit(ot,vol,PositionGetDouble(POSITION_PRICE_OPEN),sl,p))
            risk+=MathMax(0.0,-p);
      }
   }
   return count;
}
bool RiskGate(double proposed_risk,double proposed_lots)
{
   double lots=0,risk=0;
   int n=CountOurPositions(lots,risk);
   if(n>=InpMaxPositions) return false;
   if(lots+proposed_lots>InpMaxAggregateLots+1e-9) return false;
   double eq=AccountInfoDouble(ACCOUNT_EQUITY);
   if(eq<=0 || risk+proposed_risk>eq*InpRiskBudgetPercent/100.0+1e-8) return false;
   if(AccountInfoDouble(ACCOUNT_MARGIN_FREE)<=eq*InpFreeMarginReservePct/100.0) return false;
   if(InpMaxPendingOrders==0 && OrdersTotal()>0)
   {
      // Existing unrelated orders do not block this EA.
   }
   return true;
}
double CalcLot(ENUM_ORDER_TYPE type,double entry,double sl,double &risk)
{
   double eq=AccountInfoDouble(ACCOUNT_EQUITY);
   double budget=eq*InpRiskBudgetPercent/100.0;
   double vmin=SymbolInfoDouble(g_symbol,SYMBOL_VOLUME_MIN);
   if(vmin<=0) return 0;
   double p=0;
   if(!CalcProfit(type,vmin,entry,sl,p)) return 0;
   double min_risk=MathMax(0.0,-p);
   if(min_risk>budget) return 0; // Never round volume up beyond budget
   double raw=MathMin(vmin,InpMaxLotsPerPosition);
   double vol=NormalizeVolumeDown(raw);
   if(vol<=0) return 0;
   if(!CalcProfit(type,vol,entry,sl,p)) return 0;
   risk=MathMax(0.0,-p);
   return vol;
}
bool DailyRiskOK()
{
   double eq=AccountInfoDouble(ACCOUNT_EQUITY);
   if(g_day_start_equity<=0) return false;
   if(eq<=g_day_start_equity*(1.0-InpDailyLossLimitPercent/100.0))
   { g_halted=true; g_halt_reason="Daily loss limit"; }
   if(g_peak_equity>0 && eq<=g_peak_equity*(1.0-InpPeakDrawdownLimitPct/100.0))
   { g_halted=true; g_halt_reason="Peak drawdown limit"; }
   if(g_loss_streak>=InpLossStreakLimit && TimeCurrent()<g_cooldown_until) return false;
   return !g_halted;
}
void UpdateDayAndPeak()
{
   MqlDateTime dt; TimeToStruct(TimeCurrent(),dt);
   dt.hour=0; dt.min=0; dt.sec=0;
   datetime today=StructToTime(dt);
   double eq=AccountInfoDouble(ACCOUNT_EQUITY);
   if(g_day_start!=today)
   {
      g_day_start=today;
      g_day_start_equity=eq;
      g_halted=false; g_halt_reason="";
      g_loss_streak=0;
      Log("New broker day. Daily equity baseline reset.");
   }
   if(g_peak_equity<=0 || eq>g_peak_equity) g_peak_equity=eq;
}

//----------------------------- FEATURES -----------------------------
bool Features(double &velocity,double &accel,double &eff,double &imbalance,double &range_pts,double &tick_rate)
{
   velocity=accel=eff=imbalance=range_pts=tick_rate=0;
   if(g_count<InpMinTicks || g_point<=0) return false;
   int fi=MathMin(g_count-1,MathMax(2,InpFastLookbackTicks));
   int si=MathMin(g_count-1,MathMax(fi+1,InpSlowLookbackTicks));
   TickPoint now=Ago(0), fast=Ago(fi), slow=Ago(si);
   long fast_ms=MathMax(1,(int)(now.time_msc-fast.time_msc));
   long slow_ms=MathMax(1,(int)(now.time_msc-slow.time_msc));
   velocity=((now.mid-fast.mid)/g_point)/(fast_ms/1000.0);
   double slow_v=((now.mid-slow.mid)/g_point)/(slow_ms/1000.0);
   accel=velocity-slow_v;
   double path=0,up=0,down=0;
   int samples=MathMin(si,32);
   for(int i=0;i<samples;i++)
   {
      double d=Ago(i).mid-Ago(i+1).mid;
      path+=MathAbs(d);
      if(d>0) up+=d; else down+=-d;
   }
   eff=(path>0?MathAbs(now.mid-slow.mid)/path:0);
   imbalance=(up+down>0?(up-down)/(up+down):0);
   range_pts=path/g_point;
   tick_rate=samples/(slow_ms/1000.0);
   return true;
}
double EstimateGrossUSD(double lots,double velocity,double target_seconds)
{
   // Conservative heuristic only; never treated as proven expectancy.
   double move_points=MathAbs(velocity)*target_seconds*0.20;
   move_points=Clamp(move_points,2.0,InpStopPoints*0.75);
   double close=SymbolInfoDouble(g_symbol,SYMBOL_BID);
   double p=0;
   if(!OrderCalcProfit(ORDER_TYPE_BUY,g_symbol,lots,close,close+move_points*g_point,p)) return 0;
   return MathMax(0.0,p);
}

//----------------------------- STRATEGIES ----------------------------
void Offer(Opportunity &best,bool &has,int id,int dir,double score,double gross,string why,double lots)
{
   if(dir==0 || score<InpMinimumScore) return;
   double net=gross-EstimateCosts(lots);
   if(net<InpMinimumNetEdgeUSD) return;
   if(score>best.score || !has)
   {
      best.strategy=id; best.direction=dir; best.score=score;
      best.expected_net_usd=net;
      best.target_net_usd=Clamp(net,InpMinNetTargetUSD,InpMaxNetTargetUSD);
      best.reason=why; has=true;
   }
}
bool SelectOpportunity(Opportunity &best)
{
   bool has=false;
   best.score=-1;
   double v,a,e,imb,rng,rate;
   if(!Features(v,a,e,imb,rng,rate)) return false;
   double sp=SpreadPoints();
   if(sp>InpMaxSpreadPoints || (g_spread_ema>0 && sp>g_spread_ema*2.5)) return false;
   int dir=(v>=0?1:-1);
   double absV=MathAbs(v);
   double gross=0;
   double minlot=SymbolInfoDouble(g_symbol,SYMBOL_VOLUME_MIN);
   if(minlot<=0) return false;
   // Strategy scores are discovery heuristics. OOS research is required before live use.
   if(InpMomentumEnabled)
   {
      double score=42+MathMin(30,absV*0.8)+e*12+MathAbs(imb)*8;
      gross=0.10+MathMin(1.2,absV*0.003);
      Offer(best,has,STRAT_MOMENTUM,dir,score,gross,"MicroMomentum",minlot);
   }
   if(InpSweepEnabled && rng>0)
   {
      double score=40+MathMin(22,rng*0.35)+(1.0-e)*12;
      double reversal=(imb>0?-1:1);
      Offer(best,has,STRAT_SWEEP,(int)reversal,score,0.12+MathMin(0.8,rng*0.006),"SweepReversal",minlot);
   }
   if(InpPullbackEnabled && e>0.25 && MathAbs(a)>0.01)
   {
      int pd=(v>0?1:-1);
      double score=43+e*18+MathMin(18,MathAbs(a)*0.5);
      Offer(best,has,STRAT_PULLBACK,pd,score,0.15+MathMin(0.8,absV*0.002),"MicroPullback",minlot);
   }
   if(InpBurstEnabled && absV>0)
   {
      double score=40+MathMin(25,absV*0.65)+MathMin(15,MathAbs(a)*0.3);
      Offer(best,has,STRAT_BURST,dir,score,0.15+MathMin(1.0,absV*0.0025),"VolatilityBurst",minlot);
   }
   if(InpMeanReversionEnabled && e<0.45 && rng>2)
   {
      double score=45+(1.0-e)*20+MathMin(10,rng*0.15);
      Offer(best,has,STRAT_MEANREV,-dir,score,0.12+MathMin(0.7,rng*0.004),"MicroMeanReversion",minlot);
   }
   if(!has) return false;
   if(best.direction>0 && !InpAllowBuy) return false;
   if(best.direction<0 && !InpAllowSell) return false;
   return true;
}

//----------------------------- EXECUTION -----------------------------
bool PlaceOpportunity(Opportunity &op)
{
   if(!InpEnableTrading || g_halted || TimeCurrent()<g_cooldown_until) return false;
   if(!DailyRiskOK()) return false;
   long now=(long)TimeCurrent()*1000;
   if(now-g_last_decision_msc<InpDecisionCooldownMs) return false;
   if(op.direction>0 && now-g_last_buy_msc<InpSameSideCooldownMs) return false;
   if(op.direction<0 && now-g_last_sell_msc<InpSameSideCooldownMs) return false;

   MqlTick q;
   if(!FreshQuote(q)) return false;
   double spread=(q.ask-q.bid)/g_point;
   if(spread>InpMaxSpreadPoints) return false;

   ENUM_ORDER_TYPE type=(op.direction>0?ORDER_TYPE_BUY:ORDER_TYPE_SELL);
   double entry=(op.direction>0?q.ask:q.bid);
   double sl=0,risk=0;
   // Calculate provisional stop at minimum lot, then volume; re-evaluate risk after sizing.
   double minlot=SymbolInfoDouble(g_symbol,SYMBOL_VOLUME_MIN);
   if(minlot<=0) return false;
   double provisionalRisk=0;
   if(!CalcStop(type,entry,minlot,sl,provisionalRisk)) return false;
   double lots=CalcLot(type,entry,sl,risk);
   if(lots<=0) { Log("Entry skipped: broker minimum lot exceeds risk budget or invalid contract."); return false; }
   if(!RiskGate(risk,lots)) return false;

   double target=Clamp(op.target_net_usd,InpMinNetTargetUSD,InpMaxNetTargetUSD);
   double tp=TargetPrice(type,entry,lots,target);
   if(tp<=0) return false;

   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(InpDeviationPoints);
   trade.SetTypeFillingBySymbol(g_symbol);
   trade.SetAsyncMode(false);

   bool ok=false;
   if(type==ORDER_TYPE_BUY) ok=trade.Buy(lots,g_symbol,0.0,sl,tp,"OMIGA|"+IntegerToString(op.strategy));
   else ok=trade.Sell(lots,g_symbol,0.0,sl,tp,"OMIGA|"+IntegerToString(op.strategy));

   uint rc=trade.ResultRetcode();
   string msg=StringFormat("strategy=%d dir=%d score=%.1f lots=%.3f retcode=%u %s",
                           op.strategy,op.direction,op.score,lots,rc,trade.ResultRetcodeDescription());
   Log(msg); Csv("ORDER",msg);
   if(ok && (rc==TRADE_RETCODE_DONE || rc==TRADE_RETCODE_PLACED || rc==TRADE_RETCODE_DONE_PARTIAL))
   {
      g_last_decision_msc=now;
      if(op.direction>0) g_last_buy_msc=now; else g_last_sell_msc=now;
      return true;
   }
   return false;
}

//----------------------------- POSITION MANAGEMENT ------------------
void ManagePositions()
{
   MqlTick q;
   if(!SymbolInfoTick(g_symbol,q)) return;
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong ticket=PositionGetTicket(i);
      if(ticket==0 || !PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL)!=g_symbol ||
         (ulong)PositionGetInteger(POSITION_MAGIC)!=InpMagic) continue;

      ENUM_POSITION_TYPE pt=(ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
      double profit=PositionGetDouble(POSITION_PROFIT);
      double volume=PositionGetDouble(POSITION_VOLUME);
      double open=PositionGetDouble(POSITION_PRICE_OPEN);
      double sl=PositionGetDouble(POSITION_SL);
      double tp=PositionGetDouble(POSITION_TP);
      datetime opened=(datetime)PositionGetInteger(POSITION_TIME);
      int age=(int)(TimeCurrent()-opened);

      // POSITION_PROFIT may exclude some booked commission; TP includes estimated costs.
      if(profit>=InpMinNetTargetUSD)
      {
         trade.PositionClose(ticket);
         Csv("EXIT_TARGET",StringFormat("ticket=%I64u profit=%.2f",ticket,profit));
         continue;
      }
      if(age>=InpMaxHoldingSeconds)
      {
         trade.PositionClose(ticket);
         Csv("EXIT_TIME",StringFormat("ticket=%I64u age=%d profit=%.2f",ticket,age,profit));
         continue;
      }
      if(profit>=InpBreakEvenTriggerUSD && sl>0)
      {
         double newSL=(pt==POSITION_TYPE_BUY?open+InpBreakEvenOffsetPoints*g_point:open-InpBreakEvenOffsetPoints*g_point);
         newSL=NormalizePrice(newSL);
         bool improve=(pt==POSITION_TYPE_BUY?newSL>sl:newSL<sl);
         if(improve) trade.PositionModify(ticket,newSL,tp);
      }
   }
}

//----------------------------- RECONCILIATION ------------------------
void Reconcile()
{
   // Refresh broker-side truth. The EA never resends an uncertain request automatically.
   double lots=0,risk=0;
   int n=CountOurPositions(lots,risk);
   if(n>InpMaxPositions || lots>InpMaxAggregateLots+1e-9)
   {
      g_halted=true; g_halt_reason="Position/volume invariant breach";
      Log("HALT: "+g_halt_reason);
   }
   g_last_reconcile=TimeCurrent();
}
void UpdateLossStreak()
{
   datetime from=TimeCurrent()-86400*3;
   if(!HistorySelect(from,TimeCurrent())) return;
   int total=HistoryDealsTotal();
   if(total<=0) return;
   int streak=0;
   for(int i=total-1;i>=0;i--)
   {
      ulong deal=HistoryDealGetTicket(i);
      if(deal==0) continue;
      if(HistoryDealGetString(deal,DEAL_SYMBOL)!=g_symbol ||
         (ulong)HistoryDealGetInteger(deal,DEAL_MAGIC)!=InpMagic) continue;
      if((ENUM_DEAL_ENTRY)HistoryDealGetInteger(deal,DEAL_ENTRY)!=DEAL_ENTRY_OUT) continue;
      double net=HistoryDealGetDouble(deal,DEAL_PROFIT)+HistoryDealGetDouble(deal,DEAL_SWAP)+HistoryDealGetDouble(deal,DEAL_COMMISSION);
      if(net<0) streak++; else break;
   }
   if(streak>g_loss_streak) g_loss_streak=streak;
   if(g_loss_streak>=InpLossStreakLimit) g_cooldown_until=TimeCurrent()+InpLossCooldownSeconds;
}

//----------------------------- EVENTS --------------------------------
int OnInit()
{
   g_symbol=(InpTradeSymbol==""?_Symbol:InpTradeSymbol);
   if(!SymbolSelect(g_symbol,true))
   {
      Print("Cannot select symbol: ",g_symbol);
      return INIT_FAILED;
   }
   g_point=SymbolInfoDouble(g_symbol,SYMBOL_POINT);
   g_tick_size=SymbolInfoDouble(g_symbol,SYMBOL_TRADE_TICK_SIZE);
   g_digits=(int)SymbolInfoInteger(g_symbol,SYMBOL_DIGITS);
   if(g_point<=0 || g_tick_size<=0) return INIT_FAILED;

   ENUM_ACCOUNT_MARGIN_MODE mode=(ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE);
   if(InpRequireHedging && mode!=ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
   {
      Print("This build requires a Hedging account for independent simultaneous BUY/SELL positions.");
      return INIT_FAILED;
   }

   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(InpDeviationPoints);
   trade.SetTypeFillingBySymbol(g_symbol);
   trade.SetAsyncMode(false);

   MqlDateTime dt; TimeToStruct(TimeCurrent(),dt); dt.hour=0; dt.min=0; dt.sec=0;
   g_day_start=StructToTime(dt);
   g_day_start_equity=AccountInfoDouble(ACCOUNT_EQUITY);
   g_peak_equity=g_day_start_equity;

   if(InpCSVLogging)
   {
      g_log=FileOpen("XTRD_OMIGA_HFT_v2_00.csv",FILE_WRITE|FILE_READ|FILE_CSV|FILE_ANSI|FILE_SHARE_READ);
      if(g_log!=INVALID_HANDLE) { FileSeek(g_log,0,SEEK_END); if(FileSize(g_log)==0) FileWrite(g_log,"time","event","symbol","detail"); }
   }
   EventSetMillisecondTimer(MathMax(100,InpTimerMs));
   Log("Initialized for "+g_symbol+". Trading="+(InpEnableTrading?"ON":"OFF"));
   Log(StringFormat("Digits=%d Point=%g TickSize=%g MinLot=%.4f LotStep=%.4f Spread=%.1f points",
      g_digits,g_point,g_tick_size,SymbolInfoDouble(g_symbol,SYMBOL_VOLUME_MIN),
      SymbolInfoDouble(g_symbol,SYMBOL_VOLUME_STEP),SpreadPoints()));
   if(!InpEnableTrading) Log("SAFE MODE: signal monitoring only; set InpEnableTrading=true only after demo validation.");
   return INIT_SUCCEEDED;
}
void OnDeinit(const int reason)
{
   EventKillTimer();
   if(g_log!=INVALID_HANDLE) { FileFlush(g_log); FileClose(g_log); g_log=INVALID_HANDLE; }
}
void OnTick()
{
   if(_Symbol!=g_symbol) { /* EA can be attached to another chart; it still trades configured symbol. */ }
   MqlTick q;
   if(!FreshQuote(q)) return;
   AddTick(q);
   ManagePositions();

   if(!InpEnableTrading || g_halted || !DailyRiskOK()) return;
   Opportunity op;
   if(SelectOpportunity(op)) PlaceOpportunity(op);
}
void OnTimer()
{
   UpdateDayAndPeak();
   if(TimeCurrent()-g_last_reconcile>=InpReconcileSeconds) Reconcile();
   UpdateLossStreak();
   ManagePositions();

   MqlTick q;
   if(FreshQuote(q) && g_count==0) AddTick(q);
   if(g_halted) Comment("XTRD OMIGA HFT v2.00\nHALTED: ",g_halt_reason);
   else Comment("XTRD OMIGA HFT v2.00 | ",g_symbol,
                "\nMode: ",(InpEnableTrading?"TRADING":"MONITOR ONLY"),
                "\nTicks buffered: ",g_count,
                "\nSpread: ",DoubleToString(SpreadPoints(),1)," points",
                "\nOpen positions: ",PositionsTotal(),
                "\nEquity: ",DoubleToString(AccountInfoDouble(ACCOUNT_EQUITY),2),
                "\nCentral Intelligence: ACTIVE");
}
void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
{
   if(trans.type==TRADE_TRANSACTION_DEAL_ADD && trans.deal>0)
   {
      if(HistoryDealSelect(trans.deal))
      {
         string ds=HistoryDealGetString(trans.deal,DEAL_SYMBOL);
         ulong mg=(ulong)HistoryDealGetInteger(trans.deal,DEAL_MAGIC);
         if(ds==g_symbol && mg==InpMagic)
         {
            double p=HistoryDealGetDouble(trans.deal,DEAL_PROFIT);
            double c=HistoryDealGetDouble(trans.deal,DEAL_COMMISSION);
            double sw=HistoryDealGetDouble(trans.deal,DEAL_SWAP);
            Csv("DEAL",StringFormat("deal=%I64u type=%d profit=%.2f commission=%.2f swap=%.2f",
                                   trans.deal,(int)HistoryDealGetInteger(trans.deal,DEAL_ENTRY),p,c,sw));
            if((ENUM_DEAL_ENTRY)HistoryDealGetInteger(trans.deal,DEAL_ENTRY)==DEAL_ENTRY_OUT)
            {
               double net=p+c+sw;
               if(net<0) g_loss_streak++; else if(net>0) g_loss_streak=0;
               if(g_loss_streak>=InpLossStreakLimit)
                  g_cooldown_until=TimeCurrent()+InpLossCooldownSeconds;
            }
         }
      }
   }
}
//+------------------------------------------------------------------+
