//+------------------------------------------------------------------+
//|                                                 TickEngine.mqh   |
//|  High-frequency tick analysis and signal engine.                  |
//|                                                                   |
//|  Ring buffer: the last 15 ticks (bid, ask, spread, time_msc).      |
//|  Engine A: velocity and imbalance impulse, active sessions.        |
//|  Engine B: exhaustion and micro-reversal, quiet sessions.          |
//|  Engine C: micro-range breakout filtered by a tick EMA pair.       |
//|  GetTradeSignal(): picks the engines from the measured tick rate.  |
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

   //--- engine A: live forming-bar formulas
   int      m_pullbackTicks;
   double   m_pullbackPoints;
   int      m_maxImpulseMs;
   double   m_dirRatio;

   double   m_hiM1,  m_loM1,  m_hiM5,  m_loM5;
   double   m_prevHiM1, m_prevLoM1, m_prevHiM5, m_prevLoM5;
   double   m_rangePrevM1;
   datetime m_lastBarA, m_lastBarB, m_lastBarC;

   //--- high-frequency bar expansion engine
   double   m_breakoutOffsetPts;
   double   m_minBarRangePts;
   double   m_minEmaGapPts;
   int      m_maxEntriesPerBar;
   int      m_barCooldownSec;
   datetime m_barStamp;
   int      m_barEntries;
   datetime m_lastEntryTime;

   //--- engine B
   int      m_exhRunTicks;
   double   m_exhDecelMult;

   //--- engine C
   double   m_emaFast;
   double   m_emaSlow;
   double   m_emaAlphaFast;
   double   m_emaAlphaSlow;
   bool     m_emaReady;
   double   m_emaMinGapPts;
   int      m_breakoutLookback;

   //--- macro M1 trend filter
   int      m_hMaFast;
   int      m_hMaSlow;
   int      m_hRsi;
   double   m_macroFast;
   double   m_macroSlow;
   double   m_macroRsi;
   double   m_macroOpen;
   long     m_macroStampMs;
   bool     m_macroReady;

   //--- regime
   double   m_frozenRate;
   double   m_activeRate;
   bool     m_reverse;

   int      At(const int back) const { return (m_head - 1 - back + TE_CAPACITY * 2) % TE_CAPACITY; }
   double   Mid(const int back) const
            { return (m_buf[At(back)].bid + m_buf[At(back)].ask) * 0.5; }

