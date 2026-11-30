#!/usr/bin/env python3
from pathlib import Path
import subprocess,sys,tempfile
root=Path(__file__).resolve().parent
command=['bwrap','--unshare-all','--die-with-parent','--clearenv',
 '--ro-bind','/usr','/usr','--symlink','usr/lib','/lib','--symlink','usr/lib','/lib64','--symlink','usr/bin','/bin',
 '--ro-bind','/etc','/etc','--ro-bind','/sys','/sys','--proc','/proc','--dev','/dev','--dir','/dev/dri',
 '--dev-bind','/dev/dri/renderD128','/dev/dri/renderD128','--tmpfs','/run','--tmpfs','/home','--tmpfs','/tmp',
 '--bind',str(root),'/fixture','--chdir','/fixture',
 '--setenv','MOUSE_RELEASE_PRIVATE_FIXTURE','1','--setenv','PATH','/usr/bin','--setenv','XDG_RUNTIME_DIR','/fixture/runtime',
 '--setenv','XDG_CONFIG_HOME','/fixture/config','--setenv','XDG_CACHE_HOME','/fixture/cache',
 '--setenv','XDG_DATA_HOME','/fixture/data','--setenv','PYTHONUNBUFFERED','1',
 '--setenv','LD_LIBRARY_PATH','/fixture/wlroots0.20-package/usr/lib:/fixture/libliftoff-package/usr/lib',
 '--setenv','HYPRLAND_NO_SD_VARS','1','--setenv','HYPRLAND_NO_SD_NOTIFY','1','--setenv','HYPRLAND_NO_CRASHREPORTER','1',
 '--setenv','HYPRLAND_NO_RT','1','--setenv','XDG_SESSION_TYPE','wayland',
 '/usr/bin/python3','/fixture/'+(sys.argv[1] if len(sys.argv)>1 else 'capability-probe.py')]
if len(sys.argv)>2:
    snapshot=Path(sys.argv[2])
    if snapshot.name!=str(snapshot) or not (root/snapshot).is_file():raise SystemExit('Snapshot must be a fixture-local filename')
    command[-2:-2]=['--setenv','MOUSE_RELEASE_TEST_SNAPSHOT',str(snapshot)]
print('Launching private PID/network/mount namespaces; no host input or DRM card devices',flush=True)
with tempfile.TemporaryDirectory(prefix='runtime-' if len(sys.argv)>3 and sys.argv[3]=='long-runtime' else 'r-',dir=root) as temporary:
    runtime_path='/fixture/'+Path(temporary).name
    command[command.index('/fixture/runtime')]=runtime_path
    for name in ('config','cache','data'):
        command[command.index('/fixture/'+name)]=runtime_path+'/'+name
    result=subprocess.run(command,timeout=55)
raise SystemExit(result.returncode)
