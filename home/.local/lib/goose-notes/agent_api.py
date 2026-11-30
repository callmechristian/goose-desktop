"""Bounded agent operations owned by the running GTK application.

Markdown remains the source of truth. The journal stores request outcomes/hashes,
not a parallel note index. Reads never open windows; writes never save dirty drafts.
Replace rewrites a whole note and create makes a new one (no window opens), both journalled like append.
Trash moves a note to the desktop's recoverable system Trash (never an unlink) and
closes its window the way the GUI delete does; it never opens or focuses a window.
"""
from collections import Counter
from contextlib import contextmanager
import hashlib,json,re,sqlite3,os
from pathlib import Path
from render import task_entries
from store import RevisionConflict,MAX_BYTES,digest
MAX_REQUEST=512*1024
MAX_RESPONSE=2*1024*1024

class ApiError(Exception):
    def __init__(self,code,message,**details):self.code=code;self.message=message;self.details=details

def error(code,message,**details):return {'ok':False,'error':{'code':code,'message':message,**details}}
def encoded(value):return json.dumps(value,ensure_ascii=False,separators=(',',':'),sort_keys=True)
def title(text):return next((s.strip().lstrip('# ').strip()[:200] for s in text.splitlines() if s.strip()),'Empty note')
def revision(snapshot,note):
    live={'disk':snapshot['digest'],'file':snapshot['fingerprint'],'text':note.source if note else snapshot['text'],
          'edit_serial':getattr(note,'edit_serial',0),'dirty':bool(note and note.dirty)}
    return 'rev_'+digest(encoded(live).encode())

def checklist(note_id,text):
    counts=Counter();result=[]
    for item in task_entries(text):
        key=digest((note_id+'\0'+item['text']).encode())[:24];counts[key]+=1
        result.append(dict(item,task_id='task_'+key+'_'+str(counts[key])))
    return result

class Journal:
    def __init__(self,state):self.path=Path(state).with_name('api-requests.sqlite3')
    @contextmanager
    def connect(self):
        if self.path.is_symlink():raise ApiError('unsafe_state','The request journal cannot be a symbolic link')
        self.path.parent.mkdir(parents=True,exist_ok=True,mode=0o700)
        db=sqlite3.connect(self.path,timeout=2)
        try:
            db.execute('PRAGMA synchronous=FULL')
            db.execute('CREATE TABLE IF NOT EXISTS requests (id TEXT PRIMARY KEY, payload TEXT NOT NULL, note TEXT NOT NULL, before_hash TEXT NOT NULL, after_hash TEXT NOT NULL, status TEXT NOT NULL, result TEXT NOT NULL)')
            with db:yield db
        finally:db.close()
    def get(self,request_id):
        with self.connect() as db:
            db.row_factory=sqlite3.Row
            row=db.execute('SELECT * FROM requests WHERE id=?',(request_id,)).fetchone()
            return dict(row) if row else None
    def prepare(self,request_id,payload,note,before_hash,after_hash,result):
        with self.connect() as db:db.execute('INSERT INTO requests VALUES (?,?,?,?,?,?,?)',(request_id,payload,note,before_hash,after_hash,'prepared',encoded(result)))
    def finish(self,request_id,result):
        with self.connect() as db:db.execute('UPDATE requests SET status=?,result=? WHERE id=?',('committed',encoded(result),request_id))

