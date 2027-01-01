-- The host serializes Lua callbacks. Re-read storage on every invocation so a
-- failed write never leaves a different in-memory schedule running.
local function read()
  return jarvis.store.get("jobs") or {seq=0,items={}}
end
local function save(db)
  jarvis.store.set("jobs",db)
end
local function valid(x,lo,hi)
  return type(x)=="number" and x>=lo and x<=hi and math.floor(x)==x
end
local function tomorrow(j,now)
  local d=jarvis.date(now)
  for offset=0,7 do
    local t=jarvis.time({year=d.year,month=d.month,day=d.day+offset,hour=j.hour,min=j.min,sec=0})
    local day=jarvis.date(t).wday
    if t>now and (not j.days or j.days[tostring(day)]) then return t end
  end
  error("invalid calendar")
end
local function stamp(ms)
  if not ms then return nil end
  local d=jarvis.date(ms)
  return string.format("%04d-%02d-%02d %02d:%02d:%02d",d.year,d.month,d.day,d.hour,d.min,d.sec)
end
local function describe(j)
  return {id=j.id,name=j.name,job_kind=j.job_kind or "content",state=j.state,next_local=j.state=="active" and stamp(j.due) or nil,
    interval_minutes=j.every,at=j.at,weekdays=j.days,remaining=j.left,spoken=j.speak,
    last_local=stamp(j.last),last_result=j.result,runs=j.runs}
end
local function create(a)
  local now=jarvis.now()
  local db=read()
  if type(a.name)~="string" or not a.name:match("%S") or #a.name>140 or type(a.prompt)~="string"
     or not a.prompt:match("%S") or #a.prompt>2400 then return "Нужны короткое название и инструкция." end
  local kind=a.job_kind or "content"
  if kind~="content" and kind~="lookup" and kind~="action" then return "Уточни тип задания." end
  local count=0
  for _,j in pairs(db.items) do
    if jarvis.norm(a.name)==jarvis.norm(j.name) and j.state~="done" then
      return {created=false,existing=describe(j)}
    end
    count=count+1
  end
  if count>=32 then return "Достигнут лимит 32 задач. Удали ненужные через agent_job_manage." end
  db.seq=db.seq+1
  local j={id="j"..db.seq,name=a.name,prompt=a.prompt,job_kind=kind,state="active",runs=0,speak=a.speak~=false}
  if a.count~=nil and not valid(a.count,1,10000) then return "Некорректное число запусков." end
  if a.forever and a.count then return "Укажи число запусков или бессрочный повтор." end
  if a.mode=="once" then
    if a.forever or (a.count and a.count~=1) or a.interval_minutes or a.weekdays then return "Разовое задание не повторяется." end
    j.left=1
  elseif a.mode=="interval" or a.mode=="daily" then
    if not a.count and a.forever~=true then return "Уточни число запусков или повтор до отмены." end
    j.left=a.count
  else return "Неизвестный режим." end
  if a.at then
    if a.mode=="interval" or a.delay_minutes or a.interval_minutes then return "Уточни одно расписание." end
    local h,m=a.at:match("^(%d%d?):(%d%d)$")
    if not valid(tonumber(h),0,23) or not valid(tonumber(m),0,59) then return "Укажи время ЧЧ:ММ." end
    j.hour,j.min,j.at=tonumber(h),tonumber(m),a.at
    if a.weekdays then
      if type(a.weekdays)~="table" or #a.weekdays==0 then return "Укажи дни 1–7." end
      j.days={}
      for _,day in ipairs(a.weekdays) do
        if not valid(day,1,7) then return "Дни недели от 1 до 7." end
        j.days[tostring(day)]=true
      end
    end
    j.due=tomorrow(j,now)
  else
    if a.mode=="daily" or a.weekdays then return "Для ежедневного запуска укажи время." end
    if a.mode=="interval" then
      if not valid(a.interval_minutes,1,525600) then return "Интервал от 1 минуты." end
      j.every=a.interval_minutes
    end
    local delay=a.delay_minutes or j.every
    if not valid(delay,1,525600) then return "Укажи задержку в минутах." end
    j.due=now+60000*delay
  end
  db.items[j.id]=j
  save(db)
  jarvis.log("jobs created "..j.id.." next="..stamp(j.due))
  return {created=true,job=describe(j)}
