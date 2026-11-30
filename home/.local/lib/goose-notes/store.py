"""Ordinary Markdown files; atomic saves and conflict copies."""
from pathlib import Path
from urllib.parse import unquote_to_bytes
import hashlib,json,os,re,tempfile,uuid,datetime,stat,fcntl
MAX_BYTES=1024*1024

def digest(data):return hashlib.sha256(data).hexdigest()
def atomic(path,data):
    path.parent.mkdir(parents=True,exist_ok=True,mode=0o700)
    fd,tmp=tempfile.mkstemp(prefix='.'+path.name+'-',dir=path.parent)
    try:
        with os.fdopen(fd,'wb') as f:f.write(data);f.flush();os.fsync(f.fileno())
        os.replace(tmp,path)
    finally:Path(tmp).unlink(missing_ok=True)

class RevisionConflict(ValueError):pass

def fingerprint(info):return (info.st_dev,info.st_ino,info.st_size,info.st_mtime_ns,info.st_ctime_ns)

def system_trash(path):
    """Move a file to the desktop's recoverable Trash; never fall back to unlink.

    Gio's own failure (GLib.Error) is raised as an OSError with the same text, so
    every caller, the agent API included, handles one kind of failure."""
    from gi.repository import Gio,GLib
    try:moved=Gio.File.new_for_path(str(path)).trash(None)
    except GLib.Error as exc:raise OSError(str(exc)) from exc
    if not moved:
        raise OSError('The desktop could not move this note to Trash')

def user_dirs():
    """The home and data folders Gio's Trash uses (they honour HOME and XDG_DATA_HOME)."""
    from gi.repository import GLib
    return GLib.get_home_dir(),GLib.get_user_data_dir()

def trash_folders(path):
    """The Trash folders Gio may move path into, each with the folder a relative Path= starts from: the user's
    own Trash for a file on the home filesystem, else the ones at the top of the file's own filesystem (the
    freedesktop.org Trash specification as Gio implements it). Computes paths only; creates nothing."""
    home,data=user_dirs();parent=os.path.dirname(path);device=os.stat(parent).st_dev
    if device==os.stat(home).st_dev:return [(os.path.join(data,'Trash'),data)]
    top=parent
    while os.path.dirname(top)!=top and os.stat(os.path.dirname(top)).st_dev==device:top=os.path.dirname(top)
    uid=str(os.geteuid());shared=os.path.join(top,'.Trash');folders=[]
    try:
        info=os.lstat(shared)
        if stat.S_ISDIR(info.st_mode) and info.st_mode&stat.S_ISVTX:folders.append((os.path.join(shared,uid),top))
    except OSError:pass
    return folders+[(os.path.join(top,'.Trash-'+uid),top)]

def plain_bytes(path,limit):
    """At most limit+1 bytes of a regular file, never through a symbolic link (OSError otherwise)."""
    fd=os.open(path,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK)
    with os.fdopen(fd,'rb') as stream:
        if not stat.S_ISREG(os.fstat(stream.fileno()).st_mode):raise OSError('Not a regular file')
        return stream.read(limit+1)

def trash_holds(path,expected):
    """Whether a Trash folder holds the file that was at path, with exactly this content (a sha256 hex digest).

    The evidence is a .trashinfo under one of Gio's names for the file (a.md, then a.2.md, a.3.md, ...) whose
    Path= names path, beside a files/ copy with that digest. Reads only, follows no symbolic link inside the
    Trash, and counts a folder or entry it cannot read as holding nothing."""
    path=os.path.abspath(path);wanted=os.fsencode(path);head,dot,rest=os.path.basename(path).partition('.')
    names=re.compile(re.escape(head)+r'(?:\.[0-9]+)?'+re.escape(dot+rest)+r'\.trashinfo')
    for folder,top in trash_folders(path):
        try:
            with os.scandir(os.path.join(folder,'info')) as entries:found=[entry.name for entry in entries if names.fullmatch(entry.name)]
        except OSError:continue
        for info in found:
            try:
                lines=plain_bytes(os.path.join(folder,'info',info),65536).splitlines()
                original=next((unquote_to_bytes(line[5:]) for line in lines if line.startswith(b'Path=')),None)
                if original is None or os.path.join(os.fsencode(top),original)!=wanted:continue
                if digest(plain_bytes(os.path.join(folder,'files',info.removesuffix('.trashinfo')),MAX_BYTES))==expected:return True
            except OSError:continue
    return False