class NotesApi:
    def __init__(self,app):self.app=app;self.journal=Journal(app.store.state)
    def snapshot(self,note_id):
        disk=self.app.store.api_snapshot(note_id);note=self.app.notes.get(note_id)
        # A clean open editor can still be awaiting its file-monitor callback.
        if note and note.dirty and note.hash!=disk['digest']:note.keep_external_conflict()
        if note and not note.dirty and (note.hash!=disk['digest'] or note.source!=disk['text']):
            note.apply_agent_text(disk['text'],disk['digest'],record_history=False)
        return disk,note
    def describe(self,note_id,disk,note,full=False):
        text=note.source if note else disk['text']
        result={'note_id':note_id,'title':title(text),'revision':revision(disk,note),'open':bool(note),
                'editing':bool(note and note.mode.get_active()),'dirty':bool(note and note.dirty),
                'disk_conflict':bool(note and note.hash!=disk['digest'])}
        if full:
            tasks=checklist(note_id,text)
            if len(tasks)>1000:raise ApiError('output_limit','This note has more than 1000 tasks; use the Notes editor to narrow it')
            result.update(text=text,tasks=[{k:v for k,v in t.items() if k!='offset'} for t in tasks],task_count=len(tasks))
        return result
    def handle(self,request):
        try:
            result=self.dispatch(request)
            if len(encoded(result).encode())>MAX_RESPONSE:return error('output_limit','The note response exceeds the 2 MiB agent limit')
            return result
        except ApiError as exc:return error(exc.code,exc.message,**exc.details)
        except RevisionConflict as exc:return error('revision_conflict',str(exc))
        except FileNotFoundError:return error('not_found','The note no longer exists; find it again')
        except (ValueError,UnicodeError,TypeError):return error('invalid_note','The note path or content is unsupported; use a note_id returned by find')
        except (OSError,sqlite3.Error):return error('io_error','Notes could not complete the operation; read the note and retry the same request_id to check its outcome')
    def dispatch(self,request):
        if not isinstance(request,dict):raise ApiError('invalid_request','Request must be a JSON object')
        rootfd=self.app.store.api_root();os.close(rootfd)
        action=request.get('action')
        fields={'find':{'action','query','limit','offset'},'read':{'action','note_id'},
                'append':{'action','note_id','expected_revision','request_id','text'},
                'replace':{'action','note_id','expected_revision','request_id','text'},
                'create':{'action','request_id','text'},
                'set_tasks':{'action','note_id','expected_revision','request_id','tasks'},
                'trash':{'action','note_id','expected_revision','request_id'}}
        if action not in fields:raise ApiError('invalid_request','Supported actions: find, read, append, replace, create, set_tasks, trash')
        if set(request)-fields[action]:raise ApiError('invalid_request','Unknown request fields')
        if action=='find':
            query=request.get('query','');limit=request.get('limit',20);offset=request.get('offset',0)
            if not isinstance(query,str) or len(query)>512 or type(limit)!=int or not 1<=limit<=100 or type(offset)!=int or offset<0:
                raise ApiError('invalid_request','find needs query text, limit 1..100 and nonnegative offset')
            found=[];skipped=0
            for name in self.app.store.names():
                try:
                    disk,note=self.snapshot(name);info=self.describe(name,disk,note)
                except (OSError,ValueError,UnicodeError):skipped+=1;continue
                if not query or query.casefold() in info['title'].casefold():found.append(info)
            return {'ok':True,'action':action,'notes':found[offset:offset+limit],'total':len(found),
                    'offset':offset,'has_more':offset+limit<len(found),'skipped_unsupported':skipped}
        if action=='create':return self.create(request)
        note_id=request.get('note_id')
        if not isinstance(note_id,str) or not note_id or len(note_id)>255:raise ApiError('invalid_request','note_id must come from find')
        self.app.store.path(note_id)
        if action=='read':
            disk,note=self.snapshot(note_id)
            return {'ok':True,'action':action,**self.describe(note_id,disk,note,True)}
        reqid=request.get('request_id');expected=request.get('expected_revision')
        if not isinstance(reqid,str) or not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9_.:-]{0,127}',reqid):
            raise ApiError('invalid_request','request_id must be 1..128 letters, numbers, dots, hyphens, underscores or colons')
        if not isinstance(expected,str) or not expected or len(expected)>128:raise ApiError('invalid_request','expected_revision from read is required')
        if action=='append':
            text=request.get('text')
            if not isinstance(text,str) or not text.strip() or len(text)>65536:raise ApiError('invalid_request','append text must contain 1..65536 characters')
        elif action=='replace':
            text=request.get('text')
            if not isinstance(text,str) or not text.strip() or len(text)>65536:raise ApiError('invalid_request','replace text must contain 1..65536 characters')
        elif action=='set_tasks':
            updates=request.get('tasks')
            if not isinstance(updates,list) or not 1<=len(updates)<=200:raise ApiError('invalid_request','tasks must contain 1..200 task_id/checked entries')
            seen=set()
            for item in updates:
                if not isinstance(item,dict) or set(item)!={'task_id','checked'} or not isinstance(item['task_id'],str) or type(item['checked'])!=bool:
                    raise ApiError('invalid_request','Each task needs a task_id and boolean checked')
                if item['task_id'] in seen:raise ApiError('invalid_request','Each task_id may appear only once in a batch')
                seen.add(item['task_id'])
        payload=digest(encoded(request).encode());entry=self.journal.get(reqid)
        if entry and entry['payload']!=payload:raise ApiError('request_id_conflict','This request_id belongs to a different request; choose a new ID for a new operation')
        if action=='trash':return self.trash(note_id,expected,reqid,payload,entry)
        if entry and entry['status']=='committed':
            result=dict(json.loads(entry['result']),replayed=True)
            try:
                current_disk,current_note=self.snapshot(note_id)
                result['current_revision']=revision(current_disk,current_note)
                result['state_changed']=result['current_revision']!=result['revision']
                result['dirty']=bool(current_note and current_note.dirty)
            except (OSError,ValueError,UnicodeError):result['state_changed']=True;result['current_state_unavailable']=True
            return result
        disk,note=self.snapshot(note_id)
        if entry and disk['digest']==entry['after_hash']:
            if note and note.dirty:raise ApiError('request_uncertain','The saved request matches disk but a live draft now differs; no operation was replayed')
            result=dict(json.loads(entry['result']),revision=revision(disk,note),replayed=True,recovered=True)
            self.journal.finish(reqid,result);return result
        if entry and disk['digest']!=entry['before_hash']:
            raise ApiError('request_uncertain','The note changed after an interrupted request; no operation was replayed. Read it before deciding the next action')
        if note and note.dirty:raise ApiError('dirty_buffer','This note has unsaved user edits. Ask the user to save or finish editing before applying changes',note_id=note_id,current_revision=revision(disk,note))
        current=revision(disk,note)
        if expected!=current:raise ApiError('revision_conflict','The note changed since it was read. Read it again before making a new request',note_id=note_id,current_revision=current)
        before=disk['text'];changed_ids=[];buffer_edits=[]
        if action=='append':
            separator='' if not before or before.endswith('\n\n') else '\n' if before.endswith('\n') else '\n\n'
            addition=separator+text+('' if text.endswith('\n') else '\n');after=before+addition;buffer_edits=[(len(before),0,addition)]
        elif action=='replace':
            after=text+('' if text.endswith('\n') else '\n');buffer_edits=None
        else:
            tasks={t['task_id']:t for t in checklist(note_id,before)};edits=[]
            for update in updates:
                task=tasks.get(update['task_id'])
                if task is None:raise ApiError('unknown_task','A task_id is no longer present. Read the note and choose the intended task again',task_id=update['task_id'])
                if task['checked']!=update['checked']:
                    edits.append((task['offset'],'x' if update['checked'] else ' '));changed_ids.append(task['task_id'])
            after=before
            for offset,state in sorted(edits,reverse=True):after=after[:offset]+state+after[offset+1:]
            buffer_edits=[(offset,1,state) for offset,state in edits]
        if len(after.encode())>MAX_BYTES:raise ApiError('note_too_large','The change would exceed the 1 MiB note limit; nothing was saved')
        result={'ok':True,'action':action,'note_id':note_id,'request_id':reqid,'changed':after!=before,
                'changed_task_ids':changed_ids,'replayed':False}
        if not entry:self.journal.prepare(reqid,payload,note_id,disk['digest'],digest(after.encode()),result)
        if after!=before:
            saved_hash=self.app.store.save_checked(note_id,after,disk)
            if note:note.apply_agent_text(after,saved_hash,edits=buffer_edits)
            if self.app.library_window:self.app.refresh_library()
        final=self.app.store.api_snapshot(note_id)
        if final['digest']!=digest(after.encode()):raise ApiError('request_uncertain','The note changed immediately after saving. Read it before another operation; do not replay with a new ID')
        result['revision']=revision(final,note)
        self.journal.finish(reqid,result)
        return result
    def create(self,request):
        """Create one new note named by the Store's scheme and journal it by request_id. The name is chosen and journalled
        before the file exists, so a retry after an interruption writes (or finds) that same note and never a second.
        No window opens and no window state is written. A committed request replays its result, the note or not."""
        reqid=request.get('request_id');text=request.get('text')
        if not isinstance(reqid,str) or not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9_.:-]{0,127}',reqid):
            raise ApiError('invalid_request','request_id must be 1..128 letters, numbers, dots, hyphens, underscores or colons')
        if not isinstance(text,str) or len(text)>65536:raise ApiError('invalid_request','create text must be a string of at most 65536 characters')
        payload=digest(encoded(request).encode());entry=self.journal.get(reqid)
        if entry and entry['payload']!=payload:raise ApiError('request_id_conflict','This request_id belongs to a different request; choose a new ID for a new operation')
        if entry and entry['status']=='committed':
            result=dict(json.loads(entry['result']),replayed=True)
            try:
                disk,note=self.snapshot(result['note_id']);result['current_revision']=revision(disk,note)
                result['state_changed']=result['current_revision']!=result['revision'];result['dirty']=bool(note and note.dirty)
            except (OSError,ValueError,UnicodeError):result['state_changed']=True;result['current_state_unavailable']=True
            return result
        after=text+('' if not text or text.endswith('\n') else '\n');name=entry['note'] if entry else self.app.store.new_name()
        result={'ok':True,'action':'create','note_id':name,'request_id':reqid,'created':True,'replayed':False}
        if entry:
            # Prepared earlier: a note this request made and the user then moved to Trash must not be made again.
            if not (self.app.store.root/name).exists() and self.app.store.in_trash(name,entry['after_hash']):
                raise ApiError('request_uncertain','The note this request created has since been moved to Trash; nothing was created again. Tell the user instead of retrying')
        else:self.journal.prepare(reqid,payload,name,'',digest(after.encode()),result)
        recovered=False
        try:self.app.store.create_checked(name,after)
        except FileExistsError:
            if self.app.store.api_snapshot(name)['digest']!=digest(after.encode()):
                raise ApiError('request_uncertain','The note for this request exists with other content; nothing was changed. Read it before deciding the next action',note_id=name)
            recovered=bool(entry)
        final=self.app.store.api_snapshot(name)
        if final['digest']!=digest(after.encode()):raise ApiError('request_uncertain','The note changed immediately after creating it. Read it before another operation; do not replay with a new ID')
        if recovered:result['replayed']=True;result['recovered']=True
        result['revision']=revision(final,self.app.notes.get(name))
        self.journal.finish(reqid,result)
        if self.app.library_window:self.app.refresh_library()
        return result
    def revision_conflict(self,note_id,message):
        """revision_conflict for a note that changed while it was checked, with its current revision when it reads."""
        try:details={'current_revision':revision(*self.snapshot(note_id))}
        except (OSError,ValueError,UnicodeError):details={}
        return ApiError('revision_conflict',message,note_id=note_id,**details)
    def trash(self,note_id,expected,reqid,payload,entry):
        """Move one note to the system Trash under the GUI confirmation's rules.

        A committed request replays its result without the note, which is gone. A
        prepared request whose note has left the notes folder is recovered only when
        the Trash holds it with the content this request was moving (Store.in_trash):
        it was cut off after the move. Otherwise the note was moved elsewhere or deleted
        outside Notes, and the answer is request_uncertain, as for a prepared request
        whose note changed. Pending, unsaved, edited and changed notes are refused
        before anything moves. The note's window closes as after the GUI delete
        (Notes.forget_trashed)."""
        if entry and entry['status']=='committed':return dict(json.loads(entry['result']),replayed=True)
        note=self.app.notes.get(note_id)
        if note_id in self.app.delete_dialogs or (note and note.delete_pending):
            raise ApiError('delete_pending','A Move to Trash confirmation for this note is open in Notes; nothing was moved. Let the user answer it',note_id=note_id)
        try:disk,note=self.snapshot(note_id)
        except RevisionConflict:raise self.revision_conflict(note_id,'The note changed while it was being read; nothing was moved. Read it again before deciding')
        except FileNotFoundError:
            if not entry:raise
            # Only an outside removal leaves the window: a move by this request forgets it at once.
            if note_id in self.app.notes:
                raise ApiError('request_uncertain','The note file is gone, but the note is still open in a Notes window; nothing was closed. Tell the user instead of retrying',note_id=note_id)
            # A missing file alone is no move to Trash: it may have been moved elsewhere or deleted.
            if not self.app.store.in_trash(note_id,entry['before_hash']):
                raise ApiError('request_uncertain','The note left the notes folder, but no matching copy is in the Trash; nothing was changed. Tell the user instead of retrying',note_id=note_id)
            self.app.forget_trashed(note_id,None)
            result=dict(json.loads(entry['result']),replayed=True,recovered=True)
            self.journal.finish(reqid,result);return result
        if entry and disk['digest']!=entry['before_hash']:
            raise ApiError('request_uncertain','The note changed after an interrupted request; nothing was moved. Read it before deciding the next action')
        if note and note.dirty:raise ApiError('dirty_buffer','This note has unsaved user edits; nothing was moved. Ask the user to save or finish editing first',note_id=note_id,current_revision=revision(disk,note))
        if note and note.mode.get_active():raise ApiError('editing','This note is open for editing in Notes; nothing was moved. Ask the user to finish editing first',note_id=note_id)
        current=revision(disk,note)
        if expected!=current:raise ApiError('revision_conflict','The note changed since it was read; nothing was moved. Read it again before deciding',note_id=note_id,current_revision=current)
        result={'ok':True,'action':'trash','note_id':note_id,'request_id':reqid,'trashed':True,'replayed':False}
        if not entry:self.journal.prepare(reqid,payload,note_id,disk['digest'],'',result)
        try:moved=self.app.store.trash(note_id,disk)
        except RevisionConflict:
            # Changed between these checks and the move: Store.trash rechecks under flock.
            raise self.revision_conflict(note_id,'The note changed before it could move to Trash; nothing was moved. Read it again before deciding')
        if not moved.get('trashed'):raise ApiError('io_error','The desktop did not move this note to Trash; nothing was removed. Retry the same request_id later')
        self.app.forget_trashed(note_id,note)
        self.journal.finish(reqid,result)
        return result
