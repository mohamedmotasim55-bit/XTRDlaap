//+------------------------------------------------------------------+
//| CompileCheck.mq5 - temporary compile probe for TickEngine.mqh     |
//| Deleted once the header compiles with 0 errors and 0 warnings.    |
//+------------------------------------------------------------------+
#include "TickEngine.mqh"

void OnStart()
{
   CTickEngine engine(_Symbol);

   engine.Update();
   double rate  = engine.TickRate();
   double sprd  = engine.CurrentSpread();
   int    a     = engine.EngineA();
   int    b     = engine.EngineB();
   int    sig   = engine.GetTradeSignal();

   PrintFormat("ticks=%d rate=%.2f/s spread=%.0f A=%s B=%s signal=%s",
               engine.Count(), rate, sprd,
               CTickEngine::SignalName(a),
               CTickEngine::SignalName(b),
               CTickEngine::SignalName(sig));
}
