"""Offline tests: runs the BUILT package against a simulated Director and network.
Needs lupa (pip install lupa). Proves the logic, not Director, Navigator or a real mount."""
import os
os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)),".."))
import zipfile,json,xml.etree.ElementTree as E
from lupa.lua51 import LuaRuntime
z=zipfile.ZipFile("lensshift_apex_mount.c4z"); root=E.fromstring(z.read("driver.xml")); src=z.read("driver.lua").decode()
ids=[int(c.findtext("id")) for c in root.iter("connection")]; assert len(ids)==len(set(ids))==7
evid={int(e.findtext("id")):e.findtext("name") for e in root.iter("event")}; irid={int(c.findtext("id")):c.findtext("name") for c in root.iter("ircode")}
assert len(evid)==12 and len(irid)==5,(evid,irid)
irc=[c for c in root.iter("connection") if c.findtext(".//classname")=="IR_OUT"]; assert [c.findtext("id") for c in irc]==["2"]
for c in root.iter("ircode"):
    w=c.findtext("pattern").split(); assert len(w)==76
    b=''.join('1' if int(w[i+1],16)>40 else '0' for i in range(6,70,2)); assert all(b[16+i]!=b[24+i] for i in range(8)),c
for t in root.iter():
    for v in [t.text or ""]:
        if "controller://driver/" in v:
            q=v.strip().split("controller://driver/")[1]; assert q.startswith("lensshift_apex_mount/"); assert "www/"+q[21:] in z.namelist(),q
MOCK='''
now=0 timers={} events={} vars={} lists={} ir={} proxy={} persist=persist or {} posts={} ui=nil net={} ssdp={} log={}
print=function(...) log[#log+1]=table.concat({...}," ") end
C4={} 
function C4:ErrorLog(s) log[#log+1]=s end
function C4:UpdateProperty(n,v) assert(Properties[n]~=nil,n) assert(type(v)=="string",n) Properties[n]=v end
function C4:UpdatePropertyList(n,l,d) lists[n]=l Properties[n]=d end
function C4:AddVariable(n,v) vars[n]=v end
function C4:SetVariable(n,v) assert(vars[n]) vars[n]=v end
function C4:FireEventByID(i) events[#events+1]=i end
function C4:JsonDecode(s) return dec(s) end
function C4:SendDataToUI(x) ui=x end
function C4:SendIR(b,i) ir[#ir+1]=b..":"..i end
function C4:SendToProxy(b,c,p) proxy[#proxy+1]={b,c,p} end
function C4:PersistGetValue(k) return persist[k] end
function C4:PersistSetValue(k,v) persist[k]=v end
function C4:GetControllerNetworkAddress() return "192.168.1.10" end
function C4:CreateNetworkConnection() end
function C4:NetDisconnect() end
function C4:SetTimer(ms,f,rep) assert(ms>0) local t={at=now+ms,ms=ms,f=f,rep=rep} function t:Cancel() self.dead=true end timers[#timers+1]=t return t end
function C4:NetConnect(b,p,t) C4:SetTimer(5,function() OnConnectionStatusChanged(b,p,"ONLINE") end) end
function C4:SendToNetwork(b,p,d) assert(d:sub(-4)=="\\r\\n\\r\\n") for _,r in pairs(ssdp) do C4:SetTimer(50,function() ReceivedFromNetwork(b,p,r) end) end end
function C4:url() local o={} function o:OnDone(f) self.f=f return self end function o:SetOptions(x) self.o=x return self end
 local function go(s,m,u,b) local ip,path=u:match("^http://([%d%.]+)(/.*)$") local d=net[ip]
  if m=="POST" then posts[#posts+1]=ip.." "..b end
  if not d then C4:SetTimer(s.o.connect_timeout*1000,function() s.f(s,{},28,"timed out") end)
  else local r=d[path] if type(r)=="function" or type(r)=="userdata" then r=r(b) end C4:SetTimer(20,function() s.f(s,{{code=r and 200 or 404,body=r or "nope",headers={}}},0) end) end return s end
 function o:Get(u,h) return go(self,"GET",u) end function o:Post(u,b,h) assert(h["Content-Type"]=="application/json") return go(self,"POST",u,b) end return o end
function advance(ms) local stop=now+ms while true do local best for i,t in ipairs(timers) do if not t.dead and t.at<=stop and (not best or t.at<best.at) then best=t end end
  if not best then break end now=best.at if best.rep then best.at=now+best.ms else best.dead=true end best.f(best,0)
  if #timers>400 then local n={} for _,t in ipairs(timers) do if not t.dead then n[#n+1]=t end end timers=n end end now=stop end
'''
def mk(persist=None,props={"Debug Mode":"Print"},net=(),ssdp=()):
    L=LuaRuntime(unpack_returned_tuples=True); g=L.globals()
    def t(o): return L.table_from({k:t(v) for k,v in o.items()}) if isinstance(o,dict) else o
    g.dec=lambda s:t(json.loads(s)); g.persist=t(persist or {})
    p={x.findtext("name"):x.findtext("default") or "" for x in root.iter("property")}; p.update(props or {}); g.Properties=t(p)
    L.execute(MOCK)
    for ip,mac,kind in net: apex(L,ip,mac,kind)
    for i,ip in enumerate(ssdp): g.ssdp[i+1]=f"HTTP/1.1 200 OK\r\nST: urn:Nexus21:service:basicevent:1\r\nLOCATION: http://{ip}:80/description.xml\r\nUSN: x\r\n\r\n"
    L.execute(src); g.OnDriverInit(); g.OnDriverLateInit(); return L,g
