"""Markdown tokens rendered by GTK, without HTML execution or network fetching."""
from pathlib import Path
from urllib.parse import urlparse,unquote
import re
import gi
gi.require_version('Gtk','3.0')
from gi.repository import Gtk,GdkPixbuf,Pango
from markdown_it import MarkdownIt
parser=MarkdownIt('commonmark',{'html':False,'breaks':True}).enable(['table','strikethrough'])
TASK_PREFIX=re.compile(r'^\[([ xX])\](?:[ \t]+|$)')
TASK_SOURCE=re.compile(r'^([ \t>]*(?:(?:[-+*]|\d+[.)])[ \t]+)?\[)([ xX])(\])(?=[ \t\r\n]|$)')
# GoOSe tokens, mirrored from goose-style/Theme.qml (the app's CSS mirrors the same set).
TEXT='#EEEAE4'          # Theme.text: code text
TEXT_MUTED='#A6ACA9'    # Theme.textMuted: quotes, rules, open tasks, image placeholders
TEXT_SUBTLE='#7D8583'   # Theme.textSubtle: done tasks
ACCENT_TEXT='#E8A477'   # Theme.accentText: links
RAISED='#171A1D'        # Theme.raised: code background


def task_item(tokens,index,source_lines):
    """The first paragraph of a real Markdown list item, never code/escapes."""
    first=tokens[index+2] if index+2<len(tokens) and tokens[index+1].type=='paragraph_open' else None
    children=first.children if first and first.type=='inline' else []
    match=TASK_PREFIX.match(children[0].content) if children and children[0].type=='text' else None
    source=TASK_SOURCE.match(source_lines[first.map[0]]) if match else None
    return (first,match,source) if source else (first,None,None)


def task_entries(text):
    """Source locations shared by rendering and deterministic task SET edits."""
    lines=text.splitlines(keepends=True);offsets=[];offset=0
    for line in lines:offsets.append(offset);offset+=len(line)
    tokens=parser.parse(text);tasks=[]
    for index,token in enumerate(tokens):
        if token.type!='list_item_open':continue
        first,match,source=task_item(tokens,index,lines)
        if not match:continue
        line=first.map[0]
        # Identity ignores checkbox case/state and surrounding list indentation.
        # Duplicate task bodies are distinguished by their occurrence in the note.
        body=first.content[match.end():]
        tasks.append({'line':line+1,'text':body,'checked':match[1].lower()=='x',
                      'offset':offsets[line]+source.start(2)})
    return tasks


def toggle_task(text,line):
    """Toggle only the leading task marker on the renderer's source line."""
    lines=text.splitlines(keepends=True)
    if not 0<=line<len(lines):return text
    lines[line]=TASK_SOURCE.sub(lambda m:m[1]+('x' if m[2]==' ' else ' ')+m[3],lines[line],count=1)
    return ''.join(lines)


