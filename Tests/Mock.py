#!/usr/bin/python3
import sys,json,pathlib
home=pathlib.Path.cwd()
if sys.argv[1:2]==['queue']:
 import os
 assert home.samefile(os.environ['CODEX_HOME']) and home.name=='test-codex'
 assert sys.argv[1:]==['queue','--thread',(home/'thread').read_text(),'--message','Продолжить']
 with (home/'submitted').open('a') as log:log.write('1')
 sys.exit(0)
def emit(**obj):
 print(json.dumps(obj),flush=True)
tid='test-thread'
for line in sys.stdin:
 msg=json.loads(line)
 if 'id' not in msg: continue
 def reply(**value): emit(id=msg['id'],result=value)
 method=msg['method']
 params=msg['params']
 if method=='initialize':reply()
 elif method=='account/rateLimits/read':
  blocked=(home/'blocked').exists()
  reply(ordinaryUsageAllowed=not blocked,rateLimits=dict(primary=dict(usedPercent=100 if blocked else 20),secondary=dict(usedPercent=5)))
 elif method=='thread/start':reply(thread=dict(id='test-thread'))
 elif method=='thread/resume':
  tid=params['threadId']
  if tid!='test-thread':
   assert tid==(home.parent/'test-codex/thread').read_text()
   if (home/'occupied').exists():
    emit(id=msg['id'],error=dict(message='already has an active writer'))
    continue
  reply(thread=dict(id=tid))
 elif method=='turn/start':
  assert params['threadId']==tid
  text=params['input'][0]['text']
  expected='  Сверь изменения.\nНе повторяй выполненные шаги.  ' if tid=='test-thread' else 'Продолжить'
  assert text==expected
  reply(turn=dict(id='t'))
  if tid!='test-thread':
   import time
   emit(method='item/started',params=dict(threadId=tid,item=dict(type='commandExecution')))
   time.sleep(.35)
  failure=(home/'fail').exists()
  if failure:
   (home/'blocked').touch()
  else:
   emit(method='item/completed',params=dict(threadId=tid,item=dict(type='agentMessage',text='success')))
  emit(method='turn/completed',params=dict(threadId=tid,turn=dict(id='t',status='failed' if failure else 'completed',error=dict(codexErrorInfo='usageLimitExceeded') if failure else None)))
 else:raise Exception(method)