end
local function list()
  local jobs={}
  for _,j in pairs(read().items) do jobs[#jobs+1]=describe(j) end
  table.sort(jobs,function(a,b)return a.id<b.id end)
  return {now_local=stamp(jarvis.now()),count=#jobs,jobs=jobs}
end
local function manage(a)
  local db=read()
  local j=db.items[a.id]
  if not j then return "Задание не найдено." end
  local now=jarvis.now()
  if a.action=="cancel" then
    db.items[j.id]=nil
    save(db)
    return {cancelled=j.id}
  elseif a.action=="pause" and j.state=="active" then
    j.wait=math.max(j.due-now,1000)
    j.state="paused"
  elseif a.action=="resume" and j.state=="paused" then
    j.due=j.at and tomorrow(j,now) or now+j.wait
    j.state="active"
  else return {changed=false,job=describe(j)} end
  save(db)
  return {changed=true,job=describe(j)}
end
local function tick()
  if jarvis.dialog.active() then return end
  local db=read()
  local now=jarvis.now()
  local j
  for _,v in pairs(db.items) do
    if v.state=="active" and v.due<=now and (not j or v.due<j.due) then j=v end
  end
  if not j then return end
  -- Reserve before the call. On a crash, never repeat an uncertain side effect.
  j.last=now
  j.runs=j.runs+1
  if j.left then j.left=j.left-1 end
  if j.left==0 then j.state="done"
  elseif j.every then
    local step=j.every*60000
    j.due=j.due+(math.floor((now-j.due)/step)+1)*step
  else j.due=tomorrow(j,now) end
  j.result="unconfirmed"
  save(db)
  -- The selected assistant already speaks its final answer. Older jobs can
  -- explicitly ask to speak, which used to schedule a second delivery.
  local kind=j.job_kind or "content"
  local delivery=j.speak and "Ответ автоматически прозвучит на колонке." or "Ответ останется текстом."
  local prompt="Плановый запуск №"..j.runs..". Задание на этот запуск:\n"..j.prompt
    .."\nВыполни сейчас один раз. "..delivery
    .." Верни сам результат без отчёта о доставке. Не создавай сценарии и отложенные действия."
  local ok,r=pcall(jarvis.ask,prompt,{speak=j.speak,job_kind=kind})
  j.result=ok and type(r)=="table" and r.ok and "answered" or "failed"
  jarvis.log("jobs "..j.id.." run="..j.runs.." "..j.result)
  save(db)
end
local function tool(name,description,properties,required,handler)
  return {name=name,description=description,
    parameters={type="object",properties=properties,required=required,additionalProperties=false},handler=handler}
end
local str={type="string"}
local minutes={type="integer",minimum=1,maximum=525600}
return {
 init=function()
   jarvis.timers.every(3000,function()
     if not pcall(tick) then jarvis.log("jobs tick failed") end
   end)
   jarvis.log("jobs ready")
 end,
 tools={
  tool("agent_job_create","По явной просьбе отложить или повторять задание ассистента с новым ответом модели. Например, придумывать шутку каждые 5 минут. job_kind: content — сочинить текст, lookup — узнать свежие факты, action — явно запрошенное управление плеером. В prompt укажи результат одного запуска, адресата и формат. Ответ читается автоматически. Не пиши «озвучь», «передай» или время запуска. once — delay_minutes или ближайшее at ЧЧ:ММ. interval — interval_minutes, первый запуск через интервал или delay_minutes. daily — at по часам колонки, weekdays 1=Пн…7=Вс. Для повтора укажи count или forever=true при явной просьбе до отмены. По умолчанию озвучивать. Не используй для обычного таймера или напоминания.",
   {name=str,prompt=str,job_kind={type="string",enum={"content","lookup","action"}},mode={type="string",enum={"once","interval","daily"}},delay_minutes=minutes,interval_minutes=minutes,at=str,
    weekdays={type="array",items={type="integer",minimum=1,maximum=7}},count={type="integer",minimum=1,maximum=10000},forever={type="boolean"},speak={type="boolean"}},
   {"name","prompt","mode"},create),
  tool("agent_job_list","Задания ассистента, их ID, состояние, запуски, время и результат последней попытки.",{},nil,list),
  tool("agent_job_manage","Приостановить, продолжить или отменить задание по ID из agent_job_list. Отмена удаляет задание.",
   {id=str,action={type="string",enum={"pause","resume","cancel"}}},{"id","action"},manage)
 }
}
