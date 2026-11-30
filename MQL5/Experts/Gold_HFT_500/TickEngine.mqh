//+------------------------------------------------------------------+
//|                                                 TickEngine.mqh   |
//|  High-frequency tick analysis and signal engine.                  |
//|                                                                   |
//|  Ring buffer: the last 15 ticks (bid, ask, spread, time_msc).      |
//|  Engine A: velocity and imbalance impulse, active sessions.        |
//|  Engine B: exhaustion and micro-reversal, quiet sessions.          |
//|  GetTradeSignal(): picks the engine from the measured tick rate.   |
//|                                                                   |
//|  Signal contract: 1 = Buy, -1 = Sell, 0 = no signal.               |
//+------------------------------------------------------------------+
#ifndef __TICKENGINE_MQH__
#define __TICKENGINE_MQH__

#define TE_CAPACITY 15

//+------------------------------------------------------------------+
struct TickRec
{
   double bid;
   double ask;
   double spread;     // in points
   long   time_msc;   // broker time in milliseconds
};

//+------------------------------------------------------------------+
class CTickEngine
{
protected:
   string   m_symbol;
   double   m_point;

   TickRec  m_buf[TE_CAPACITY];
   int      m_head;          // next write slot
   int      m_count;         // valid records, saturates at TE_CAPACITY
   long     m_lastSignalMs;
   int      m_cooldownMs;

   //--- engine A
   int      m_impulseTicks;
   double   m_minImpulsePoints;
   int      m_maxImpulseMs;
   double   m_dirRatio;

   //--- engine B
   int      m_exhRunTicks;
   double   m_exhDecelMult;

   //--- regime
   double   m_frozenRate;
   double   m_activeRate;

   int      At(const int back) const { return (m_head - 1 - back + TE_CAPACITY * 2) % TE_CAPACITY; }
   double   Mid(const int back) const
            { return (m_buf[At(back)].bid + m_buf[At(back)].ask) * 0.5; }

public:
                     CTickEngine(const string symbol = "");

   void              SetSymbol(const string symbol);
   void              SetCooldownMs(const int ms) { m_cooldownMs = (ms > 0 ? ms : 0); }
   void              SetActiveRate(const double ticksPerSecond) { m_activeRate = ticksPerSecond; }

   //--- called from OnTick()
   bool              Update();

   //--- state
   int               Count()      const { return m_count; }
   double            TickRate()   const;
   double            CurrentSpread() const { return (m_count > 0 ? m_buf[At(0)].spread : 0.0); }
   long              LastTimeMs() const { return (m_count > 0 ? m_buf[At(0)].time_msc : 0); }

   //--- engines
   int               EngineA();
   int               EngineB();
   int               GetTradeSignal();

   static string     SignalName(const int signal)
                     { return (signal > 0 ? "BUY" : (signal < 0 ? "SELL" : "NONE")); }
};

//+------------------------------------------------------------------+
CTickEngine::CTickEngine(const string symbol)
{
   m_symbol          = (symbol == "" ? _Symbol : symbol);
   m_point           = SymbolInfoDouble(m_symbol, SYMBOL_POINT);
   m_head            = 0;
   m_count           = 0;
   m_lastSignalMs    = 0;
   m_cooldownMs      = 300;

   m_impulseTicks      = 9;
   m_minImpulsePoints  = 18.0;
   m_maxImpulseMs      = 1200;
   m_dirRatio          = 0.75;

   m_exhRunTicks       = 7;
   m_exhDecelMult      = 2.5;

   m_frozenRate        = 0.5;
   m_activeRate        = 4.0;
}

void CTickEngine::SetSymbol(const string symbol)
{
   m_symbol = (symbol == "" ? _Symbol : symbol);
   m_point  = SymbolInfoDouble(m_symbol, SYMBOL_POINT);
}

//+------------------------------------------------------------------+
//| Reads SymbolInfoTick and pushes it into the ring buffer.          |
//| A repeated tick (same time_msc) refreshes the newest record.      |
//+------------------------------------------------------------------+
bool CTickEngine::Update()
{
   if(m_point <= 0.0)
   {
      m_point = SymbolInfoDouble(m_symbol, SYMBOL_POINT);
      if(m_point <= 0.0) return false;
   }

   MqlTick q;
   if(!SymbolInfoTick(m_symbol, q)) return false;
   if(q.bid <= 0.0 || q.ask <= 0.0 || q.ask < q.bid) return false;

   double sp = (q.ask - q.bid) / m_point;

   if(m_count > 0)
   {
      int last = At(0);
      if(m_buf[last].time_msc == q.time_msc)
      {
         m_buf[last].bid    = q.bid;
         m_buf[last].ask    = q.ask;
         m_buf[last].spread = sp;
         return true;
      }
   }

   m_buf[m_head].bid      = q.bid;
   m_buf[m_head].ask      = q.ask;
   m_buf[m_head].spread   = sp;
   m_buf[m_head].time_msc = q.time_msc;

   m_head = (m_head + 1) % TE_CAPACITY;
   if(m_count < TE_CAPACITY) m_count++;
   return true;
}