class Store:
    def __init__(self,root,state):
        self.root=Path(root);self.state=Path(state)
        self.root.mkdir(parents=True,exist_ok=True,mode=0o700)
        try:self.meta=json.loads(self.state.read_text())
        except (FileNotFoundError,ValueError):self.meta={}
    def path(self,name):
        if Path(name).name!=name or not name.endswith('.md'):raise ValueError('Invalid note filename')
        p=self.root/name
        if p.is_symlink():raise ValueError('Symbolic-link notes are not edited automatically')
        return p
    def read(self,name):
        with self.path(name).open('rb') as f:data=f.read(MAX_BYTES+1)
        if len(data)>MAX_BYTES:raise ValueError('This note exceeds the 1 MiB editing limit')
        return data.decode('utf-8'),digest(data)
    def new_name(self):return datetime.datetime.now().strftime('%Y-%m-%d-%H%M%S-')+uuid.uuid4().hex[:6]+'.md'
    def new(self,text=''):
        name=self.new_name()
        atomic(self.path(name),text.encode('utf-8'));self.update(name,open=True)
        return name
    def save(self,name,text,expected):
        data=text.encode('utf-8')
        if len(data)>MAX_BYTES:raise ValueError('Note is too large; changes remain in the editor')
        try:current=self.read(name)[1]
        except FileNotFoundError:current=None
        conflict=current!=expected
        if conflict:
            name=self.new(text)
        else:atomic(self.path(name),data)
        return name,digest(data),conflict
    def update(self,name,**values):
        self.meta.setdefault(name,{}).update(values)
        atomic(self.state,json.dumps(self.meta,indent=2).encode())
    def names(self):return sorted((p.name for p in self.root.glob('*.md') if p.is_file() and not p.is_symlink()),reverse=True)
    def api_root(self):
        # Keep all agent operations beneath a real, configured root directory.
        if self.root.absolute()!=self.root.resolve():raise ValueError('The notes root must not contain symbolic links')
        return os.open(self.root,os.O_RDONLY|os.O_DIRECTORY|os.O_NOFOLLOW)
    def api_snapshot(self,name):
        self.path(name)
        rootfd=self.api_root()
        try:
            fd=os.open(name,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK,dir_fd=rootfd)
            try:
                before=os.fstat(fd)
                if not stat.S_ISREG(before.st_mode) or before.st_nlink!=1:raise ValueError('Only ordinary, unlinked Markdown files are supported')
                with os.fdopen(os.dup(fd),'rb') as stream:data=stream.read(MAX_BYTES+1)
                if len(data)>MAX_BYTES:raise ValueError('This note exceeds the 1 MiB editing limit')
                after=os.fstat(fd)
                current=os.stat(name,dir_fd=rootfd,follow_symlinks=False)
                if fingerprint(before)!=fingerprint(after) or fingerprint(after)!=fingerprint(current):
                    raise RevisionConflict('The note changed while it was being read; read it again')
                return {'text':data.decode('utf-8'),'digest':digest(data),'fingerprint':fingerprint(after)}
            finally:os.close(fd)
        finally:os.close(rootfd)
    def trash(self,name,expected):
        """Trash exactly the note revision that the user confirmed.

        Pass the snapshot captured before displaying confirmation. Identity,
        content, and file type are checked again immediately before Gio moves
        the note to the system Trash. Metadata is deliberately left to the
        caller after success so a metadata-write failure cannot report a
        completed Trash move as a failed deletion.

        flock coordinates cooperating writers. Gio trashes a pathname; an
        arbitrary external writer cannot offer a filesystem compare-and-swap
        between the last check and that synchronous move.
        """
        self.path(name)
        if not isinstance(expected,dict) or 'digest' not in expected or 'fingerprint' not in expected:
            raise ValueError('Read the note before moving it to Trash')
        rootfd=self.api_root();fd=None
        try:
            fd=os.open(name,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK,dir_fd=rootfd)
            fcntl.flock(fd,fcntl.LOCK_EX|fcntl.LOCK_NB)
            info=os.fstat(fd)
            if not stat.S_ISREG(info.st_mode) or info.st_nlink!=1:
                raise ValueError('Only ordinary, unlinked Markdown files can be moved to Trash')
            if fingerprint(info)!=tuple(expected['fingerprint']):
                raise RevisionConflict('The note changed before deletion; read it again')
            with os.fdopen(os.dup(fd),'rb') as stream:data=stream.read(MAX_BYTES+1)
            if len(data)>MAX_BYTES:raise ValueError('This note exceeds the 1 MiB editing limit')
            if digest(data)!=expected['digest']:
                raise RevisionConflict('The note changed before deletion; read it again')
            current=os.stat(name,dir_fd=rootfd,follow_symlinks=False)
            after=os.fstat(fd)
            if fingerprint(current)!=tuple(expected['fingerprint']) or fingerprint(after)!=fingerprint(current):
                raise RevisionConflict('The note changed before deletion; read it again')
            root=os.stat(self.root,follow_symlinks=False);opened_root=os.fstat(rootfd)
            if self.root.absolute()!=self.root.resolve() or (root.st_dev,root.st_ino)!=(opened_root.st_dev,opened_root.st_ino):
                raise RevisionConflict('The notes folder changed before deletion; read the note again')
            system_trash(self.root/name)
            return {'name':name,'trashed':True}
        finally:
            if fd is not None:os.close(fd)
            os.close(rootfd)
    def create_checked(self,name,text):
        """API create: write a brand-new note and never replace an existing file (FileExistsError). It leaves no window
        state behind (unlike new(), which marks the note open), so no window opens now or at the next start."""
        self.path(name);data=text.encode('utf-8')
        if len(data)>MAX_BYTES:raise ValueError('Note is too large; nothing was created')
        rootfd=self.api_root();tempname='.'+name+'-api-'+uuid.uuid4().hex
        try:
            tempfd=os.open(tempname,os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,0o600,dir_fd=rootfd)
            with os.fdopen(tempfd,'wb') as stream:stream.write(data);stream.flush();os.fsync(stream.fileno())
            os.link(tempname,name,src_dir_fd=rootfd,dst_dir_fd=rootfd,follow_symlinks=False)
            os.unlink(tempname,dir_fd=rootfd);os.fsync(rootfd)
            return digest(data)
        finally:
            try:os.unlink(tempname,dir_fd=rootfd)
            except FileNotFoundError:pass
            os.close(rootfd)
    def in_trash(self,name,expected):
        """Whether the desktop's Trash holds this note with exactly this content (trash_holds): the evidence that
        a move by trash() happened, where a missing file alone may have been moved elsewhere or deleted."""
        self.path(name);return trash_holds(os.path.join(os.path.abspath(self.root),name),expected)
    def save_checked(self,name,text,expected):
        """API save: never overwrite an observed change or create a conflict copy.

        A root-relative, no-follow descriptor and final content/identity recheck
        cover changes during rendering/fsync. flock coordinates cooperating
        writers; arbitrary external editors do not offer a filesystem CAS.
        """
        self.path(name);data=text.encode('utf-8')
        if len(data)>MAX_BYTES:raise ValueError('Note is too large; no changes were saved')
        rootfd=self.api_root();fd=None;tempname='.'+name+'-api-'+uuid.uuid4().hex
        try:
            fd=os.open(name,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK,dir_fd=rootfd)
            fcntl.flock(fd,fcntl.LOCK_EX|fcntl.LOCK_NB)
            original=os.fstat(fd)
            if not stat.S_ISREG(original.st_mode) or original.st_nlink!=1:raise ValueError('Only ordinary, unlinked Markdown files are supported')
            def recheck():
                current=os.stat(name,dir_fd=rootfd,follow_symlinks=False)
                if fingerprint(current)!=tuple(expected['fingerprint']) or fingerprint(os.fstat(fd))!=fingerprint(current):
                    raise RevisionConflict('The note changed before saving; read it again')
                os.lseek(fd,0,os.SEEK_SET)
                with os.fdopen(os.dup(fd),'rb') as stream:actual=stream.read(MAX_BYTES+1)
                if digest(actual)!=expected['digest']:raise RevisionConflict('The note changed before saving; read it again')
            recheck()
            tempfd=os.open(tempname,os.O_WRONLY|os.O_CREAT|os.O_EXCL|os.O_NOFOLLOW,stat.S_IMODE(original.st_mode),dir_fd=rootfd)
            with os.fdopen(tempfd,'wb') as stream:stream.write(data);stream.flush();os.fsync(stream.fileno())
            recheck()
            os.replace(tempname,name,src_dir_fd=rootfd,dst_dir_fd=rootfd);os.fsync(rootfd)
            return digest(data)
        finally:
            try:os.unlink(tempname,dir_fd=rootfd)
            except FileNotFoundError:pass
            if fd is not None:os.close(fd)
            os.close(rootfd)
