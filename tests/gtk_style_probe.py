#!/usr/bin/python3 -I
"""Subprocess half of tests/test_gtk_styles.py: GTK 3 on a Broadway display the test started for itself (no window is shown on
any real display). argv[1] is a JSON spec; the result is JSON on stdout.

modes
  base      {'mode': 'base'}                       computed colours of a bare Gtk.Dialog (what the base theme gives)
  notes     {'mode': 'notes', 'notes_dir', 'sheets': [css paths at USER priority], 'bump': n}
            computed style of every widget and of the frame node of GoOSe Notes' real Move to Trash and error dialogs,
            built the way app.py builds them (Notes' own CSS at APPLICATION priority, plus n)
  popover   {'mode': 'popover', 'sheets': [...]}    a dialog with an open GtkMenuButton popover: node tree and colours
  thunar    {'mode': 'thunar', 'sheets': [...]}     computed colours of a window.thunar and of a plain window
  dialog    {'mode': 'dialog', 'sheets': [...]}     computed colours of title bar and body of dialogs, header bar or not
  window    {'mode': 'window', 'sheets': [...], 'window_classes': [...], 'kind': 'app'|'popup'|'dialog'}
            computed colours of every widget (and the internal CSS nodes) of one window holding one of everything; 'app' is a
            GtkApplicationWindow with a header bar and the given extra style classes (thunar, goose-note, ...), 'popup' a
            Gtk.Window(type=POPUP) like the one GTK draws a menu in, 'dialog' a Gtk.Dialog; plus the tooltip node's colours
"""
import json
import os
import sys
import types

import gi
gi.require_version('Gtk', '3.0')
gi.require_version('Gdk', '3.0')
from gi.repository import Gdk, GLib, Gtk  # noqa: E402

spec = json.loads(sys.argv[1])
mode = spec['mode']
# Computed values are read at once, so no style change may still be animating (the sheet's buttons transition).
Gtk.Settings.get_default().set_property('gtk-enable-animations', False)


def pump(ms=400):
    end = GLib.get_monotonic_time() + ms * 1000
    while GLib.get_monotonic_time() < end:
        while Gtk.events_pending():
            Gtk.main_iteration()
        GLib.usleep(10000)


def load(sheets, priority=Gtk.STYLE_PROVIDER_PRIORITY_USER):
    for path in sheets:
        provider = Gtk.CssProvider()
        provider.load_from_path(path)
        Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), provider, priority)


def rgb(c):
    return [round(c.red * 255), round(c.green * 255), round(c.blue * 255), round(c.alpha, 3)]


STATES = {'normal': Gtk.StateFlags.NORMAL, 'hover': Gtk.StateFlags.PRELIGHT, 'active': Gtk.StateFlags.ACTIVE,
          'focus': Gtk.StateFlags.FOCUSED, 'disabled': Gtk.StateFlags.INSENSITIVE, 'checked': Gtk.StateFlags.CHECKED,
          'selected': Gtk.StateFlags.SELECTED}


def computed(ctx, states=('normal',)):
    out = {}
    for name in states:
        st = Gtk.StateFlags.NORMAL
        for part in name.split('+'):
            st |= ctx.get_state() if part == 'own' else STATES[part]
        item = {}
        # An outline is drawn only while the widget has the focus (every other state sets outline-style none), so its
        # colour is compared there only.
        for prop in ('background-color', 'color', 'border-color') + (('outline-color',) if name == 'focus' else ()):
            item[prop] = rgb(ctx.get_property(prop, st))
        for prop in ('padding', 'margin', 'border-width'):
            b = ctx.get_property(prop, st)
            item[prop] = [b.top, b.right, b.bottom, b.left]
        for prop in ('min-width', 'min-height', 'border-radius', 'outline-offset'):
            item[prop] = ctx.get_property(prop, st)
        font = ctx.get_property('font', st)
        item['font'] = [font.get_family(), font.get_size(), int(font.get_weight())]
        out[name] = item
    return out


def tree(widget, depth=0, acc=None):
    acc = [] if acc is None else acc
    acc.append((depth, widget))
    if isinstance(widget, Gtk.Container):
        for child in widget.get_children():
            tree(child, depth + 1, acc)
    return acc


