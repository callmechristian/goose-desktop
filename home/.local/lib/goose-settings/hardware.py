#!/usr/bin/python3 -I
"""Bounded hardware operations with enumerated targets and measured readback."""
import json
from pathlib import Path
import subprocess
import sys

BACKLIGHT=Path('/sys/class/backlight')
PROFILE=Path('/sys/firmware/acpi/platform_profile')
CHOICES=Path('/sys/firmware/acpi/platform_profile_choices')

def run(argv):
 r=subprocess.run(argv,capture_output=True,text=True,timeout=6)
 if r.returncode:raise ValueError('The device did not accept the change or is unavailable.')
 return r.stdout.strip()

def audio():
 info=json.loads(run(['pactl','-f','json','info']))
 result={}
 for kind,default in [('sink','default_sink_name'),('source','default_source_name')]:
  devices=[]
  for d in json.loads(run(['pactl','-f','json','list',kind+'s'])):
   if kind=='source' and (d.get('monitor_source') or d['name'].endswith('.monitor')):continue
   levels=[float(v['value'])/65536*100 for v in d.get('volume',{}).values()]
   devices.append({'id':str(d['index']),'name':d['name'],'label':d.get('description') or d['name'],
                   'volume':round(sum(levels)/len(levels)) if levels else 0,'muted':bool(d['mute'])})
  result[kind+'s']=devices
  result[kind]=next((d for d in devices if d['name']==info.get(default)),None)
 return result

def system():
 value={'brightness':None,'profiles':[],'profile':''}
 for path in sorted(BACKLIGHT.iterdir()):
  try:
   maximum=int((path/'max_brightness').read_text());current=int((path/'brightness').read_text())
   if maximum<1:continue
   value['brightness']={'device':path.name,'percent':round(current/maximum*100),'max':maximum,'path':str(path/'brightness')}
   break
  except (OSError,ValueError):continue
 try:
  value['profiles']=[v for v in CHOICES.read_text().split() if v in ['quiet','balanced','performance']]
  value['profile']=PROFILE.read_text().strip()
 except OSError:pass
 return value

def snapshot():
 result={'ok':True,'audio':None,'system':None,'audio_error':'','system_error':''}
 try:result['audio']=audio()
 except (OSError,ValueError,KeyError,TypeError,subprocess.SubprocessError):result['audio_error']='Audio service unavailable. Check PipeWire, then try again.'
 try:result['system']=system()
 except (OSError,ValueError):result['system_error']='Hardware status is unavailable.'
 return result

def percent(s,minimum=0):
 if not s.isascii() or not s.isdecimal() or not minimum<=int(s)<=100:raise ValueError('Percentage is outside the allowed range.')
 return int(s)

def execute(args):
 if args==['status']:return snapshot()
 if len(args)==4 and args[0] in ['volume','mute'] and args[1] in ['sink','source']:
  operation,kind,ident,raw=args
  number=percent(raw) if operation=='volume' else None
  if operation=='mute' and raw not in ['0','1']:raise ValueError('Invalid mute state.')
  target=next((d for d in audio()[kind+'s'] if d['id']==ident),None)
  if target is None:raise ValueError('That audio device disconnected. Refresh and choose another.')
  run(['pactl','set-'+kind+'-'+operation,target['name'],str(number)+'%' if operation=='volume' else raw])
  current=next((d for d in audio()[kind+'s'] if d['name']==target['name']),None)
  if current is None:raise ValueError('Device disconnected before the change could be verified.')
  if operation=='mute' and current['muted']!=(raw=='1'):raise ValueError('Mute change could not be verified.')
  if operation=='volume' and abs(current['volume']-number)>1:raise ValueError('Volume change could not be verified.')
 elif len(args)==3 and args[0]=='default' and args[1] in ['sink','source']:
  _,kind,ident=args
  target=next((d for d in audio()[kind+'s'] if d['id']==ident),None)
  if target is None:raise ValueError('That audio device disconnected. Refresh and choose another.')
  run(['pactl','set-default-'+kind,target['name']])
  current=audio()[kind]
  if current is None or current['name']!=target['name']:raise ValueError('Default device change could not be verified.')
 elif len(args)==2 and args[0]=='brightness':
  amount=percent(args[1],2);device=system()['brightness']
  if device is None:raise ValueError('Laptop brightness control unavailable.')
  run(['brightnessctl','--device='+device['device'],'--min-value=2','set',str(amount)+'%'])
  current=system()['brightness']
  tolerance=max(1,round(100/device['max']))
  if current is None or abs(current['percent']-amount)>tolerance:raise ValueError('Brightness change could not be verified.')
 elif len(args)==2 and args[0]=='profile':
  profile=args[1]
  if profile not in system()['profiles']:raise ValueError('Unsupported power profile.')
  run(['asusctl','profile','set',{'quiet':'Quiet','balanced':'Balanced','performance':'Performance'}[profile]])
  if system()['profile']!=profile:raise ValueError('Profile did not stay selected; another power policy may have changed it.')
 else:raise ValueError('Unknown hardware action.')
 result=snapshot();result['message']='Applied';return result

def main():
 try:r=execute(sys.argv[1:])
 except (OSError,ValueError,KeyError,TypeError,subprocess.SubprocessError) as exc:r={'ok':False,'error':str(exc)[:240]}
 print(json.dumps(r));return 0 if r['ok'] else 1
if __name__=='__main__':sys.exit(main())
