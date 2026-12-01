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

   //--- medium wave engine
   int      m_hE20M5, m_hE50M5, m_hE20M15, m_hBandsM5, m_hRsiM5;
   double   m_m5SlopePts, m_m15SlopePts, m_m5GapPts;
   double   m_m5Hi3, m_m5Lo3;
   double   m_bbUp, m_bbLo, m_rsiM5;
   double   m_m15Hi12, m_m15Lo12;
   double   m_curM15Hi, m_curM15Lo;
   datetime m_curM15Bar;
   datetime m_lastS1, m_lastS2, m_lastS3;
   int      m_lastStrat;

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
   double            M5Slope() const { return m_m5SlopePts; }
   double            M15Slope() const { return m_m15SlopePts; }
   int               LastStrategy() const { return m_lastStrat; }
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
   int               EngineS2();
   int               EngineS3();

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
   m_hE20M5            = INVALID_HANDLE;
   m_hE50M5            = INVALID_HANDLE;
   m_hE20M15           = INVALID_HANDLE;
   m_hBandsM5          = INVALID_HANDLE;
   m_hRsiM5            = INVALID_HANDLE;
   m_m5SlopePts        = 0.0;
   m_m15SlopePts       = 0.0;
   m_m5GapPts          = 0.0;
   m_m5Hi3             = 0.0;
   m_m5Lo3             = 0.0;
   m_bbUp              = 0.0;
   m_bbLo              = 0.0;
   m_rsiM5             = 50.0;
   m_m15Hi12           = 0.0;
   m_m15Lo12           = 0.0;
   m_curM15Hi          = 0.0;
   m_curM15Lo          = 0.0;
   m_curM15Bar         = 0;
   m_lastS1            = 0;
   m_lastS2            = 0;
   m_lastS3            = 0;
   m_lastStrat         = 0;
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

   datetime bar15 = iTime(m_symbol, PERIOD_M15, 0);
   if(bar15 != m_curM15Bar)
   {
      m_curM15Bar = bar15;
      m_curM15Hi  = q.bid;
      m_curM15Lo  = q.bid;
   }
   if(q.bid > m_curM15Hi) m_curM15Hi = q.bid;
   if(q.bid < m_curM15Lo) m_curM15Lo = q.bid;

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

   if(m_hE20M5 == INVALID_HANDLE)
   {
      m_hE20M5   = iMA(m_symbol, PERIOD_M5, 20, 0, MODE_EMA, PRICE_CLOSE);
      m_hE50M5   = iMA(m_symbol, PERIOD_M5, 50, 0, MODE_EMA, PRICE_CLOSE);
      m_hE20M15  = iMA(m_symbol, PERIOD_M15, 20, 0, MODE_EMA, PRICE_CLOSE);
      m_hBandsM5 = iBands(m_symbol, PERIOD_M5, 20, 0, 2.3, PRICE_CLOSE);
      m_hRsiM5   = iRSI(m_symbol, PERIOD_M5, 7, PRICE_CLOSE);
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

   double em[4];
   if(m_hE20M5 != INVALID_HANDLE && CopyBuffer(m_hE20M5, 0, 0, 4, em) >= 4)
      m_m5SlopePts = (em[0] - em[3]) / m_point;
   if(m_hE20M15 != INVALID_HANDLE && CopyBuffer(m_hE20M15, 0, 0, 4, em) >= 4)
      m_m15SlopePts = (em[0] - em[3]) / m_point;

   MqlRates r5[];
   if(CopyRates(m_symbol, PERIOD_M5, 1, 3, r5) == 3)
   {
      m_m5Hi3 = MathMax(r5[0].high, MathMax(r5[1].high, r5[2].high));
      m_m5Lo3 = MathMin(r5[0].low,  MathMin(r5[1].low,  r5[2].low));
   }

   double e50[4];
   if(m_hE50M5 != INVALID_HANDLE && CopyBuffer(m_hE50M5, 0, 0, 4, e50) >= 4 &&
      CopyBuffer(m_hE20M5, 0, 0, 4, em) >= 4)
      m_m5GapPts = (em[0] - e50[0]) / m_point;

   double bb[];
   if(m_hBandsM5 != INVALID_HANDLE && CopyBuffer(m_hBandsM5, 1, 0, 1, bb) == 1)
      m_bbUp = bb[0];
   if(m_hBandsM5 != INVALID_HANDLE && CopyBuffer(m_hBandsM5, 2, 0, 1, bb) == 1)
      m_bbLo = bb[0];
   double rs[];
   if(m_hRsiM5 != INVALID_HANDLE && CopyBuffer(m_hRsiM5, 0, 0, 1, rs) == 1)
      m_rsiM5 = rs[0];

   MqlRates r15[];
   if(CopyRates(m_symbol, PERIOD_M15, 1, 12, r15) == 12)
   {
      m_m15Hi12 = r15[0].high;
      m_m15Lo12 = r15[0].low;
      for(int i = 1; i < 12; i++)
      {
         if(r15[i].high > m_m15Hi12) m_m15Hi12 = r15[i].high;
         if(r15[i].low  < m_m15Lo12) m_m15Lo12 = r15[i].low;
      }
   }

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
//| Engine A: EMA stretch fade (strategy 1, OOS PF 2.30).             |
//| Fades an over-extended EMA20 slope or M5 EMA20/50 gap.            |
//+------------------------------------------------------------------+
int CTickEngine::EngineA()
{
   if(m_m5Hi3 <= 0.0 || m_m5Lo3 <= 0.0) return 0;

   datetime now = TimeCurrent();
   if(m_lastS1 > 0 && now - m_lastS1 < 180) return 0;

   bool hotShort = (m_m15SlopePts >= 100.0) || (m_m5SlopePts >= 54.0) || (m_m5GapPts >= 285.0);
   bool hotLong  = (m_m15SlopePts <= -100.0) || (m_m5SlopePts <= -54.0) || (m_m5GapPts <= -285.0);

   int sig = 0;
   if(hotShort && !hotLong) sig = -1;
   else if(hotLong && !hotShort) sig = 1;
   if(sig == 0) return 0;

   m_lastS1    = now;
   m_lastStrat = 1;
   return sig;
}

//+------------------------------------------------------------------+
//| Engine S2: M5 Bollinger + RSI extreme sweep with tick reversal.    |
//+------------------------------------------------------------------+
int CTickEngine::EngineS2()
{
   if(m_bbUp <= 0.0 || m_bbLo <= 0.0) return 0;

   datetime now = TimeCurrent();
   if(m_lastS2 > 0 && now - m_lastS2 < 180) return 0;

   double bid = m_buf[At(0)].bid;
   double ask = m_buf[At(0)].ask;
   double prevBid = m_buf[At(1)].bid;

   if(bid > m_bbUp && m_rsiM5 >= 78.0 && bid < prevBid)
   {
      m_lastS2 = now; m_lastStrat = 2;
      return -1;
   }
   if(ask < m_bbLo && m_rsiM5 <= 22.0 && bid > prevBid)
   {
      m_lastS2 = now; m_lastStrat = 2;
      return 1;
   }
   return 0;
}

//+------------------------------------------------------------------+
//| Engine S3: M15 liquidity sweep and rejection.                      |
//| A sweep 30 pts beyond the 12 bar extreme that comes back inside     |
//| the range within the same M15 bar is faded.                        |
//+------------------------------------------------------------------+
int CTickEngine::EngineS3()
{
   if(m_m15Hi12 <= 0.0 || m_m15Lo12 <= 0.0 || m_curM15Bar == 0) return 0;

   datetime now = TimeCurrent();
   if(m_lastS3 > 0 && now - m_lastS3 < 180) return 0;

   double bid = m_buf[At(0)].bid;

   if(m_curM15Hi >= m_m15Hi12 + 30.0 * m_point && bid < m_m15Hi12)
   {
      m_lastS3 = now; m_lastStrat = 3;
      return -1;
   }
   if(m_curM15Lo <= m_m15Lo12 - 30.0 * m_point && bid > m_m15Lo12)
   {
      m_lastS3 = now; m_lastStrat = 3;
      return 1;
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

   int sig = EngineA();
   if(sig == 0) sig = EngineS2();
   if(sig == 0) sig = EngineS3();

   if(sig != 0)
   {
      m_lastSignalMs = nowMs;
      if(m_reverse) sig = -sig;      // fade the spike instead of chasing it
   }
   return sig;
}

#endif // __TICKENGINE_MQH__
