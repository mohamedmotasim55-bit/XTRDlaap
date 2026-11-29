//+------------------------------------------------------------------+
//|                                                  LabSmoke.mq5    |
//|  Lab self-test: touches no orders. Counts every tick the tester   |
//|  delivers and writes the raw spread/price profile to             |
//|  Common\Files\labsmoke.csv so the data flow can be verified.      |
//+------------------------------------------------------------------+
#property version "1.00"
#property strict

long   nTicks = 0;
double sumSpread = 0.0, minSpread = 1e9, maxSpread = 0.0;
double firstBid = 0.0, lastBid = 0.0;
datetime firstTime = 0, lastTime = 0;
double spreadByHour[24];
long   cntByHour[24];
double hiAll = 0.0, loAll = 1e9;
int    fh = INVALID_HANDLE;

int OnInit()
{
   ArrayInitialize(spreadByHour, 0.0);
   ArrayInitialize(cntByHour, 0);
   fh = FileOpen("labsmoke.csv", FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_COMMON, ',');
   if(fh == INVALID_HANDLE) return(INIT_FAILED);
   FileWrite(fh, "item", "value");
   return(INIT_SUCCEEDED);
}

void OnTick()
{
   MqlTick t;
   if(!SymbolInfoTick(_Symbol, t)) return;
   long sp = SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   if(nTicks == 0) { firstBid = t.bid; firstTime = t.time; }
   lastBid = t.bid; lastTime = t.time;
   nTicks++;
   sumSpread += (double)sp;
   if(sp < minSpread) minSpread = (double)sp;
   if(sp > maxSpread) maxSpread = (double)sp;
   if(t.bid > hiAll) hiAll = t.bid;
   if(t.bid < loAll) loAll = t.bid;

   MqlDateTime dt;
   TimeToStruct(t.time, dt);
   spreadByHour[dt.hour] += (double)sp;
   cntByHour[dt.hour]++;
}

void OnDeinit(const int reason)
{
   double point = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   long digits  = SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   FileWrite(fh, "symbol", _Symbol);
   FileWrite(fh, "digits", IntegerToString(digits));
   FileWrite(fh, "point", DoubleToString(point, 10));
   FileWrite(fh, "ticks", IntegerToString(nTicks));
   FileWrite(fh, "first_time", TimeToString(firstTime, TIME_DATE | TIME_SECONDS));
   FileWrite(fh, "last_time", TimeToString(lastTime, TIME_DATE | TIME_SECONDS));
   FileWrite(fh, "first_bid", DoubleToString(firstBid, (int)digits));
   FileWrite(fh, "last_bid", DoubleToString(lastBid, (int)digits));
   FileWrite(fh, "range_low", DoubleToString(loAll, (int)digits));
   FileWrite(fh, "range_high", DoubleToString(hiAll, (int)digits));
   FileWrite(fh, "min_spread_pts", DoubleToString(minSpread, 0));
   FileWrite(fh, "avg_spread_pts", DoubleToString(nTicks ? sumSpread / nTicks : 0.0, 1));
   FileWrite(fh, "max_spread_pts", DoubleToString(maxSpread, 0));
   FileWrite(fh, "min_spread_price", DoubleToString(minSpread * point, (int)digits));
   FileWrite(fh, "avg_spread_price", DoubleToString((nTicks ? sumSpread / nTicks : 0.0) * point, (int)digits));
   for(int h = 0; h < 24; h++)
      FileWrite(fh, "hour_" + IntegerToString(h, 2, '0'),
                DoubleToString(cntByHour[h] ? spreadByHour[h] / cntByHour[h] : 0.0, 1) + "pts over " + IntegerToString(cntByHour[h]) + " ticks");
   FileClose(fh);
   PrintFormat("LABSMOKE %s ticks=%d %s..%s spread avg=%.1f min=%.0f max=%.0f pts bid %.3f..%.3f",
               _Symbol, nTicks, TimeToString(firstTime, TIME_DATE), TimeToString(lastTime, TIME_DATE),
               (nTicks ? sumSpread / nTicks : 0.0), minSpread, maxSpread, loAll, hiAll);
}