def gallery(box):
    """One of everything a dialog holds: fields, toggles, sliders, a notebook of lists and banners, a menu button."""
    nb = Gtk.Notebook()
    box.pack_start(nb, True, True, 0)
    g = Gtk.Grid(column_spacing=12, row_spacing=8, margin=12)
    cb = Gtk.ComboBoxText()
    for text in ('Alpha', 'Beta'):
        cb.append_text(text)
    cb.set_active(0)
    bad = Gtk.Entry(text='bad/name')
    bad.get_style_context().add_class('error')
    ra = Gtk.RadioButton(label='Radio A')
    rb = Gtk.RadioButton.new_with_label_from_widget(ra, 'Radio B')
    sw = Gtk.Switch()
    sw.set_active(True)
    scale = Gtk.Scale.new_with_range(Gtk.Orientation.HORIZONTAL, 0, 100, 1)
    pb = Gtk.ProgressBar()
    pb.set_fraction(0.4)
    lv = Gtk.LevelBar.new_for_interval(0, 10)
    lv.set_value(6)
    frame = Gtk.Frame(label='Frame')
    frame.add(Gtk.Label(label='Inside'))
    dim = Gtk.Label(label='Muted')
    dim.get_style_context().add_class('dim-label')
    for row, w in enumerate((Gtk.Entry(text='Entry'), bad, Gtk.SpinButton.new_with_range(0, 9, 1), cb, Gtk.CheckButton(label='Check'),
                             ra, rb, sw, scale, pb, lv, frame, dim, Gtk.LinkButton.new_with_label('https://example.org', 'Link'))):
        g.attach(w, 0, row, 1, 1)
    nb.append_page(g, Gtk.Label(label='General'))
    v = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8, margin=12)
    store = Gtk.ListStore(str, str)
    for i in range(4):
        store.append(('Row %d' % i, 'Value'))
    tv = Gtk.TreeView(model=store)
    for i, title in enumerate(('Name', 'Value')):
        tv.append_column(Gtk.TreeViewColumn(title, Gtk.CellRendererText(), text=i))
    tv.get_selection().select_path(Gtk.TreePath.new_from_string('1'))
    scroll = Gtk.ScrolledWindow()
    scroll.set_shadow_type(Gtk.ShadowType.IN)
    scroll.add(tv)
    scroll.set_size_request(-1, 90)
    v.pack_start(scroll, True, True, 0)
    text = Gtk.TextView()
    text.get_buffer().set_text('Some text')
    v.pack_start(text, False, True, 0)
    expander = Gtk.Expander(label='Expander')
    expander.add(Gtk.Label(label='Hidden'))
    v.pack_start(expander, False, True, 0)
    rows = Gtk.ListBox()
    for i in range(2):
        rows.add(Gtk.Label(label='List row %d' % i, xalign=0))
    v.pack_start(rows, False, True, 0)
    nb.append_page(v, Gtk.Label(label='Lists'))
    b = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8, margin=12)
    for kind in (Gtk.MessageType.INFO, Gtk.MessageType.WARNING, Gtk.MessageType.ERROR):
        bar = Gtk.InfoBar(message_type=kind)
        bar.get_content_area().add(Gtk.Label(label='A banner'))
        bar.add_button('Action', 1)
        bar.set_show_close_button(True)
        b.pack_start(bar, False, True, 0)
    flat = Gtk.Button(label='Flat')
    flat.get_style_context().add_class('flat')
    b.pack_start(flat, False, True, 0)
    b.pack_start(Gtk.MenuButton(label='Menu button'), False, True, 0)
    nb.append_page(b, Gtk.Label(label='Banners'))


if mode == 'base':
    d = Gtk.Dialog()
    ctx = d.get_style_context()
    print(json.dumps({'background': rgb(ctx.get_background_color(Gtk.StateFlags.NORMAL)),
                      'color': rgb(ctx.get_color(Gtk.StateFlags.NORMAL))}))

def import_notes(notes_dir):
    """GoOSe Notes' app.py (never run), with a stub where markdown_it is missing: only its CSS and classes are used here."""
    sys.path.insert(0, notes_dir)
    try:
        import markdown_it  # noqa: F401
    except ImportError:  # the live Notes runs from a venv that has it; a stub is enough to build its windows and dialogs
        stub = types.ModuleType('markdown_it')

        class MarkdownIt:
            def __init__(self, *a, **k):
                pass

            def enable(self, *a):
                return self
        stub.MarkdownIt = MarkdownIt
        sys.modules['markdown_it'] = stub
    import app as notes
    return notes


