pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Contacts.js" as Contacts

// Everything the panel draws and every key it answers: the words typed, the contacts they find, one contact's phone
// numbers and email addresses, and what to say when there is nothing to list. It is apart from the layer-shell
// window in Panel.qml so that dev/plugin.sh can load and drive it with no compositor.
//
// The names, labels and values shown are an address book's, which is other people's text: every Text is plain text.
BorderSurface {
  id: card

  required property var backend
  // "list" (the contacts found) or "detail" (one contact's values).
  property string view: "list"
  property string typed: ""
  // The row with the cursor, in each view; the list's is kept while a contact is looked at.
  property int selected: 0
  property int detailSelected: 0
  property var person: null
  // A value has just been copied: the panel says so for a moment, then closes.
  property bool confirming: false
  property bool copyFailed: false
  signal closeRequested()

  // The shell declares `menu` as a plain QtObject, which hides its colours from qmllint: read through a var once.
  readonly property var menu: Commons.Color.menu
  readonly property color ink: menu.text
  readonly property color accent: menu.selectedText
  readonly property string family: Style.font.menuFamily
  readonly property int rowHeight: Style.space(44)
  readonly property int headerHeight: Style.space(40)
  readonly property int footerHeight: Style.space(30)
  readonly property int gap: Style.spacing.md

  readonly property var rows: card.view === "detail" ? (card.person ? card.person.values : []) : card.backend.results
  readonly property int cursor: card.view === "detail" ? card.detailSelected : card.selected

  width: Style.space(560)
  height: contentTopInset + contentBottomInset + headerHeight + footerHeight + 2 * gap
    + Contacts.MAX_ROWS * rowHeight + Style.spacing.hairline * 2
  radius: Style.cornerRadius
  color: menu.background
  borderSpec: Border.surfaceSpec("menu", "border", menu.border, Math.max(1, Style.space(2)))
  padding: Style.spacing.panelPadding

  function dim(strength: real): color { return Qt.alpha(card.ink, strength) }
  function number(value: int): string { return Commons.I18n.formatNumber(value) }

  // The panel has just been summoned: it starts empty, whatever it showed last.
  function present() {
    view = "list"
    typed = ""
    selected = 0
    detailSelected = 0
    person = null
    confirming = false
    copyFailed = false
    confirmed.stop()
    backend.open()
    Qt.callLater(function() { keys.forceActiveFocus() })
  }

  function type(text: string) {
    typed = text.slice(0, Contacts.MAX_QUERY)
    selected = 0
    backend.setQuery(typed)
  }

  function move(step: int) {
    if (card.rows.length === 0) return
    var next = Math.max(0, Math.min(card.rows.length - 1, card.cursor + step))
    if (card.view === "detail") detailSelected = next
    else selected = next
    copyFailed = false
  }

  // Enter: a contact opens to its values, a value is copied. With no account linked there is one thing to do.
  function activate() {
    if (card.backend.link === "unlinked") return card.openApp()
    if (card.backend.link !== "ready" || card.rows.length === 0) return
    if (card.view === "list") {
      // Not while the rows are still an earlier word's: Enter right after a letter would open someone else.
      if (card.backend.answered !== card.backend.wanted) return
      person = card.rows[card.selected]
      detailSelected = 0
      view = "detail"
    } else {
      copyFailed = false
      card.backend.copy(card.rows[card.detailSelected].value)
    }
  }

  // Escape: back from a contact to the list, and from the list out of the panel.
  function back() {
    if (card.view === "detail" && !card.confirming) {
      view = "list"
      person = null
      copyFailed = false
    } else {
      card.close()
    }
  }

  function close() {
    confirmed.stop()
    card.closeRequested()
  }

  // Ctrl+O: the app's window, at the contact looked at, or at the row with the cursor once the rows answer what is
  // typed (as Enter waits for); with neither, the window as it is.
  function openApp() {
    var shown = null
    if (card.view === "detail") shown = card.person
    else if (card.backend.link === "ready" && card.backend.answered === card.backend.wanted) shown = card.rows[card.selected]
    card.backend.openApp(shown ? shown.id : "")
    card.close()
  }

  // What there is to say in place of rows: a title, and a line under it.
  readonly property string messageTitle: {
    switch (card.backend.link) {
    case "missing": return strings.t("state.missing.title")
    case "unlinked": return strings.t("state.unlinked.title")
    case "error": return strings.t("state.error.title")
    case "checking": return ""
    }
    if (card.view === "detail") return card.rows.length === 0 ? strings.t("state.noValues.title") : ""
    if (card.typed.trim() === "") return strings.t("state.start.title")
    // Only once the words on screen are the words answered: a search still on its way is not "no match".
    if (card.rows.length === 0 && card.backend.answered === card.backend.wanted)
      return strings.t("state.noMatch.title").arg(card.backend.answered)
    return ""
  }
  readonly property string messageDetail: {
    switch (card.backend.link) {
    case "missing": return strings.t("state.missing.detail")
    case "unlinked": return strings.t("state.unlinked.detail")
    case "error":
      if (card.backend.problemKind === "timeout") return strings.t("state.error.timeout")
      return card.backend.problemDetail !== "" ? card.backend.problemDetail : strings.t("state.error.detail")
    case "checking": return ""
    }
    if (card.view === "detail") return card.rows.length === 0 ? strings.t("state.noValues.detail") : ""
    if (card.typed.trim() === "")
      return card.backend.signedOut > 0
        ? strings.tn("notice.signedOut", card.backend.signedOut).arg(card.number(card.backend.signedOut))
        : ""
    if (card.rows.length === 0 && card.backend.answered === card.backend.wanted) return strings.t("state.noMatch.detail")
    return ""
  }

  // In place of the keys for a moment: what was just done, or what went wrong.
  readonly property string notice: card.confirming ? strings.t("notice.copied")
    : (card.copyFailed ? strings.t("notice.copyFailed") : "")
  // Beside the words typed, when more contacts match than the list has rows for.
  readonly property string more: card.view === "list" && card.backend.link === "ready" && card.rows.length > 0
      && card.backend.total > card.rows.length
    ? strings.tn("notice.more", card.backend.total).arg(card.number(card.rows.length)).arg(card.number(card.backend.total))
    : ""

  // Every key the view answers, so none has to be remembered. Keys stay as printed on the keyboard.
  readonly property var hints: {
    var open = {keys: "Ctrl O", label: strings.t("hint.openApp")}
    if (card.backend.link === "missing") return [{keys: "Esc", label: strings.t("hint.close")}]
    if (card.backend.link === "unlinked") return [{keys: "↵", label: strings.t("hint.openApp")}, {keys: "Esc", label: strings.t("hint.close")}]
    if (card.view === "detail")
      return [{keys: "↑ ↓", label: strings.t("hint.select")}, {keys: "↵", label: strings.t("hint.copy")}, open,
        {keys: "Esc", label: strings.t("hint.back")}]
    return [{keys: "↑ ↓", label: strings.t("hint.select")}, {keys: "↵", label: strings.t("hint.details")}, open,
      {keys: "Esc", label: strings.t("hint.close")}]
  }

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  Connections {
    target: card.backend
    function onResultsChanged() {
      if (card.view === "list") card.selected = 0
    }
    function onCopied(ok) {
      if (ok) {
        card.confirming = true
        confirmed.restart()
      } else {
        card.copyFailed = true
      }
    }
  }

  // Long enough to read one word, and no longer.
  Timer {
    id: confirmed
    interval: 700
    onTriggered: card.close()
  }

  // A click on the card is not a click outside it.
  MouseArea { anchors.fill: parent; onClicked: keys.forceActiveFocus() }

  Item {
    id: keys
    objectName: "contactsKeys"
    anchors.fill: parent
    focus: true

    Keys.priority: Keys.BeforeItem
    Keys.onPressed: function(event) {
      event.accepted = true
      if (event.key === Qt.Key_Escape) return card.back()
      // The panel is on its way out with the value copied: nothing else is taken.
      if (card.confirming) return
      if (event.key === Qt.Key_O && event.modifiers === Qt.ControlModifier) {
        if (card.backend.link !== "missing") card.openApp()
      } else if (event.key === Qt.Key_Up) {
        card.move(-1)
      } else if (event.key === Qt.Key_Down) {
        card.move(1)
      } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
        card.activate()
      } else if (card.view === "detail" && Util.readingKey(event) === Qt.Key_Left) {
        card.back()
      } else if (card.view !== "list") {
        // A contact's values are not typed into.
      } else if (Util.editsFilter(event, card.typed)) {
        card.type(Util.editedFilter(event, card.typed))
      } else if (!(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))
          && event.text.length > 0 && event.text.charCodeAt(0) >= 32 && event.text.charCodeAt(0) !== 127) {
        card.type(card.typed + event.text)
      } else {
        event.accepted = false
      }
    }
  }

  Column {
    anchors.fill: parent
    anchors.topMargin: card.contentTopInset
    anchors.rightMargin: card.contentRightInset
    anchors.bottomMargin: card.contentBottomInset
    anchors.leftMargin: card.contentLeftInset
    spacing: card.gap

    // What is typed, or the contact being looked at.
    Item {
      width: parent.width
      height: card.headerHeight

      Text {
        textFormat: Text.PlainText
        id: glyph
        anchors.left: parent.left
        anchors.leftMargin: Style.spacing.md
        anchors.verticalCenter: parent.verticalCenter
        text: card.view === "detail" ? "󰀄" : "󰍉"
        color: card.dim(0.6)
        font.family: card.family
        font.pixelSize: Style.font.iconLarge
      }
      Text {
        textFormat: Text.PlainText
        id: heading
        objectName: "contactsHeading"
        anchors.left: glyph.right
        anchors.leftMargin: Style.spacing.lg
        anchors.verticalCenter: parent.verticalCenter
        width: Math.min(implicitWidth, parent.width - x - count.width - 2 * Style.spacing.xl)
        readonly property bool placeholder: card.view === "list" && card.typed === ""
        text: card.view === "detail" ? ((card.person && card.person.name) || strings.t("row.noName"))
          : (placeholder ? strings.t("search.placeholder") : card.typed)
        color: card.ink
        opacity: placeholder ? 0.5 : 1
        font.family: card.family
        font.pixelSize: Style.font.heading
        elide: card.view === "detail" ? Text.ElideRight : Text.ElideLeft
      }
      Text {
        textFormat: Text.PlainText
        id: count
        objectName: "contactsMore"
        anchors.right: parent.right
        anchors.rightMargin: Style.spacing.md
        anchors.verticalCenter: parent.verticalCenter
        text: card.more
        color: card.dim(0.6)
        font.family: card.family
        font.pixelSize: Style.font.body
      }
      // Where the next letter goes.
      Rectangle {
        visible: card.view === "list" && card.backend.link === "ready"
        anchors.left: heading.placeholder ? heading.left : heading.right
        anchors.leftMargin: heading.placeholder ? 0 : Style.spacing.xxs
        anchors.verticalCenter: parent.verticalCenter
        width: Math.max(1, Style.space(2))
        height: Style.font.heading + Style.spacing.sm
        color: card.accent
      }
    }

    Rectangle { width: parent.width; height: Style.spacing.hairline; color: card.dim(0.12) }

    Item {
      width: parent.width
      height: Contacts.MAX_ROWS * card.rowHeight

      // A contact can have more values than there are rows: the list follows the cursor.
      ListView {
        id: list
        anchors.fill: parent
        visible: card.messageTitle === ""
        clip: true
        interactive: false
        model: card.rows
        currentIndex: card.cursor
        highlightFollowsCurrentItem: false
        onCurrentIndexChanged: positionViewAtIndex(currentIndex, ListView.Contain)

        delegate: Rectangle {
          id: row
          required property int index
          required property var modelData
          readonly property bool current: index === card.cursor
          readonly property bool isDetail: card.view === "detail"
          // A contact's first phone number, or first email address where it has no number: its values are kept
          // in that order. (As the view changes a row is, for a moment, a row of the other kind.)
          readonly property string first: !isDetail && modelData.values && modelData.values.length > 0
            ? modelData.values[0].value : ""

          width: list.width
          height: card.rowHeight
          radius: Style.cornerRadius
          color: current ? card.menu.selectedBackground : "transparent"

          Text {
            textFormat: Text.PlainText
            id: mark
            visible: row.isDetail
            anchors.left: parent.left
            anchors.leftMargin: Style.spacing.xl
            anchors.verticalCenter: parent.verticalCenter
            text: row.isDetail && row.modelData.kind === "email" ? "󰇰" : "󰏲"
            color: row.current ? card.accent : card.dim(0.6)
            font.family: card.family
            font.pixelSize: Style.font.icon
          }
          Text {
            textFormat: Text.PlainText
            id: main
            objectName: "contactsRow" + row.index
            anchors.left: row.isDetail ? mark.right : parent.left
            anchors.leftMargin: Style.spacing.xl
            anchors.verticalCenter: parent.verticalCenter
            width: Math.min(implicitWidth, parent.width - x - side.width - 2 * Style.spacing.xl)
            text: row.isDetail ? (row.modelData.value || "") : (row.modelData.name || strings.t("row.noName"))
            color: row.current ? card.accent : card.ink
            font.family: card.family
            font.pixelSize: Style.font.title
            elide: Text.ElideRight
          }
          Text {
            textFormat: Text.PlainText
            id: side
            objectName: "contactsSide" + row.index
            anchors.right: parent.right
            anchors.rightMargin: Style.spacing.xl
            anchors.verticalCenter: parent.verticalCenter
            width: Math.min(implicitWidth, parent.width * 0.5)
            horizontalAlignment: Text.AlignRight
            text: row.isDetail ? (row.modelData.label || "") : row.first
            color: card.dim(0.6)
            font.family: card.family
            font.pixelSize: Style.font.body
            elide: Text.ElideRight
          }
          MouseArea {
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: {
              if (card.confirming) return
              if (row.isDetail) card.detailSelected = row.index
              else card.selected = row.index
              card.activate()
            }
          }
        }
      }

      Column {
        visible: card.messageTitle !== ""
        anchors.centerIn: parent
        width: parent.width - 2 * Style.spacing.huge
        spacing: Style.spacing.lg

        Text {
          textFormat: Text.PlainText
          objectName: "contactsMessageTitle"
          width: parent.width
          text: card.messageTitle
          color: card.ink
          font.family: card.family
          font.pixelSize: Style.font.heading
          horizontalAlignment: Text.AlignHCenter
          wrapMode: Text.Wrap
          maximumLineCount: 2
          elide: Text.ElideRight
        }
        Text {
          textFormat: Text.PlainText
          objectName: "contactsMessageDetail"
          width: parent.width
          text: card.messageDetail
          color: card.dim(0.65)
          font.family: card.family
          font.pixelSize: Style.font.body
          horizontalAlignment: Text.AlignHCenter
          wrapMode: Text.Wrap
          maximumLineCount: 4
          elide: Text.ElideRight
        }
      }
    }

    Rectangle { width: parent.width; height: Style.spacing.hairline; color: card.dim(0.12) }

    Item {
      width: parent.width
      height: card.footerHeight

      Text {
        textFormat: Text.PlainText
        objectName: "contactsNotice"
        visible: text !== ""
        anchors.left: parent.left
        anchors.leftMargin: Style.spacing.md
        anchors.right: parent.right
        anchors.rightMargin: Style.spacing.md
        anchors.verticalCenter: parent.verticalCenter
        text: card.confirming ? "󰄬  " + card.notice : card.notice
        color: card.confirming ? card.accent : card.dim(0.75)
        font.family: card.family
        font.pixelSize: Style.font.body
        elide: Text.ElideRight
      }
      Row {
        visible: card.notice === ""
        anchors.left: parent.left
        anchors.leftMargin: Style.spacing.md
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.spacing.huge

        Repeater {
          model: card.hints

          Row {
            id: hint
            required property var modelData
            spacing: Style.spacing.md

            Text {
              textFormat: Text.PlainText
              text: hint.modelData.keys
              color: card.dim(0.85)
              font.family: card.family
              font.pixelSize: Style.font.bodySmall
              font.bold: true
            }
            Text {
              textFormat: Text.PlainText
              text: hint.modelData.label
              color: card.dim(0.6)
              font.family: card.family
              font.pixelSize: Style.font.bodySmall
            }
          }
        }
      }
    }
  }
}
