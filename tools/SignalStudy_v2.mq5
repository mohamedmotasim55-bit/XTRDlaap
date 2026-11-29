//+------------------------------------------------------------------+
//|                                            SignalStudy_v2.mq5    |
//|  Measurement harness — sends no orders.                           |
//|  Takes the v2.10 impulse/imbalance signal and, for every sample,  |
//|  records the FIRST-PASSAGE times (seconds) to a set of upside and |
//|  downside excursions. Offline this answers one question per       |
//|  (stop, target) pair: was the trade reachable, and in which order |
//|  — so no exit rule has to be guessed.                             |
//|  Samples are taken sequentially (600 s each, never overlapping).  |
//|  Output: Common\Files\signal_study.csv                            |
//+------------------------------------------------------------------+
#property version "1.00"
#property strict

input string InpSymbol          = "XAUUSD.m";
input int    InpBufferTicks     = 512;
input int    InpFastWindowTicks = 8;
input int    InpSlowWindowTicks = 32;
input int    InpMinTicks        = 40;
input double InpMinImbalance    = 0.62;
input double InpMinEfficiency   = 0.28;
input double InpMinImpulsePoints= 5.0;
input int    InpStudySeconds    = 600;

#define LEVELS 8

struct TickRec { double bid, ask, mid; long ms; };
TickRec ticks[];
int head = 0, cnt = 0;
string sym = "";
double point_size = 0, tick_size = 0;
int digits_count = 0;
int fh = INVALID_HANDLE;

bool   st_on = false;
int    st_dir = 0;
double st_entry = 0, st_spread = 0, st_score = 0, st_imb = 0, st_eff = 0, st_move = 0;
datetime st_start = 0;
int    st_hour = 0;
double t_up[LEVELS], t_dn[LEVELS];       // seconds to first touch, -1 = never
double lvl[LEVELS] = {20, 40, 60, 80, 120, 160, 200, 260};
double st_end_pts = 0;
int    nDone = 0;

void PushTick(MqlTick &q)
{
   ticks[head].bid = q.bid; ticks[head].ask = q.ask;
   ticks[head].mid = (q.bid + q.ask) * 0.5; ticks[head].ms = q.time_msc;
   head = (head + 1) % ArraySize(ticks);
   if(cnt < ArraySize(ticks)) cnt++;
}
TickRec Ago(int n) { return ticks[(head - 1 - n + ArraySize(ticks) * 2) % ArraySize(ticks)]; }

bool TickFeatures(double &imb, double &eff, double &move, double &score, int &dir)
{
   imb = eff = move = score = 0; dir = 0;
   if(cnt < MathMax(InpMinTicks, InpSlowWindowTicks + 2)) return false;
   int fastN = MathMin(InpFastWindowTicks, cnt - 1);
   int slowN = MathMin(InpSlowWindowTicks, cnt - 1);
   TickRec now = Ago(0), fast = Ago(fastN), slow = Ago(slowN);
   double up = 0, down = 0, path = 0;
   for(int i = 0; i < slowN; i++)
   {
      double d = Ago(i).mid - Ago(i + 1).mid;
      path += MathAbs(d);
      if(d > 0) up += d; else if(d < 0) down -= d;
   }
   double total = up + down;
   if(total <= 0 || path <= 0) return false;
   imb = (up - down) / total;
   move = (now.mid - slow.mid) / point_size;
   eff = MathAbs(now.mid - slow.mid) / path;
   dir = (imb > 0 ? 1 : -1);
   double aligned = (dir * move > 0 ? 1.0 : 0.0);
   score = 40.0 + MathAbs(imb) * 28.0 + eff * 18.0 + MathMin(14.0, MathAbs(move) * 0.8);
   if(!aligned) score -= 20.0;
   return true;
}

void FinishStudy(double px)
{
   long secs = (long)(TimeCurrent() - st_start);
   st_end_pts = (st_dir > 0 ? (px - st_entry) : (st_entry - px)) / point_size;
   if(fh != INVALID_HANDLE)
   {
      FileWrite(fh, TimeToString(st_start, TIME_DATE | TIME_SECONDS),
                (st_dir > 0 ? "BUY" : "SELL"),
                IntegerToString(st_hour, 2, '0'),
                DoubleToString(st_spread, 0),
                DoubleToString(st_score, 1),
                DoubleToString(st_imb, 3),
                DoubleToString(st_eff, 3),
                DoubleToString(st_move, 1),
                IntegerToString(secs));
      string row = "";
      for(int i = 0; i < LEVELS; i++) row += DoubleToString(t_up[i], 0) + ",";
      for(int i = 0; i < LEVELS; i++) row += DoubleToString(t_dn[i], 0) + ",";
      FileWrite(fh, row + DoubleToString(st_end_pts, 1));
   }
   nDone++;
   st_on = false;
}

void Track(double mid)
{
   long secs = (long)(TimeCurrent() - st_start);
   double up = (st_dir > 0 ? mid - st_entry : st_entry - mid) / point_size;
   for(int i = 0; i < LEVELS; i++)
   {
      if(t_up[i] < 0 && up >= lvl[i]) t_up[i] = (double)secs;
      if(t_dn[i] < 0 && up <= -lvl[i]) t_dn[i] = (double)secs;
   }
   if(secs >= InpStudySeconds) FinishStudy(mid);
}

int OnInit()
{
   sym = InpSymbol;
   if(!SymbolSelect(sym, true)) return INIT_FAILED;
   point_size = SymbolInfoDouble(sym, SYMBOL_POINT);
   tick_size = SymbolInfoDouble(sym, SYMBOL_TRADE_TICK_SIZE);
   digits_count = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   if(point_size <= 0) return INIT_FAILED;
   ArrayResize(ticks, MathMax(128, InpBufferTicks));
   fh = FileOpen("signal_study.csv", FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
   if(fh == INVALID_HANDLE) return INIT_FAILED;
   string hdr = "time,dir,hour,spread,score,imb,eff,move,secs";
   for(int i = 0; i < LEVELS; i++) hdr += ",up" + IntegerToString((int)lvl[i], 0);
   for(int i = 0; i < LEVELS; i++) hdr += ",dn" + IntegerToString((int)lvl[i], 0);
   FileWrite(fh, hdr + ",end_pts");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(fh != INVALID_HANDLE) FileClose(fh);
   PrintFormat("STUDY samples=%d point=%g", nDone, point_size);
}

void OnTick()
{
   MqlTick q;
   if(!SymbolInfoTick(sym, q) || q.bid <= 0 || q.ask <= q.bid) return;
   PushTick(q);
   double mid = (q.bid + q.ask) * 0.5;

   if(st_on) { Track(mid); return; }

   double imb, eff, move, score;
   int dir;
   if(!TickFeatures(imb, eff, move, score, dir)) return;
   if(MathAbs(imb) < InpMinImbalance || eff < InpMinEfficiency) return;
   if(MathAbs(move) < InpMinImpulsePoints || dir * move <= 0) return;

   st_on = true; st_dir = dir; st_entry = mid;
   st_spread = (q.ask - q.bid) / point_size;
   st_score = score; st_imb = imb; st_eff = eff; st_move = move;
   st_start = TimeCurrent();
   MqlDateTime dt; TimeToStruct(st_start, dt); st_hour = dt.hour;
   for(int i = 0; i < LEVELS; i++) { t_up[i] = -1; t_dn[i] = -1; }
}
