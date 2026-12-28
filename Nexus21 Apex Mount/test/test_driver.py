"""Offline tests: runs the BUILT package against a simulated Director and network.
Needs lupa (pip install lupa). Proves the logic, not Director, Navigator or a real mount."""
import os
os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)),".."))
import zipfile,json,xml.etree.ElementTree as E
from lupa.lua51 import LuaRuntime
z=zipfile.ZipFile("lensshift_apex_mount.c4z"); root=E.fromstring(z.read("driver.xml")); src=z.read("driver.lua").decode()
ids=[int(c.findtext("id")) for c in root.iter("connection")]; assert len(ids)==len(set(ids))==12
evid={int(e.findtext("id")):e.findtext("name") for e in root.iter("event")}; irid={int(c.findtext("id")):c.findtext("name") for c in root.iter("ircode")}
assert len(evid)==7 and len(irid)==5,(evid,irid)
irc=[c for c in root.iter("connection") if c.findtext(".//classname")=="IR_OUT"]; assert [c.findtext("id") for c in irc]==["2"]
for c in root.iter("ircode"):
    w=c.findtext("pattern").split(); assert len(w)==76
    b=''.join('1' if int(w[i+1],16)>40 else '0' for i in range(6,70,2)); assert all(b[16+i]!=b[24+i] for i in range(8)),c
for t in root.iter():
    for v in [t.text or ""]:
        if "controller://driver/" in v:
            q=v.strip().split("controller://driver/")[1]; assert q.startswith("lensshift_apex_mount/"); assert "www/"+q[21:] in z.namelist(),q
MOCK='''
now=0 timers={} events={} vars={} lists={} ir={} proxy={} persist=persist or {} posts={} ui=nil net={} fail={} from=nil ssdp={} log={}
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
function C4:SendToProxy(b,c,p,k) proxy[#proxy+1]={b,c,p} end
function C4:PersistGetValue(k) return persist[k] end
function C4:PersistSetValue(k,v) persist[k]=v end
function C4:GetControllerNetworkAddress() return "192.168.1.10" end
function C4:CreateNetworkConnection() end
function C4:NetDisconnect() end
function C4:SetTimer(ms,f,rep) assert(ms>0) local t={at=now+ms,ms=ms,f=f,rep=rep} function t:Cancel() self.dead=true end timers[#timers+1]=t return t end
function C4:NetConnect(b,p,t) C4:SetTimer(5,function() OnConnectionStatusChanged(b,p,"ONLINE") end) end
function C4:SendToNetwork(b,p,d) if p==53 then local a=dns(d) if a then C4:SetTimer(9,function() ReceivedFromNetwork(b,p,a) end) end return end assert(d:sub(-4)=="\\r\\n\\r\\n") for _,r in pairs(ssdp) do C4:SetTimer(50,function() ReceivedFromNetwork(b,p,r,from and from[_]) end) end end
function C4:url() local o={} function o:OnDone(f) self.f=f return self end function o:SetOptions(x) self.o=x return self end
 local function go(s,m,u,b) local ip,path=u:match("^http://([%d%.]+)(/.*)$") local d=net[ip] if d and (fail[ip] or 0)>0 then fail[ip]=fail[ip]-1 C4:SetTimer(20,function() s.f(s,{},52,"Empty reply from server") end) return s end
  if m=="POST" then posts[#posts+1]=ip.." "..b end
  if not d then C4:SetTimer(s.o.connect_timeout*1000,function() s.f(s,{},28,"timed out") end)
  else local r=d[path] if type(r)=="function" or type(r)=="userdata" then r=r(b) end C4:SetTimer(20,function() s.f(s,{{code=r and 200 or 404,body=r or "nope",headers={}}},0) end) end return s end
 function o:Get(u,h) return go(self,"GET",u) end function o:Post(u,b,h) assert(h["Content-Type"]=="application/json") return go(self,"POST",u,b) end return o end
function advance(ms) local stop=now+ms while true do local best for i,t in ipairs(timers) do if not t.dead and t.at<=stop and (not best or t.at<best.at) then best=t end end
  if not best then break end now=best.at if best.rep then best.at=now+best.ms else best.dead=true end best.f(best,0)
  if #timers>400 then local n={} for _,t in ipairs(timers) do if not t.dead then n[#n+1]=t end end timers=n end end now=stop end
'''
def mk(persist=None,props=None,net=(),ssdp=()):
    L=LuaRuntime(unpack_returned_tuples=True,encoding="latin-1"); g=L.globals()
    def t(o): return None if o is None else L.table_from({k:t(v) for k,v in o.items()}) if isinstance(o,dict) else o
    g.dec=lambda s:t(json.loads(s)); g.dns=lambda d:None; g.persist=t(persist or {})
    p={x.findtext("name"):x.findtext("default") or "" for x in root.iter("property")}; p.update(props or {}); g.Properties=t(p)
    L.execute(MOCK)
    for ip,mac,kind in net: apex(L,ip,mac,kind)
    for i,ip in enumerate(ssdp): g.ssdp[i+1]=f"HTTP/1.1 200 OK\r\nST: urn:Nexus21:service:basicevent:1\r\nLOCATION: http://{ip}:80/description.xml\r\nUSN: x\r\n\r\n"
    L.execute(src); g.OnDriverInit(); g.OnDriverLateInit(); return L,g