if mode == 'notes':
    notes = import_notes(spec['notes_dir'])
    provider = Gtk.CssProvider()
    provider.load_from_data(notes.CSS)
    Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), provider,
                                             Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION + spec.get('bump', 0))
    load(spec['sheets'])
    lib = Gtk.Window(title='Library')
    stub_self = types.SimpleNamespace(
        notes={}, delete_dialogs={}, delete_dialog=None, delete_errors=[], last_delete_error='', library_window=lib,
        delete_response=lambda *a: None,
        store=types.SimpleNamespace(api_snapshot=lambda n: {'text': '# Shopping list\n- milk', 'digest': 'x'}))
    result = {}
    dialogs = {'delete': notes.Notes.request_delete(stub_self, 'shopping-list-1a2b3c.md', lib)}
    notes.Notes.delete_error(stub_self, 'Nothing was moved. The note file is not readable.', lib, None)
    dialogs['error'] = stub_self.delete_errors[0]
    for key, dialog in dialogs.items():
        pump(600)
        nodes = {}
        for index, (depth, widget) in enumerate(tree(dialog)):
            states = ('normal', 'hover', 'active', 'focus', 'disabled') if isinstance(widget, Gtk.Button) else ('normal',)
            nodes['%02d %s %s' % (index, type(widget).__name__, ' '.join(sorted(widget.get_style_context().list_classes())))] = computed(
                widget.get_style_context(), states)
        # the dialog's frame node (client-side decoration), which no widget stands for
        path = dialog.get_style_context().get_path().copy()
        index = path.append_type(Gtk.Widget)
        path.iter_set_object_name(index, 'decoration')
        ctx = Gtk.StyleContext()
        ctx.set_path(path)
        ctx.set_screen(Gdk.Screen.get_default())
        nodes['decoration'] = computed(ctx)
        # the default-decoration title bar and its window button: internal nodes no widget of the tree stands for
        bar = dialog.get_style_context().get_path().copy()
        index = bar.append_type(Gtk.HeaderBar)
        for name in ('titlebar', 'default-decoration'):
            bar.iter_add_class(index, name)
        ctx = Gtk.StyleContext()
        ctx.set_path(bar)
        ctx.set_screen(Gdk.Screen.get_default())
        nodes['titlebar'] = computed(ctx)
        close = bar.copy()
        index = close.append_type(Gtk.Button)
        for name in ('titlebutton', 'close'):
            close.iter_add_class(index, name)
        ctx = Gtk.StyleContext()
        ctx.set_path(close)
        ctx.set_screen(Gdk.Screen.get_default())
        nodes['titlebar close button'] = computed(ctx, ('normal', 'hover'))
        result[key] = nodes
    print(json.dumps(result))

elif mode == 'popover':
    load(spec['sheets'])
    d = Gtk.Dialog(title='Popover')
    box = d.get_content_area()
    button = Gtk.MenuButton(label='Menu')
    popover = Gtk.Popover()
    inner = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6, margin=10)
    entry = Gtk.Entry(text='entry')
    item = Gtk.ModelButton(text='Model button')
    regular = Gtk.Button(label='Button')
    check = Gtk.CheckButton(label='check')
    for w in (Gtk.Label(label='Popover content'), entry, check, regular, item):
        inner.add(w)
    inner.show_all()
    popover.add(inner)
    button.set_popover(popover)
    box.add(button)
    d.show_all()
    pump(500)
    popover.popup()
    pump(600)
    nodes = d.get_style_context().to_string(Gtk.StyleContextPrintFlags.RECURSE)
    st = Gtk.StateFlags.NORMAL
    print(json.dumps({
        'nodes': nodes,
        'popover': rgb(popover.get_style_context().get_background_color(st)),
        'popover_color': rgb(popover.get_style_context().get_color(st)),
        'entry': rgb(entry.get_style_context().get_background_color(st)),
        'button': rgb(regular.get_style_context().get_background_color(st)),
        'model': computed(item.get_style_context())['normal']['min-height'],
    }))

elif mode == 'thunar':
    load(spec['sheets'])
    out = {}
    for name, classes in (('thunar', ('thunar', 'background')), ('plain', ('background',))):
        w = Gtk.Window()
        for c in classes:
            w.get_style_context().add_class(c)
        w.show_all()
        pump(200)
        ctx = w.get_style_context()
        out[name] = computed(ctx)['normal']
        for child_name, child in (('entry', Gtk.Entry()), ('button', Gtk.Button(label='x')), ('label', Gtk.Label(label='x'))):
            w.add(child)
            child.show()
            out[name + ' ' + child_name] = computed(child.get_style_context())['normal']
            w.remove(child)
    print(json.dumps(out))

