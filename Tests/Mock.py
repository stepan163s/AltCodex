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
  assert params['threadId']=='test-thread'
  reply(thread=dict(id='test-thread'))
 elif method=='turn/start':
  assert params['threadId']=='test-thread'
  text=params['input'][0]['text']
  reply(turn=dict(id='t'))
  failure=(home/'fail').exists()
  if failure:
   assert text=='test'
   (home/'blocked').touch()
  else:
   assert text.startswith('Продолжи')
   emit(method='item/completed',params=dict(threadId='test-thread',item=dict(type='agentMessage',text='success')))
  emit(method='turn/completed',params=dict(threadId='test-thread',turn=dict(id='t',status='failed' if failure else 'completed',error=dict(codexErrorInfo='usageLimitExceeded') if failure else None)))
 else:raise Exception(method)