OKW={"HOME","STOP","MEMORY POSITION 1","MEMORY POSITION 2","MEMORY POSITION 3"}
def apex(L,ip,mac,kind="apex",pos=""):
    st={"pos":pos}
    def status(b): return json.dumps({"STATUS":"OK","POSITION":None} if kind=="apex" else {"STATUS":"OK","VERTICAL":"UP","HORIZONTAL":""})
    def cmd(b): return json.dumps({"STATUS":"OK"} if json.loads(b)["COMMAND"] in OKW else {"STATUS":"ERROR","EXCEPTION":"Unknown Command!"})
    L.globals().net[ip]=L.table_from({"/api/status":status,"/api/command":cmd,"/x":"","/api/mac":'{"MAC":"%s"}'%mac}); return st
P=lambda g:g.Properties; last=lambda g:list(g.events.values()); A,B="AA:BB:CC:00:00:01","AA:BB:CC:00:00:02"
def ok(n): print("ok  ",n)
L,g=mk(net=[("192.168.1.86",A,"apex"),("192.168.1.50",B,"lift")],ssdp=["192.168.1.86","192.168.1.50"]); g.advance(90000)
assert P(g)["Mount Address"]=="192.168.1.86" and P(g)["Connection Status"]=="Online" and g.persist["mount"]["mac"]==A and "1.50" not in g.lists["Discovered Mounts"]; assert len(g.posts)==0; ok("auto: finds Apex, ignores lift, sends no movement")
L,g=mk(net=[("192.168.1.86",A,"apex")]); g.advance(90000); assert P(g)["Mount Address"]=="192.168.1.86"; ok("auto: found by subnet check when SSDP is silent")
L,g=mk(net=[("192.168.1.86",A,"apex"),("192.168.1.87",B,"apex")],ssdp=["192.168.1.86"]); g.advance(90000)
lst=lambda:g.lists["Discovered Mounts"]; assert P(g)["Mount Address"]=="192.168.1.87" and P(g)["Discovered Mounts"]=="192.168.1.87 (%s)"%B and lst().count("192.168")==2,(lst(),P(g)["Mount Address"]); ok("two mounts: both listed, last discovered is used and shown as selected")
P(g)["Discovered Mounts"]="192.168.1.86 (%s)"%A; g.OnPropertyChanged("Discovered Mounts"); g.advance(100); assert P(g)["Mount Address"]=="192.168.1.86" and P(g)["Connection Status"]=="Online"
g.ExecuteCommand("Find Mounts",L.table()); g.advance(90000); assert P(g)["Mount Address"]=="192.168.1.86" and P(g)["Discovered Mounts"].startswith("192.168.1.86"); ok("two mounts: your pick survives another Find Mounts")
g.net["192.168.1.86"]=None; g.advance(400000); assert P(g)["Mount Address"]=="192.168.1.86"; g.ExecuteCommand("Find Mounts",L.table()); g.advance(90000); assert P(g)["Mount Address"]=="192.168.1.87"; ok("chosen mount gone: only a manual Find Mounts moves to the other one")
import struct
def dns(names):
    def f(d):
        d=d.encode("latin-1"); qid,fl,qd=struct.unpack(">HHH",d[:6]); assert (fl,qd)==(256,1); l=[];k=12
        while d[k]: l.append(d[k+1:k+1+d[k]].decode()); k+=d[k]+1
        assert l[4:]==["in-addr","arpa"] and d[k+1:]==b"\0\x0c\0\x01"; ip=".".join(l[3::-1]); n=names.get(ip); h=struct.pack(">HHHHHH",qid,0x8180,1,1 if n else 0,0,0)+d[12:]
        if n: r=b"".join(bytes([len(p)])+p.encode() for p in n.split("."))+b"\0"; h+=b"\xc0\x0c"+struct.pack(">HHIH",12,1,60,len(r))+r
        return h.decode("latin-1")
    return f
