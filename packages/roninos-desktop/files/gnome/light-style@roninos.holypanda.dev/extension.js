// SPDX-FileCopyrightText: 2023 Florian Müllner <fmuellner@gnome.org>
// SPDX-FileCopyrightText: 2026 holypanda.dev
//
// SPDX-License-Identifier: GPL-2.0-or-later

// GNOME's Light Style extension, and what GTK 3 apps need: they know no light or dark mode, only the name of a theme.
// Of RoninOS's two, theirs is the one of the mode. Any other theme is somebody's choice and stays.
// High contrast has a style of its own, black in both modes: the light one is not put over it.

import Gio from 'gi://Gio';
import St from 'gi://St';

import * as Main from 'resource:///org/gnome/shell/ui/main.js';

export default class Extension {
    _updateColorScheme(scheme) {
        Main.sessionMode.colorScheme = scheme;
        St.Settings.get().notify('color-scheme');
    }

    _updateShell() {
        const scheme = St.Settings.get().high_contrast ? this._savedColorScheme : 'prefer-light';
        if (Main.sessionMode.colorScheme !== scheme)
            this._updateColorScheme(scheme);
    }

    _updateGtk3() {
        const theme = this._interface.get_string('color-scheme') === 'prefer-dark' ? 'adw-gtk3-dark' : 'adw-gtk3';
        const now = this._interface.get_string('gtk-theme');
        if (now !== theme && ['adw-gtk3', 'adw-gtk3-dark'].includes(now))
            this._interface.set_string('gtk-theme', theme);
    }

    enable() {
        this._savedColorScheme = Main.sessionMode.colorScheme;
        this._contrast = St.Settings.get().connect('notify::high-contrast', () => this._updateShell());
        this._updateShell();
        this._interface = new Gio.Settings({schema_id: 'org.gnome.desktop.interface'});
        this._changed = this._interface.connect('changed::color-scheme', () => this._updateGtk3());
        this._updateGtk3();
    }

    disable() {
        St.Settings.get().disconnect(this._contrast);
        this._interface.disconnect(this._changed);
        this._interface = null;
        this._updateColorScheme(this._savedColorScheme);
    }
}
