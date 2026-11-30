//+------------------------------------------------------------------+
//|                                                  MarketXray.mq5  |
//|  Measurement only: no trading. Collects per server hour          |
//|  average spread (M1 bar field and live tick), max spread,        |
//|  average M1 high-low range and the range/spread ratio.           |
//|  Writes MQL5/Files/market_xray.csv at the end of the run.        |
//+------------------------------------------------------------------+
#property version   "1.00"
#property description "XAUUSD hourly spread and range x-ray (no trading)."

double g_point = 0.0;

int HourOf(const datetime t)
{
   MqlDateTime dt;
   TimeToStruct(t, dt);
   return dt.hour;
}
double g_spreadSum[24];
long   g_spreadCount[24];
double g_spreadMax[24];

int OnInit()
{
   g_point = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   if(g_point <= 0.0) return INIT_FAILED;
   ArrayInitialize(g_spreadSum, 0.0);
   ArrayInitialize(g_spreadCount, 0);
   ArrayInitialize(g_spreadMax, 0.0);
   PrintFormat("MarketXray start: %s point=%.5f", _Symbol, g_point);
   return INIT_SUCCEEDED;
}

void OnTick()
{
   MqlTick q;
   if(!SymbolInfoTick(_Symbol, q)) return;
   if(q.ask <= 0.0 || q.bid <= 0.0) return;

   int h = HourOf(TimeCurrent());
   if(h < 0 || h > 23) return;

   double sp = (q.ask - q.bid) / g_point;
   g_spreadSum[h] += sp;
   g_spreadCount[h]++;
   if(sp > g_spreadMax[h]) g_spreadMax[h] = sp;
}

void WriteCsv(const int reason)
{
   static bool written = false;
   if(written) return;
   written = true;
   MqlRates r[];
   int n = CopyRates(_Symbol, PERIOD_M1, 0, 60000, r);

   double rangeSum[24], barSpreadSum[24];
   long   barCount[24];
   ArrayInitialize(rangeSum, 0.0);
   ArrayInitialize(barSpreadSum, 0.0);
   ArrayInitialize(barCount, 0);

   for(int i = 0; i < n; i++)
   {
      int h = HourOf(r[i].time);
      if(h < 0 || h > 23) continue;
      rangeSum[h]     += (r[i].high - r[i].low) / g_point;
      barSpreadSum[h] += (double)r[i].spread;
      barCount[h]++;
   }

   int fh = FileOpen("market_xray.csv", FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
   if(fh == INVALID_HANDLE)
   {
      PrintFormat("MarketXray: cannot write csv, error %d", GetLastError());
      return;
   }
   FileWrite(fh, "hour", "avg_spread_m1", "avg_spread_tick", "max_spread_tick",
                 "avg_range_m1", "ratio_range_spread", "m1_bars", "ticks");

   for(int h = 0; h < 24; h++)
   {
      double avgBar  = (barCount[h] > 0 ? barSpreadSum[h] / (double)barCount[h] : 0.0);
      double avgTick = (g_spreadCount[h] > 0 ? g_spreadSum[h] / (double)g_spreadCount[h] : 0.0);
      double avgRng  = (barCount[h] > 0 ? rangeSum[h] / (double)barCount[h] : 0.0);
      double ratio   = (avgBar > 0.0 ? avgRng / avgBar : 0.0);

      FileWrite(fh, IntegerToString(h),
                    DoubleToString(avgBar, 2),
                    DoubleToString(avgTick, 2),
                    DoubleToString(g_spreadMax[h], 2),
                    DoubleToString(avgRng, 2),
                    DoubleToString(ratio, 2),
                    IntegerToString((int)barCount[h]),
                    IntegerToString((int)g_spreadCount[h]));

      PrintFormat("XRAY hour=%02d spreadM1=%6.2f spreadTick=%6.2f maxTick=%7.2f rangeM1=%7.2f ratio=%5.2f bars=%d ticks=%d",
                  h, avgBar, avgTick, g_spreadMax[h], avgRng, ratio,
                  (int)barCount[h], (int)g_spreadCount[h]);
   }
   FileClose(fh);
   PrintFormat("MarketXray done: %d M1 bars scanned (reason %d)", n, reason);
}

double OnTester()
{
   WriteCsv(99);
   return 0.0;
}

void OnDeinit(const int reason)
{
   WriteCsv(reason);
}