def render(buffer,text,root):
    buffer.set_text('')
    specs={'bold':{'weight':700},'italic':{'style':Pango.Style.ITALIC},'strike':{'strikethrough':True},
      'code':{'family':'Adwaita Mono','background':RAISED,'foreground':TEXT},
      'muted':{'foreground':TEXT_MUTED},'link':{'foreground':ACCENT_TEXT,'underline':Pango.Underline.SINGLE},
      'task-done':{'foreground':TEXT_SUBTLE,'strikethrough':True},
      'quote':{'foreground':TEXT_MUTED,'left_margin':12}}
    for i in range(1,7):specs['h'+str(i)]={'weight':600,'scale':{1:1.55,2:1.3,3:1.15}.get(i,1.0),'pixels_above_lines':8,'pixels_below_lines':5}
    table=buffer.get_tag_table()
    for name,props in specs.items():
        if table.lookup(name) is None:buffer.create_tag(name,**props)
    # Remove tags from the previous render that carry links or task locations.
    old=[];table.foreach(lambda t,_:old.append(t) if getattr(t,'target',None) else None,None)
    for t in old:table.remove(t)
    stack=[];lists=[];items=[];paragraph_tags=[];counter=0;source_lines=text.splitlines()
    def insert(s,extra=()):buffer.insert_with_tags_by_name(buffer.get_end_iter(),s,*(paragraph_tags+stack+list(extra)))
    def target_tag(target,checked=False):
        nonlocal counter
        counter+=1
        props={'foreground':ACCENT_TEXT,'underline':Pango.Underline.SINGLE}
        if target[0]=='task':props={'foreground':TEXT_SUBTLE if checked else TEXT_MUTED,'underline':Pango.Underline.NONE,'strikethrough':False}
        tag=buffer.create_tag('target'+str(counter),**props);tag.target=target;return tag.get_property('name')
    def list_tag(depth,first):
        name=f'list-{depth}-{int(first)}'
        if table.lookup(name) is None:
            tabs=Pango.TabArray.new(1,True);tabs.set_tab(0,Pango.TabAlign.LEFT,22)
            buffer.create_tag(name,left_margin=22*(depth+(0 if first else 1)),indent=-22 if first else 0,tabs=tabs,pixels_below_lines=4)
        return name
    def inline(tokens,trim=0):
        nonlocal paragraph_tags
        for index,t in enumerate(tokens):
            if t.type in ('strong_open','em_open','s_open'):stack.append({'strong_open':'bold','em_open':'italic','s_open':'strike'}[t.type])
            elif t.type in ('strong_close','em_close','s_close','link_close'):
                if stack:stack.pop()
            elif t.type=='link_open':stack.append(target_tag(('uri',t.attrGet('href'))))
            elif t.type=='code_inline':insert(t.content,['code'])
            elif t.type in ('softbreak','hardbreak'):
                insert('\n')
                if items:paragraph_tags=[list_tag(len(lists),False)]+[tag for tag in paragraph_tags if not tag.startswith('list-')]
            elif t.type=='image':
                src=t.attrGet('src') or '';uri=urlparse(src)
                try:
                    if uri.scheme or uri.netloc:raise ValueError()
                    p=(Path(root)/unquote(src)).resolve()
                    # Linked local images only; no remote downloads or animation loops.
                    if p.stat().st_size>16*1024*1024:raise ValueError()
                    pix=GdkPixbuf.Pixbuf.new_from_file_at_scale(str(p),260,180,True)
                    buffer.insert_pixbuf(buffer.get_end_iter(),pix)
                except Exception:insert('[Image: '+t.content+']',['muted'])
            else:insert(t.content[trim:] if index==0 else t.content)
    tokens=parser.parse(text)
    for index,t in enumerate(tokens):
        if t.type=='heading_open':stack.append(t.tag)
        elif t.type=='heading_close':stack.pop();insert('\n')
        elif t.type in ('bullet_list_open','ordered_list_open'):lists.append(None if t.type=='bullet_list_open' else int(t.attrGet('start') or 1))
        elif t.type in ('bullet_list_close','ordered_list_close'):
            lists.pop()
            if not lists:insert('\n')
        elif t.type=='list_item_open':
            first,match,_=task_item(tokens,index,source_lines)
            marker=str(lists[-1])+'.' if lists and lists[-1] is not None else '•'
            if lists and lists[-1] is not None:lists[-1]+=1
            items.append({'first':True,'task':match,'line':first.map[0] if match else None,'marker':marker})
        elif t.type=='list_item_close':items.pop();paragraph_tags=[]
        elif t.type=='paragraph_open':
            paragraph_tags=[]
            if items:
                item=items[-1];paragraph_tags=[list_tag(len(lists),item['first'])]
                if item['first']:
                    if item['task']:
                        checked=item['task'][1].lower()=='x'
                        insert('☑' if checked else '☐',[target_tag(('task',item['line']),checked)])
                        insert('\t')
                    else:insert(item['marker']+'\t')
                if item['task'] and item['task'][1].lower()=='x':paragraph_tags.append('task-done')
        elif t.type=='inline':
            trim=items[-1]['task'].end() if items and items[-1]['first'] and items[-1]['task'] else 0
            inline(t.children or [],trim)
            if items:items[-1]['first']=False
        elif t.type=='paragraph_close':insert('\n' if lists else '\n\n');paragraph_tags=[]
        elif t.type=='blockquote_open':stack.append('quote')
        elif t.type=='blockquote_close':stack.pop()
        elif t.type in ('fence','code_block'):insert(t.content,['code']);insert('\n')
        elif t.type=='hr':insert('────────────────────\n',['muted'])
        elif t.type=='th_open':stack.append('bold')
        elif t.type=='th_close':stack.pop();insert('   ')
        elif t.type=='td_close':insert('   ')
        elif t.type=='tr_close':insert('\n')
        elif t.type=='table_close':insert('\n')