for got,want in (("Omega-0000.localdomain","Omega-0000"),("Nexus 21 Apex Mount - Master.lan","Nexus 21 Apex Mount - Master"),(None,None)):
    L,g=mk(net=[("192.168.1.86",A,"apex")]); g.dns=dns({"192.168.1.86":got}); g.advance(90000); w="192.168.1.86 - "+want if want else "192.168.1.86"
    assert P(g)["Mount Address"]==w and P(g)["Discovered Mounts"]==(w if want else w+" (%s)"%A) and P(g)["Connection Status"]=="Online",(dict(P(g).items()),w)
ok("network name shown next to the address when the router has one")
for bad in ("","\x00\x01","\x00\x01\x81\x80\x00\x01\x00\x01\x00\x00\x00\x00\xc0\x0c","\x00\x01"+"\xff"*60): L,g=mk(net=[("192.168.1.86",A,"apex")]); g.dns=lambda d,bad=bad:bad; g.advance(90000); assert P(g)["Connection Status"]=="Online"
ok("broken name replies are ignored")
sv0={"mount":{"ip":"192.168.1.86","mac":A}}
RAW="HTTP/1.1 200 OK\r\nST: urn:Nexus21:service:basicevent:1\r\nUSN: uuid:4e455855-3231-4000-8000-aabbcc000001::urn:Nexus21:service:basicevent:1\r\n\r\n"
def announced(name,**k):
    L,g=mk(props={"Debug Mode":"Print - Basic"}); apex(L,"192.168.1.86","zz"); g.ssdp[1]=RAW; g["from"]=L.table_from(["192.168.1.86"])
    if k.get("fail"): g.fail["192.168.1.86"]=k["fail"]
    if k.get("body"): g.net["192.168.1.86"]["/api/status"]=k["body"]
    g.advance(90000); return L,g
for name,k in (("no address in the reply, only the sender",{}),("mount drops the first 3 requests",{"fail":3}),("status without a POSITION",{"body":'{"STATUS":"OK"}'})):
    L,g=announced(name,**k); assert P(g)["Mount Address"]=="192.168.1.86" and P(g)["Connection Status"]=="Online" and g.persist["mount"]["mac"]==A,(name,list(g.log.values())); ok("announced: "+name)
