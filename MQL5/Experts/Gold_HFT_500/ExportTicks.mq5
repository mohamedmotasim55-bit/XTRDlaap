//+------------------------------------------------------------------+
//|                                                  ExportTicks.mq5 |
//|  Strategy-tester data pump: replays real ticks and dumps them to  |
//|  CSV so the Python miner can study the raw tape offline.          |
//|  Writes the same file twice (terminal sandbox + common folder).   |
//+------------------------------------------------------------------+
#property strict
#property description "Dumps replayed ticks to xau_ticks.csv for offline mining."

input string InpFileName = "xau_ticks.csv";   // Output file name

int    g_file   = INVALID_HANDLE;
int    g_common = INVALID_HANDLE;
long   g_written = 0;

void CloseAll()
{
   if(g_file != INVALID_HANDLE)
   {
      FileFlush(g_file);
      FileClose(g_file);
      g_file = INVALID_HANDLE;
   }
   if(g_common != INVALID_HANDLE)
   {
      FileFlush(g_common);
      FileClose(g_common);
      g_common = INVALID_HANDLE;
   }
}

int OnInit()
{
   g_file = FileOpen(InpFileName, FILE_WRITE | FILE_TXT | FILE_ANSI);
   if(g_file == INVALID_HANDLE)
      PrintFormat("ExportTicks: local open failed, error %d", GetLastError());

   g_common = FileOpen(InpFileName, FILE_WRITE | FILE_TXT | FILE_ANSI | FILE_COMMON);
   if(g_common == INVALID_HANDLE)
      PrintFormat("ExportTicks: common open failed, error %d", GetLastError());

   if(g_file != INVALID_HANDLE)   FileWriteString(g_file, "time_msc,bid,ask\n");
   if(g_common != INVALID_HANDLE) FileWriteString(g_common, "time_msc,bid,ask\n");

   PrintFormat("ExportTicks: start symbol=%s point=%.5f", _Symbol,
               SymbolInfoDouble(_Symbol, SYMBOL_POINT));
   return (g_file == INVALID_HANDLE && g_common == INVALID_HANDLE) ? INIT_FAILED : INIT_SUCCEEDED;
}

void OnTick()
{
   MqlTick t;
   if(!SymbolInfoTick(_Symbol, t)) return;

   string line = StringFormat("%I64d,%.5f,%.5f\n", t.time_msc, t.bid, t.ask);
   if(g_file   != INVALID_HANDLE) FileWriteString(g_file, line);
   if(g_common != INVALID_HANDLE) FileWriteString(g_common, line);
   g_written++;

   if((g_written % 200000) == 0)
   {
      if(g_file   != INVALID_HANDLE) FileFlush(g_file);
      if(g_common != INVALID_HANDLE) FileFlush(g_common);
      PrintFormat("ExportTicks: %I64d ticks", g_written);
   }
}

double OnTester()
{
   CloseAll();
   return 0.0;
}

void OnDeinit(const int reason)
{
   CloseAll();
   PrintFormat("ExportTicks: done reason=%d ticks=%I64d", reason, g_written);
}
