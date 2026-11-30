from pathlib import Path
import json,os,select,signal,socket,subprocess,time

ROOT=Path('/fixture')
SNAPSHOT=ROOT/os.environ['MOUSE_RELEASE_TEST_SNAPSHOT']
if SNAPSHOT.parent != ROOT: raise RuntimeError('Snapshot must be fixture-local')

class Session:
    def __init__(self, name, plugin=False):
        if os.environ.get('MOUSE_RELEASE_PRIVATE_FIXTURE')!='1' or not os.environ.get('XDG_RUNTIME_DIR','').startswith(('/fixture/runtime-','/fixture/r-')):
            raise RuntimeError('Session runner must execute under the private bwrap launcher')
        self.name=name
        self.plugin=plugin
        self.runtime=Path(os.environ['XDG_RUNTIME_DIR'])
        self.env=os.environ.copy()
        self.processes=[]
        self.handles=[]
        self.buffers={}
        self.ipc=[]
        self.states=[]
        self.inputs=[]
        self.virtual_button_balance=0

    def __enter__(self):
        try:
            parent_env=self.env.copy()
            parent_env.update(WLR_BACKENDS='headless',WLR_HEADLESS_OUTPUTS='1',WLR_RENDERER='gles2',WLR_RENDER_DRM_DEVICE='/dev/dri/renderD128',WLR_NO_HARDWARE_CURSORS='1')
            parent=self.spawn(['/fixture/tinywl'],self.name+'-parent',env=parent_env,pipe=False)
            self.wait(lambda:any(p.is_socket() for p in self.runtime.glob('wayland-*')),8,'parent socket')
            parent_socket=next(p for p in self.runtime.glob('wayland-*') if p.is_socket())
            config=ROOT/(self.name+'-hyprland.lua')
            extra=''
            if self.plugin:
                extra='hl.plugin.load("'+str(SNAPSHOT)+'")\n'+'''
if desktop_mouse_escape and desktop_mouse_escape.stop then desktop_mouse_escape:stop() end
desktop_mouse_escape = dofile("/fixture/mouse-escape.lua").start()
'''
            config.write_text('''hl.monitor({output="", mode="1000x700@60", position="0x0", scale=1})
hl.config({general={gaps_in=0,gaps_out=0,border_size=0}, misc={disable_hyprland_logo=true,disable_splash_rendering=true}, animations={enabled=false}, input={follow_mouse=0}})
'''+extra)
            child_env=self.env.copy()
            child_env['WAYLAND_DISPLAY']=parent_socket.name
            self.hypr=self.spawn(['/usr/bin/Hyprland','--config',str(config)],self.name+'-hypr',env=child_env,pipe=False)
            def socket_ready():
                sockets=[p for p in self.runtime.glob('wayland-*') if p.is_socket() and p!=parent_socket]
                instances=[p for p in (self.runtime/'hypr').glob('*') if (p/'.socket.sock').exists() and (p/'.socket2.sock').exists()]
                if not sockets or not instances:
                    return False
                self.env['WAYLAND_DISPLAY']=sockets[-1].name
                self.env['HYPRLAND_INSTANCE_SIGNATURE']=instances[-1].name
                return True
            self.wait(socket_ready,10,'Hyprland socket')
            self.ctl('output','create','headless','fixture-headless')
            self.single_monitor()
            if self.plugin:
                self.wait(lambda:self.repl("type(hl.plugin.goose_mouse and hl.plugin.goose_mouse.capture)")=='function',5,'native plugin registration')
            self.wait(self.event_socket_ready,3,'connectable private event socket')
            self.event_observer=socket.socket(socket.AF_UNIX,socket.SOCK_STREAM)
            self.event_observer.connect(str(self.runtime/'hypr'/self.env['HYPRLAND_INSTANCE_SIGNATURE']/'.socket2.sock'))
            self.event_observer.setblocking(False)
            self.env['QT_QPA_PLATFORM']='wayland'
            self.env['QT_QUICK_BACKEND']='software'
            self.env['SDL_VIDEO_DRIVER']='wayland'
            self.wait(lambda:any(p.is_socket() for p in Path('/tmp/.X11-unix').glob('X*')),5,'private Xwayland socket')
            x_socket=next(p for p in Path('/tmp/.X11-unix').glob('X*') if p.is_socket())
            self.env['DISPLAY']=':'+x_socket.name[1:]
            print('PRIVATE SESSION',self.name,'monitor=',self.query('monitors')[0]['name'],'display=',self.env['DISPLAY'],'signature=',self.env['HYPRLAND_INSTANCE_SIGNATURE'],flush=True)
            self.input=self.spawn(['/fixture/virtual-input'],self.name+'-input')
            assert self.readline(self.input,3).startswith('READY virtual-input')
            return self
        except BaseException:
            self.close()
            raise

    FIXTURE_OUTPUT='fixture-headless'

    def single_monitor(self,timeout=8,settle=.5):
        """The suite was designed for exactly one monitor, the headless output created above. Since Hyprland 0.57.1 the
        nested wayland backend also brings up its own output (WAYLAND-1), focused and at 0,0, so the source window lands
        on it while the controller is pinned to the headless one. Remove every other output as it appears and demand that
        the monitor list stays exactly [fixture-headless], focused, for `settle` seconds. A backend that never brings up an
        output (0.57.0) passes at once. If the compositor answers but the monitor list cannot be reduced, this is a HARNESS problem
        (the message starts 'HARNESS:', which verify.py classifies as a harness error, exit 2). If the compositor does not answer
        at all, that is not proof of a fixture problem (a plugin under test that crashes the compositor at startup looks the same),
        so it stays an ordinary failure for the tests to report."""
        name=self.FIXTURE_OUTPUT
        deadline=time.monotonic()+timeout
        stable_since=None
        last='no monitor query answered'
        answered=False
        while time.monotonic()<deadline:
            try:
                monitors=self.query('monitors')
            except (RuntimeError,ValueError,FileNotFoundError,subprocess.TimeoutExpired) as error:
                last=f'monitor query failed: {error}'
                answered=False
                stable_since=None
                time.sleep(.05)
                continue
            answered=True
            names=[m.get('name') for m in monitors]
            last=f'monitors={names} focused={[m.get("name") for m in monitors if m.get("focused")]}'
            others=[n for n in names if n!=name]
            if others:
                stable_since=None
                for other in others:
                    try:
                        self.ctl('output','remove',other)
                    except (RuntimeError,subprocess.TimeoutExpired) as error:
                        last+=f'; removing {other} failed: {error}'
                time.sleep(.05)
                continue
            if names==[name] and monitors[0].get('focused'):
                stable_since=stable_since or time.monotonic()
                if time.monotonic()-stable_since>=settle:
                    return
            else:
                stable_since=None
            time.sleep(.025)
        if not answered:
            raise RuntimeError(f'the private compositor did not answer monitor queries within {timeout} s ({last})')
        raise RuntimeError(f'HARNESS: the test session could not be reduced to the single focused monitor {name!r} within {timeout} s ({last}). This is a fixture problem, not a plugin failure: a Hyprland upgrade probably changed how outputs come up in the nested session.')

    def event_socket_ready(self):
        observer=socket.socket(socket.AF_UNIX,socket.SOCK_STREAM)
        try:
            observer.connect(str(self.runtime/'hypr'/self.env['HYPRLAND_INSTANCE_SIGNATURE']/'.socket2.sock'))
            return True
        except OSError:
            return False
        finally:
            observer.close()

    def spawn(self,args,label,env=None,pipe=True):
        stderr=(ROOT/(label+'.log')).open('w')
        self.handles.append(stderr)
        process=subprocess.Popen(args,env=env or self.env,stdin=subprocess.PIPE if pipe else subprocess.DEVNULL,
            stdout=subprocess.PIPE if pipe else stderr,stderr=stderr,bufsize=0)
        self.processes.append((label,process))
        return process

    def readline(self,process,timeout=2):
        fd=process.stdout.fileno()
        deadline=time.monotonic()+timeout
        buffer=self.buffers.get(fd,b'')
        while b'\n' not in buffer:
            remaining=deadline-time.monotonic()
            if remaining<=0 or not select.select([fd],[],[],remaining)[0]:
                raise TimeoutError(f'No line from private process {process.pid}: {buffer!r}')
            chunk=os.read(fd,65536)
            if not chunk:
                raise RuntimeError(f'Private process {process.pid} stopped: {process.poll()} {buffer!r}')
            buffer+=chunk
        line,buffer=buffer.split(b'\n',1)
        self.buffers[fd]=buffer
        return line.decode()

    def command(self,process,text):
        process.stdin.write((text+'\n').encode())
        process.stdin.flush()
        return self.readline(process,3)

    def input_command(self,text):
        result=self.command(self.input,text)
        if text.startswith('press '):self.virtual_button_balance+=1
        if text.startswith('release '):self.virtual_button_balance-=1
        self.inputs.append({'command':text,'receipt':result,'virtual_button_balance':self.virtual_button_balance})
        assert result.startswith('DONE '),result
        time.sleep(.04)

    def motion(self,count=8,dx=3,dy=1):
        for _ in range(count):
            self.input_command(f'rel {dx} {dy}')

    def abs(self,x,y):
        self.input_command(f'abs {x} {y} 1000 700')

    def click(self):
        self.input_command('click 272')

    def stats(self,process):
        result=self.command(process,'stats')
        assert result.startswith('STATS '),result
        return json.loads(result[6:])

    def client(self,title,lock=False,x11=False):
        env=self.env.copy()
        env['SDL_VIDEO_DRIVER']='x11' if x11 else 'wayland'
        process=self.spawn(['/fixture/sdl-client',title,'lock' if lock else 'plain'],self.name+'-'+title,env=env)
        line=self.readline(process,3)
        assert line.startswith('READY '),line
        self.wait(lambda:self.window(title),5,'window '+title)
        return process

    def window(self,title):
        return next((window for window in self.query('clients') if window['title']==title),None)

    def ctl(self,*args):
        if not self.env.get('HYPRLAND_INSTANCE_SIGNATURE'):
            raise RuntimeError('No private compositor signature')
        command=['hyprctl','-i',self.env['HYPRLAND_INSTANCE_SIGNATURE'],*args]
        result=subprocess.run(command,env=self.env,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=3)
        self.ipc.append({'arguments':list(args),'exit':result.returncode,'output':result.stdout})
        if result.returncode:
            raise RuntimeError(f'Private IPC failed {args!r}: {result.stdout}')
        return result.stdout.strip()

    def query(self,name):
        return json.loads(self.ctl('-j',name))

    def repl(self,expression):
        return self.ctl('repl',expression)

    def focus(self,window):
        address=window['address']
        result=self.repl('hl.dispatch(hl.dsp.focus({window="address:'+address+'"}))')
        self.wait(lambda:self.query('activewindow').get('address')==address,2,'focus '+address)
        return result

    def move_window(self,window,x,y,width=360,height=220):
        address=window['address']
        self.repl('(function() local w=hl.get_window("address:'+address+'"); if not w.floating then hl.dispatch(hl.dsp.window.float({action="enable",window=w})) end; hl.dispatch(hl.dsp.window.resize({window=w,x='+str(width)+',y='+str(height)+',relative=false})); return hl.dispatch(hl.dsp.window.move({window=w,x='+str(x)+',y='+str(y)+',relative=false})) end)()')
        actual=next(w for w in self.query('clients') if w['address']==address)
        assert actual['floating'] and actual['at']==[x,y] and actual['size']==[width,height],actual

    @staticmethod
    def wait(predicate,timeout,label):
        deadline=time.monotonic()+timeout
        while time.monotonic()<deadline:
            try:
                result=predicate()
            except (RuntimeError,ValueError,FileNotFoundError):
                result=False
            if result:
                return result
            time.sleep(.025)
        raise TimeoutError(label)

    def close(self):
        lifetimes=[]
        if hasattr(self,'event_observer'):
            chunks=[]
            while True:
                try:
                    part=self.event_observer.recv(65536)
                except BlockingIOError:
                    break
                if not part: break
                chunks.append(part)
            (ROOT/(self.name+'-events.log')).write_bytes(b''.join(chunks))
            self.event_observer.close()
        for label,process in reversed(self.processes):
            if process.poll() is None:
                process.terminate()
        for label,process in reversed(self.processes):
            try:
                process.wait(timeout=2)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
            lifetimes.append({'label':label,'private_pid':process.pid,'exit':process.returncode})
        for handle in self.handles:
            handle.close()
        (ROOT/(self.name+'-ipc.json')).write_text(json.dumps(self.ipc,indent=2))
        (ROOT/(self.name+'-lifetimes.json')).write_text(json.dumps(lifetimes,indent=2))
        (ROOT/(self.name+'-input-receipts.json')).write_text(json.dumps(self.inputs,indent=2))
        self.processes=[]
        self.handles=[]
        print('PRIVATE SESSION STOPPED',self.name,len(lifetimes),'processes',flush=True)

    def __exit__(self,*exc):
        self.close()
