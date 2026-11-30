from integration_helpers import *
import hashlib,json
records=[]
def passed(name,**data):
    print('PASS',name,data,flush=True);records.append({'case':name,'passed':True,**data})
try:
    with Session('x11-final',plugin=True) as s:
        other,ow=raw_client(s,'COOPERATIVE_OTHER');s.move_window(ow,600,80);ow=s.window('COOPERATIVE_OTHER')
        p,source=raw_client(s,'COOPERATIVE_SOURCE',cooperative=True);s.move_window(source,80,80);source=s.window('COOPERATIVE_SOURCE')
        s.focus(source);s.abs(180,180);assert s.command(p,'lock')=='ACK lock=0';s.wait(lambda:capture(s)['locked'],2,'positive Xlib lock')
        before=s.stats(p);s.motion(5);locked=s.stats(p);assert locked['raw']>before['raw'] and locked['motion']>before['motion'],(before,locked)
        focus_before=xfocus(s,p);assert focus_before['window']==focus_before['source']
        begin(s,source)
        s.wait(lambda:xfocus(s,p)['window']!=focus_before['source'],2,'genuine X focus leaves source')
        s.wait(lambda:s.stats(p)['focus_out']>locked['focus_out'] and not s.stats(p)['relative'],2,'cooperative source releases X grab')
        own=layer(s);qipc(s,own,'hide')
        released=s.stats(p)
        assert not capture(s)['constrained'] and native_state(s)['released']
        passed('genuine-x-focusout-releases-cooperative-lock',before=locked,released=released,xfocus=xfocus(s,p))
        s.abs(180,180);s.motion(5);exposed=s.stats(p);assert exposed['motion']==released['motion'] and exposed['raw']==released['raw'],(released,exposed)
        other_before=s.stats(other);s.abs(700,160);s.motion(5);s.click()
        s.wait(lambda:s.query('activewindow').get('address')==ow['address'],2,'other X app native focus')
        other_after=s.stats(other);source_after=s.stats(p)
        assert other_after['motion']>other_before['motion'] and other_after['buttons']>other_before['buttons'],(other_before,other_after)
        assert source_after['motion']==exposed['motion'] and source_after['buttons']==exposed['buttons'],(exposed,source_after)
        assert native_state(s)['released'] and s.repl('desktop_mouse_escape.release()')=='false'
        passed('cooperative-source-core-stops-other-x-app-interacts',source_before=released,source_after=source_after,other_before=other_before,other_after=other_after,xfocus=xfocus(s,p))
        s.abs(180,180);s.click();s.motion(1)
        s.wait(lambda:not native_state(s)['released'],2,'X source click resume')
        s.wait(lambda:xfocus(s,p)['window']==focus_before['source'],2,'exact source X focus restored')
        s.wait(lambda:capture(s)['locked'] and capture(s)['window']==source['address'],2,'cooperative source real X lock restored')
        resumed=s.stats(p);assert resumed['raw']>source_after['raw'] and resumed['motion']>source_after['motion'],(source_after,resumed)
        passed('cooperative-source-click-restores-real-x-focus-and-capture',xfocus=xfocus(s,p),capture=capture(s),source=resumed)
        qipc(s,own,'close');s.wait(lambda:own.poll() is not None,2,'first static controller closed')
        begin(s,source);own=layer(s);s.wait(lambda:native_state(s)['controller_focused'],2,'exclusive controller for X API resume')
        assert s.repl('hl.plugin.goose_mouse.resume()')=='true'
        qipc(s,own,'close');s.wait(lambda:own.poll() is not None,2,'deferred X return controller closes')
        s.wait(lambda:xfocus(s,p)['window']==focus_before['source'],2,'deferred native X focus return')
        s.motion(1);s.wait(lambda:capture(s)['locked'],2,'deferred X lock return')
        passed('early-exclusive-resume-restores-exact-x-source',xfocus=xfocus(s,p),capture=capture(s))
except BaseException as error:
    records.append({'case':'failure','passed':False,'error':repr(error)});raise
finally:
    ROOT.joinpath('x11-final-results.json').write_text(json.dumps({'plugin_sha256':hashlib.sha256(SNAPSHOT.read_bytes()).hexdigest(),'cases':records},indent=2))
