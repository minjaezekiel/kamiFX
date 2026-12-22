//+------------------------------------------------------------------+
//|  StateBridge.mqh - file channel between the EA and the MCP server  |
//|                                                                   |
//|  The EA writes  MQL5/Files/kamifx/state.json   (machine readable) |
//|  and appends    MQL5/Files/kamifx/trades.csv   (closed deals)     |
//|  and            MQL5/Files/kamifx/events.log   (human readable)   |
//|                                                                   |
//|  The MCP server writes MQL5/Files/kamifx/command.ini as simple    |
//|  key=value lines - MQL5 has no JSON parser worth trusting, and a   |
//|  malformed command must never be able to wedge a live EA.          |
//|  The EA replies in ack.json and deletes the command file.          |
//+------------------------------------------------------------------+
#include "Core.mqh"

#define KFX_DIR_NAME   "kamifx"
#define KFX_F_STATE    "kamifx\\state.json"
#define KFX_F_CMD      "kamifx\\command.ini"
#define KFX_F_ACK      "kamifx\\ack.json"
#define KFX_F_TRADES   "kamifx\\trades.csv"
#define KFX_F_EVENTS   "kamifx\\events.log"
#define KFX_MAX_ARGS   16

//+------------------------------------------------------------------+
struct KfxCommand
  {
   bool              present;
   string            id;
   string            cmd;
   string            keys[KFX_MAX_ARGS];
   string            vals[KFX_MAX_ARGS];
   int               nArgs;
  };

