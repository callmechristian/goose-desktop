#!/usr/bin/python3 -I
"""Fixed settings operations. No shell evaluation or arbitrary command input."""
import json
import os
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import sys
import tempfile

BASE = Path(__file__).resolve().parent
HOME = Path.home()
DOCK = HOME / '.config/xhr1s-desktop/dock.json'
UI = HOME / '.config/goose/ui.json'
UI_SCALES = ('0.9','1.0','1.1','1.25','1.5')
LEGACY = runpy.run_path(str(BASE / 'legacy-menu.py'))
DISPLAY = runpy.run_path(str(BASE / 'display_layout.py'))
COMMANDS = LEGACY['COMMANDS']
DESCRIPTIONS = {
 'Backgrounds':'Choose a wallpaper or an efficient animated one',
 'Workspaces':'Switch between your named workspaces',
 'Rename workspace':'Give the current workspace a useful name',
 'Clear workspace name':'Restore the current workspace’s default name',
 'Window layout':'Arrange the windows in the current workspace',
 'Saved layouts':'Save, restore and undo a window arrangement',
 'Audio':'Every app and device, in the mixer',
 'Restart audio':'Restarts PipeWire and WirePlumber',
 'Network':'Wi-Fi and wired networks, in a terminal',
 'Power':'Keep awake, battery and power profiles',
 'ASUS hardware':'Keyboard lighting, fans and firmware',
 'Display information':'Monitor details in a terminal',
 'Recording controls':'Record the screen: region and audio sources',
 'Presentation mode':'Keep things private while you share your screen',
 'Dictation':'Microphone, insertion and transcription options',
 'Speech':'Voices, read-aloud and agent speech preferences',
 'Apps, files and actions':'Search everything from the command launcher',
 'Find files':'Quick filename search',
 'File search':'The full file search window',
 'Clipboard history':'Browse and reuse copied items',
 'Agent workspace':'Open the GoOSe chat sidebar',
 'Character':'Pick who GoOSe speaks as, in Voice & personality',
 'Keyboard shortcuts':'Find a keyboard shortcut',
 'Task manager':'See what is running, end a stuck app, watch CPU, memory and GPU',
 'System upgrade':'Runs pacman -Syu in a terminal; you confirm each step',
 'Lock screen':'Lock this session right away',
 'Log out':'Close all apps and end this session',
}
# In-place actions (Settings stays open). `run` waits for the command, at most
# RUN_TIMEOUT seconds, and reports what really happened, so "Restarted" means
# done rather than started. A command that keeps running by design (the lock
# screen) succeeds once it has stayed up for `settle` seconds.
RUN_TIMEOUT = 10
RUN = {
 'Clear workspace name':{'done':'Workspace name cleared', 'failed':'The workspace name wasn’t cleared', 'late':'Clearing the workspace name'},
 'Restart audio':{'done':'Audio restarted', 'failed':'Audio didn’t restart', 'late':'Restarting audio'},
 'Lock screen':{'done':'Screen locked', 'failed':'The screen didn’t lock', 'settle':1.5},
}

def catalog():
 groups=[{'title':title, 'description':description,
          'actions':[{'id':name, 'title':name, 'detail':DESCRIPTIONS.get(name,'Open controls')} for name in actions if name not in ('Bottom bar','Display information')]}
         for title,description,icon,actions in LEGACY['GROUPS']]
 groups.insert(2, {'title':'Displays', 'description':'Arrange screens and align pointer crossings', 'actions':[]})
 # Settings > Launcher (AppsPage.qml, desktop-launcher-apps): which apps Super+D and Super+Space list.
 groups.insert(4, {'title':'Launcher', 'description':'Choose which apps appear in the launcher and the command menu', 'actions':[]})
 return groups

def dock_state():
 try:
  value=json.loads(DOCK.read_text())
  if value.get('mode') not in ('smart','always'): raise ValueError('Invalid dock mode')
  return value['mode']
 except FileNotFoundError: return 'smart'

def snapshot():
 return {'ok':True, 'groups':catalog(), 'dock':dock_state()}

def write_ui_scale(scale):
 # Keep gap, border and any other keys; replace atomically so watchers never read a partial file.
 try:
  value=json.loads(UI.read_text())
  if not isinstance(value,dict): value={}
 except (FileNotFoundError,ValueError): value={}
 value.setdefault('gap',14); value.setdefault('border',1)
 value['scale']=scale
 UI.parent.mkdir(parents=True,exist_ok=True)
 temporary=UI.with_name('.ui.json.tmp-%d'%os.getpid())
 temporary.write_text(json.dumps(value)+'\n')
 os.chmod(temporary,0o644)
 os.replace(temporary,UI)

def require_tools(argv):
 # The program, and the app that `uwsm app --` starts, must exist.
 for executable in [argv[0]] + ([argv[3]] if argv[:3]==['uwsm','app','--'] else []):
  if not shutil.which(executable): raise ValueError('Required application is unavailable')

