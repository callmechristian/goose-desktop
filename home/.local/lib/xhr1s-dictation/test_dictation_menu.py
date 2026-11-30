"""The dictation menus on the resident palette (goose-pick): what they show and what each answer
does. No microphone, no speech engine and no program runs: the picker, the state and the actions
are replaced, and settings are written to a scratch file."""

import importlib.util
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

BASE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location('dictation_menu_under_test', BASE / 'controller.py')
controller = importlib.util.module_from_spec(spec)
spec.loader.exec_module(controller)


class ChooserTests(unittest.TestCase):
    """The picker is goose-pick (fuzzel only as its fallback): fuzzel's flags, the answer an index."""

    def choose(self, *args, answer=('1\n', 0), **options):
        calls = []

        def run(argv, **kwargs):
            calls.append((list(argv), kwargs))
            return subprocess.CompletedProcess(argv, answer[1], answer[0], '')

        with patch.object(controller.subprocess, 'run', side_effect=run):
            return controller.choose(*args, **options), calls[0]

    def test_the_menu_runs_on_goose_pick_with_fuzzels_flags(self):
        picked, (argv, kwargs) = self.choose(['One', 'Two'], 'Pick: ')
        self.assertEqual(picked, 1)
        self.assertEqual(argv[0], '/home/xhr1s/.local/bin/goose-pick')
        self.assertEqual(argv[1:], ['--dmenu', '--index', '--only-match', '--log-level=none', '--log-no-syslog',
                                    '--width=64', '--lines=10', '--prompt=Pick: ', '--goose-icon=mic', '--no-icons'])
        self.assertEqual(kwargs['input'], 'One\nTwo\n')
        self.assertTrue(kwargs['text'] and kwargs['capture_output'])

    def test_icons_that_do_not_match_the_rows_are_refused(self):
        with patch.object(controller.subprocess, 'run') as run, self.assertRaises(controller.DictationError):
            controller.choose(['One', 'Two'], 'Pick: ', icons=['check'])
        run.assert_not_called()

    def test_icons_meta_the_current_value_and_a_status(self):
        _, (argv, kwargs) = self.choose(['A: 1', 'B'], 'Pick: ', glyph='timer', icons=['globe', 'check'],
                                        meta=': ', current=1, message='Listening')
        self.assertNotIn('--no-icons', argv)
        self.assertEqual([arg for arg in argv if arg.startswith('--goose-') or arg.startswith('--mesg')],
                         ['--goose-icon=timer', '--goose-meta=: ', '--goose-selected=1', '--mesg=Listening'])
        self.assertEqual(kwargs['input'], 'A: 1\0icon\x1fglobe\nB\0icon\x1fcheck\n')

    def test_what_the_menu_answers(self):
        answers = {'the first row': (('0\n', 0), 0), 'another': (('1\n', 0), 1),
                   'Esc (goose-pick exits 2)': (('', 2), None), 'an error': (('', 1), None),
                   'a SIGTERM': (('', -15), None), 'a row that is not there': (('2\n', 0), None),
                   'text': (('Two\n', 0), None), 'nothing': (('', 0), None)}
        for name, (answer, expected) in answers.items():
            with self.subTest(name):
                self.assertEqual(self.choose(['One', 'Two'], 'Pick: ', answer=answer)[0], expected)


