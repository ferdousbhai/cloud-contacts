//! `cloud-contacts-app` opens the Contacts window (GTK 4 with omui's look and
//! widgets and Omarchy's current theme). The package installs it under
//! `/usr/lib/cloud-contacts/`, off `PATH`: `cloud-contacts open` (and
//! `cloud-contacts` with no command), which the desktop entry runs, runs it in
//! its place, and `cloud-contacts open CONTACT_ID` with `open` and the ID, which
//! shows that contact, in the window that is already open when one is. Given a
//! command it runs the command line, like `cloud-contacts`.
//!
//! The window's code lives in this binary, not in the library: the command
//! line links the library, so no GTK code may reach it (not even through
//! generic code a debug build shares between modules of one crate).

mod window;

use std::cell::RefCell;
use std::rc::{Rc, Weak};

use gtk::prelude::*;
use gtk::{gio, glib};

/// The application's D-Bus name, which keeps one window for every launch. GLib takes only a name with a dot in it,
/// so this cannot be [`NAME`]; it is the name the app has always had, so a window from before an upgrade is the one
/// a later launch presents.
pub const APP_ID: &str = "com.ferdousbhai.cloudcontacts";

/// The app's one name: the command, the package, the desktop entry, the icon, and the window's Wayland app id
/// (Hyprland's `class`), which [`omui::application`] gives every window of the app.
pub const NAME: &str = "cloud-contacts";

/// The application's action that shows one contact, its ID the parameter: what `open CONTACT_ID` activates.
const SHOW_CONTACT: &str = "show-contact";

/// The window's strings in each language, English listing them all.
const CATALOGS: &[(&str, &str)] = &[("en", include_str!("../../i18n/en.json"))];

fn main() {
    omui::i18n::register_all(CATALOGS);
    // `cloud-contacts open` runs this binary with no arguments; `open` given here too is the window, not a command,
    // and so is `open` with one contact's ID, written as an ID is.
    let args: Vec<_> = std::env::args_os().skip(1).collect();
    let contact = match args.as_slice() {
        [] => None,
        [open] if open == "open" => None,
        [open, id] if open == "open" && id.to_str().is_some_and(cloud_contacts::book::valid_id) => {
            id.to_str().map(String::from)
        }
        _ => std::process::exit(cloud_contacts::cli::run().into()),
    };
    // The one window, for the action below: the application keeps it, and it is gone once closed.
    let shown: Rc<RefCell<Weak<window::Window>>> = Rc::default();
    let keep = shown.clone();
    let app = omui::application(APP_ID, NAME, "Contacts", "", move |app| {
        let window = window::Window::new(app);
        *keep.borrow_mut() = Rc::downgrade(&window);
        window.present();
    });
    // `open CONTACT_ID`: an action of the application's, so that the launch that asks reaches the app already
    // running (GApplication sends an action to the first instance) as it does its own. It makes or presents the
    // window as a launch does, then shows the contact. An app from before the action knows none of it and shows
    // its window as it was. What arrives is checked again here: anything on the session bus can send it.
    let show = gio::SimpleAction::new(SHOW_CONTACT, Some(glib::VariantTy::STRING));
    let weak = app.downgrade();
    show.connect_activate(move |_, id| {
        let (Some(app), Some(id)) = (weak.upgrade(), id.and_then(|id| id.str())) else {
            return;
        };
        if !cloud_contacts::book::valid_id(id) {
            return;
        }
        app.activate();
        if let Some(window) = shown.borrow().upgrade() {
            window.show_contact(id);
        }
    });
    app.add_action(&show);
    app.set_accels_for_action("win.refresh", &["<Ctrl>r", "F5"]);
    app.set_accels_for_action("win.new", &["<Ctrl>n"]);
    app.set_accels_for_action("win.find", &["<Ctrl>f"]);
    app.set_accels_for_action("win.edit", &["<Ctrl>e"]);
    // Registered here, not by `run`, to know which instance this is before the action is sent: this one's own
    // action, or the first instance's. Without a session bus (as in QA) the app is its own first instance.
    if let Some(id) = contact
        && app.register(gio::Cancellable::NONE).is_ok()
    {
        app.activate_action(SHOW_CONTACT, Some(&id.to_variant()));
    }
    // The program's name alone: `open`, if given, is not for GApplication's own option parsing.
    std::process::exit(app.run_with_args(&[NAME]).get().into());
}

#[cfg(test)]
mod tests {
    /// `en.json` lists exactly the strings the window translates.
    #[test]
    fn the_catalogs_match_the_sources() {
        let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"));
        omui::i18n::CatalogCheck::new(root.join("src"), root.join("src/i18n")).assert_ok();
    }
}