L,g=announced("lift",body='{"STATUS":"OK","VERTICAL":"UP"}'); assert P(g)["Mount Address"]=="None" and any("not used" in x for x in g.log.values()); ok("announced lift is still refused")
L,g=announced("dead",fail=99); assert P(g)["Mount Address"]=="None" and any("sent nothing" in x for x in list(g.log.values())[-6:]); ok("announced but never answers: the end of the log says so")
L,g=mk(); g.advance(90000); assert P(g)["Connection Status"].startswith("No mount found"); ok("none found: points to Manual")
assert P(g)["Manual IP Address"]=="" and "192.168." not in src and "192.168." not in z.read("driver.xml").decode(); ok("clean install: no address built in")
apex(L,"192.168.1.86",A); g.ExecuteCommand("Check Status",L.table()); assert "run Find Mounts" in list(g.log.values())[-1]; g.advance(9000); assert P(g)["Mount Address"]=="None"; ok("Check Status never starts a scan and says what to do")
P(g)["Manual IP Address"]="192.168.1.86"; g.OnPropertyChanged("Manual IP Address"); g.advance(100); assert P(g)["Address Mode"]=="Manual" and P(g)["Connection Status"]=="Online" and P(g)["Mount Address"]=="192.168.1.86"; ok("typing an address switches to Manual and connects")
g.ExecuteCommand("Check Status",L.table()); g.advance(100); assert '"STATUS"' in list(g.log.values())[-1]; ok("Check Status prints the mount's reply with Debug Mode off")
g.ExecuteCommand("Find Mounts",L.table()); g.advance(90000); assert "192.168.1.86" in g.lists["Discovered Mounts"] and P(g)["Address Mode"]=="Manual"; P(g)["Discovered Mounts"]="192.168.1.86 picked"; g.OnPropertyChanged("Discovered Mounts"); g.advance(100); assert P(g)["Address Mode"]=="Auto Discovery" and P(g)["Connection Status"]=="Online"; ok("picking a found mount switches to Auto Discovery")
L,g=mk(props={"Address Mode":"Manual"}); g.advance(100); assert P(g)["Connection Status"]=="Manual IP Address is empty"; g.ExecuteCommand("Home",L.table()); assert len(g.posts)==0; ok("manual with no address: says so, sends nothing")
L,g=mk(sv0,net=[("192.168.1.86",A,"apex")]); g.advance(100); assert len(g.log)==1; P(g)["Debug Mode"]="Print - Basic"; g.OnPropertyChanged("Debug Mode"); assert "Online" in list(g.log.values())[-1]; ok("choosing a debug level prints a line straight away")
def out(mode):
    L,g=mk(props={"Debug Mode":mode},net=[("192.168.1.86",A,"apex"),("192.168.1.50",B,"lift")],ssdp=["192.168.1.86"]); g.net["192.168.1.60"]=L.table_from({"/api/status":"<html>hi</html>"}); g.advance(90000); g.ExecuteCommand("Home",L.table()); g.advance(100); return list(g.log.values())[1:]
