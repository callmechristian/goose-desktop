#!/usr/bin/env python3
import os
os.umask(0o077)
from pathlib import Path
import json,re,signal,subprocess,sys,time
if __name__=='__main__' and sys.argv[1:2]==['browse']:
    # The dock's Notes browser reads this listing: files only, so it runs before GTK loads and needs no running app.
    from notes_core import browse_main
    sys.exit(browse_main(sys.argv[2:]))
import gi
gi.require_version('Gtk','3.0')
from gi.repository import Gtk,Gdk,Gio,GLib,GLibUnix,GdkPixbuf,Pango
GLib.set_prgname("goose-notes")
GLib.set_application_name("GoOSe Notes")
from store import Store,atomic
from render import render,toggle_task
from agent_api import NotesApi,MAX_REQUEST,error,encoded
from notes_core import notes_dir,state_file,preview_text,note_title,note_preview,edited_text,window_title,title_key,existing_note,place_commands
ROOT=notes_dir()
STATE=state_file()
CSS_TEMPLATE='''
/* GoOSe tokens, mirrored from goose-style/Theme.qml: Quiet Graphite surfaces,
   warm type, one Ember accent. Every px below scales with the interface size
   (1px lines follow the shared border width). */
@define-color goose_bg #0B0C0D;
@define-color goose_sunken #0E1012;
@define-color goose_surface #121517;
@define-color goose_raised #171A1D;
@define-color goose_overlay #1A1E21;
@define-color goose_control #1F2326;
@define-color goose_control_hover #262A2E;
@define-color goose_control_pressed #2C3135;
@define-color goose_text #EEEAE4;
@define-color goose_text_muted #A6ACA9;
@define-color goose_text_subtle #7D8583;
@define-color goose_text_on_accent #1A0F08;
@define-color goose_accent #D98B5F;
@define-color goose_accent_hover #E49B70;
@define-color goose_accent_pressed #C57A50;
@define-color goose_accent_text #E8A477;
@define-color goose_focus #E8A477;
@define-color goose_danger #F2889B;
@define-color goose_hover alpha(@goose_text, 0.05);
@define-color goose_press alpha(@goose_text, 0.09);
@define-color goose_current alpha(@goose_text, 0.12);
@define-color goose_line alpha(@goose_text, 0.075);
@define-color goose_line_strong alpha(@goose_text, 0.13);
@define-color goose_line_hover alpha(@goose_text, 0.20);
@define-color goose_accent_soft alpha(@goose_accent, 0.14);
@define-color goose_accent_line alpha(@goose_accent, 0.50);
@define-color goose_selection alpha(@goose_accent, 0.30);
@define-color goose_danger_soft alpha(@goose_danger, 0.14);
@define-color goose_shadow alpha(black, 0.50);
/* Note colours (a note's own skin): charcoal is the canvas; ember and moss tint it. */
@define-color goose_note_ember mix(@goose_bg, @goose_accent, 0.06);
@define-color goose_note_moss #111815;

/* ---- Notes and the library window */
window.goose-note, window.goose-library { background-color: @goose_bg; color: @goose_text; }
.goose-note textview, .goose-note textview text { background-color: @goose_bg; color: @goose_text; font-family: 'Adwaita Sans'; font-size: 14px; }
.goose-note textview.editor, .goose-note textview.editor text { font-family: 'Adwaita Mono'; font-size: 13px; caret-color: @goose_accent; -GtkWidget-cursor-aspect-ratio: 0.12; }
.goose-note textview text selection, .goose-library entry selection, .goose-library label selection { background-color: @goose_selection; color: @goose_text; }
.goose-note.ember textview, .goose-note.ember textview text, .goose-note.ember { background-color: @goose_note_ember; }
.goose-note.moss textview, .goose-note.moss textview text, .goose-note.moss { background-color: @goose_note_moss; }
.goose-note .status { font-family: 'Adwaita Sans'; font-size: 12px; color: @goose_text_subtle; padding: 6px 12px 8px 12px; }
/* A failure (save, move to Trash) reads as an error band, not as routine status. */
.goose-note .status.error { color: @goose_danger; background-color: @goose_danger_soft; }

/* ---- The floating tool pill: two overlay capsules with pill buttons */
.note-pill { background: transparent; color: @goose_text; border: none; padding: 0; box-shadow: none; }
.note-pill .note-tools { background-color: @goose_overlay; border: 1px solid @goose_line; border-radius: 999px; padding: 4px; box-shadow: none; }
.note-pill button, .goose-library headerbar button, .goose-library list button { min-height: 28px; min-width: 28px; padding: 0 6px; border: none; border-radius: 999px; background-color: transparent; background-image: none; box-shadow: none; text-shadow: none; -gtk-icon-shadow: none; color: @goose_text_muted; font-family: 'Adwaita Sans'; font-size: 14px; font-weight: 500; transition: background-color 110ms ease-out, color 110ms ease-out; }
.note-pill button image, .goose-library headerbar button image, .goose-library list button image { opacity: 0.72; transition: opacity 110ms ease-out; }
.note-pill button:hover, .goose-library headerbar button:hover, .goose-library list button:hover { background-color: @goose_hover; color: @goose_text; }
.note-pill button:hover image, .goose-library headerbar button:hover image, .goose-library list button:hover image { opacity: 1; }
.note-pill button:active, .goose-library headerbar button:active, .goose-library list button:active { background-color: @goose_press; color: @goose_text; }
.note-pill button > label { padding: 0 6px; }
/* The library's buttons are the kit's sm ghost icon buttons: 28px rounded squares with
   6px corners. Only the floating note pill keeps round buttons. */
.goose-library headerbar button, .goose-library list button { padding: 0; border-radius: 6px; }
/* Edit becomes Save while editing: the primary action, an Ember pill. */
.note-pill button:checked:not(.popup) { background-color: @goose_accent; color: @goose_text_on_accent; }
.note-pill button:checked:not(.popup):hover { background-color: @goose_accent_hover; }
.note-pill button:checked:not(.popup):active { background-color: @goose_accent_pressed; }
/* The colour menu's button stays neutral while its menu is open. */
.note-pill button.popup:checked { background-color: @goose_press; color: @goose_text; }
.note-pill button.popup:checked image { opacity: 1; }
.note-pill button:disabled, .goose-library button:disabled { opacity: 0.4; }
.note-pill button:focus { outline: 2px solid @goose_focus; outline-offset: -2px; -gtk-outline-radius: 999px; }
/* The kit's focus ring: 2px, 2px outside the button. GTK rounds the ring's outer edge, so
   its radius is the button's plus 4 (6 + 4 for the library's icon buttons). */
.goose-library button:focus { outline: 2px solid @goose_focus; outline-offset: 2px; -gtk-outline-radius: 10px; }

/* ---- Menus (note colour) and tooltips: overlay panels, as the shared GTK menu and
   tooltip styles (~/.config/goose/gtk3-menus.css, gtk-tooltips.css) draw them: a
   lineStrong edge over the fill, and where the session composites, a popup frame
   that follows the menu's corners with the kit's level-2 shadow. */
.goose-note-colors { background-color: @goose_overlay; color: @goose_text; border: 1px solid @goose_line_strong; border-radius: 12px; padding: 6px; box-shadow: none; }
.csd.popup decoration { border-radius: 12px; box-shadow: 0 1px 6px alpha(black, 0.5), 0 6px 20px alpha(black, 0.6); }
.goose-note-colors menuitem { min-height: 32px; padding: 0 10px 0 8px; border-radius: 6px; color: @goose_text; font-family: 'Adwaita Sans'; font-size: 14px; transition: background-color 110ms ease-out; }
.goose-note-colors menuitem:hover { background-color: @goose_hover; color: @goose_text; }
.goose-note-colors menuitem:active { background-color: @goose_press; }
.goose-note-colors .current-mark { color: @goose_accent_text; font-weight: 600; }
window.goose-note tooltip, window.goose-library tooltip, .note-pill tooltip, tooltip.background { background-color: @goose_overlay; background-clip: border-box; color: @goose_text; border: 1px solid @goose_line_strong; border-radius: 8px; box-shadow: none; text-shadow: none; }
/* GTK 3 ignores a tooltip's own padding and insets its box by 6px: 4px more on the sides makes 6 by 10. */
tooltip > box { padding: 0 4px; }
tooltip.background label, tooltip label { padding: 0; font-family: 'Adwaita Sans'; font-size: 13px; color: @goose_text; }

/* ---- Library: header, search well, quiet list rows */
window.goose-library decoration { border-radius: 10px; box-shadow: 0 2px 6px @goose_shadow, 0 0 0 1px @goose_line; }
window.goose-library.solid-csd decoration { padding: 0; border: 1px solid @goose_line; background-color: @goose_bg; box-shadow: none; border-radius: 0; }
.goose-library headerbar { background-color: @goose_bg; background-image: none; border: none; box-shadow: none; min-height: 44px; padding: 0 8px; }
.goose-library headerbar .title { font-family: 'Adwaita Sans'; font-size: 15px; font-weight: 600; color: @goose_text; }
.goose-library headerbar button.titlebutton { min-height: 24px; min-width: 24px; padding: 2px; }
.goose-library entry { background-color: @goose_sunken; background-image: none; color: @goose_text; caret-color: @goose_accent; border: 1px solid @goose_line_strong; border-radius: 8px; min-height: 34px; padding: 0 10px; box-shadow: none; font-family: 'Adwaita Sans'; font-size: 14px; transition: border-color 110ms ease-out; }
.goose-library entry:hover { border-color: @goose_line_hover; }
.goose-library entry:focus { border-color: @goose_accent_line; box-shadow: none; outline: none; }
/* GoOSe-Lucide icons are outlines: GTK 3's symbolic renderer would fill them,
   so entry and window-control icons use the regular (outline) variant. */
.goose-library entry image, .goose-library headerbar button.titlebutton image { -gtk-icon-style: regular; opacity: 0.55; }
.goose-library entry image.right:hover, .goose-library headerbar button.titlebutton:hover image { opacity: 1; }
.goose-library scrolledwindow, .goose-library list { background-color: @goose_bg; color: @goose_text; }
.goose-library list { padding: 4px 8px 8px 8px; }
.goose-library row { padding: 8px 4px 8px 12px; margin-bottom: 2px; border: none; border-radius: 8px; background-color: transparent; background-image: none; color: @goose_text; font-family: 'Adwaita Sans'; font-size: 14px; transition: background-color 110ms ease-out; }
.goose-library row:hover { background-color: @goose_hover; }
.goose-library row:active { background-color: @goose_press; }
/* The current note: the shared current-row look (a light pill and a slim Ember bar), never an Ember fill. */
.goose-library row:selected, .goose-library row:selected:hover { background-color: @goose_current; background-image: linear-gradient(@goose_accent, @goose_accent); background-size: 3px 16px; background-position: left center; background-repeat: no-repeat; color: @goose_text; }
.goose-library row:selected label { color: @goose_text; }
.goose-library row:focus { outline: 2px solid @goose_focus; outline-offset: -2px; -gtk-outline-radius: 8px; }
/* No notes yet: the kit's GooseEmptyState (a 56px soft disc, a 16px title, a muted line and
   a secondary button), centred in the list. */
.goose-library .empty-disc { min-width: 54px; min-height: 54px; margin-bottom: 12px; border-radius: 999px; background-color: @goose_hover; border: 1px solid @goose_line; }
.goose-library .empty-disc image { opacity: 0.72; }
.goose-library .empty-title { font-family: 'Adwaita Sans'; font-size: 16px; font-weight: 600; color: @goose_text; }
.goose-library .empty-body { font-family: 'Adwaita Sans'; font-size: 14px; color: @goose_text_muted; }
.goose-library button.empty-action { min-height: 34px; padding: 0 14px; margin-top: 12px; border: none; border-radius: 8px; background-color: @goose_control; background-image: none; box-shadow: none; text-shadow: none; color: @goose_text; font-family: 'Adwaita Sans'; font-size: 14px; font-weight: 500; transition: background-color 110ms ease-out; }
.goose-library button.empty-action:hover { background-color: @goose_control_hover; }
.goose-library button.empty-action:active { background-color: @goose_control_pressed; }
.goose-library button.empty-action label { color: inherit; }
.goose-library button.empty-action:focus { -gtk-outline-radius: 12px; }
/* Row actions (open, move to Trash) wait for the pointer or the keyboard. */
.goose-library list row button { opacity: 0; transition: opacity 110ms ease-out, background-color 110ms ease-out; }
.goose-library list row:hover button, .goose-library list row:selected button, .goose-library list row:focus button,
.goose-library list row button:hover, .goose-library list row button:focus { opacity: 1; }

/* ---- Overlay scrollbars: a slim thumb, no track */
.goose-note scrollbar, .goose-library scrollbar { background-color: transparent; border: none; }
.goose-note scrollbar slider, .goose-library scrollbar slider { min-width: 6px; min-height: 6px; border: 2px solid transparent; border-radius: 999px; background-clip: padding-box; background-color: alpha(@goose_text_subtle, 0.5); }
.goose-note scrollbar slider:hover, .goose-library scrollbar slider:hover { background-color: alpha(@goose_text_muted, 0.75); }

/* ---- Confirm and error dialogs: an overlay sheet, actions as buttons */
messagedialog.background, messagedialog .dialog-vbox { background-color: @goose_overlay; color: @goose_text; }
messagedialog decoration { border-radius: 12px; box-shadow: 0 8px 24px @goose_shadow, 0 0 0 1px @goose_line; }
messagedialog.solid-csd decoration { padding: 0; border: 1px solid @goose_line; background-color: @goose_overlay; box-shadow: none; border-radius: 0; }
messagedialog .titlebar { background-color: @goose_overlay; background-image: none; border: none; box-shadow: none; }
messagedialog .dialog-vbox > box { margin-top: 12px; }
messagedialog label { font-family: 'Adwaita Sans'; font-size: 14px; color: @goose_text_muted; }
messagedialog .dialog-vbox box > label:first-child { font-size: 16px; font-weight: 600; color: @goose_text; }
messagedialog .dialog-action-area { padding: 12px 16px 16px 16px; border: none; }
messagedialog .dialog-action-area button { min-height: 34px; padding: 0 14px; margin-left: 8px; border: none; border-radius: 8px; background-color: @goose_control; background-image: none; box-shadow: none; text-shadow: none; color: @goose_text; font-family: 'Adwaita Sans'; font-size: 14px; font-weight: 500; transition: background-color 110ms ease-out, color 110ms ease-out; }
messagedialog .dialog-action-area button:first-child { margin-left: 0; }
messagedialog .dialog-action-area button:hover { background-color: @goose_control_hover; }
messagedialog .dialog-action-area button:active { background-color: @goose_control_pressed; }
messagedialog .dialog-action-area button label { color: inherit; }
messagedialog .dialog-action-area button.destructive-action { background-color: @goose_danger_soft; color: @goose_danger; }
messagedialog .dialog-action-area button.destructive-action:hover { background-color: @goose_danger; color: @goose_text_on_accent; }
messagedialog .dialog-action-area button.destructive-action:active { background-color: mix(@goose_danger, @goose_bg, 0.16); color: @goose_text_on_accent; }
messagedialog .dialog-action-area button:focus { outline: 2px solid @goose_focus; outline-offset: 2px; -gtk-outline-radius: 12px; }
'''

