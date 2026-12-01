.pragma library

// What the panel keeps of `cloud-contacts` output. Every word of it is someone else's: a contact's name is whatever
// a person (or a spammer's invitation) put in an address book. So nothing is used as it arrives: each text is cut to
// one bounded line, each list to a bounded length, and anything that is not the shape expected is dropped. None of
// it is ever part of a command, and every Text that shows it is plain text. The one thing handed back to the app is
// a contact's ID, as an argument of its own and only when it is written exactly as the app writes one.

// The rows the panel shows of a search; the command line has no limit of its own, so the rest is counted, not kept.
var MAX_ROWS = 8
// Phones and emails kept of one contact.
var MAX_VALUES = 12
var MAX_NAME = 80
var MAX_LABEL = 24
var MAX_VALUE = 120
var MAX_QUERY = 100
var MAX_DETAIL = 200
// A contact's ID as the app writes one, and the only shape handed back to it (`cloud-contacts open ID`): an account's
// name, a colon, and the account's own id in letters, digits and -._/:@+=~, as `valid_id` in the app's book.rs has it.
var CONTACT_ID = /^[a-z][a-z0-9-]{0,31}:[A-Za-z0-9._\/:@+=~-]{1,200}$/
// More output than any address book makes: past it the answer is refused unread.
var MAX_OUTPUT = 16 * 1024 * 1024

// One bounded line: control and invisible formatting characters out (a newline in a name, a right-to-left override
// that would make a value read as another), runs of blanks to one.
function line(value, limit) {
  if (typeof value !== "string") return ""
  var text = value.replace(/[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u2028-\u202e\u2060-\u206f\ufeff]/g, " ")
    .replace(/\s+/g, " ").trim()
  if (text.length <= limit) return text
  // Not through the middle of a pair of surrogates.
  var cut = text.slice(0, limit - 1)
  if (/[\ud800-\udbff]$/.test(cut)) cut = cut.slice(0, -1)
  return cut + "\u2026"
}

// What is typed, as it goes to the command: one line, bounded.
function query(text) {
  return line(String(text || ""), MAX_QUERY + 1).slice(0, MAX_QUERY).trim()
}

// The ID, or nothing: one of any other shape is not cut or cleaned into one.
function contactId(value) {
  return typeof value === "string" && CONTACT_ID.test(value) ? value : ""
}

function values(list, kind) {
  var out = []
  if (!Array.isArray(list)) return out
  for (var i = 0; i < list.length && out.length < MAX_VALUES; i++) {
    var entry = list[i]
    if (!entry || typeof entry !== "object") continue
    // A value is copied whole or not shown: one too long to be a number or an address is no use cut short.
    var value = line(entry.value, MAX_VALUE + 1)
    if (value === "" || value.length > MAX_VALUE) continue
    out.push({ kind: kind, label: line(entry.label, MAX_LABEL), value: value })
  }
  return out
}

function contact(entry) {
  if (!entry || typeof entry !== "object" || Array.isArray(entry)) return null
  var phones = values(entry.phones, "phone")
  var emails = values(entry.emails, "email")
  return { id: contactId(entry.id), name: line(entry.name, MAX_NAME), values: phones.concat(emails) }
}

// The JSON envelope a command wrote, or null: `{ok: true, data: ...}`.
function envelope(text) {
  if (typeof text !== "string" || text.length === 0 || text.length > MAX_OUTPUT) return null
  var parsed
  try {
    parsed = JSON.parse(text)
  } catch (error) {
    return null
  }
  return parsed && typeof parsed === "object" && !Array.isArray(parsed) && parsed.ok === true ? parsed : null
}

// `cloud-contacts --cached list --json -- QUERY`: the first contacts, and how many there were.
function listed(text) {
  var parsed = envelope(text)
  if (!parsed || !Array.isArray(parsed.data)) return null
  var rows = []
  for (var i = 0; i < parsed.data.length && rows.length < MAX_ROWS; i++) {
    var row = contact(parsed.data[i])
    if (row) rows.push(row)
  }
  return { rows: rows, total: Math.max(rows.length, parsed.data.length) }
}

// `cloud-contacts status --json`: how many accounts are linked, and how many of them are signed out.
function accounts(text) {
  var parsed = envelope(text)
  var list = parsed && parsed.data && typeof parsed.data === "object" ? parsed.data.accounts : null
  if (!Array.isArray(list)) return null
  var signedOut = 0
  for (var i = 0; i < list.length; i++)
    if (list[i] && typeof list[i] === "object" && list[i].signed_in === false) signedOut++
  return { linked: list.length, signedOut: signedOut }
}

// What a failed command said of itself on stderr (`{ok: false, error: {code, message}}`), as one line.
function failure(text) {
  if (typeof text !== "string" || text.length > MAX_OUTPUT) return ""
  try {
    var parsed = JSON.parse(text)
    if (parsed && parsed.error && typeof parsed.error === "object") return line(parsed.error.message, MAX_DETAIL)
  } catch (error) {
    // Not the error object: the first line of whatever it was.
  }
  return line(text.split("\n")[0], MAX_DETAIL)
}
