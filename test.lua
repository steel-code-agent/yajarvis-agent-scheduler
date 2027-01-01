-- Lua 5.4. No real clock, speech, account or network.
local db,now,tick,busy,failure={},0,nil,false,false
local calls={}
local function copy(t)
 if type(t)~="table" then return t end
 local out={}
 for k,v in pairs(t) do out[k]=copy(v) end
 return out
end
jarvis={
 store={get=function(k)return copy(db[k]) end,set=function(k,v)assert(not failure);db[k]=copy(v) end},
 timers={every=function(_,fn)tick=fn end},
 ask=function(text,a)
  assert(db.jobs.items["j1"].result=="unconfirmed")
  calls[#calls+1]={text=text,speak=a.speak,job_kind=a.job_kind}
  return {ok=#calls~=2}
 end,
 log=function()end,norm=function(s)return s:lower()end,
 dialog={active=function()return busy end},now=function()return now end,
 date=function(t)
  local k=t//60000
  return {year=2026,month=1,day=k//1440+1,hour=k//60%24,min=k%60,sec=0,wday=k//1440%7+1}
 end,
 time=function(d)return ((d.day-1)*1440+d.hour*60+d.min)*60000 end
}
local t={}
local function boot()
 local p=dofile("main.lua")
 p.init()
 for _,a in ipairs(p.tools) do t[a.name]=a.handler end
end
boot()
local create,manage=t.agent_job_create,t.agent_job_manage
local a={name="jokes",prompt="new joke",mode="interval",interval_minutes=5}
assert(type(create(a))=="string")
a.count=3
assert(create(a).created and create(a).created==false)
assert(db.jobs.items.j1.job_kind=="content")
db.jobs.items.j1.job_kind=nil -- pre-upgrade job
now=299999;tick();assert(#calls==0)
busy=true;now=300000;tick();assert(#calls==0)
busy=false;failure=true;tick();assert(#calls==0)
failure=false;tick();tick()
assert(#calls==1 and calls[1].speak and calls[1].text:find("new joke"))
assert(calls[1].job_kind=="content" and calls[1].text:find("автоматически прозвучит"))
boot()
now=602000;tick();assert(#calls==2 and db.jobs.items.j1.result=="failed")
manage({id="j1",action="pause"})
now=1200000;tick();assert(#calls==2)
manage({id="j1",action="resume"})
now=3600000;tick();tick()
assert(#calls==3 and db.jobs.items.j1.state=="done")
assert(manage({id="j1",action="cancel"}).cancelled=="j1")
assert(t.agent_job_list().count==0)
assert(create({mode="daily",at="09:30",weekdays={3},name="morning",prompt="check",forever=true}).created)
assert(db.jobs.items.j2.due==(2*1440+570)*60000)
assert(create({mode="once",at="00:30",name="once",prompt="one"}).created)
assert(db.jobs.items.j3.due==1470*60000)
assert(type(create({mode="once",at="29:00",name="wrong",prompt="one"}))=="string")
assert(create({mode="interval",interval_minutes=5,delay_minutes=1,name="limited",prompt="run",forever=true,speak=false}).created)
jarvis.ask=function(_,a)assert(not a.speak);return {ok=true} end
now=7200000;tick();assert(db.jobs.items.j4.runs==1 and db.jobs.items.j4.due>now)
db={};now=0
assert(type(create({name="bad",prompt="x",mode="once",delay_minutes=1,job_kind="other"}))=="string")
for _,kind in ipairs({"lookup","action","content"}) do
 local seen=false
 jarvis.ask=function(text,opts)
  assert(opts.job_kind==kind and opts.speak==false)
  assert(text:find("останется текстом") and text:find("Не создавай сценарии"))
  seen=true
  return {ok=true,answer="not stored"}
 end
 assert(create({name=kind,prompt="x",mode="once",delay_minutes=1,speak=false,job_kind=kind}).created)
 now=now+60000
 tick()
 assert(seen)
end
print("scheduler tests passed")