elif mode == 'dialog':
    load(spec['sheets'])
    out = {}
    for name, header in (('plain', False), ('headerbar', True)):
        d = Gtk.Dialog(title='Dialog', use_header_bar=header)
        gallery(d.get_content_area())
        d.add_button('Cancel', Gtk.ResponseType.CANCEL)
        d.add_button('OK', Gtk.ResponseType.OK).get_style_context().add_class('suggested-action')
        d.show_all()
        pump(500)
        nodes = {}
        for index, (depth, widget) in enumerate(tree(d)):
            nodes['%02d %s %s' % (index, type(widget).__name__, ' '.join(sorted(widget.get_style_context().list_classes())))] = computed(
                widget.get_style_context())
        out[name] = {'nodes': nodes, 'tree': d.get_style_context().to_string(Gtk.StyleContextPrintFlags.RECURSE)}
    # an application window with its own header bar is not a dialog
    w = Gtk.Window(title='App')
    bar = Gtk.HeaderBar(title='App', show_close_button=True)
    bar.pack_start(Gtk.Button(label='Back'))
    w.set_titlebar(bar)
    w.add(Gtk.Label(label='App'))
    w.show_all()
    pump(400)
    out['app window'] = {'nodes': {'%02d %s %s' % (i, type(x).__name__, ' '.join(sorted(x.get_style_context().list_classes()))): computed(
        x.get_style_context()) for i, (_, x) in enumerate(tree(w))}}
    print(json.dumps(out))


def node(widget, *names, classes=()):
    """A style context for an internal CSS node below a widget (tab, slider, trough ...) that no widget stands for."""
    path = widget.get_style_context().get_path().copy()
    for name in names:
        index = path.append_type(Gtk.Widget)
        path.iter_set_object_name(index, name)
    for c in classes:
        path.iter_add_class(path.length() - 1, c)
    ctx = Gtk.StyleContext()
    ctx.set_path(path)
    ctx.set_screen(Gdk.Screen.get_default())
    return ctx


menu_items = {}