OKW={"HOME","STOP","MEMORY POSITION 1","MEMORY POSITION 2","MEMORY POSITION 3"}
def apex(L,ip,mac,kind="apex",pos=""):
    st={"pos":pos}
    def status(b): return json.dumps({"STATUS":"OK","POSITION":st["pos"]} if kind=="apex" else {"STATUS":"OK","VERTICAL":"UP","HORIZONTAL":""})
    def cmd(b): return json.dumps({"STATUS":"OK"} if json.loads(b)["COMMAND"] in OKW else {"STATUS":"ERROR","EXCEPTION":"Unknown Command!"})
    L.globals().net[ip]=L.table_from({"/api/status":status,"/api/command":cmd,"/api/mac":'{"MAC":"%s"}'%mac}); return st
P=lambda g:g.Properties; last=lambda g:list(g.events.values()); A,B="AA:BB:CC:00:00:01","AA:BB:CC:00:00:02"
def ok(n): print("ok  ",n)
L,g=mk(net=[("192.168.1.86",A,"apex"),("192.168.1.50",B,"lift")],ssdp=["192.168.1.86","192.168.1.50"]); g.advance(60000)
assert P(g)["Mount Address"]=="192.168.1.86" and P(g)["Connection Status"]=="Online" and g.persist["mount"]["mac"]==A and "1.50" not in g.lists["Discovered Mounts"]; assert len(g.posts)==0; ok("auto: finds Apex, ignores lift, sends no movement")
L,g=mk(net=[("192.168.1.86",A,"apex")]); g.advance(60000); assert P(g)["Mount Address"]=="192.168.1.86"; ok("auto: found by subnet check when SSDP is silent")
L,g=mk(net=[("192.168.1.86",A,"apex"),("192.168.1.87",B,"apex")],ssdp=["192.168.1.86"]); g.advance(60000)
assert P(g)["Mount Address"]=="None" and P(g)["Connection Status"].startswith("2 mounts found"); g.ExecuteCommand("Home",L.table()); assert len(g.posts)==0
P(g)["Discovered Mounts"]=f"192.168.1.87 ({B})"; g.OnPropertyChanged("Discovered Mounts"); g.advance(100); assert P(g)["Mount Address"]=="192.168.1.87" and P(g)["Connection Status"]=="Online"; ok("two mounts: refuses to guess, pick list works")
L,g=mk(); g.advance(60000); assert P(g)["Connection Status"].startswith("No mount found"); ok("none found: points to Manual")
assert P(g)["Manual IP Address"]=="" and "192.168." not in src and "192.168." not in z.read("driver.xml").decode(); ok("clean install: no address built in")
P(g)["Address Mode"]="Manual"; apex(L,"192.168.1.86",A); g.OnPropertyChanged("Address Mode"); g.advance(100); assert P(g)["Connection Status"]=="Manual IP Address is empty"; g.ExecuteCommand("Home",L.table()); assert len(g.posts)==0 and "no mount address" in P(g)["Last Command"]; ok("manual with no address: says so, sends nothing")
P(g)["Manual IP Address"]="192.168.1.86"; g.OnPropertyChanged("Manual IP Address"); g.advance(100); assert P(g)["Connection Status"]=="Online" and P(g)["Mount Address"]=="192.168.1.86"; ok("manual address works")
sv={"mount":{"ip":"192.168.1.86","mac":A}}
L,g=mk(sv,net=[("192.168.1.99",A,"apex")],ssdp=["192.168.1.99"]); g.advance(240000); assert P(g)["Mount Address"]=="192.168.1.99" and P(g)["Connection Status"]=="Online"; ok("same mount at a new address is followed")
L,g=mk(sv,net=[("192.168.1.99",B,"apex")],ssdp=["192.168.1.99"]); g.advance(240000); assert P(g)["Mount Address"]=="192.168.1.86" and "not found" in P(g)["Connection Status"] or "Offline" in P(g)["Connection Status"]; g.ExecuteCommand("Home",L.table()); assert list(g.posts.values())[-1].startswith("192.168.1.86"); ok("different mount is never taken over")
# commands from every source
L,g=mk(sv); st=apex(L,"192.168.1.86",A); g.advance(35000); names=[c.findtext("name") for c in root.iter("command") if c.find("name") is not None]
for i,n in enumerate(names):
    for src_ in (lambda:g.ExecuteCommand(n,L.table()),lambda:g.ExecuteCommand("LUA_ACTION",L.table_from({"ACTION":n})),lambda:g.UIRequest(n,L.table()),lambda:(g.ReceivedFromProxy(301+i,"DO_PUSH",L.table()),g.ReceivedFromProxy(301+i,"DO_CLICK",L.table())),lambda:g.ReceivedFromProxy(301+i,"DO_CLICK",L.table())):
        k=len(g.posts); e=len(g.events); src_(); g.advance(100); assert len(g.posts)==k+1; assert P(g)["Last Command"]==n+" - accepted"; assert [evid[x] for x in last(g)[e:]]==[n+" Command Sent","Command Accepted"]
    assert json.loads(list(g.posts.values())[-1].split(" ",1)[1])["COMMAND"]==n.upper()