def ui_metrics():
    # Shared GoOSe sizing (~/.config/goose/ui.json); read once at startup.
    scale,border=1.0,1
    try:
        data=json.loads((Path.home()/'.config/goose/ui.json').read_text())
        value=float(data.get('scale',1.0))
        if value==value and value>0: scale=max(0.8,min(1.6,value))
        value=int(round(float(data.get('border',1))))
        if value>=0: border=value
    except (OSError,ValueError,TypeError,AttributeError): pass
    return scale,border
UI_SCALE,UI_BORDER=ui_metrics()
def S(value): return max(0,int(round(value*UI_SCALE)))
# 1px lines follow the shared border width; every other length scales.
CSS=re.sub(r'(\d+)px',lambda m:(str(UI_BORDER) if m.group(1)=='1' else str(S(int(m.group(1)))))+'px',CSS_TEMPLATE).encode()

def library_label(markup,lines,ellipsize):
    label=Gtk.Label();label.set_markup(markup);label.set_xalign(0);label.set_max_width_chars(48)
    label.set_ellipsize(ellipsize)
    if lines>1:label.set_line_wrap(True);label.set_line_wrap_mode(Pango.WrapMode.WORD_CHAR);label.set_lines(lines)
    else:label.set_single_line_mode(True)
    return label

