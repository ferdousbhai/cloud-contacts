import QtQuick
import QtTest
import Quickshell
import Quickshell.Io
import qs.Commons

// Loads the plugin's real Card and Backend in an ordinary window, with dev/plugin/fake-cloud-contacts standing in for
// `cloud-contacts` and dev/plugin/fake-wl-copy for the clipboard, and drives one scene with real key events:
// dev/plugin.sh runs every scene offscreen and fails on a wrong result or on any warning the plugin's QML logs. The
// panel's own layer-shell window (Panel.qml) can't be created offscreen, which is why what it shows lives in Card.
//
// Environment: CONTACTS_PLUGIN (the plugin folder), CONTACTS_COMMAND and CONTACTS_COPY (the commands to run),
// CONTACTS_SCENE, CONTACTS_FAKE_LOG and CONTACTS_FAKE_CLIP (what the stand-ins write), and CONTACTS_SHOT (optional:
// where to save a picture of the scene's last state).
ShellRoot {
  id: root
  readonly property string plugin: Quickshell.env("CONTACTS_PLUGIN")
  readonly property string scene: Quickshell.env("CONTACTS_SCENE")
  readonly property string shot: Quickshell.env("CONTACTS_SHOT") || ""
  property var backend: null
  property var card: null
  property int closes: 0
  property var steps: []
  property int at: 0
  property int waited: 0

  function fail(message) {
    console.log("HARNESS_FAIL " + root.scene + ": " + message)
    Qt.quit()
  }
  function equal(actual, expected, what) {
    if (JSON.stringify(actual) !== JSON.stringify(expected))
      throw new Error(what + ": expected " + JSON.stringify(expected) + ", got " + JSON.stringify(actual))
  }
  function find(name, from) {
    var item = from || root.card
    if (item.objectName === name) return item
    var children = item.children || []
    for (var i = 0; i < children.length; i++) {
      var found = root.find(name, children[i])
      if (found) return found
    }
    return null
  }
  function text(name) {
    var item = root.find(name)
    if (!item) throw new Error("nothing is named " + name)
    return item.text
  }
  // Every text the card holds right now, and that each of them is plain: a name shaped like markup is then only
  // its letters, whatever it says.
  function texts(from, into) {
    var item = from || root.card
    var out = into || []
    if (item.textFormat !== undefined && item.text !== undefined) {
      if (item.textFormat !== Text.PlainText) throw new Error("a text that is not plain text: " + item.text)
      if (item.visible) out.push(item.text)
    }
    var children = item.children || []
    for (var i = 0; i < children.length; i++) root.texts(children[i], out)
    return out
  }
  function press(key, modifiers) { events.keyClick(key, modifiers || Qt.NoModifier, -1) }
  function type(characters) {
    for (var i = 0; i < characters.length; i++) events.keyClickChar(characters.charAt(i), Qt.NoModifier, -1)
  }
  // What the stand-ins wrote: each call of the command as its list of arguments, and what was copied.
  function calls() {
    log.reload()
    return log.text().split("\n").filter(function(line) { return line !== "" })
  }
  // The calls of the command that were for its window.
  function opens() {
    return root.calls().filter(function(line) { return line.indexOf('["open"') === 0 })
  }
  function clipboard() {
    clip.reload()
    return clip.text()
  }
  function clipboardArguments() {
    clipArguments.reload()
    return clipArguments.text().trim()
  }

  // A scene is a list of steps: `run` does something and checks its result at once, `until` waits for the panel to
  // catch up (an answer from the command, the pause after typing) and fails the scene if it never does.
  function next() {
    if (root.at >= root.steps.length) return root.finish()
    var step = root.steps[root.at]
    try {
      if (step.until) {
        if (!step.until()) {
          if (++root.waited > 160) return root.fail("still waiting for: " + step.what)
          return tick.restart()
        }
      } else {
        step.run()
      }
    } catch (error) {
      return root.fail(String(error.message || error))
    }
    root.at++
    root.waited = 0
    Qt.callLater(root.next)
  }
  function finish() {
    if (root.shot === "") {
      console.log("HARNESS_OK " + root.scene)
      return Qt.quit()
    }
    host.grabToImage(function(result) {
      result.saveToFile(root.shot)
      console.log("HARNESS_OK " + root.scene)
      Qt.quit()
    })
  }

  function open() { return {run: function() { root.card.present() }} }
  function link(state) { return {until: function() { return root.backend.link === state && root.backend.job === "" }, what: "the panel to be " + state} }
  function answer(words) { return {until: function() { return root.backend.answered === words && root.backend.job === "" }, what: "the answer for " + words} }
  function wait(ticks) { var seen = 0; return {until: function() { return ++seen > ticks }, what: "time to pass"} }
  function closed() { return {until: function() { return root.closes === 1 }, what: "the panel to close"} }

  readonly property var listArguments: ["--cached", "list", "--json", "--"]

  readonly property var scenes: ({
    // Typing finds contacts, a contact per row with its first number or address; the arrows move and stop at the
    // ends; Enter shows the contact's values; Enter on a value copies exactly it and the panel says so, then closes.
    "search-and-copy": [
      root.open(), root.link("ready"),
      {run: function() {
        root.equal(root.calls(), ['["status","--json"]'], "opening asks only whether an account is linked")
        root.equal(root.text("contactsHeading"), "Search contacts", "the placeholder")
        root.equal(root.text("contactsMessageTitle"), "Type a name, a number or an email address", "the empty panel")
        root.type("acme")
      }},
      root.answer("acme"),
      {run: function() {
        root.equal(root.calls().slice(1), [JSON.stringify(root.listArguments.concat(["acme"]))], "one search for the word, from the cache")
        root.equal(root.backend.results.length, 2, "contacts found")
        root.equal([root.text("contactsRow0"), root.text("contactsSide0")], ["Acme Hardware", "+1 555 010 0000"], "first row")
        root.equal([root.text("contactsRow1"), root.text("contactsSide1")], ["Ann Lee", "+1 (555) 010-0100"], "second row")
        root.equal(root.text("contactsMore"), "", "nothing is left out")
        root.press(Qt.Key_Up)
        root.equal(root.card.selected, 0, "the selection stops at the top")
        root.press(Qt.Key_Down)
        root.press(Qt.Key_Down)
        root.equal(root.card.selected, 1, "and at the bottom")
        root.press(Qt.Key_Return)
        root.equal(root.card.view, "detail", "Enter opens the contact")
        root.equal(root.text("contactsHeading"), "Ann Lee", "its name")
        root.equal([root.text("contactsRow0"), root.text("contactsSide0")], ["+1 (555) 010-0100", "mobile"], "first number")
        root.equal([root.text("contactsRow1"), root.text("contactsSide1")], ["+1 555 010 0199", "work"], "second number")
        root.equal([root.text("contactsRow2"), root.text("contactsSide2")], ["ann@acme.example", "work"], "the address")
        root.type("x")
        root.equal(root.card.typed, "acme", "a contact's values are not typed into")
        root.press(Qt.Key_Down)
        root.press(Qt.Key_Return)
      }},
      {until: function() { return root.card.confirming }, what: "the copy to be confirmed"},
      {run: function() {
        root.equal(root.clipboard(), "+1 555 010 0199", "exactly the value, with no line end")
        root.equal(root.clipboardArguments(), "0", "the value is no argument of wl-copy")
        root.equal(root.text("contactsNotice").indexOf("Copied") >= 0, true, "the panel says it copied")
        root.equal(root.closes, 0, "and stays a moment to say so")
      }},
      root.closed(),
      {run: function() { root.equal(root.calls().length, 2, "no command ran but the two") }}
    ],
    // An email-only contact shows its address in the row; a search by number finds its owner.
    "email-and-number": [
      root.open(), root.link("ready"),
      {run: function() { root.type("dana") }},
      root.answer("dana"),
      {run: function() {
        root.equal([root.text("contactsRow0"), root.text("contactsSide0")], ["Dana Okafor", "dana@okafor.example"], "the address stands in for a number")
        for (var i = 0; i < 4; i++) root.press(Qt.Key_Backspace)
        root.equal(root.card.typed, "", "Backspace takes the word away")
        root.equal(root.backend.results.length, 0, "and the list with it, at once")
        root.type("+47 555")
      }},
      root.answer("+47 555"),
      {run: function() { root.equal(root.text("contactsRow0"), "Bob Berg", "found by number") }}
    ],
    // Escape goes back from a contact to the list, then closes; Left goes back too.
    "escape": [
      root.open(), root.link("ready"),
      {run: function() { root.type("mira") }},
      root.answer("mira"),
      {run: function() {
        root.press(Qt.Key_Return)
        root.equal(root.card.view, "detail", "in the contact")
        root.press(Qt.Key_Escape)
        root.equal([root.card.view, root.closes], ["list", 0], "Escape goes back to the list")
        root.equal(root.text("contactsRow0"), "Mira Santos", "which is as it was")
        root.press(Qt.Key_Return)
        root.press(Qt.Key_Left)
        root.equal([root.card.view, root.closes], ["list", 0], "Left goes back too")
        root.press(Qt.Key_Escape)
        root.equal(root.closes, 1, "Escape on the list closes the panel")
      }}
    ],
    // Fast typing is one search, not one a letter; a search still running is waited for, never joined by another;
    // and the last words typed are the ones answered.
    "typing": [
      root.open(), root.link("ready"),
      {run: function() { root.type("slowly") }},
      {until: function() { return root.backend.job === "list" }, what: "the search to start"},
      {run: function() {
        root.equal(root.backend.started, 2, "six letters started one search")
        root.press(Qt.Key_Backspace)
        root.press(Qt.Key_Backspace)
        root.type("er")
      }},
      root.wait(4),
      {run: function() {
        root.equal(root.backend.job, "list", "the first search is still running")
        root.equal(root.backend.started, 2, "and the next one waits for it")
      }},
      root.answer("slower"),
      {run: function() { root.card.type("bo") }},
      root.answer("bo"),
      {run: function() {
        root.type("b")
        root.press(Qt.Key_Return)
        root.equal(root.card.view, "list", "Enter does not open a row that answers an earlier word")
        root.card.type("slower")
      }},
      root.answer("slower"),
      {run: function() {
        var calls = root.calls()
        root.equal(calls.indexOf("OVERLAP"), -1, "no two commands ran at once")
        root.equal(calls.slice(1, 3), [JSON.stringify(root.listArguments.concat(["slowly"])), JSON.stringify(root.listArguments.concat(["slower"]))], "two searches, in order")
        root.equal(root.text("contactsMessageTitle"), "No contact matches “slower”", "the answer shown is for the words on screen")
      }}
    ],
    // Whatever is typed is one argument after `--`: words with blanks, quotes and dollars, and words that begin
    // like an option.
    "words-are-one-argument": [
      root.open(), root.link("ready"),
      {run: function() { root.type("--help -x") }},
      root.answer("--help -x"),
      {run: function() { root.type("'; $(touch pwned) `id`") }},
      root.answer("--help -x'; $(touch pwned) `id`"),
      {run: function() {
        var calls = root.calls()
        root.equal(calls[calls.length - 1], JSON.stringify(root.listArguments.concat(["--help -x'; $(touch pwned) `id`"])), "the words as they were typed")
        root.equal(root.text("contactsMessageTitle"), "No contact matches “--help -x'; $(touch pwned) `id`”", "and said back as they were typed")
        root.card.type(new Array(400).join("a"))
        root.equal(root.card.typed.length, 100, "what is typed has an end")
      }}
    ],
    "no-match": [
      root.open(), root.link("ready"),
      {run: function() { root.type("zed") }},
      root.answer("zed"),
      {run: function() {
        root.equal(root.text("contactsMessageTitle"), "No contact matches “zed”", "what is wrong")
        root.equal(root.text("contactsMessageDetail").indexOf("last fetched") >= 0, true, "and what was searched")
        root.press(Qt.Key_Return)
        root.equal([root.card.view, root.closes], ["list", 0], "Enter on nothing does nothing")
      }}
    ],
    // More contacts than rows: the first eight, and how many there were.
    "many": [
      root.open(), root.link("ready"),
      {run: function() { root.type("many") }},
      root.answer("many"),
      {run: function() {
        root.equal(root.backend.results.length, 8, "eight rows at most")
        root.equal(root.text("contactsMore"), "8 of 23", "the rest is counted")
        for (var i = 0; i < 12; i++) root.press(Qt.Key_Down)
        root.equal(root.card.selected, 7, "the selection stops at the last row")
      }}
    ],
    // A contact with neither a number nor an address says so, and Enter there copies nothing.
    "no-values": [
      root.open(), root.link("ready"),
      {run: function() { root.type("noor") }},
      root.answer("noor"),
      {run: function() {
        root.equal(root.text("contactsSide0"), "", "nothing beside the name")
        root.press(Qt.Key_Return)
        root.equal(root.text("contactsMessageTitle"), "No phone number or email address", "what the contact lacks")
        root.press(Qt.Key_Return)
        root.equal([root.card.confirming, root.closes], [false, 0], "nothing is copied")
      }}
    ],
    // Ctrl+O opens the app's window and closes the panel. With no contact chosen it is `open` alone, and the app
    // is not asked what it can open.
    "open-app": [
      root.open(), root.link("ready"),
      {run: function() {
        root.press(Qt.Key_O, Qt.ControlModifier)
        root.equal(root.closes, 1, "the panel closes")
      }},
      {until: function() { return root.calls().indexOf('["open"]') >= 0 }, what: "the app to be opened"},
      {run: function() {
        var calls = root.calls()
        root.equal(calls[calls.length - 2].indexOf('["uwsm-app","--","') === 0 && /","open"\]$/.test(calls[calls.length - 2]), true, "started as the app launcher starts an app")
        root.equal(root.opens(), ['["open"]'], "the window alone")
      }}
    ],
    // Ctrl+O with a contact chosen opens the window at that contact: the row with the cursor, and from a contact's
    // values that contact. The ID is one argument after `open`, to an app whose `open --help` says it takes one.
    "open-contact": [
      root.open(), root.link("ready"),
      {run: function() { root.type("acme") }},
      root.answer("acme"),
      {run: function() {
        root.press(Qt.Key_Down)
        root.equal(root.text("contactsRow1"), "Ann Lee", "the row with the cursor")
        root.press(Qt.Key_O, Qt.ControlModifier)
        root.equal(root.closes, 1, "the panel closes")
      }},
      {until: function() { return root.calls().indexOf('["open","icloud:ANN-LEE"]') >= 0 }, what: "the app to be opened at Ann Lee"},
      {run: function() {
        var calls = root.calls()
        root.equal(root.opens(), ['["open","--help"]', '["open","icloud:ANN-LEE"]'], "asked what it opens, then opened at the contact")
        root.equal(calls[calls.length - 2].indexOf('["uwsm-app","--","') === 0 && /","open","icloud:ANN-LEE"\]$/.test(calls[calls.length - 2]), true, "started as the app launcher starts an app")
        root.closes = 0
        root.card.present()
      }},
      root.link("ready"),
      {run: function() { root.type("dana") }},
      root.answer("dana"),
      {run: function() {
        root.press(Qt.Key_Return)
        root.equal(root.card.view, "detail", "Dana Okafor's values")
        root.press(Qt.Key_O, Qt.ControlModifier)
      }},
      {until: function() { return root.calls().indexOf('["open","google:people/c7"]') >= 0 }, what: "the app to be opened at Dana Okafor"},
      {run: function() { root.equal(root.opens().slice(2), ['["open","--help"]', '["open","google:people/c7"]'], "the contact looked at") }},
      // Letters typed since the rows were answered: the row under the cursor is an earlier word's, and nobody's.
      {run: function() {
        root.closes = 0
        root.card.present()
      }},
      root.link("ready"),
      {run: function() { root.type("acme") }},
      root.answer("acme"),
      {run: function() {
        root.type("x")
        root.press(Qt.Key_O, Qt.ControlModifier)
      }},
      {until: function() { return root.opens().length === 5 }, what: "the app to be opened"},
      {run: function() { root.equal(root.opens()[4], '["open"]', "the window alone while the rows are an earlier word's") }}
    ],
    // A package from before `open CONTACT_ID` (0.5.3 and earlier) is opened as it always was: it is asked, says
    // nothing of a contact's ID, and is given none.
    "open-contact-older-app": [
      root.open(), root.link("ready"),
      {run: function() { root.type("acme") }},
      root.answer("acme"),
      {run: function() { root.press(Qt.Key_O, Qt.ControlModifier) }},
      {until: function() { return root.calls().indexOf('["open"]') >= 0 }, what: "the app to be opened"},
      {run: function() {
        var calls = root.calls()
        root.equal(root.opens(), ['["open","--help"]', '["open"]'], "asked, then opened without the contact")
        root.equal(calls[calls.length - 2].indexOf('["uwsm-app","--","') === 0 && /","open"\]$/.test(calls[calls.length - 2]), true, "started as the app launcher starts an app")
      }}
    ],
    // IDs that are not IDs (a command, an option, pages of letters): none is kept, so the window opens alone and
    // nothing of them reaches a command line.
    "hostile-id": [
      root.open(), root.link("ready"),
      {run: function() { root.type("eve") }},
      root.answer("eve"),
      {run: function() {
        root.equal([root.backend.results[0].id, root.backend.results[1].id, root.backend.results[2].id], ["", "", ""], "no ID is kept of them")
        root.equal(root.backend.results[3].id, "icloud:E0", "and a real one is")
        root.press(Qt.Key_O, Qt.ControlModifier)
      }},
      {until: function() { return root.calls().indexOf('["open"]') >= 0 }, what: "the app to be opened"},
      {run: function() {
        root.equal(root.opens(), ['["open"]'], "the window alone, unasked")
        root.closes = 0
        root.card.present()
      }},
      root.link("ready"),
      {run: function() { root.type("eve") }},
      root.answer("eve"),
      {run: function() {
        // Whatever reaches the backend is held to the shape again.
        var bad = ["icloud:$(touch pwned)", "icloud:a b", "--help", "-x:y", "icloud:", "ICLOUD:A", "icloud:a;touch pwned", "icloud:a\nb", 7, null, {}]
        for (var i = 0; i < bad.length; i++) root.backend.openApp(bad[i])
      }},
      {until: function() { return root.opens().length === 12 }, what: "the app to be opened each time"},
      {run: function() {
        var opens = root.opens()
        for (var i = 0; i < opens.length; i++) root.equal(opens[i], '["open"]', "nothing but the window")
      }}
    ],
    // Without the command the panel says what to install, and typing runs nothing.
    "not-installed": [
      root.open(), root.link("missing"),
      {run: function() {
        root.equal(root.text("contactsMessageTitle"), "Cloud Contacts isn’t installed", "what is wrong")
        root.equal(root.text("contactsMessageDetail").indexOf("cloud-contacts package") >= 0, true, "and what to install")
        root.type("ann")
      }},
      root.wait(8),
      {run: function() {
        root.equal(root.backend.started, 1, "typing started nothing")
        root.press(Qt.Key_Escape)
        root.equal(root.closes, 1, "Escape closes")
      }}
    ],
    // With no account linked the panel says so, and Enter opens the app, where one is linked.
    "no-account": [
      root.open(), root.link("unlinked"),
      {run: function() {
        root.equal(root.text("contactsMessageTitle"), "No account is linked", "what is wrong")
        root.type("ann")
      }},
      root.wait(8),
      {run: function() {
        root.equal(root.backend.started, 1, "typing started nothing")
        root.press(Qt.Key_Return)
        root.equal(root.closes, 1, "Enter closes the panel")
      }},
      {until: function() { return root.calls().indexOf('["open"]') >= 0 }, what: "the app to be opened"},
      {run: function() {
        var calls = root.calls()
        root.equal(calls[calls.length - 2].indexOf('["uwsm-app","--","') === 0 && /","open"\]$/.test(calls[calls.length - 2]), true, "started as the app launcher starts an app")
      }}
    ],
    // An account that needs signing in is said, and its contacts are still found.
    "signed-out": [
      root.open(), root.link("ready"),
      {run: function() {
        root.equal(root.text("contactsMessageDetail").indexOf("1 account is signed out") === 0, true, "the account is named as signed out")
        root.type("bob")
      }},
      root.answer("bob"),
      {run: function() { root.equal(root.text("contactsRow0"), "Bob Berg", "the last fetch is still searched") }}
    ],
    // A command that fails is said to have failed, in its own words as plain text, and typing again asks again.
    "failing": [
      root.open(), root.link("error"),
      {run: function() {
        root.equal(root.text("contactsMessageTitle"), "Cloud Contacts couldn’t answer", "what is wrong")
        root.equal(root.text("contactsMessageDetail"), "the address book <b>did not</b> answer", "the command's own words, letter for letter")
        root.texts()
        root.type("a")
      }},
      {until: function() { return root.backend.started === 2 }, what: "typing to ask again"},
      root.link("error")
    ],
    // A command that never answers is stopped.
    "timeout": [
      {run: function() { root.backend.patience = 200 }},
      root.open(), root.link("ready"),
      {run: function() { root.type("slow") }},
      root.link("error"),
      {run: function() {
        root.equal(root.text("contactsMessageDetail").indexOf("took too long") >= 0, true, "what happened")
        root.equal(root.backend.results.length, 0, "and nothing is listed")
      }}
    ],
    // Where the clipboard's tool is missing, the panel says the value was not copied and stays open.
    "copy-fails": [
      {run: function() { root.backend.copyCommand = "/nonexistent/wl-copy" }},
      root.open(), root.link("ready"),
      {run: function() { root.type("bob") }},
      root.answer("bob"),
      {run: function() {
        root.press(Qt.Key_Return)
        root.press(Qt.Key_Return)
      }},
      {until: function() { return root.card.copyFailed }, what: "the failure to be noticed"},
      {run: function() {
        root.equal(root.text("contactsNotice").indexOf("Couldn’t copy") === 0, true, "what is wrong")
        root.equal(root.closes, 0, "the panel stays")
      }}
    ],
    // An address book made to break a panel: markup stays the letters it is, long names and long lists are cut,
    // what is no contact is dropped, and a value shaped like a command is copied as the text it is and run nowhere.
    "hostile": [
      root.open(), root.link("ready"),
      {run: function() { root.type("eve") }},
      root.answer("eve"),
      {run: function() {
        root.equal(root.backend.results.length, 8, "eight rows of the hundreds")
        root.equal(root.text("contactsMore"), "8 of 407", "the rest only counted")
        root.equal(root.text("contactsRow0"), "<img src=\"https://example.invalid/t.png\"><b>Eve</b> &amp; co", "markup is shown as its letters")
        root.equal(root.text("contactsRow1"), "Eve Second enil", "a name is one line, read in one direction")
        root.equal(root.text("contactsRow2").length, 80, "a long name is cut")
        root.equal(root.backend.results[1].values.length, 0, "values that are not values are dropped")
        var all = root.texts()
        for (var i = 0; i < all.length; i++)
          if (all[i].length > 200) throw new Error("a text of " + all[i].length + " characters")
        root.press(Qt.Key_Return)
        root.equal(root.card.rows.length, 14, "two numbers and twelve addresses of the five hundred and three values")
        root.equal(root.card.rows[1].value, "--paste-once", "the oversized number is dropped, not cut")
        root.equal([root.text("contactsRow0"), root.text("contactsSide0")], ["$(touch pwned); `touch pwned` '; touch pwned #", "$(touch pwned)"], "a value shaped like a command")
        root.texts()
        root.press(Qt.Key_Return)
      }},
      {until: function() { return root.card.confirming }, what: "the copy to be confirmed"},
      {run: function() {
        root.equal(root.clipboard(), "$(touch pwned); `touch pwned` '; touch pwned #", "copied as the text it is")
        root.equal(root.clipboardArguments(), "0", "and as no argument")
        root.card.present()
      }},
      root.link("ready"),
      {run: function() { root.type("eve") }},
      root.answer("eve"),
      {run: function() {
        root.press(Qt.Key_Return)
        root.press(Qt.Key_Down)
        root.press(Qt.Key_Return)
      }},
      {until: function() { return root.card.confirming }, what: "the second copy"},
      {run: function() { root.equal([root.clipboard(), root.clipboardArguments()], ["--paste-once", "0"], "a value shaped like an option is still only text") }}
    ],
    // Closing forgets: a panel opened again starts empty, and a closed one holds no contact.
    "forgets": [
      root.open(), root.link("ready"),
      {run: function() { root.type("ann") }},
      root.answer("ann"),
      {run: function() {
        root.press(Qt.Key_Return)
        root.backend.close()
        root.equal([root.backend.results.length, root.backend.wanted, root.backend.answered], [0, "", ""], "a closed panel holds no contact")
        root.card.present()
        root.equal([root.card.view, root.card.typed, root.card.person], ["list", "", null], "an opened one starts empty")
      }},
      root.link("ready"),
      {run: function() { root.equal(root.backend.started, 3, "and asks again whether an account is linked") }}
    ],
    // Scenes that only arrange a view for dev/plugin.sh --look; they assert nothing.
    "look-list": [
      root.open(), root.link("ready"),
      {run: function() { root.type("a") }}, root.answer("a"),
      {run: function() { root.press(Qt.Key_Down) }}, root.wait(4)
    ],
    "look-contact": [
      root.open(), root.link("ready"),
      {run: function() { root.type("ann") }}, root.answer("ann"),
      {run: function() { root.press(Qt.Key_Return); root.press(Qt.Key_Down) }}, root.wait(4)
    ],
    "look-copied": [
      root.open(), root.link("ready"),
      {run: function() { root.type("ann") }}, root.answer("ann"),
      {run: function() { root.press(Qt.Key_Return); root.press(Qt.Key_Return) }},
      {until: function() { return root.card.confirming }, what: "the copy"}, root.wait(2)
    ],
    "look-start": [root.open(), root.link("ready"), root.wait(4)],
    "look-many": [root.open(), root.link("ready"), {run: function() { root.type("many") }}, root.answer("many"), root.wait(4)],
    "look-no-match": [root.open(), root.link("ready"), {run: function() { root.type("zed") }}, root.answer("zed"), root.wait(4)],
    "look-not-installed": [root.open(), root.link("missing"), root.wait(4)],
    "look-no-account": [root.open(), root.link("unlinked"), root.wait(4)],
    "look-signed-out": [root.open(), root.link("ready"), root.wait(4)],
    "look-failing": [root.open(), root.link("error"), root.wait(4)]
  })

  FileView { id: log; path: Quickshell.env("CONTACTS_FAKE_LOG"); blockLoading: true; blockAllReads: true; printErrors: false }
  FileView { id: clip; path: Quickshell.env("CONTACTS_FAKE_CLIP"); blockLoading: true; blockAllReads: true; printErrors: false }
  FileView { id: clipArguments; path: Quickshell.env("CONTACTS_FAKE_CLIP") + ".args"; blockLoading: true; blockAllReads: true; printErrors: false }

  FloatingWindow {
    id: window
    implicitWidth: Style.space(640)
    implicitHeight: Style.space(560)
    color: Color.background
    Item {
      id: host
      anchors.fill: parent
      TestEvent { id: events }
    }
  }
  Timer { id: tick; interval: 50; onTriggered: root.next() }
  Timer {
    // Long enough for the window to exist; everything after waits on real conditions.
    interval: 300
    running: true
    onTriggered: {
      var steps = root.scenes[root.scene]
      if (!steps) return root.fail("no such scene")
      // The bar icon cannot be made without a bar, but it must at least be QML that loads, with everything it
      // names found. (The window, Panel.qml, does not load without a compositor: qmllint is its only check here.)
      var icon = Qt.createComponent("file://" + root.plugin + "/Widget.qml")
      if (icon.status !== Component.Ready) return root.fail(icon.errorString())
      var parts = {backend: "Backend.qml", card: "Card.qml"}
      var made = {}
      for (var name in parts) {
        var component = Qt.createComponent("file://" + root.plugin + "/" + parts[name])
        if (component.status !== Component.Ready) return root.fail(component.errorString())
        made[name] = component
      }
      root.backend = made.backend.createObject(host, {command: Quickshell.env("CONTACTS_COMMAND"), copyCommand: Quickshell.env("CONTACTS_COPY")})
      if (!root.backend) return root.fail("the backend could not be created: " + made.backend.errorString())
      root.card = made.card.createObject(host, {backend: root.backend})
      if (!root.card) return root.fail("the card could not be created: " + made.card.errorString())
      root.card.anchors.centerIn = host
      root.card.closeRequested.connect(function() { root.closes++; root.backend.close() })
      host.Window.window.requestActivate()
      root.steps = [{until: function() { return host.Window.active }, what: "the window to take the keyboard"}].concat(steps)
      root.next()
    }
  }
}
