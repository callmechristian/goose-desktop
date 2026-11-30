"""What GoOSe Notes needs that does not need GTK, so the app and `desktop-notes browse` share it: where the
notes live, how a note reads as text (title, preview, when it was edited), what its window is called and how a
window finds its note, the listing the dock's Notes browser reads, and where a note's window goes. app.py runs
`browse` from here before it loads GTK: the listing reads files only, opens no window and works with the app not running."""
import json,os,re,sys,time
from pathlib import Path
from store import Store

def notes_dir():return Path(os.environ.get('GOOSE_NOTES_DIR',str(Path.home()/'Notes/GoOSe')))
def state_file():return Path(os.environ.get('GOOSE_NOTES_STATE',str(Path.home()/'.local/state/goose-notes/windows.json')))

# Library previews read as text, not Markdown source: task boxes become the
# note's own ☐/☑, list bullets a dot, and quote and heading marks drop away. Those
# are Markdown only at the start of a line, so they are matched there ("Milk * 2"
# keeps its star). Emphasis, code and link targets drop away anywhere (link text stays).
PREVIEW_LINE_MARKS=[
    (re.compile(r'^(?:>[ \t]?)+',re.M),''),
    (re.compile(r'^#{1,6}[ \t]+',re.M),''),
    (re.compile(r'^[-*+][ \t]+\[[xX]\](?=[ \t]|$)',re.M),'☑'),
    (re.compile(r'^[-*+][ \t]+\[ \](?=[ \t]|$)',re.M),'☐'),
    (re.compile(r'^[-*+][ \t]+',re.M),'• '),
]
PREVIEW_INLINE_MARKS=[
    (re.compile(r'!?\[([^\]]*)\]\([^)]*\)'),'\\1'),
    (re.compile(r'(\*\*|__|~~)(\S(?:.*?\S)?)\1'),'\\2'),
    (re.compile(r'(?<![\w*])\*(\S(?:.*?\S)?)\*(?![\w*])'),'\\1'),
    (re.compile(r'(?<!\w)_(\S(?:.*?\S)?)_(?!\w)'),'\\1'),
    (re.compile(r'`+([^`]*)`+'),'\\1'),
]
# A preview has two lines of room (the label clamps and ends them with …); a wide library
# fills them, so the text is cut only well past what two lines can hold. A title has two
# lines of its own and clamps the same way.
PREVIEW_LIMIT=240
TITLE_LIMIT=400
SENTENCE_ENDS=('.','!','?',':',';','…')
LIST_MARKS=('•','☐','☑')
def preview_text(text,limit=PREVIEW_LIMIT):
    """One line of plain text from the note's lines (newline-separated, as written). Lines
    run on with " · " between them, unless one ends a sentence or the next is a list item,
    whose own mark then separates them."""
    for pattern,replacement in PREVIEW_LINE_MARKS+PREVIEW_INLINE_MARKS:text=pattern.sub(replacement,text)
    out=''
    for line in text.splitlines():
        line=' '.join(line.split())
        if not line:continue
        if out:out+=' ' if out.endswith(SENTENCE_ENDS) or line.startswith(LIST_MARKS) else ' · '
        out+=line
    if len(out)<=limit:return out
    cut=out.rfind(' ',0,limit)
    return out[:cut if cut>limit//2 else limit].rstrip(' ,;:·•☐☑')+'…'

MONTHS=('Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec')
def edited_text(mtime,now=None):
    """When a note last changed, in the shared GoOSe wording (goose-style GooseStyle.relativeTime
    with ago, lowered mid-sentence): "Edited just now", "Edited 5 min ago", "Edited 3 h ago",
    "Edited 2 d ago", then the date: "Edited Sep 26" ("Edited Sep 26, 2025" in another year).
    A moment ahead (a clock that moved) reads as just now."""
    now=time.time() if now is None else now
    span=max(0,round(now-mtime))
    if span<60:return 'Edited just now'
    if span<7*86400:
        return 'Edited '+(f'{span//60} min' if span<3600 else f'{span//3600} h' if span<86400 else f'{span//86400} d')+' ago'
    day=time.localtime(mtime)
    return f'Edited {MONTHS[day.tm_mon-1]} {day.tm_mday}'+('' if day.tm_year==time.localtime(now).tm_year else f', {day.tm_year}')

def note_title(lines):
    """The library title: the first line, read as text like the preview (heading marks, task
    boxes and emphasis go); the label clamps it to two lines and ends it with …"""
    if not lines:return 'Empty note'
    return preview_text(lines[0],TITLE_LIMIT) or lines[0].strip()

def note_preview(lines):
    """The body of a note as its preview reads it: the lines after the title, blank ones left out and with their
    line starts (so only real list and quote marks change), as many as a preview can show."""
    return '\n'.join([line.strip() for line in lines[1:] if line.strip()][:12])[:1200]

def name_suffix(name):
    """The short unique part of a note's file name (its random tail), used to tell windows apart."""
    stem=name[:-3] if name.endswith('.md') else name
    return stem.rsplit('-',1)[-1] or stem

def window_title(name,source):
    """The window name: the note's own title plus a short unique suffix, e.g. 'OS Bugs · 574233'."""
    title=' '.join(note_title((source or '').strip().splitlines()).split())
    if len(title)>48:title=title[:47].rstrip()+'…'
    return (title or 'Empty note')+' · '+name_suffix(name)

def title_key(title):
    """The unique suffix of a note window title, or None for any other window. Windows are matched by this
    key, so a title that is briefly stale after an edit still finds its note."""
    if not title or ' · ' not in title:return None
    return title.rsplit(' · ',1)[-1]

def existing_note(store,name):
    """The path of an existing note, by its plain file name. ValueError for anything else that is not a note file
    (a path, "..", not Markdown, a symbolic link), FileNotFoundError when there is no such note."""
    path=store.path(name)
    if not path.is_file():raise FileNotFoundError('No note named '+name)
    return path

UNREADABLE_TITLE='Unreadable note'
def browse(root,state):
    """Every note for the dock's Notes browser, the most recently edited first: its file name, `key` (the suffix
    its window title ends with, name_suffix), title, preview, edited (epoch seconds) and what the window state file
    remembers: whether its window was open and on which workspace. A note that cannot be read (over the size limit,
    not UTF-8) is listed all the same, titled 'Unreadable note' with no preview and `readable` false: the app cannot
    open it either. Reads files only; a missing notes
    folder is an empty list, and nothing is created."""
    root=Path(root)
    if not root.is_dir():return {'version':1,'notes':[]}
    store=Store(root,state)
    meta=store.meta if isinstance(store.meta,dict) else {}
    notes=[]
    for name in store.names():
        try:edited=int(store.path(name).stat().st_mtime)
        except (OSError,ValueError):continue
        try:text,_=store.read(name)
        except (OSError,ValueError,UnicodeError):text=None
        # A note the app cannot read (over the size limit, not UTF-8) is still a note: listed, as unreadable.
        lines=text.strip().splitlines() if text is not None else []
        saved=meta.get(name) if isinstance(meta.get(name),dict) else {}
        workspace=saved.get('workspace')
        notes.append({'name':name,'key':name_suffix(name),'title':note_title(lines) if text is not None else UNREADABLE_TITLE,
            'preview':preview_text(note_preview(lines)),'readable':text is not None,'edited':edited,'open':saved.get('open') is True,'workspace':workspace if type(workspace)==int and workspace>0 else 0})
    notes.sort(key=lambda note:(note['edited'],note['name']),reverse=True)
    return {'version':1,'notes':notes}

def browse_main(argv):
    """desktop-notes browse: the listing as one JSON document on standard output."""
    if argv:
        sys.stderr.write('usage: desktop-notes browse\n');return 2
    try:document=browse(notes_dir(),state_file())
    except (OSError,ValueError,UnicodeError) as e:
        sys.stderr.write('Could not list notes: '+str(e)+'\n');return 1
    sys.stdout.write(json.dumps(document,separators=(',',':'))+'\n');return 0

def place_commands(addr,client,monitors,meta,count,new=False,here=False):
    """The Lua `hyprctl repl` runs to put a note window (address addr, as Hyprland lists it in client) where it
    belongs: its saved size and position, on its saved monitor and workspace. With `here` (a note opened from the
    dock's browser) the saved place is only a size and a position: the window stays on the workspace and monitor it
    appeared on, the focused ones, and takes the focus. count is the number of open notes, for the cascade."""
    focused=next((m for m in monitors if m.get('focused')),monitors[0])
    current=next((m for m in monitors if m['id']==client.get('monitor')),focused)
    monitor=current if here else next((m for m in monitors if m['name']==meta.get('monitor')),current)
    w,h=monitor['width']/monitor['scale'],monitor['height']/monitor['scale']
    if monitor.get('transform',0)%2:w,h=h,w
    offset=34*((count-1)%6)
    width=max(260,min(int(meta.get('width',330)),int(w)-40));height=max(190,min(int(meta.get('height',300)),int(h)-130))
    x=int(monitor['x']+max(16,min(meta.get('x',64+offset),w-width-16)))
    y=int(monitor['y']+max(16,min(meta.get('y',80+offset),h-height-100)))
    target='"address:'+addr+'"';commands=[]
    ws=meta.get('workspace',0)
    if not new and not here and type(ws)==int and ws>0 and any(m['name']==meta.get('monitor') for m in monitors):commands.append('hl.dispatch(hl.dsp.window.move({window='+target+',workspace='+str(ws)+',follow=false}))')
    commands.extend(['hl.dispatch(hl.dsp.window.resize({window='+target+',x='+str(width)+',y='+str(height)+',relative=false}))','hl.dispatch(hl.dsp.window.move({window='+target+',x='+str(x)+',y='+str(y)+',relative=false}))'])
    if here:commands.append('hl.dispatch(hl.dsp.focus({window='+target+'}))')
    return commands