def edited_markup(text):
    return '<span font_desc="Adwaita Sans '+str(S(13))+'px" alpha="50%">'+GLib.markup_escape_text(text)+'</span>'

def library_entry(title,preview,edited):
    # The title (two lines at most), a muted preview clamped to two lines, and when the note
    # changed: two type sizes, and each line its own label, so the clamps hold at any width.
    # Returns the box, the preview as shown and the label of the time (the library's clock
    # keeps it current).
    esc=GLib.markup_escape_text
    box=Gtk.Box(orientation=Gtk.Orientation.VERTICAL,spacing=0);box.set_hexpand(True)
    box.pack_start(library_label('<span weight="500">'+esc(title)+'</span>',2,Pango.EllipsizeMode.END),False,False,0)
    preview=preview_text(preview) if preview else ''
    if preview:
        box.pack_start(library_label('<span font_desc="Adwaita Sans '+str(S(13))+'px" alpha="70%">'+esc(preview)+'</span>',2,Pango.EllipsizeMode.END),False,False,0)
    when=None
    if edited:
        when=library_label(edited_markup(edited),1,Pango.EllipsizeMode.END);box.pack_start(when,False,False,0)
    return box,preview,when

ICON_CACHE={}
def icon_image(name,size=16):
    if (name,size) not in ICON_CACHE:
        ICON_CACHE[name,size]=GdkPixbuf.Pixbuf.new_from_file_at_scale(str(Path(__file__).resolve().parent/'icons'/(name+'.svg')),S(size),S(size),True)
    return Gtk.Image.new_from_pixbuf(ICON_CACHE[name,size])

def icon_button(name,tip,callback):
    # Centred, never stretched to its row or header: a 28px square like the kit's icon buttons.
    b=Gtk.Button();b.set_image(icon_image(name));b.set_tooltip_text(tip);b.set_valign(Gtk.Align.CENTER);b.connect('clicked',callback);return b

def ipc_json(what):
    try:return json.loads(subprocess.check_output(['hyprctl','-j',what],timeout=1))
    except (OSError,subprocess.SubprocessError,ValueError):return []