//+------------------------------------------------------------------+
//| Ticks per second measured across the whole buffer.                |
//+------------------------------------------------------------------+
double CTickEngine::TickRate() const
{
   if(m_count < 3) return 0.0;
   long span = m_buf[At(0)].time_msc - m_buf[At(m_count - 1)].time_msc;
   if(span <= 0) return 0.0;
   return (double)(m_count - 1) * 1000.0 / (double)span;
}

//+------------------------------------------------------------------+
//| Engine A: velocity and imbalance.                                  |
//| Buy when price runs up fast, on aligned ticks, with a stable       |
//| spread. Mirror image for a sell.                                   |
//+------------------------------------------------------------------+
int CTickEngine::EngineA()
{
   int n = m_impulseTicks;
   if(m_count < n + 1) return 0;

   double dispPts = (Mid(0) - Mid(n)) / m_point;
   long   elapsed = m_buf[At(0)].time_msc - m_buf[At(n)].time_msc;

   if(elapsed <= 0 || elapsed > (long)m_maxImpulseMs) return 0;
   if(MathAbs(dispPts) < m_minImpulsePoints) return 0;

   int dir  = (dispPts > 0.0 ? 1 : -1);
   int same = 0;
   for(int k = 0; k < n; k++)
   {
      double step = (Mid(k) - Mid(k + 1)) / m_point;
      if(step * (double)dir > 0.0) same++;
   }
   if((double)same / (double)n < m_dirRatio) return 0;

   //--- spread must not widen while the impulse is running
   double sum = 0.0, worst = 0.0;
   for(int k = 0; k <= n; k++)
   {
      sum += m_buf[At(k)].spread;
      if(m_buf[At(k)].spread > worst) worst = m_buf[At(k)].spread;
   }
   double avg = sum / (double)(n + 1);
   double cur = m_buf[At(0)].spread;
   if(cur > MathMax(avg, worst) * 1.15 + 1.0) return 0;

   return dir;
}

//+------------------------------------------------------------------+
//| Engine B: exhaustion and micro-reversal.                           |
//| A run of >= 7 aligned ticks, then two slow ticks that fail to      |
//| extend the run extreme: trade against the run.                     |
//+------------------------------------------------------------------+
int CTickEngine::EngineB()
{
   const int decel = 2;
   if(m_count < m_exhRunTicks + decel + 1) return 0;

   int limit = MathMin(TE_CAPACITY - 1, m_count - 1);

   //--- the run ends at offset `decel` and is counted backwards
   int dir = 0, run = 0;
   for(int k = decel; k < limit; k++)
   {
      double step = (Mid(k) - Mid(k + 1)) / m_point;
      if(step == 0.0) break;
      int d = (step > 0.0 ? 1 : -1);
      if(dir == 0) { dir = d; run = 1; }
      else if(d == dir) run++;
      else break;
   }
   if(dir == 0 || run < m_exhRunTicks) return 0;
   if(decel + run > m_count - 1) return 0;

   //--- extreme of the run
   double hi = -1e18, lo = 1e18;
   for(int k = decel; k <= decel + run; k++)
   {
      double m = Mid(k);
      if(m > hi) hi = m;
      if(m < lo) lo = m;
   }

   //--- average tick interval inside the run
   long runSpan = m_buf[At(decel)].time_msc - m_buf[At(decel + run)].time_msc;
   if(runSpan <= 0) return 0;
   double avgInterval = (double)runSpan / (double)run;
   if(avgInterval <= 0.0) return 0;

   //--- the two ticks after the run
   long dt1 = m_buf[At(1)].time_msc - m_buf[At(2)].time_msc;
   long dt2 = m_buf[At(0)].time_msc - m_buf[At(1)].time_msc;
   if((double)dt1 <= avgInterval * m_exhDecelMult) return 0;
   if((double)dt2 <= avgInterval * m_exhDecelMult) return 0;

   //--- and they must fail to extend the extreme
   if(dir > 0)
   {
      if(Mid(1) > hi || Mid(0) > hi) return 0;
      return -1;
   }
   if(Mid(1) < lo || Mid(0) < lo) return 0;
   return 1;
}

//+------------------------------------------------------------------+
//| Regime selector.                                                   |
//| Frozen market: no signal.                                          |
//| Active session: Engine A first, Engine B as a fallback.            |
//| Quiet session : Engine B only.                                     |
//+------------------------------------------------------------------+
int CTickEngine::GetTradeSignal()
{
   if(m_count < 4) return 0;

   double rate = TickRate();
   if(rate < m_frozenRate) return 0;          // dead market

   long nowMs = m_buf[At(0)].time_msc;
   if(m_lastSignalMs > 0 && (nowMs - m_lastSignalMs) < (long)m_cooldownMs) return 0;

   int sig = 0;
   if(rate >= m_activeRate)
   {
      sig = EngineA();
      if(sig == 0) sig = EngineB();
   }
   else
   {
      sig = EngineB();
   }

   if(sig != 0) m_lastSignalMs = nowMs;
   return sig;
}

#endif // __TICKENGINE_MQH__