con={int(c.findtext("id")):c.findtext("connectionname") for c in root.iter("connection")}; assert all(con[301+i]==n+" Button" for i,n in enumerate(names)); ok("all 5 commands from programming, Actions, panel, keypad push/click: exactly one send each")
k=len(g.posts); g.ReceivedFromProxy(5001,"SELECT",L.table()); g.UIRequest("GetState",L.table()); assert len(g.posts)==k; ok("opening the panel never moves the mount")
for txt,n in [("HOME","Home"),("MEMORY POSITION 1","Memory Position 1"),("MEM2","Memory Position 2"),("MEMORY 3","Memory Position 3")]:
    e=len(g.events); st["pos"]=txt; g.advance(31000); r=[evid[x] for x in last(g)[e:]]; assert r==["Position Changed","Reached "+n],r
    led={p[1]:p[3]["STATE"] for p in list(g.proxy.values())[-5:]}; assert [con[b] for b,v in led.items() if v]==[n+" Button"]; assert P(g)["Last Position"]==txt
st["pos"]=""; g.advance(31000); assert P(g)["Last Position"]=="MEMORY 3" and f"<place></place>" in g.ui; ok("position: events, LEDs, blank keeps last known")
E.fromstring(g.ui); OKW.discard("HOME"); g.ExecuteCommand("Home",L.table()); g.advance(100); assert "Unknown Command!" in P(g)["Last Command"] and evid[last(g)[-1]]=="Command Failed"; OKW.add("HOME"); ok("rejected command reported")
# IR
k=len(g.posts); P(g)["Control Method"]="IR"; g.OnPropertyChanged("Control Method")
for n in names: g.ExecuteCommand(n,L.table())
g.advance(120000); assert [irid[int(x.split(":")[1])] for x in g.ir.values()]==names and all(x.startswith("2:") for x in g.ir.values()) and len(g.posts)==k and "not confirmed" in P(g)["Last Command"]; ok("IR: right code for each command, no network traffic")
P(g)["Control Method"]="IP"; g.OnPropertyChanged("Control Method"); g.advance(100); assert P(g)["Connection Status"]=="Online"; ok("switch back to IP")
print("ALL PASS")