class Note(Gtk.ApplicationWindow):
    def __init__(self,app,name,new=False,here=False):
        # Read before the window exists: a note that cannot be read raises here, with nothing registered with the app.
        source,digest=app.store.read(name)
        super().__init__(application=app)
        self.app=app;self.name=name;self.here=here;self.timer=0;self.geometry_timer=0;self.placing=True;self.dirty=False;self.loading=True
        self.history=[];self.redo=[];self.edit_serial=0;self.delete_pending=False;self.deleted=False
        self.place_timer=0;self.scroll_timers=set()
        self.source,self.hash=source,digest
        self.set_title(window_title(name,self.source));self.set_default_size(S(330),S(300))
        self.get_style_context().add_class('goose-note')
        self.theme=app.store.meta.get(name,{}).get('theme','charcoal');self.apply_theme()
        self.set_decorated(False)
        box=Gtk.Box(orientation=Gtk.Orientation.VERTICAL);self.add(box)
        self.toolbar=Gtk.EventBox();self.toolbar.set_valign(Gtk.Align.START);self.toolbar.set_halign(Gtk.Align.FILL)
        head=Gtk.Box(spacing=10);self.toolbar.add(head)
        left=Gtk.Box(spacing=4);left.get_style_context().add_class('note-tools')
        right=Gtk.Box(spacing=4);right.get_style_context().add_class('note-tools')
        head.pack_start(left,False,False,0)
        head.pack_start(Gtk.Box(),True,True,0)
        head.pack_end(right,False,False,0)
        self.note_hover=False;self.pill_hover=False;self.blur_timer=0
        self.pill=Gtk.Window(type=Gtk.WindowType.POPUP)
        self.pill.set_transient_for(self)
        self.pill.set_accept_focus(False)
        self.pill.set_focus_on_map(False)
        self.pill.set_resizable(False)
        self.pill.set_type_hint(Gdk.WindowTypeHint.POPUP_MENU)
        visual=self.get_screen().get_rgba_visual()
        if visual:self.pill.set_visual(visual)
        self.pill.get_style_context().add_class('note-pill')
        self.pill.add(self.toolbar)
        self.pill.add_events(Gdk.EventMask.ENTER_NOTIFY_MASK|Gdk.EventMask.LEAVE_NOTIFY_MASK)
        self.pill.connect('enter-notify-event',self.hover_enter)
        self.pill.connect('leave-notify-event',self.hover_leave)
        self.toolbar.connect('enter-notify-event',lambda w,e:self.hover_enter(self.pill,e))
        self.toolbar.connect('leave-notify-event',lambda w,e:self.hover_leave(self.pill,e))
        self.toolbar.set_no_show_all(True)
        left.pack_start(icon_button('goose-plus-symbolic','New note · Super+Shift+N',lambda _:app.new()),False,False,0)
        self.mode=Gtk.ToggleButton(label='Edit');self.mode.set_tooltip_text('Edit Markdown · Ctrl+E');self.mode.connect('toggled',self.toggle);left.pack_start(self.mode,False,False,0)
        right.pack_start(icon_button('goose-list-checks-symbolic','All notes',lambda _:app.library()),False,False,0)
        self.colors=Gtk.MenuButton();self.colors.set_image(icon_image('goose-palette-symbolic'));self.colors.set_tooltip_text('Note color')
        # A chooser, not a context menu: wide enough that the check sits apart from the names.
        menu=Gtk.Menu();menu.get_style_context().add_class("goose-note-colors");menu.set_reserve_toggle_size(False);menu.set_size_request(S(160),-1)
        marks={}
        for theme in ['charcoal','ember','moss']:
            item=Gtk.MenuItem();row=Gtk.Box(spacing=S(12));row.pack_start(Gtk.Label(label=theme.title(),xalign=0),True,True,0)
            mark=Gtk.Label(label='✓');mark.get_style_context().add_class('current-mark');mark.set_no_show_all(True);row.pack_end(mark,False,False,0)
            item.add(row);marks[theme]=mark
            item.connect('activate',lambda _,t=theme:self.set_theme(t));menu.append(item)
        # Styling only: each time the menu opens, the check follows the note's colour.
        menu.connect('show',lambda *_:[mark.set_visible(theme==self.theme) for theme,mark in marks.items()])
        menu.show_all();self.colors.set_popup(menu);right.pack_start(self.colors,False,False,0)
        self.delete_button=icon_button('goose-trash-symbolic','Move note to Trash',lambda _:app.request_delete(self.name,parent=self))
        right.pack_start(self.delete_button,False,False,0)
        self.close_button=icon_button('goose-x-symbolic','Hide note · saved in Notes',self.hide_note)
        right.pack_start(self.close_button,False,False,0)
        head.show_all()
        self.hover_timer=0;self.click_timer=0;self.skip_preview_click=False
        self.add_events(Gdk.EventMask.ENTER_NOTIFY_MASK|Gdk.EventMask.LEAVE_NOTIFY_MASK)
        self.connect('enter-notify-event',self.hover_enter)
        self.connect('leave-notify-event',self.hover_leave)
        menu.connect('deactivate',lambda *_:self.hover_leave())
        self.stack=Gtk.Stack();box.pack_start(self.stack,True,True,0)
        self.editor=Gtk.TextView();self.editor.get_style_context().add_class('editor')
        self.preview=Gtk.TextView();self.preview.set_editable(False);self.preview.set_cursor_visible(False)
        for label,view in [('edit',self.editor),('preview',self.preview)]:
            view.add_events(Gdk.EventMask.ENTER_NOTIFY_MASK|Gdk.EventMask.LEAVE_NOTIFY_MASK)
            view.connect('enter-notify-event',self.hover_enter)
            view.connect('leave-notify-event',self.hover_leave)
            view.set_wrap_mode(Gtk.WrapMode.WORD_CHAR);view.set_left_margin(S(12));view.set_right_margin(S(12));view.set_top_margin(S(12));view.set_bottom_margin(S(12))
            scroll=Gtk.ScrolledWindow();scroll.set_policy(Gtk.PolicyType.NEVER,Gtk.PolicyType.AUTOMATIC);scroll.add(view);self.stack.add_named(scroll,label)
        self.status=Gtk.Label();self.status.set_no_show_all(True);self.status.set_line_wrap(True);self.status.set_xalign(0);self.status.get_style_context().add_class('status');box.pack_end(self.status,False,False,0)
        self.editor.get_buffer().set_text(self.source);self.editor.get_buffer().connect('changed',self.changed)
        self.preview.connect('button-press-event',self.preview_press)
        self.preview.connect('button-release-event',self.preview_click)
        self.connect('delete-event',lambda *_:self.hide_note())
        self.connect('focus-out-event',lambda *_:self.focus_out())
        self.connect('configure-event',self.configured)
        self.connect('key-press-event',self.key)
        self.loading=False;self.render();self.show_all();self.mode.set_active(new or not self.source);self.toggle()
        app.store.update(name,open=True)
        self.place_timer=GLib.timeout_add(180,self.place,0,new)
    def message(self,text):
        self.status.set_text(text);self.status.set_visible(bool(text))
        # Styling only: failures (nothing saved or moved) wear the error band.
        context=self.status.get_style_context()
        if text.startswith(('Save failed','Nothing was moved','The desktop did not')):context.add_class('error')
        else:context.remove_class('error')
    def hover_enter(self,widget=None,event=None):
        if self.deleted:return False
        if widget is self.pill:self.pill_hover=True
        else:self.note_hover=True
        if self.hover_timer:GLib.source_remove(self.hover_timer);self.hover_timer=0
        if not self.pill.get_visible():
            self.position_pill();self.toolbar.show();self.pill.show()
        return False
    def hover_leave(self,widget=None,event=None):
        if self.deleted:return False
        if event is not None and event.detail==Gdk.NotifyType.INFERIOR:return False
        if widget is self.pill:self.pill_hover=False
        else:self.note_hover=False
        if self.hover_timer:GLib.source_remove(self.hover_timer)
        self.hover_timer=GLib.timeout_add(400,self.check_hover);return False
    def position_pill(self):
        if self.deleted:return
        self.toolbar.set_size_request(max(S(260),self.get_allocated_width()-S(12)),-1)
        rect=Gdk.Rectangle();rect.x=self.get_allocated_width()//2;rect.y=0;rect.width=1;rect.height=1
        if not self.pill.get_realized():self.pill.realize()
        self.pill.get_window().move_to_rect(rect,Gdk.Gravity.NORTH,Gdk.Gravity.SOUTH,
            Gdk.AnchorHints.FLIP_Y|Gdk.AnchorHints.SLIDE_X|Gdk.AnchorHints.SLIDE_Y,0,-8)
    def check_hover(self):
        self.hover_timer=0
        if self.deleted:return False
        if self.colors.get_active() or self.note_hover or self.pill_hover:return False
        self.pill.hide();self.toolbar.hide();return False
    def text(self):
        b=self.editor.get_buffer();return b.get_text(b.get_start_iter(),b.get_end_iter(),True)
    def changed(self,*_):
        if self.loading or self.deleted:return
        self.edit_serial+=1
        self.history.append(self.source);self.history=self.history[-60:];self.redo=[]
        self.source=self.text();self.dirty=True
        if self.timer:GLib.source_remove(self.timer)
        self.timer=0 if self.delete_pending else GLib.timeout_add(450,self.save)
    def save(self):
        if self.timer:GLib.source_remove(self.timer);self.timer=0
        if self.deleted or self.delete_pending:return False
        if not self.dirty:return False
        try:
            old=self.name;self.name,self.hash,conflict=self.app.store.save(self.name,self.source,self.hash)
            if conflict:
                self.app.notes.pop(old,None);self.app.notes[self.name]=self
                self.app.store.update(old,open=False);self.app.store.update(self.name,open=True,theme=self.theme)
            self.dirty=False;self.refresh_title();self.message('External change preserved · draft saved as a new note' if conflict else '')
        except (OSError,ValueError,UnicodeError):self.message('Save failed — keep this note open; Ctrl+S to retry')
        return False
    def refresh_title(self):
        title=window_title(self.name,self.source)
        if title!=self.get_title():self.set_title(title)
    def window_key(self):return title_key(self.get_title())
    def render(self):render(self.preview.get_buffer(),self.source or '*Empty note — select Edit to write.*',ROOT)
    def keep_external_conflict(self):
        # A file-monitor/agent read must not turn a dirty user buffer into an
        # unexpected conflict-copy write. Leave explicit GUI saving available.
        if self.timer:GLib.source_remove(self.timer);self.timer=0
        self.message('Markdown changed on disk. Unsaved edits are kept here; finish editing before an agent update.')
    def apply_agent_text(self,text,hash,record_history=True,edits=None):
        """Refresh a clean live note without moving focus, its caret, or scroll.

        Keep existing undo history; one successful agent operation is one undo
        step. Precise task/append edits avoid replacing the whole GTK buffer.
        """
        if self.dirty:raise ValueError('Refusing to replace a dirty live draft')
        old=self.source
        if old==text:self.hash=hash;return
        if edits is None:
            start=0;end=min(len(old),len(text))
            while start<end and old[start]==text[start]:start+=1
            suffix=0
            while suffix<end-start and old[len(old)-suffix-1]==text[len(text)-suffix-1]:suffix+=1
            edits=[(start,len(old)-suffix-start,text[start:len(text)-suffix if suffix else len(text)])]
        buffer=self.editor.get_buffer()
        cursor=buffer.get_iter_at_mark(buffer.get_insert()).get_offset()
        anchor=buffer.get_iter_at_mark(buffer.get_selection_bound()).get_offset()
        def translated(position):
            moved=position
            for start,length,value in sorted(edits):
                if position>=start+length and (position>start or length):moved+=len(value)-length
                elif position>start:moved+=min(position-start,len(value))-(position-start)
            return max(0,min(len(text),moved))
        adjustments=[]
        for name in ('edit','preview'):
            scroll=self.stack.get_child_by_name(name)
            adjustments.append((scroll.get_vadjustment(),scroll.get_vadjustment().get_value()))
        if record_history:self.history.append(old);self.history=self.history[-60:];self.redo=[]
        self.loading=True;buffer.begin_user_action()
        try:
            for start,length,value in sorted(edits,reverse=True):
                buffer.delete(buffer.get_iter_at_offset(start),buffer.get_iter_at_offset(start+length))
                buffer.insert(buffer.get_iter_at_offset(start),value)
            buffer.select_range(buffer.get_iter_at_offset(translated(cursor)),buffer.get_iter_at_offset(translated(anchor)))
            self.source=text;self.hash=hash;self.edit_serial+=1;self.dirty=False
        finally:buffer.end_user_action();self.loading=False
        self.render();self.message('')
        # TextView lays out a changed buffer on the next main-loop iteration.
        serial=self.edit_serial
        source_id=[0]
        def restore_scroll():
            self.scroll_timers.discard(source_id[0])
            if self.deleted:return False
            if self.edit_serial==serial:
                for adjustment,value in adjustments:adjustment.set_value(min(value,max(0,adjustment.get_upper()-adjustment.get_page_size())))
            return False
        source_id[0]=GLib.idle_add(restore_scroll);self.scroll_timers.add(source_id[0])
    def toggle(self,*_):
        if self.deleted:return
        self.save()
        if self.dirty and not self.mode.get_active():
            self.mode.set_active(True);return
        self.mode.set_label('Save' if self.mode.get_active() else 'Edit')
        self.mode.set_tooltip_text('Save and preview · Ctrl+S / Ctrl+E' if self.mode.get_active() else 'Edit Markdown · Ctrl+E')
        if self.mode.get_active():self.stack.set_visible_child_name('edit');self.editor.set_cursor_visible(True);self.editor.grab_focus()
        else:self.skip_preview_click=False;self.render();self.stack.set_visible_child_name('preview')
    def apply_theme(self):
        for t in ['ember','moss']:self.get_style_context().remove_class(t)
        if self.theme in ['ember','moss']:self.get_style_context().add_class(self.theme)
    def set_theme(self,theme):self.theme=theme;self.apply_theme();self.app.store.update(self.name,theme=theme)
    def focus_out(self):
        if self.delete_pending or self.deleted:return False
        if self.blur_timer:GLib.source_remove(self.blur_timer)
        self.blur_timer=GLib.timeout_add(100,self.finish_outside_edit)
        return False
    def finish_outside_edit(self):
        self.blur_timer=0
        if self.delete_pending or self.deleted:return False
        if self.is_active() or self.colors.get_active():return False
        if self.pill.get_visible() and self.pill.get_window():
            device=Gdk.Display.get_default().get_default_seat().get_pointer()
            _,x,y,_=self.pill.get_window().get_device_position(device)
            if 0<=x<self.pill.get_allocated_width() and 0<=y<self.pill.get_allocated_height():return False
        self.save()
        if not self.dirty and self.mode.get_active():self.mode.set_active(False)
        self.app.checkpoint();return False
    def configured(self,*_):
        if self.deleted:return False
        if self.pill.get_visible():self.position_pill()
        if self.placing:return False
        if self.geometry_timer:GLib.source_remove(self.geometry_timer)
        self.geometry_timer=GLib.timeout_add(700,self.geometry_save)
        return False
    def geometry_save(self):self.geometry_timer=0;self.app.checkpoint();return False
    def hide_note(self,*_):
        if self.deleted:return True
        if self.delete_pending:
            dialog=self.app.delete_dialogs.get(self.name)
            if dialog:dialog.present()
            return True
        self.save()
        if self.dirty:return True
        # An empty note is not kept: closing it moves the file to Trash like a delete, with no question to answer.
        if self.app.trash_if_empty(self):return True
        self.app.checkpoint();self.app.store.update(self.name,open=False)
        self.app.notes.pop(self.name,None)
        self.cancel_timers()
        self.pill.destroy()
        self.destroy();return True
    def cancel_timers(self):
        for attribute in ('timer','geometry_timer','hover_timer','click_timer','blur_timer','place_timer'):
            source_id=getattr(self,attribute,0)
            if source_id:GLib.source_remove(source_id);setattr(self,attribute,0)
        for source_id in self.scroll_timers:GLib.source_remove(source_id)
        self.scroll_timers.clear()
    def dispose_after_delete(self):
        # The file has already moved. Never save/checkpoint from this path.
        self.deleted=True;self.delete_pending=False;self.cancel_timers();self.pill.destroy();self.destroy()
    def key(self,_,event):
        if self.delete_pending or self.deleted:return False
        if not event.state&Gdk.ModifierType.CONTROL_MASK:return False
        key=Gdk.keyval_name(event.keyval).lower()
        if key=='e':self.mode.set_active(not self.mode.get_active());return True
        if key=='s':
            self.save()
            if not self.dirty:self.mode.set_active(False)
            return True
        if key=='w':self.hide_note();return True
        if key=='z' and self.mode.get_active():
            redo=bool(event.state&Gdk.ModifierType.SHIFT_MASK);src=self.redo if redo else self.history;dst=self.history if redo else self.redo
            if src:
                dst.append(self.source);value=src.pop();self.loading=True;self.editor.get_buffer().set_text(value);self.loading=False;self.source=value;self.edit_serial+=1;self.dirty=True;self.save()
            return True
        return False
    def preview_press(self,view,event):
        if event.button==1 and event.type==Gdk.EventType._2BUTTON_PRESS:
            if self.click_timer:GLib.source_remove(self.click_timer);self.click_timer=0
            self.skip_preview_click=True
            self.mode.set_active(True);self.editor.grab_focus()
            return True
        return False
    def preview_click(self,view,event):
        if event.button!=1:return False
        if self.skip_preview_click:self.skip_preview_click=False;return True
        x,y=view.window_to_buffer_coords(Gtk.TextWindowType.WIDGET,int(event.x),int(event.y));found,it=view.get_iter_at_location(x,y)
        if not found:return False
        for tag in it.get_tags():
            target=getattr(tag,'target',None)
            if not target:continue
            if self.click_timer:GLib.source_remove(self.click_timer)
            delay=Gtk.Settings.get_default().get_property('gtk-double-click-time')+20
            self.click_timer=GLib.timeout_add(delay,self.activate_target,target)
            return True
        return False
    def activate_target(self,target):
        self.click_timer=0
        if self.delete_pending or self.deleted:return False
        if self.mode.get_active():return False
        kind,value=target
        if kind=='uri' and re.match(r'^(https?://|mailto:)',value):Gio.AppInfo.launch_default_for_uri(value,None)
        elif kind=='task':
            updated=toggle_task(self.source,value)
            if updated!=self.source:
                self.editor.get_buffer().set_text(updated);self.save();self.render()
        return False
    def bring_forward(self):
        # present() alone leaves the compositor's focus where it was on Wayland, so Hyprland is asked too. A minimized
        # window (on its hidden workspace) is left to the dock, which restores it: focusing it would show that workspace.
        self.present()
        client=next((c for c in ipc_json('clients') if title_key(c.get('title'))==self.window_key()),None)
        addr=client.get('address','') if client else ''
        if not re.fullmatch(r'0x[0-9a-fA-F]+',addr) or str((client.get('workspace') or {}).get('name','')).startswith('special:'):return
        try:subprocess.run(['hyprctl','repl','hl.dispatch(hl.dsp.focus({window="address:'+addr+'"}))'],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=2)
        except (OSError,subprocess.SubprocessError):pass
    def place(self,attempt,new):
        self.place_timer=0
        if self.deleted or self.app.notes.get(self.name) is not self:return False
        client=next((c for c in ipc_json('clients') if title_key(c.get('title'))==self.window_key()),None)
        if not client:
            if attempt<4:self.place_timer=GLib.timeout_add(150,self.place,attempt+1,new)
            else:self.placing=False
            return False
        addr=client.get('address','');monitors=ipc_json('monitors')
        if not re.fullmatch(r'0x[0-9a-fA-F]+',addr) or not monitors:self.placing=False;return False
        commands=place_commands(addr,client,monitors,self.app.store.meta.get(self.name,{}),len(self.app.notes),new,self.here)
        try:subprocess.run(['hyprctl','repl',';'.join(commands)],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=2)
        except (OSError,subprocess.SubprocessError):pass
        self.placing=False;return False