o={m:out(m) for m in ("Off","Print - Basic","Print - Detailed","Print - Raw")}; n=[len(v) for v in o.values()]; assert n[0]==0 and n[0]<n[1]<n[2]<n[3] and n[1]<15,n
assert any("not with JSON" in x for x in o["Print - Detailed"]) and any("<< http" in x for x in o["Print - Raw"]); ok("debug levels: %s lines for off/basic/detailed/raw"%n); print("\n".join("       "+x for x in o["Print - Basic"]))
sv={"mount":{"ip":"192.168.1.86","mac":A}}
L,g=mk(sv,net=[("192.168.1.99",A,"apex")],ssdp=["192.168.1.99"]); g.advance(240000); assert P(g)["Mount Address"]=="192.168.1.99" and P(g)["Connection Status"]=="Online"; ok("same mount at a new address is followed")
L,g=mk(sv,net=[("192.168.1.99",B,"apex")],ssdp=["192.168.1.99"]); g.advance(240000); assert P(g)["Mount Address"]=="192.168.1.86" and "not found" in P(g)["Connection Status"] or "Offline" in P(g)["Connection Status"]; g.ExecuteCommand("Home",L.table()); assert list(g.posts.values())[-1].startswith("192.168.1.86"); ok("different mount is never taken over")
L,g=mk(sv,props={"Debug Mode":"Print"}); st=apex(L,"192.168.1.86",A); g.advance(60000); assert P(g)["Debug Mode"]=="Off" and len(g.log)==1; ok("leftover debug value from an old build is reset, nothing prints")
# commands from every source
L,g=mk(sv); st=apex(L,"192.168.1.86",A); g.advance(35000); names=[c.findtext("name") for c in root.iter("command") if c.find("name") is not None]
for i,n in enumerate(names):
    for src_ in (lambda:g.ExecuteCommand(n,L.table()),lambda:g.ExecuteCommand("LUA_ACTION",L.table_from({"ACTION":n})),lambda:g.UIRequest(n,L.table()),lambda:(g.ReceivedFromProxy(301+i,"DO_PUSH",L.table()),g.ReceivedFromProxy(301+i,"DO_CLICK",L.table())),lambda:g.ReceivedFromProxy(301+i,"DO_CLICK",L.table())):
        k=len(g.posts); e=len(g.events); src_(); g.advance(100); assert len(g.posts)==k+1; assert P(g)["Last Command"]==n+" - accepted"; assert [evid[x] for x in last(g)[e:]]==[n+" Command Sent","Command Accepted"]
    assert json.loads(list(g.posts.values())[-1].split(" ",1)[1])["COMMAND"]==n.upper()
con={int(c.findtext("id")):c.findtext("connectionname") for c in root.iter("connection")}; assert all(con[301+i]==n+" Button" for i,n in enumerate(names)); ok("all 5 commands from programming, Actions, panel, bound keypad: exactly one send each")
k=len(g.posts); g.ReceivedFromProxy(5001,"SELECT",L.table()); g.UIRequest("GetState",L.table()); assert len(g.posts)==k; ok("opening the panel never moves the mount")
prox={int(x.get("proxybindingid")):x.get("name") for x in root.iter("proxy")}; web=[x.get("proxybindingid") for x in root.iter("web_view_url")]; disp=[int(x.get("proxybindingid")) for x in root.iter("navigator_display_option")]
assert web==["5001"] and sorted(disp)==sorted(prox)==list(range(5001,5007)) and all(b in con for b in prox)
for i,n in enumerate(names):
    assert prox[5002+i]=="Apex "+n.replace(" Position",""), prox
    k=len(g.posts); g.ReceivedFromProxy(5002+i,"SOMETHING_ELSE",L.table()); assert len(g.posts)==k
    g.ReceivedFromProxy(5002+i,"SELECT",L.table()); g.advance(100); assert len(g.posts)==k+1 and json.loads(list(g.posts.values())[-1].split(" ",1)[1])["COMMAND"]==n.upper()
ok("one-touch buttons: each sends its own command once, only on SELECT, no web panel")
E.fromstring(g.ui); OKW.discard("HOME"); g.ExecuteCommand("Home",L.table()); g.advance(100); assert "Unknown Command!" in P(g)["Last Command"] and evid[last(g)[-1]]=="Command Failed"; OKW.add("HOME"); ok("rejected command reported")
# IR
k=len(g.posts); P(g)["Control Method"]="IR"; g.OnPropertyChanged("Control Method")
for n in names: g.ExecuteCommand(n,L.table())
g.advance(120000); assert [irid[int(x.split(":")[1])] for x in g.ir.values()]==names and all(x.startswith("2:") for x in g.ir.values()) and len(g.posts)==k and "not confirmed" in P(g)["Last Command"]; ok("IR: right code for each command, no network traffic")
P(g)["Control Method"]="IP"; g.OnPropertyChanged("Control Method"); g.advance(100); assert P(g)["Connection Status"]=="Online"; ok("switch back to IP")
print("ALL PASS")