def window_widgets():
    """One of everything an application window holds; returns (container, {name: widget or (widget, node names...)})."""
    named = {}
    grid = Gtk.Grid(column_spacing=12, row_spacing=8, margin=12)

    def add(name, widget, row, col=0):
        grid.attach(widget, col, row, 1, 1)
        named[name] = widget
        return widget
    row = 0
    bar = Gtk.MenuBar()
    top = Gtk.MenuItem(label='File')
    menu = Gtk.Menu()
    menu.append(Gtk.MenuItem(label='Open'))
    off = Gtk.MenuItem(label='Disabled')
    off.set_sensitive(False)
    menu.append(off)
    menu.append(Gtk.SeparatorMenuItem())
    checked = Gtk.CheckMenuItem(label='Word wrap')
    checked.set_active(True)
    menu.append(checked)
    radio = Gtk.RadioMenuItem(label='Spaces')
    radio.set_active(True)
    menu.append(radio)
    menu.show_all()
    top.set_submenu(menu)
    bar.append(top)
    named['menubar'] = bar
    menu_items.update({'menu': menu, 'menu disabled item': off, 'menu check item': checked, 'menu radio item': radio,
                       'menu separator item': menu.get_children()[2]})
    named['menubar item'] = top
    tb = Gtk.Toolbar()
    tool = Gtk.ToolButton(icon_name='document-new-symbolic')
    tb.insert(tool, -1)
    named['toolbar'] = tb
    named['toolbar button'] = tool.get_child()
    box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
    box.pack_start(bar, False, True, 0)
    box.pack_start(tb, False, True, 0)
    box.pack_start(grid, True, True, 0)
    add('entry', Gtk.Entry(text='Entry'), row); row += 1
    bad = Gtk.Entry(text='bad')
    bad.get_style_context().add_class('error')
    add('entry error', bad, row); row += 1
    dis = Gtk.Entry(text='off')
    dis.set_sensitive(False)
    add('entry disabled', dis, row); row += 1
    add('search entry', Gtk.SearchEntry(), row); row += 1
    add('spin button', Gtk.SpinButton.new_with_range(0, 9, 1), row); row += 1
    add('button', Gtk.Button(label='Button'), row); row += 1
    for cls in ('suggested-action', 'destructive-action', 'flat'):
        b = Gtk.Button(label=cls)
        b.get_style_context().add_class(cls)
        add('button ' + cls, b, row); row += 1
    off = Gtk.Button(label='off')
    off.set_sensitive(False)
    add('button disabled', off, row); row += 1
    tg = Gtk.ToggleButton(label='on')
    tg.set_active(True)
    add('toggle checked', tg, row); row += 1
    cb = Gtk.CheckButton(label='c')
    cb.set_active(True)
    add('check checked', cb, row); row += 1
    add('check', Gtk.CheckButton(label='c'), row); row += 1
    ra = Gtk.RadioButton(label='r')
    add('radio', ra, row); row += 1
    rb = Gtk.RadioButton.new_with_label_from_widget(ra, 'r')
    rb.set_active(True)
    add('radio checked', rb, row); row += 1
    sw = Gtk.Switch()
    sw.set_active(True)
    add('switch checked', sw, row); row += 1
    add('switch', Gtk.Switch(), row); row += 1
    sc = Gtk.Scale.new_with_range(Gtk.Orientation.HORIZONTAL, 0, 100, 1)
    sc.set_value(40)
    sc.set_size_request(120, -1)
    add('scale', sc, row); row += 1
    pb = Gtk.ProgressBar()
    pb.set_fraction(0.4)
    add('progress bar', pb, row); row += 1
    lv = Gtk.LevelBar.new_for_interval(0, 10)
    lv.set_value(6)
    add('level bar', lv, row); row += 1
    add('link button', Gtk.LinkButton.new_with_label('https://example.org', 'link'), row); row += 1
    dim = Gtk.Label(label='dim')
    dim.get_style_context().add_class('dim-label')
    add('dim label', dim, row); row += 1
    add('label', Gtk.Label(label='label'), row); row += 1
    add('separator', Gtk.Separator(), row); row += 1
    nb = Gtk.Notebook()
    nb.append_page(Gtk.Label(label='one'), Gtk.Label(label='One'))
    nb.append_page(Gtk.Label(label='two'), Gtk.Label(label='Two'))
    add('notebook', nb, row); row += 1
    store = Gtk.ListStore(str)
    for i in range(3):
        store.append(('Row %d' % i,))
    tv = Gtk.TreeView(model=store)
    tv.append_column(Gtk.TreeViewColumn('Name', Gtk.CellRendererText(), text=0))
    tv.get_selection().select_path(Gtk.TreePath.new_from_string('1'))
    scroll = Gtk.ScrolledWindow()
    scroll.set_shadow_type(Gtk.ShadowType.IN)
    scroll.add(tv)
    scroll.set_size_request(-1, 90)
    add('tree view', scroll, row); row += 1
    named['tree view widget'] = tv
    txt = Gtk.TextView()
    txt.get_buffer().set_text('text')
    add('text view', txt, row); row += 1
    lb = Gtk.ListBox()
    for i in range(2):
        lb.add(Gtk.Label(label='List row %d' % i, xalign=0))
    lb.select_row(lb.get_row_at_index(1))
    add('list box', lb, row); row += 1
    named['list row selected'] = lb.get_row_at_index(1)
    side = Gtk.ListBox()
    side.get_style_context().add_class('sidebar')
    side.add(Gtk.Label(label='Sidebar row', xalign=0))
    side.select_row(side.get_row_at_index(0))
    add('sidebar', side, row); row += 1
    named['sidebar row selected'] = side.get_row_at_index(0)
    for kind, name in ((Gtk.MessageType.INFO, 'infobar'), (Gtk.MessageType.WARNING, 'infobar warning'), (Gtk.MessageType.ERROR, 'infobar error')):
        ib = Gtk.InfoBar(message_type=kind)
        ib.get_content_area().add(Gtk.Label(label='banner'))
        add(name, ib, row); row += 1
    add('status bar', Gtk.Statusbar(), row); row += 1
    add('action bar', Gtk.ActionBar(), row); row += 1
    return box, named