class Notes(Gtk.Application):
    def __init__(self):
        super().__init__(application_id=os.environ.get('GOOSE_NOTES_APP_ID','io.goose.Notes'),flags=Gio.ApplicationFlags.HANDLES_COMMAND_LINE)
        self.store=Store(ROOT,STATE);self.notes={};self.library_window=None;self.library_clock=0;self.monitor_timer=0
        self.delete_dialogs={};self.delete_dialog=None;self.delete_errors=[];self.last_delete_error=''
        self.agent_api=NotesApi(self)
    def do_startup(self):
        Gtk.Application.do_startup(self);self.hold()
        Gtk.Settings.get_default().set_property("gtk-cursor-blink",False)
        css=Gtk.CssProvider();css.load_from_data(CSS);Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(),css,Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
        self.monitor=Gio.File.new_for_path(str(ROOT)).monitor_directory(Gio.FileMonitorFlags.NONE,None);self.monitor.connect('changed',self.files_changed)
        # Before any window opens (restore included): empty notes left by a crash, a restart or another program.
        self.sweep_empty()
        GLibUnix.signal_add(GLib.PRIORITY_DEFAULT,signal.SIGTERM,self.stop)
    def do_command_line(self,command):
        args=command.get_arguments();action=args[1] if len(args)>1 else 'new'
        try:
            if action=='api':
                if not command.get_is_remote():
                    command.print_literal(encoded(error('offline','Notes is not running. Open Notes, then retry this request; no note windows were opened.'))+'\n');self.quit();return 0
                stream=command.get_stdin();chunks=[];size=0
                if stream is None:result=error('invalid_request','Send one JSON request on standard input')
                else:
                    while size<=MAX_REQUEST:
                        chunk=bytes(stream.read_bytes(min(65536,MAX_REQUEST+1-size),None).get_data())
                        if not chunk:break
                        chunks.append(chunk);size+=len(chunk)
                    if size>MAX_REQUEST:result=error('invalid_request','Request exceeds the 512 KiB input limit')
                    else:
                        try:request=json.loads(b''.join(chunks).decode('utf-8'));result=self.agent_api.handle(request)
                        except (ValueError,UnicodeError):result=error('invalid_request','Send one valid UTF-8 JSON object')
                command.print_literal(encoded(result)+'\n')
            elif action=='new':self.new()
            elif action=='list':self.library()
            elif action=='checkpoint':self.checkpoint()
            elif action=='status':
                def tooltips(widget):
                    values=[widget.get_tooltip_text()] if widget.get_tooltip_text() else []
                    for child in widget.get_children() if isinstance(widget,Gtk.Container) else []:values.extend(tooltips(child))
                    return values
                command.print_literal(json.dumps({'pid':os.getpid(),'notes':[{'name':name,'dirty':note.dirty,'editing':note.mode.get_active(),'tooltips':tooltips(note.toolbar)} for name,note in self.notes.items()],'overview_visible':bool(self.library_window and self.library_window.get_visible()),'pending_deletions':list(self.delete_dialogs)})+'\n')
            elif action=='outside' and len(args)==3 and re.fullmatch(r'0x[0-9a-fA-F]+',args[2]):
                title=next((c.get('title') for c in ipc_json('clients') if c.get('address')==args[2]),None)
                for note in list(self.notes.values()):
                    if title is not None and note.window_key()==title_key(title) and not note.colors.get_active() and not note.delete_pending and note.name not in self.delete_dialogs:
                        note.save()
                        if not note.dirty:note.mode.set_active(False)

            elif action=='restore':
                for name in self.store.names():
                    if self.store.meta.get(name,{}).get('open',False):self.open(name)
            elif action=='open':
                if len(args)!=3:return self.refuse(command,'usage: desktop-notes open NAME\n',2,True)
                self.open_here(args[2])
            else:return 2
        except (OSError,ValueError,UnicodeError) as e:
            return self.refuse(command,'Could not open notes: '+str(e)+'\n',1,action=='open')
        return 0
    def refuse(self,command,text,code,leave=False):
        """A request that opens nothing: why, on its standard error, and the exit status. With `leave`, an app that
        this request started has no window and nothing to wait for, so it quits and the command line ends with the status."""
        command.printerr_literal(text)
        if leave and not command.get_is_remote() and not self.notes:self.quit()
        return code
    def new(self):self.checkpoint();self.open(self.store.new(),True)
    def open(self,name,new=False):
        if name in self.notes:self.notes[name].present();return
        self.notes[name]=Note(self,name,new)
    def open_here(self,name):
        """desktop-notes open NAME (the dock's Notes browser): a note whose window is open is shown and focused where it
        is; any other opens on the workspace and monitor that have the focus, not where it was last saved, and takes
        the focus. NAME must be the plain file name of an existing note (ValueError, FileNotFoundError otherwise).
        A note that cannot be read (over the size limit, not UTF-8) is refused before any window exists: a half-built
        Note would stay attached to this long-running app with nothing on screen."""
        existing_note(self.store,name)
        if name in self.notes:self.notes[name].bring_forward();return
        try:self.store.read(name)
        except UnicodeError:raise ValueError('This note is not UTF-8 text')
        self.notes[name]=Note(self,name,here=True)
    def delete_error(self,text,parent=None,note=None,title='Could not move note to Trash'):
        self.last_delete_error=text
        if note is not None and not note.deleted:
            note.message(text);return
        dialog=Gtk.MessageDialog(transient_for=parent or self.library_window,modal=True,
            message_type=Gtk.MessageType.ERROR,buttons=Gtk.ButtonsType.CLOSE,text=title)
        dialog.format_secondary_text(text);self.delete_errors.append(dialog)
        def close_error(widget,*_):
            if widget in self.delete_errors:self.delete_errors.remove(widget)
            widget.destroy()
        dialog.connect('response',close_error);dialog.show_all()
    def refresh_failed_delete(self,name,note):
        # An external edit is visible after a failed confirmation; a live draft
        # always remains in the editor and never becomes an automatic save.
        if note is not None and not note.deleted:
            try:snapshot=self.store.api_snapshot(name)
            except (OSError,ValueError,UnicodeError):snapshot=None
            if snapshot and note.name==name:
                if note.dirty:note.keep_external_conflict()
                elif note.hash!=snapshot['digest'] or note.source!=snapshot['text']:
                    note.apply_agent_text(snapshot['text'],snapshot['digest'],record_history=False)
        if self.library_window:self.refresh_library()
    def request_delete(self,name,parent=None):
        existing=self.delete_dialogs.get(name)
        if existing:existing.present();return existing
        note=self.notes.get(name);parent=parent or note or self.library_window
        self.last_delete_error=''
        if note is not None:
            if note.dirty:note.save()
            if note.name!=name:
                self.delete_error('An external change was preserved and your draft is now a separate note. Review it before moving either note to Trash.',parent,note)
                if self.library_window:self.refresh_library()
                return None
            if note.dirty:
                self.delete_error('Save failed. Your edits remain in the editor; retry Ctrl+S before moving this note to Trash.',parent,note)
                return None
        try:snapshot=self.store.api_snapshot(name)
        except (OSError,ValueError,UnicodeError) as exc:
            self.delete_error('Nothing was moved. '+str(exc),parent,note);return None
        if note is not None and (note.hash!=snapshot['digest'] or note.source!=snapshot['text']):
            note.apply_agent_text(snapshot['text'],snapshot['digest'],record_history=False)
            self.delete_error('The Markdown note changed on disk. The latest text is shown; review it before moving it to Trash.',parent,note)
            if self.library_window:self.refresh_library()
            return None
        lines=snapshot['text'].strip().splitlines()
        title=(lines[0].lstrip('# ').strip() if lines else '') or 'Empty note'
        dialog=Gtk.MessageDialog(transient_for=parent,modal=True,message_type=Gtk.MessageType.QUESTION,
            buttons=Gtk.ButtonsType.NONE,text='Move “'+title[:180]+'” to Trash?')
        dialog.format_secondary_text('The Markdown note '+name+' will be moved to your system Trash. You can restore it from Trash.')
        dialog.note_name=name;dialog.note_title=title;dialog.delete_snapshot=snapshot
        dialog.delete_note=note;dialog.delete_serial=note.edit_serial if note else None
        dialog.cancel_button=dialog.add_button('Cancel',Gtk.ResponseType.CANCEL)
        dialog.confirm_button=dialog.add_button('Move to Trash',Gtk.ResponseType.ACCEPT)
        dialog.confirm_button.get_style_context().add_class('destructive-action')
        dialog.set_default_response(Gtk.ResponseType.CANCEL)
        if note is not None:
            note.delete_pending=True
            # Focus changes from a modal dialog must not save or switch the
            # editor to preview. Delayed checkbox/link activation is stopped.
            for attribute in ('timer','blur_timer','click_timer'):
                source_id=getattr(note,attribute,0)
                if source_id:GLib.source_remove(source_id);setattr(note,attribute,0)
        self.delete_dialogs[name]=dialog;self.delete_dialog=dialog
        dialog.connect('response',self.delete_response);dialog.show_all();return dialog
    def delete_response(self,dialog,response):
        name=dialog.note_name;note=dialog.delete_note;parent=dialog.get_transient_for()
        if self.delete_dialogs.get(name) is not dialog:return
        self.delete_dialogs.pop(name,None)
        if self.delete_dialog is dialog:self.delete_dialog=None
        try:
            if response!=Gtk.ResponseType.ACCEPT:return
            current=self.notes.get(name)
            changed=current is not note
            if note is not None:
                changed=changed or note.deleted or note.name!=name or note.dirty or note.edit_serial!=dialog.delete_serial or note.hash!=dialog.delete_snapshot['digest'] or note.source!=dialog.delete_snapshot['text']
            if changed:
                self.refresh_failed_delete(name,current)
                self.delete_error('This note changed while confirmation was open. Nothing was moved; review it and try again.',parent,current)
                return
            try:result=self.store.trash(name,dialog.delete_snapshot)
            except (OSError,ValueError,UnicodeError,GLib.Error) as exc:
                self.refresh_failed_delete(name,note)
                self.delete_error('Nothing was moved. '+str(exc),parent,note);return
            if not result.get('trashed'):
                self.delete_error('The desktop did not move this note to Trash. Nothing was removed from Notes.',parent,note);return
            if not self.forget_trashed(name,note):
                self.delete_error('The note is in Trash, but its saved window state could not be updated.',self.library_window,title='Note moved to Trash')
        finally:
            if note is not None and not note.deleted:note.delete_pending=False
            dialog.destroy()
    def forget_trashed(self,name,note):
        """Forget a note that is already in the system Trash: its window (note, or
        None when it is not open), its saved window state and its library row.

        Shared by the GUI confirmation and the agent API. Never saves, opens or
        focuses a window. Returns False when the window state could not be
        rewritten; the move itself has succeeded and the caller decides whether to
        say so (the API never opens an error dialog)."""
        # Remove the live identity before destruction: neither teardown,
        # directory monitors, nor checkpoints may recreate the trashed file.
        if note is not None:
            self.notes.pop(name,None);note.dispose_after_delete()
        self.store.meta.pop(name,None)
        try:atomic(self.store.state,json.dumps(self.store.meta,indent=2).encode());saved=True
        except (OSError,ValueError,UnicodeError):saved=False
        if self.library_window:self.refresh_library()
        return saved
    def trash_if_empty(self,note):
        """Closing an empty note (nothing but blank space, on screen and on disk) moves its file to the system Trash,
        where it can be restored, and forgets its window and window state as a delete does (forget_trashed). True
        when it did. A note with any text, unsaved edits, a pending delete, a file that changed or cannot be read,
        or a failed move is left alone (False) and its window closes as usual."""
        if note.dirty or note.delete_pending or note.deleted or note.source.strip():return False
        try:
            snapshot=self.store.api_snapshot(note.name)
            if snapshot['text'].strip() or not self.store.trash(note.name,snapshot).get('trashed'):return False
        except (OSError,ValueError,UnicodeError,GLib.Error):return False
        self.forget_trashed(note.name,note)
        return True
    def sweep_empty(self):
        """Move every empty note that has no window to the system Trash and forget its window state, so the lists
        show only notes with text. Runs when the app starts (before restore opens windows) and when the library is
        opened or refreshed; a note with a window or a pending delete confirmation is skipped (an empty new note
        stays until its window closes: trash_if_empty), as is any note that cannot be read or moved. Returns the
        names it moved."""
        swept=[]
        for name in self.store.names():
            if name in self.notes or name in self.delete_dialogs:continue
            try:
                snapshot=self.store.api_snapshot(name)
                if snapshot['text'].strip() or not self.store.trash(name,snapshot).get('trashed'):continue
            except (OSError,ValueError,UnicodeError,GLib.Error):continue
            swept.append(name);self.store.meta.pop(name,None)
        if swept:
            try:atomic(self.store.state,json.dumps(self.store.meta,indent=2).encode())
            except (OSError,ValueError,UnicodeError):pass
        return swept
    def checkpoint(self):
        clients=ipc_json('clients');monitors={m['id']:m for m in ipc_json('monitors')}
        for name,note in list(self.notes.items()):
            if note.delete_pending or note.deleted:continue
            note.save()
            if note.placing:continue
            c=next((c for c in clients if title_key(c.get('title'))==note.window_key()),None)
            if not c:continue
            m=monitors.get(c['monitor'])
            if m:self.store.update(note.name,x=c['at'][0]-m['x'],y=c['at'][1]-m['y'],width=c['size'][0],height=c['size'][1],monitor=m['name'],workspace=c['workspace']['id'])
    def files_changed(self,*_):
        if self.monitor_timer:GLib.source_remove(self.monitor_timer)
        self.monitor_timer=GLib.timeout_add(300,self.reload_files)
    def reload_files(self):
        self.monitor_timer=0
        for name,note in list(self.notes.items()):
            try:text,hash=self.store.read(name)
            except (OSError,ValueError,UnicodeError):continue
            if hash==note.hash:continue
            if note.dirty:note.keep_external_conflict();continue
            note.loading=True;note.source=text;note.hash=hash;note.editor.get_buffer().set_text(text);note.loading=False;note.history=[];note.redo=[];note.render();note.message('')
        if self.library_window:self.refresh_library()
        return False
    def library(self):
        self.sweep_empty()
        if self.library_window:
            self.refresh_library();self.library_window.present();self.library_search.grab_focus();return
        win=Gtk.ApplicationWindow(application=self);self.library_window=win;win.set_title('GoOSe Notes');win.set_default_size(S(480),S(460));win.get_style_context().add_class('goose-library')
        win.connect('destroy',self.library_closed)
        # "Edited 5 min ago" stays true while the library is open.
        self.library_clock=GLib.timeout_add_seconds(60,self.tick_library)
        win.connect('key-press-event',self.library_key)
        head=Gtk.HeaderBar(title='Notes');head.set_show_close_button(True);win.set_titlebar(head)
        head.pack_start(icon_button('goose-plus-symbolic','New note · Super+Shift+N',lambda _:self.new()))
        head.pack_end(icon_button('goose-folder-open-symbolic','Open Markdown folder',lambda _:Gio.AppInfo.launch_default_for_uri(ROOT.as_uri(),None)))
        head.pack_end(icon_button('goose-refresh-cw-symbolic','Refresh',lambda _:(self.sweep_empty(),self.refresh_library())))
        box=Gtk.Box(orientation=Gtk.Orientation.VERTICAL,spacing=8);win.add(box)
        search=Gtk.SearchEntry();self.library_search=search;search.set_placeholder_text('Search all notes…');search.set_margin_start(S(12));search.set_margin_end(S(12));search.set_margin_top(S(8))
        box.pack_start(search,False,False,0)
        scroll=Gtk.ScrolledWindow();box.pack_start(scroll,True,True,0);rows=Gtk.ListBox();self.library_rows=rows;scroll.add(rows)
        rows.set_filter_func(lambda row:not search.get_text().strip() or search.get_text().strip().casefold() in row.search_text)
        search.connect('search-changed',lambda *_:rows.invalidate_filter())
        search.connect('activate',self.activate_library_match)
        rows.connect('row-activated',lambda _,row:self.open(row.note_name) if row.note_name else None)
        self.library_empty=self.library_empty_state();self.library_empty_shown=False
        self.refresh_library()
        win.show_all();win.present();search.grab_focus()
    def refresh_library(self):
        if not self.library_window:return
        rows=self.library_rows
        selected=rows.get_selected_row();selected_name=selected.note_name if selected else None
        for row in rows.get_children():rows.remove(row)
        for name in self.store.names():
            try:text,_=self.store.read(name)
            except (OSError,ValueError,UnicodeError):continue
            row=Gtk.ListBoxRow();row.note_name=name;row.search_text=(name+'\n'+text).casefold()
            contents=Gtk.Box(spacing=12);row.add(contents)
            lines=text.strip().splitlines();title=note_title(lines)
            preview=note_preview(lines)
            try:row.edited_at=self.store.path(name).stat().st_mtime
            except (OSError,ValueError):row.edited_at=None
            edited=edited_text(row.edited_at) if row.edited_at else ''
            entry,shown,row.edited_label=library_entry(title,preview,edited)
            # The file name (searchable too) stays at hand without a line of its own.
            entry.set_tooltip_text(name)
            row.get_accessible().set_name(title);row.get_accessible().set_description(', '.join(part for part in (shown,edited,name) if part))
            contents.pack_start(entry,True,True,0)
            contents.pack_end(icon_button('goose-arrow-up-right-symbolic','Open note',lambda _,n=name:self.open(n)),False,False,0)
            row.delete_button=icon_button('goose-trash-symbolic','Move note to Trash',lambda _,n=name:self.request_delete(n,parent=self.library_window))
            contents.pack_end(row.delete_button,False,False,0);rows.add(row)
            if name==selected_name:rows.select_row(row)
        # No notes at all: the list's placeholder is the empty state (a search that matches
        # nothing still shows an empty list, as before).
        empty=not rows.get_children()
        if empty!=self.library_empty_shown:
            rows.set_placeholder(self.library_empty if empty else None);self.library_empty_shown=empty
        rows.show_all();rows.invalidate_filter()
    def tick_library(self):
        if not self.library_window:
            self.library_clock=0;return False
        now=time.time()
        for row in self.library_rows.get_children():
            label=getattr(row,'edited_label',None)
            if label and row.edited_at:label.set_markup(edited_markup(edited_text(row.edited_at,now)))
        return True
    def library_closed(self,*_):
        if getattr(self,'library_clock',0):GLib.source_remove(self.library_clock)
        self.library_clock=0;self.library_window=None
    def library_empty_state(self):
        # The kit's GooseEmptyState: an icon in a soft disc, a title, a muted line and the
        # action that fills the list.
        box=Gtk.Box(orientation=Gtk.Orientation.VERTICAL,spacing=S(4));box.get_style_context().add_class('library-empty')
        box.set_halign(Gtk.Align.CENTER);box.set_valign(Gtk.Align.CENTER);box.set_margin_bottom(S(24))
        disc=Gtk.Box();disc.set_halign(Gtk.Align.CENTER);disc.get_style_context().add_class('empty-disc')
        icon=icon_image('goose-notebook-pen-symbolic',24);icon.set_hexpand(True);disc.add(icon);box.add(disc)
        for text,kind in (('No notes yet','empty-title'),('Start one here or with Super+Shift+N.','empty-body')):
            label=Gtk.Label(label=text);label.set_line_wrap(True);label.set_justify(Gtk.Justification.CENTER);label.set_max_width_chars(40)
            label.get_style_context().add_class(kind);box.add(label)
        button=Gtk.Button(label='New note');button.set_halign(Gtk.Align.CENTER);button.get_style_context().add_class('empty-action')
        button.connect('clicked',lambda _:self.new());box.add(button);self.library_empty_button=button
        box.get_accessible().set_name('No notes yet')
        box.show_all();return box
    def activate_library_match(self,*_):
        row=next((r for r in self.library_rows.get_children() if r.get_child_visible() and r.note_name),None)
        if row:self.open(row.note_name)
    def library_key(self,win,event):
        key=Gdk.keyval_name(event.keyval).lower()
        if key=='escape':win.destroy();return True
        if event.state&Gdk.ModifierType.CONTROL_MASK and key=='f':self.library_search.grab_focus();return True
        if event.state&Gdk.ModifierType.CONTROL_MASK and key=='n':self.new();return True
        return False
    def stop(self):self.checkpoint();self.quit();return False
    def do_shutdown(self):self.checkpoint();Gtk.Application.do_shutdown(self)

def api_owner_running():
    """An agent request must not start a second UI or a held background app."""
    try:
        bus=Gio.bus_get_sync(Gio.BusType.SESSION,None)
        result=bus.call_sync('org.freedesktop.DBus','/org/freedesktop/DBus','org.freedesktop.DBus','NameHasOwner',
            GLib.Variant('(s)',(os.environ.get('GOOSE_NOTES_APP_ID','io.goose.Notes'),)),GLib.VariantType('(b)'),Gio.DBusCallFlags.NONE,1500,None)
        return result.unpack()[0]
    except GLib.Error:return False

if __name__=='__main__':
    if len(sys.argv)>1 and sys.argv[1]=='api' and not api_owner_running():
        print(encoded(error('offline','Notes is not running. Open Notes, then retry this request; no note windows were opened.')));sys.exit(0)
    sys.exit(Notes().run(sys.argv))