//+------------------------------------------------------------------+
class CKfxBridge
  {
private:
   bool              m_enabled;
   datetime          m_lastWrite;
   int               m_writeSeconds;
   bool              m_headerDone;

public:
   CKfxBridge(void) { m_enabled=true; m_lastWrite=0; m_writeSeconds=5; m_headerDone=false; }

   void Configure(const bool enabled,const int writeSeconds)
     { m_enabled=enabled; m_writeSeconds=MathMax(1,writeSeconds); }

   bool Enabled(void) const { return m_enabled; }

   bool Init(void)
     {
      if(!m_enabled) return true;
      ResetLastError();
      if(!FolderCreate(KFX_DIR_NAME,0))
        {
         int e=GetLastError();
         ResetLastError();
         // an existing folder is the normal case, not a failure
         if(e!=0 && e!=5019 && e!=5020 && e!=4301)
            KFX_WARN(StringFormat("bridge: FolderCreate returned %d (continuing)",e));
        }
      Event("bridge initialised, build "+KFX_VERSION);
      return true;
     }

   //--- human readable log -------------------------------------------
   void Event(const string msg)
     {
      if(!m_enabled) return;
      int h=FileOpen(KFX_F_EVENTS,FILE_READ|FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_SHARE_READ|FILE_SHARE_WRITE);
      if(h==INVALID_HANDLE) return;
      FileSeek(h,0,SEEK_END);
      FileWriteString(h,StringFormat("%s\t%s\n",
                      TimeToString(TimeCurrent(),TIME_DATE|TIME_SECONDS),msg));
      FileClose(h);
     }

   //--- closed-deal ledger for the analytics side ---------------------
   void TradeRow(const string sym,const string side,const double volume,
                 const double price,const double profit,const double commission,
                 const double swap,const double balance,const string tag)
     {
      if(!m_enabled) return;
      bool fresh=!FileIsExist(KFX_F_TRADES);
      int h=FileOpen(KFX_F_TRADES,FILE_READ|FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_SHARE_READ|FILE_SHARE_WRITE);
      if(h==INVALID_HANDLE) return;
      if(fresh)
         FileWriteString(h,"time,symbol,side,volume,price,profit,commission,swap,balance,tag\n");
      FileSeek(h,0,SEEK_END);
      FileWriteString(h,StringFormat("%s,%s,%s,%.4f,%.5f,%.2f,%.2f,%.2f,%.2f,%s\n",
                      TimeToString(TimeCurrent(),TIME_DATE|TIME_SECONDS),
                      sym,side,volume,price,profit,commission,swap,balance,
                      KfxJsonEsc(tag)));
      FileClose(h);
     }

   //--- throttled state dump ------------------------------------------
   bool DueForWrite(void)
     { return (m_enabled && TimeCurrent()-m_lastWrite>=m_writeSeconds); }

   bool WriteState(const string json)
     {
      if(!m_enabled) return false;
      int h=FileOpen(KFX_F_STATE,FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_SHARE_READ);
      if(h==INVALID_HANDLE)
        { KFX_DBG(StringFormat("bridge: cannot write state (%d)",GetLastError())); return false; }
      FileWriteString(h,json);
      FileClose(h);
      m_lastWrite=TimeCurrent();
      return true;
     }

   //+---------------------------------------------------------------+
   //| Read and consume a pending command.                             |
   //| Format (one per line, '#' starts a comment):                    |
   //|    id=abc123                                                    |
   //|    cmd=set_risk                                                 |
   //|    risk_pct=0.75                                                |
   //+---------------------------------------------------------------+
   bool Poll(KfxCommand &c)
     {
      c.present=false; c.id=""; c.cmd=""; c.nArgs=0;
      if(!m_enabled) return false;
      if(!FileIsExist(KFX_F_CMD)) return false;

      int h=FileOpen(KFX_F_CMD,FILE_READ|FILE_TXT|FILE_ANSI|FILE_SHARE_READ|FILE_SHARE_WRITE);
      if(h==INVALID_HANDLE) return false;

      while(!FileIsEnding(h))
        {
         string line=FileReadString(h);
         StringTrimLeft(line); StringTrimRight(line);
         if(StringLen(line)==0) continue;
         if(StringGetCharacter(line,0)=='#') continue;
         int eq=StringFind(line,"=");
         if(eq<=0) continue;
         string k=StringSubstr(line,0,eq);
         string v=StringSubstr(line,eq+1);
         StringTrimLeft(k); StringTrimRight(k);
         StringTrimLeft(v); StringTrimRight(v);
         StringToLower(k);
         if(k=="id")       c.id=v;
         else if(k=="cmd") { StringToLower(v); c.cmd=v; }
         else if(c.nArgs<KFX_MAX_ARGS)
           { c.keys[c.nArgs]=k; c.vals[c.nArgs]=v; c.nArgs++; }
        }
      FileClose(h);
      FileDelete(KFX_F_CMD);

      if(StringLen(c.cmd)==0) return false;
      c.present=true;
      return true;
     }

   void Ack(const string id,const string cmd,const bool ok,const string message)
     {
      if(!m_enabled) return;
      int h=FileOpen(KFX_F_ACK,FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_SHARE_READ);
      if(h==INVALID_HANDLE) return;
      FileWriteString(h,StringFormat(
         "{\"id\":\"%s\",\"cmd\":\"%s\",\"ok\":%s,\"message\":\"%s\",\"at\":\"%s\"}",
         KfxJsonEsc(id),KfxJsonEsc(cmd),(ok?"true":"false"),
         KfxJsonEsc(message),TimeToString(TimeCurrent(),TIME_DATE|TIME_SECONDS)));
      FileClose(h);
      Event(StringFormat("cmd %s(%s) -> %s: %s",cmd,id,(ok?"ok":"FAILED"),message));
     }

   //--- argument helpers -----------------------------------------------
   static string ArgStr(const KfxCommand &c,const string key,const string def="")
     {
      for(int i=0;i<c.nArgs;i++) if(c.keys[i]==key) return c.vals[i];
      return def;
     }
   static double ArgDbl(const KfxCommand &c,const string key,const double def=0)
     {
      for(int i=0;i<c.nArgs;i++) if(c.keys[i]==key) return StringToDouble(c.vals[i]);
      return def;
     }
   static int ArgInt(const KfxCommand &c,const string key,const int def=0)
     {
      for(int i=0;i<c.nArgs;i++) if(c.keys[i]==key) return (int)StringToInteger(c.vals[i]);
      return def;
     }
   static bool ArgBool(const KfxCommand &c,const string key,const bool def=false)
     {
      for(int i=0;i<c.nArgs;i++)
         if(c.keys[i]==key)
           {
            string v=c.vals[i]; StringToLower(v);
            return (v=="1"||v=="true"||v=="yes"||v=="on");
           }
      return def;
     }
   static bool Has(const KfxCommand &c,const string key)
     {
      for(int i=0;i<c.nArgs;i++) if(c.keys[i]==key) return true;
      return false;
     }
  };