def window_report(widgets):
    """Computed colours of each widget at its own state (and the buttons and entries at every state), and of the notebook tab nodes."""
    rep = {}
    for name, w in widgets.items():
        if isinstance(w, (Gtk.Button, Gtk.Entry)) and not isinstance(w, (Gtk.CheckButton, Gtk.RadioButton)):
            states = ('normal', 'hover', 'active', 'focus', 'disabled')
        elif isinstance(w, (Gtk.CheckButton, Gtk.RadioButton)):
            rep[name + ' indicator'] = computed(node(w, 'check' if isinstance(w, Gtk.CheckButton) and not isinstance(w, Gtk.RadioButton) else 'radio'),
                                                ('normal', 'hover', 'checked', 'checked+hover', 'disabled'))
            continue
        elif isinstance(w, Gtk.Switch):
            states = ('own', 'own+hover')
        elif name == 'tree view widget':
            states = ('normal', 'selected')
        else:
            states = ('own',)
        rep[name] = computed(w.get_style_context(), states)
    nb = widgets['notebook']
    rep['notebook header'] = computed(node(nb, 'header', classes=('top',)))
    rep['notebook tab'] = computed(node(nb, 'header', 'tabs', 'tab', classes=()), ('normal', 'hover', 'checked'))
    return rep


if mode == 'window':
    kind = spec.get('kind', 'app')
    if spec.get('notes_dir'):
        # GoOSe Notes' own CSS, at application priority, as the real program loads it
        provider = Gtk.CssProvider()
        provider.load_from_data(import_notes(spec['notes_dir']).CSS)
        Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
    load(spec['sheets'])
    content, widgets = window_widgets()
    if kind == 'popup':
        win = Gtk.Window(type=Gtk.WindowType.POPUP)
        for c in spec.get('window_classes', []):
            win.get_style_context().add_class(c)
        win.add(content)
    elif kind == 'dialog':
        win = Gtk.Dialog(title='Dialog')
        win.get_content_area().add(content)
    elif kind == 'messagedialog':
        win = Gtk.MessageDialog(text='Message', secondary_text='Secondary')
        win.get_content_area().add(content)
    else:
        win = Gtk.ApplicationWindow()
        bar = Gtk.HeaderBar(title='Title', subtitle='Sub', show_close_button=True)
        bar.pack_start(Gtk.Button(label='Bar button'))
        win.set_titlebar(bar)
        widgets['headerbar'] = bar
        widgets['headerbar button'] = bar.get_children()[0]
        for c in spec.get('window_classes', []):
            win.get_style_context().add_class(c)
        win.add(content)
    widgets['window'] = win
    win.show_all()
    pump(500)
    rep = window_report(widgets)
    if kind == 'app':
        # The menu bar's menu, popped up: GTK 3 hangs a menu below its attach widget in the CSS tree, so the application window is
        # one of its ancestors. Its toplevel (a popup window), items, check, radio and separator must be left to the menu sheet.
        menu = menu_items['menu']
        menu.popup(None, None, None, None, 1, Gtk.get_current_event_time())
        pump(500)
        menu_report = {'menu popup window': computed(menu.get_toplevel().get_style_context()),
                       'menu': computed(menu.get_style_context()),
                       'menu separator': computed(menu_items['menu separator item'].get_style_context()),
                       'menu disabled label': computed(menu_items['menu disabled item'].get_child().get_style_context(), ('normal', 'disabled'))}
        for key, cls in (('menu check item', 'check'), ('menu radio item', 'radio')):
            menu_report[key + ' indicator'] = computed(node(menu_items[key], cls), ('normal', 'checked', 'hover'))
            menu_report[key] = computed(menu_items[key].get_style_context(), ('normal', 'hover'))
        rep['menu popup'] = menu_report
        menu.popdown()
    nodes = {}
    for label, widget, names in (('scale trough', 'scale', ('trough',)), ('scale highlight', 'scale', ('trough', 'highlight')),
                                 ('scale slider', 'scale', ('trough', 'slider')), ('progress trough', 'progress bar', ('trough',)),
                                 ('progress fill', 'progress bar', ('trough', 'progress')), ('switch slider', 'switch checked', ('slider',)),
                                 ('treeview header button', 'tree view widget', ('header', 'button'))):
        nodes[label] = computed(node(widgets[widget], *names))
    rep['internal nodes'] = nodes
    # a tooltip window: GTK's tooltip node, as a bare path of the node name
    tip = Gtk.StyleContext()
    path = Gtk.WidgetPath()
    index = path.append_type(Gtk.Window)
    path.iter_set_object_name(index, 'tooltip')
    tip.set_path(path)
    tip.set_screen(Gdk.Screen.get_default())
    rep['tooltip'] = computed(tip)
    print(json.dumps(rep))