def last_line(data):
 # The helper's own last word on a failure, without a "program: " prefix.
 lines=[line.strip() for line in data.decode('utf-8','replace').splitlines() if line.strip()]
 return re.sub(r'^[A-Za-z0-9_.-]+: ','',lines[-1])[:160] if lines else ''

def run_in_place(name):
 policy=RUN[name]; argv=COMMANDS[name]
 require_tools(argv)
 settle=policy.get('settle')
 # Output goes to an unlinked file, never a pipe: a command that outlives this
 # helper (the lock screen, a slow restart) must not die writing to a closed pipe.
 with tempfile.TemporaryFile() as output:
  sink=subprocess.DEVNULL if settle else output
  p=subprocess.Popen(argv,stdin=subprocess.DEVNULL,stdout=sink,stderr=sink,start_new_session=True)
  try: code=p.wait(timeout=settle or RUN_TIMEOUT)
  except subprocess.TimeoutExpired:
   if settle: return {'ok':True,'message':policy['done']}
   raise ValueError(policy['late']+' is taking longer than %d seconds. It may still finish.'%RUN_TIMEOUT)
  if code:
   output.seek(0)
   detail=last_line(output.read(8192)) if not settle else ''
   raise ValueError(policy['failed']+(': '+detail if detail else '.'))
 return {'ok':True,'message':policy['done']}

def execute(args):
 if args == ['status']: return snapshot()
 if args == ['display-status']:
  return {'ok':True, **DISPLAY['snapshot']()}
 if len(args)==2 and args[0]=='display-apply':
  if len(args[1])>8192: raise ValueError('Display layout is too large.')
  value=json.loads(args[1])
  if not isinstance(value,dict) or set(value)!={'positions'}: raise ValueError('Invalid display layout.')
  return {'ok':True, **DISPLAY['apply'](value['positions'])}
 if len(args)==2 and args[0] in ('display-confirm','display-revert'):
  operation='confirm' if args[0]=='display-confirm' else 'revert'
  return {'ok':True, **DISPLAY[operation](args[1])}
 if len(args)==2 and args[0]=='motion' and args[1] in ('subtle','reduced','off'):
  subprocess.run([str(HOME/'.local/bin/desktop-motion'),args[1]],check=True,capture_output=True,text=True,timeout=20)
  return {'ok':True,'message':'Motion preference saved'}
 if len(args)==2 and args[0]=='ui-scale' and args[1] in UI_SCALES:
  helper=HOME/'.local/bin/goose-ui-apply'
  if helper.is_file() and os.access(helper,os.X_OK):
   subprocess.run([str(helper),'--scale',args[1]],check=True,capture_output=True,text=True,timeout=20)
  else: write_ui_scale(float(args[1]))
  return {'ok':True,'message':'Interface size saved'}
 if len(args)==2 and args[0]=='dock' and args[1] in ('smart','always'):
  subprocess.run([str(HOME/'.local/bin/desktop-dock'),args[1]],check=True,capture_output=True,text=True,timeout=5)
  value=snapshot()
  if value['dock'] != args[1]: raise ValueError('Dock setting did not persist')
  value['message']='Dock visibility saved'
  return value
 if len(args)==2 and args[0]=='run' and args[1] in RUN and args[1] in COMMANDS:
  return run_in_place(args[1])
 if len(args)==2 and args[0]=='open' and args[1] in COMMANDS:
  argv=COMMANDS[args[1]]
 elif args[:1]==['backgrounds']:
  # The Backgrounds picker on one target: Settings' rows per workspace, the default, Flow groups and Motion.
  target=args[1:]
  if target==[]: extra=[]
  elif target==['default']: extra=['--default']
  elif target==['motion']: extra=['--motion']
  elif len(target)==2 and target[0]=='workspace' and re.fullmatch(r'[1-9][0-9]{0,2}',target[1]): extra=['--workspace',target[1]]
  elif len(target)==2 and target[0]=='flow' and re.fullmatch(r'[A-Za-z0-9_-]{1,40}',target[1]): extra=['--flow',target[1]]
  else: raise ValueError('Unknown settings action')
  argv=COMMANDS['Backgrounds']+extra
 elif args == ['logout','confirmed']:
  argv=['uwsm','stop']
 else: raise ValueError('Unknown settings action')
 # Existing helpers retain their own cancellation, authentication and review.
 require_tools(argv)
 p=subprocess.Popen(argv,stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,start_new_session=True)
 try:
  code=p.wait(timeout=0.15)
  if code: raise ValueError('The application could not be started')
 except subprocess.TimeoutExpired: pass
 return {'ok':True,'message':'Opening '+args[-1] if args[0]=='open' else 'Opening Backgrounds' if args[0]=='backgrounds' else 'Ending session'}

def main():
 try: result=execute(sys.argv[1:])
 except (ValueError,OSError,subprocess.SubprocessError) as exc:
  result={'ok':False,'error':str(exc)[:240]}
 print(json.dumps(result))
 return 0 if result['ok'] else 1
if __name__=='__main__': sys.exit(main())