public:
                     CTickEngine(const string symbol = "");

   void              SetSymbol(const string symbol);
   void              SetCooldownMs(const int ms) { m_cooldownMs = (ms > 0 ? ms : 0); }
   void              SetActiveRate(const double ticksPerSecond) { m_activeRate = ticksPerSecond; }
   void              SetPullback(const double points) { m_pullbackPoints = points; }
   void              SetBarEngine(const double offsetPts, const double minRangePts,
                                  const double minGapPts)
                     {
                        m_breakoutOffsetPts = offsetPts;
                        m_minBarRangePts    = minRangePts;
                        m_minEmaGapPts      = minGapPts;
                     }
   void              SetBarEntries(const int maxPerBar, const int cooldownSec)
                     {
                        m_maxEntriesPerBar = (maxPerBar > 0 ? maxPerBar : 1);
                        m_barCooldownSec   = (cooldownSec > 0 ? cooldownSec : 0);
                     }
   void              SetImpulse(const double points, const int ms)
                     { m_pullbackPoints = points; m_maxImpulseMs = ms; }
   void              SetEmaPeriods(const int fastPeriod, const int slowPeriod)
                     {
                        if(fastPeriod >= 2) m_emaAlphaFast = 2.0 / ((double)fastPeriod + 1.0);
                        if(slowPeriod >= 2) m_emaAlphaSlow = 2.0 / ((double)slowPeriod + 1.0);
                     }
   void              SetReverse(const bool on) { m_reverse = on; }
   void              ReleaseIndicators()
                     {
                        if(m_hMaFast != INVALID_HANDLE) IndicatorRelease(m_hMaFast);
                        if(m_hMaSlow != INVALID_HANDLE) IndicatorRelease(m_hMaSlow);
                        if(m_hRsi    != INVALID_HANDLE) IndicatorRelease(m_hRsi);
                        m_hMaFast = INVALID_HANDLE;
                        m_hMaSlow = INVALID_HANDLE;
                        m_hRsi    = INVALID_HANDLE;
                     }

   //--- called from OnTick()
   bool              Update();

   //--- state
   int               Count()      const { return m_count; }
   double            TickRate()   const;
   double            CurrentSpread() const { return (m_count > 0 ? m_buf[At(0)].spread : 0.0); }
   long              LastTimeMs() const { return (m_count > 0 ? m_buf[At(0)].time_msc : 0); }
   double            EmaFast()    const { return m_emaFast; }
   double            EmaSlow()    const { return m_emaSlow; }

   //--- engines
   bool              RefreshMacro();
   bool              MacroTrendOk(const int dir);
   int               EngineA();
   int               EngineB();
   int               EngineC();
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

   //--- tuned for XAUUSD.m on a 26-32 point spread feed
   m_pullbackTicks     = 8;
   m_pullbackPoints    = 18.0;
   m_maxImpulseMs      = 1500;
   m_dirRatio          = 0.80;

   m_exhRunTicks       = 6;
   m_exhDecelMult      = 2.0;

   m_emaFast           = 0.0;
   m_emaSlow           = 0.0;
   m_emaAlphaFast      = 2.0 / (30.0 + 1.0);
   m_emaAlphaSlow      = 2.0 / (100.0 + 1.0);
   m_emaReady          = false;
   m_emaMinGapPts      = 3.0;
   m_breakoutLookback  = 12;

   m_frozenRate        = 0.5;
   m_activeRate        = 4.0;
   m_reverse           = false;

   m_hMaFast           = INVALID_HANDLE;
   m_hMaSlow           = INVALID_HANDLE;
   m_hRsi              = INVALID_HANDLE;
   m_macroRsi          = 50.0;
   m_hiM1 = m_loM1 = m_hiM5 = m_loM5 = 0.0;
   m_prevHiM1 = m_prevLoM1 = m_prevHiM5 = m_prevLoM5 = 0.0;
   m_rangePrevM1       = 0.0;
   m_lastBarA          = 0;
   m_lastBarB          = 0;
   m_lastBarC          = 0;

   m_breakoutOffsetPts = 5.0;
   m_minBarRangePts    = 120.0;
   m_minEmaGapPts      = 60.0;
   m_maxEntriesPerBar  = 2;
   m_barCooldownSec    = 10;
   m_barStamp          = 0;
   m_barEntries        = 0;
   m_lastEntryTime     = 0;
   m_macroFast         = 0.0;
   m_macroSlow         = 0.0;
   m_macroOpen         = 0.0;
   m_macroStampMs      = 0;
   m_macroReady        = false;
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

   double sp  = (q.ask - q.bid) / m_point;
   double mid = (q.ask + q.bid) * 0.5;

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

   //--- the extremes of the tick before this one: a breakout is then a
   //--- genuinely causal comparison instead of a self reference
   m_prevHiM1 = m_hiM1;
   m_prevLoM1 = m_loM1;
   m_prevHiM5 = m_hiM5;
   m_prevLoM5 = m_loM5;
   m_hiM1 = iHigh(m_symbol, PERIOD_M1, 0);
   m_loM1 = iLow(m_symbol, PERIOD_M1, 0);
   m_hiM5 = iHigh(m_symbol, PERIOD_M5, 0);
   m_loM5 = iLow(m_symbol, PERIOD_M5, 0);

   if(m_macroStampMs == 0 || q.time_msc - m_macroStampMs >= 200)
   {
      m_macroStampMs = q.time_msc;
      RefreshMacro();
   }

   if(!m_emaReady)
   {
      m_emaFast  = mid;
      m_emaSlow  = mid;
      m_emaReady = true;
   }
   else
   {
      m_emaFast += m_emaAlphaFast * (mid - m_emaFast);
      m_emaSlow += m_emaAlphaSlow * (mid - m_emaSlow);
   }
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
//| M1 macro trend: EMA(9) vs EMA(21) plus the live candle direction.  |
//| Refreshed at most every 200 ms, which is far below the M1 rate.    |
//+------------------------------------------------------------------+
bool CTickEngine::RefreshMacro()
{
   if(m_hMaFast == INVALID_HANDLE)
   {
      m_hMaFast = iMA(m_symbol, PERIOD_M1, 14, 0, MODE_EMA, PRICE_CLOSE);
      m_hMaSlow = iMA(m_symbol, PERIOD_M1, 50, 0, MODE_EMA, PRICE_CLOSE);
      m_hRsi    = iRSI(m_symbol, PERIOD_M1, 7, PRICE_CLOSE);
      if(m_hMaFast == INVALID_HANDLE || m_hMaSlow == INVALID_HANDLE || m_hRsi == INVALID_HANDLE)
         return false;
   }

   double b[];
   if(CopyBuffer(m_hMaFast, 0, 0, 1, b) != 1) return false;
   m_macroFast = b[0];
   if(CopyBuffer(m_hMaSlow, 0, 0, 1, b) != 1) return false;
   m_macroSlow = b[0];

   if(CopyBuffer(m_hRsi, 0, 0, 1, b) != 1) return false;
   m_macroRsi = b[0];

   MqlRates r[];
   if(CopyRates(m_symbol, PERIOD_M1, 1, 1, r) != 1) return false;
   m_rangePrevM1 = (r[0].high - r[0].low) / m_point;

   m_macroReady = (m_macroFast > 0.0 && m_macroSlow > 0.0);
   return m_macroReady;
}

bool CTickEngine::MacroTrendOk(const int dir)
{
   if(!m_macroReady) return false;
   double bid = m_buf[At(0)].bid;
   if(dir > 0) return (m_macroFast > m_macroSlow && bid > m_macroOpen);
   if(dir < 0) return (m_macroFast < m_macroSlow && bid < m_macroOpen);
   return false;
}

