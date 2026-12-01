import Quickshell
import Quickshell.Io
import QtQuick
import "Contacts.js" as Contacts

// The panel's only way to the contacts: the `cloud-contacts` command, run with fixed arguments and the typed words
// as one argument of their own, never through a shell's reading of them. It asks two things. When the panel opens,
// `cloud-contacts status --json`: whether the app is installed and an account linked (no network, by the app's own
// word). And for what is typed, `cloud-contacts --cached list --json -- WORDS`: the contacts the app last fetched,
// read from its files on this computer, so a search sends nothing anywhere. Typing waits a moment before it asks,
// one command runs at a time, and a newer question waits for the running one to end and replaces any older one
// still waiting. Nothing runs while the panel is closed. Opening the app's window is the one other thing it starts
// (`openApp`).
Item {
  id: backend
  visible: false

  // Tests name stand-ins here.
  property string command: "cloud-contacts"
  property string copyCommand: "wl-copy"

  // The panel is on screen.
  property bool active: false
  // "checking", "ready", "missing" (no such command), "unlinked" (no account) or "error".
  property string link: "checking"
  // For "error": "timeout", or "failed" with what the command said in `problemDetail`.
  property string problemKind: ""
  property string problemDetail: ""
  property int linked: 0
  property int signedOut: 0

  // The contacts shown (at most Contacts.MAX_ROWS), how many matched, and the words they answer.
  property var results: []
  property int total: 0
  property string answered: ""
  // The words typed, as the next command will get them.
  property string wanted: ""

  // What is running: "", "status" or "list".
  property string job: ""
  property string jobQuery: ""
  // The running command's answer is for a panel that has closed, or been opened again, since.
  property bool discard: false
  property bool timedOut: false
  property int ended: 0
  property int exitCode: 0
  // How many commands were started: the checks count them.
  property int started: 0

  property string copying: ""
  signal copied(bool ok)

  // How long typing rests before a search starts, and how long a command may take, in milliseconds.
  property int typingPause: 150
  property int patience: 5000

  function open() {
    active = true
    link = "checking"
    problemKind = ""
    problemDetail = ""
    clear()
    pump()
  }

  // Nothing of anyone's address book stays in the shell's memory once the panel is gone.
  function close() {
    active = false
    typing.stop()
    clear()
    if (job !== "") {
      discard = true
      runner.running = false
    }
  }

  function clear() {
    results = []
    total = 0
    answered = ""
    wanted = ""
  }

  function setQuery(text) {
    wanted = Contacts.query(text)
    if (wanted === "") {
      typing.stop()
      results = []
      total = 0
      answered = ""
      return
    }
    // Typing again after a failure asks again from the start.
    if (link === "error") link = "checking"
    typing.restart()
  }

  // Starts what is due, if nothing is running.
  function pump() {
    if (job !== "" || !active) return
    if (link === "checking") return start("status", "")
    if (link === "ready" && wanted !== "" && wanted !== answered && !typing.running) start("list", wanted)
  }

  function start(kind, words) {
    job = kind
    jobQuery = words
    discard = false
    timedOut = false
    ended = 0
    exitCode = 0
    // `exec "$0" "$@"` is the whole script: the command and its arguments are sh's positional parameters, which it
    // hands on as they are. Going through sh makes a missing command an exit status (127) instead of a process
    // that never starts. `--` ends the options, so words that begin with a dash are still words.
    var argv = kind === "status" ? ["status", "--json"] : ["--cached", "list", "--json", "--", words]
    runner.command = ["/bin/sh", "-c", 'exec "$0" "$@"', backend.command].concat(argv)
    started++
    runner.running = true
    watchdog.restart()
  }

  // Called for the exit and for the end of each stream; the answer is read once all three have come.
  function part() {
    if (++ended < 3) return
    watchdog.stop()
    var kind = job, words = jobQuery, stale = discard
    job = ""
    discard = false
    if (stale || !active) return pump()
    if (timedOut) return fail("timeout", "")
    if (exitCode === 127 || exitCode === 126) {
      link = "missing"
      return
    }
    if (kind === "status") {
      const found = exitCode === 0 ? Contacts.accounts(output.text) : null
      if (!found) return fail("failed", Contacts.failure(errors.text))
      linked = found.linked
      signedOut = found.signedOut
      link = found.linked === 0 ? "unlinked" : "ready"
    } else {
      const list = exitCode === 0 ? Contacts.listed(output.text) : null
      if (!list) return fail("failed", Contacts.failure(errors.text))
      results = list.rows
      total = list.total
      answered = words
    }
    pump()
  }

  function fail(kind, detail) {
    link = "error"
    problemKind = kind
    problemDetail = detail
    results = []
    total = 0
    answered = ""
  }

  // The value goes to wl-copy's standard input, as the clipboard's own tools take it: it is never an argument, so
  // it is in no process list, and nothing reads it as an option.
  function copy(value) {
    var text = String(value || "")
    if (text === "" || copier.running) return
    copying = text
    copier.stdinEnabled = true
    copier.running = true
    copyPatience.restart()
  }

  // The app's window, started as the app launcher starts one where it can; a window already open comes forward.
  // Given a contact's ID (anything not written as one is dropped here, again), the window opens at that contact:
  // `cloud-contacts open ID`, where the installed app takes one, which its `open --help` says by naming CONTACT_ID.
  // An older package is started with `open` alone, as before. The ID is the script's own argument after the
  // command, never part of the script.
  function openApp(contactId) {
    Quickshell.execDetached(["/bin/sh", "-c",
      'if [ -n "$1" ] && "$0" open --help 2>/dev/null | grep -q CONTACT_ID; then set -- open "$1"; else set -- open; fi; '
      + 'command -v uwsm-app >/dev/null 2>&1 && exec uwsm-app -- "$0" "$@"; exec "$0" "$@"',
      backend.command, Contacts.contactId(contactId)])
  }

  Process {
    id: runner
    stdout: StdioCollector { id: output; waitForEnd: true; onStreamFinished: backend.part() }
    stderr: StdioCollector { id: errors; waitForEnd: true; onStreamFinished: backend.part() }
    onExited: function(exitCode, exitStatus) {
      backend.exitCode = exitCode
      backend.part()
    }
  }

  Timer {
    id: typing
    interval: backend.typingPause
    onTriggered: backend.pump()
  }

  // A command that does not answer is stopped, and said to have not answered.
  Timer {
    id: watchdog
    interval: backend.patience
    onTriggered: {
      backend.timedOut = true
      runner.running = false
    }
  }

  Process {
    id: copier
    command: ["/bin/sh", "-c", 'exec "$0"', backend.copyCommand]
    stdinEnabled: true
    onStarted: {
      write(backend.copying)
      // Closes its input: wl-copy reads to the end.
      stdinEnabled = false
    }
    onExited: function(exitCode, exitStatus) {
      copyPatience.stop()
      backend.copying = ""
      backend.copied(exitCode === 0)
    }
  }

  Timer {
    id: copyPatience
    interval: 3000
    onTriggered: copier.running = false
  }
}