class MenuTests(unittest.TestCase):
    SETTINGS = {'version': 1, 'language': 'auto', 'microphone': 'default', 'max_seconds': 120, 'auto_insert': True}
    DEVICES = [{'name': 'alsa_input.usb-Yeti', 'description': 'Blue Yeti Analog Stereo', 'mute': False},
               {'name': 'alsa_input.pci-0000', 'description': 'Built-in Audio Analog Stereo', 'mute': False}]

    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.shown, self.calls, self.saved = [], [], []

    def run_menu(self, function, answers, phase='idle', **settings):
        """controller.<function>() with the picker answering `answers` in turn; settings are written
        to a scratch file and recorded."""
        answers = list(answers)

        def choose(labels, prompt, **options):
            self.shown.append((labels, prompt, options))
            return answers.pop(0)

        def record(name):
            return lambda *args, **kwargs: self.calls.append((name, args, kwargs))

        current = dict(self.SETTINGS, **settings)
        patches = [patch.object(controller, 'choose', side_effect=choose),
                   patch.object(controller, 'state', return_value={'phase': phase}),
                   patch.object(controller, 'config', return_value=current),
                   patch.object(controller, 'microphones', return_value=self.DEVICES),
                   patch.object(controller, 'CONFIG', Path(self.temporary.name) / 'dictation.json'),
                   patch.object(controller, 'write_json', side_effect=lambda path, value: self.saved.append(dict(value)))]
        for name in ('start', 'stop', 'preview'):
            patches.append(patch.object(controller, name, side_effect=record(name)))
        for each in patches:
            each.start()
            self.addCleanup(each.stop)
        function()
        self.assertEqual(answers, [], 'the menus asked for exactly the answers given')

    def test_the_menu_shows_what_dictation_is_doing_as_its_status(self):
        for phase, words, glyph in (('idle', 'Idle', 'mic'), ('recording', 'Listening', 'mic'),
                                    ('transcribing', 'Transcribing', 'audio-lines'),
                                    ('sending', 'Sending to GoOSe', 'audio-lines'),
                                    ('ready', 'Review voice', 'mic'), ('error', 'Failed, retry', 'mic')):
            with self.subTest(phase):
                self.shown.clear()
                self.run_menu(controller.menu, [None], phase=phase)
                labels, prompt, options = self.shown[0]
                self.assertEqual((prompt, options['message'], options['glyph']), ('Dictation: ', words, glyph))
        self.assertEqual(labels[:2], ['Dictate text — start / stop', 'Voice to agent — start / stop'])
        self.assertEqual(options['meta'], ' — ')
        self.assertEqual(len(options['icons']), len(labels))

    def test_each_row_still_does_what_it_did(self):
        for index, expected in enumerate((('start', ('dictation',), {}), ('start', ('agent',), {}), ('stop', (), {}),
                                          ('preview', (), {}), ('stop', (), {'cancel': True}))):
            with self.subTest(index):
                self.calls.clear()
                self.run_menu(controller.menu, [index])
                self.assertEqual(self.calls, [expected])
        self.calls.clear()
        self.run_menu(controller.menu, [None])
        self.assertEqual(self.calls, [])

    def test_the_settings_rows_read_as_name_and_value(self):
        self.run_menu(controller.settings_menu, [4])
        labels, prompt, options = self.shown[0]
        self.assertEqual(labels, ['Language: auto', 'Microphone: default', 'Recording limit: 120 seconds',
                                  'Insertion: Automatic when original app stays focused', 'Done'])
        self.assertEqual((prompt, options['meta'], len(options['icons'])), ('Dictation settings: ', ': ', 5))
        self.assertEqual(self.saved, [])

    def test_the_language_chooser_checks_the_current_language(self):
        for language, index in (('auto', 0), ('en', 1), ('es', 2)):
            with self.subTest(language):
                self.shown.clear()
                self.saved.clear()
                self.run_menu(controller.settings_menu, [0, 2, 4], language=language)
                labels, prompt, options = self.shown[1]
                self.assertEqual((labels, prompt, options['current']), (['Automatic language', 'English', 'Spanish'],
                                                                         'Speech language: ', index))
                self.assertEqual(self.saved[-1]['language'], 'es')

    def test_the_microphone_chooser_checks_the_current_microphone(self):
        for microphone, index in (('default', 0), ('alsa_input.usb-Yeti', 1), ('alsa_input.pci-0000', 2), ('gone', None)):
            with self.subTest(microphone):
                self.shown.clear()
                self.saved.clear()
                self.run_menu(controller.settings_menu, [1, 2, 4], microphone=microphone)
                labels, prompt, options = self.shown[1]
                # Each device as Recording settings lists it: the description, the node as its note.
                self.assertEqual((labels, prompt, options.get('current'), options.get('meta')),
                                 (['Default microphone at recording start', 'Blue Yeti Analog Stereo · alsa_input.usb-Yeti',
                                   'Built-in Audio Analog Stereo · alsa_input.pci-0000'], 'Microphone: ', index, ' · '))
                self.assertEqual(self.saved[-1]['microphone'], 'alsa_input.pci-0000')
        self.saved.clear()
        self.run_menu(controller.settings_menu, [1, 0, 4], microphone='alsa_input.usb-Yeti')
        self.assertEqual(self.saved[-1]['microphone'], 'default')

    def test_the_recording_limit_chooser_checks_the_current_limit(self):
        for limit, index in ((30, 0), (60, 1), (120, 2), (45, None)):
            with self.subTest(limit):
                self.shown.clear()
                self.saved.clear()
                self.run_menu(controller.settings_menu, [2, 0, 4], max_seconds=limit)
                labels, prompt, options = self.shown[1]
                self.assertEqual((labels, prompt, options.get('current')),
                                 (['30 seconds', '60 seconds', '120 seconds'], 'Recording limit: ', index))
                self.assertEqual(self.saved[-1]['max_seconds'], 30)

    def test_insertion_flips_and_cancelling_a_chooser_keeps_the_setting(self):
        self.run_menu(controller.settings_menu, [3, 0, None, 4])
        self.assertEqual([saved['auto_insert'] for saved in self.saved], [False, False])
        self.assertEqual(self.saved[-1]['language'], 'auto')

    def test_every_glyph_is_in_the_icon_set(self):
        spec = importlib.util.spec_from_file_location('lucide', BASE.parent / 'goose-style/lucide.py')
        lucide = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(lucide)
        glyphs = set()
        for phase in ('idle', 'transcribing'):
            self.run_menu(controller.menu, [None], phase=phase)
        self.run_menu(controller.settings_menu, [0, None, 1, None, 2, None, 4])
        for _, _, options in self.shown:
            glyphs |= {options.get('glyph', 'mic'), *options.get('icons', [])}
        self.assertEqual({glyph for glyph in glyphs if lucide.resolve(glyph) != glyph}, set())


if __name__ == '__main__':
    unittest.main()