//+------------------------------------------------------------------+
//| Engine A: the strict formulas mined from the tick tape.            |
//| Every input is live and causal: forming-bar extremes as of the      |
//| previous tick, the completed previous M1 range, EMA14/50 and RSI7.  |
//| One entry per M1 bar per formula.                                   |
//+------------------------------------------------------------------+
int CTickEngine::EngineA()
{
   if(!m_macroReady) return 0;
   if(m_hiM1 <= 0.0 || m_loM1 <= 0.0 || m_prevHiM1 <= 0.0 || m_prevLoM1 <= 0.0) return 0;

   double   ask     = m_buf[At(0)].ask;
   double   bid     = m_buf[At(0)].bid;
   double   rangeM1 = m_hiM1 - m_loM1;
   double   gapPts  = (m_macroFast - m_macroSlow) / m_point;
   datetime barT    = (datetime)(m_buf[At(0)].time_msc / 1000);
   barT -= (barT % 60);

   //--- A: 10 point break of the live M1 extreme inside a wide bar
   if(barT != m_lastBarA && rangeM1 >= 595.0 * m_point)
   {
      if((ask - m_prevHiM1) / m_point >= 10.0 && gapPts <= -37.6)
      { m_lastBarA = barT; return 1; }
      if((m_prevLoM1 - bid) / m_point >= 10.0 && gapPts >= 37.6)
      { m_lastBarA = barT; return -1; }
   }

   //--- B: price stretched past the bar range in a strong EMA trend
   if(barT != m_lastBarB && rangeM1 > 0.0)
   {
      if((ask - m_loM1) / rangeM1 >= 1.244 && gapPts >= 872.0 && m_macroRsi <= 59.0)
      { m_lastBarB = barT; return 1; }
      if((m_hiM1 - bid) / rangeM1 >= 1.244 && gapPts <= -872.0 && m_macroRsi >= 41.0)
      { m_lastBarB = barT; return -1; }
   }

   //--- C: stretched bar breaking the live M5 extreme after a quiet bar
   if(barT != m_lastBarC && rangeM1 > 0.0)
   {
      if((ask - m_loM1) / rangeM1 >= 1.244 && (ask - m_prevHiM5) / m_point >= 599.0
         && m_rangePrevM1 <= 307.0)
      { m_lastBarC = barT; return 1; }
      if((m_hiM1 - bid) / rangeM1 >= 1.244 && (m_prevLoM5 - bid) / m_point >= 599.0
         && m_rangePrevM1 <= 307.0)
      { m_lastBarC = barT; return -1; }
   }

   return 0;
}

//+------------------------------------------------------------------+
//| Engine B: exhaustion and micro-reversal.                           |
//| A run of aligned ticks, then two slow ticks that fail to extend    |
//| the run extreme: trade against the run.                            |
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
//| Engine C: micro-range breakout with a trend filter.                |
//| Fast EMA above slow EMA plus a break of the 12 tick extreme,       |
//| confirmed by a two tick pullback before the break tick.            |
//+------------------------------------------------------------------+
int CTickEngine::EngineC()
{
   int look = m_breakoutLookback;
   if(!m_emaReady || m_count < look + 2) return 0;

   //--- extreme of the older part of the window (skips the pullback ticks)
   double hi = -1e18, lo = 1e18;
   for(int k = 2; k <= look + 1 && k < m_count; k++)
   {
      double m = Mid(k);
      if(m > hi) hi = m;
      if(m < lo) lo = m;
   }
   if(hi <= -1e17 || lo >= 1e17) return 0;

   double gapPts = (m_emaFast - m_emaSlow) / m_point;
   if(MathAbs(gapPts) < m_emaMinGapPts) return 0;   // flat: no trend, no trade

   if(m_emaFast > m_emaSlow)
   {
      bool broke     = (Mid(0) > hi);
      bool pullback  = (Mid(1) <= hi && Mid(1) < Mid(2));
      bool resuming  = (Mid(0) > Mid(1));
      if(broke && pullback && resuming) return 1;
   }
   else
   {
      bool broke     = (Mid(0) < lo);
      bool pullback  = (Mid(1) >= lo && Mid(1) > Mid(2));
      bool resuming  = (Mid(0) < Mid(1));
      if(broke && pullback && resuming) return -1;
   }
   return 0;
}

//+------------------------------------------------------------------+
//| Regime selector.                                                   |
//| Frozen market: no signal.                                          |
//| Active session: Engine A, then C, then B.                          |
//| Quiet session : Engine C, then B.                                  |
//+------------------------------------------------------------------+
int CTickEngine::GetTradeSignal()
{
   if(m_count < 4) return 0;

   double rate = TickRate();
   if(rate < m_frozenRate) return 0;          // dead market

   long nowMs = m_buf[At(0)].time_msc;
   if(m_lastSignalMs > 0 && (nowMs - m_lastSignalMs) < (long)m_cooldownMs) return 0;

   int sig = EngineA();      // trend aligned pullback is the only entry model

   if(sig != 0)
   {
      m_lastSignalMs = nowMs;
      if(m_reverse) sig = -sig;      // fade the spike instead of chasing it
   }
   return sig;
}

#endif // __TICKENGINE_MQH__
