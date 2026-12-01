import Quickshell.Wayland
import QtQuick
import qs.Commons as Commons
import qs.Ui

// The plugin's panel: the shell loads it when it is summoned (a key bound to it, the bar icon, or
// `omarchy-shell shell toggle ferdousbhai.cloud-contacts`) and calls open() and close(). It is the window, as
// Omarchy's own emoji and clipboard pickers are theirs: a full-screen layer that takes the keyboard, dims the
// desktop and closes on a click outside. What is drawn in it is Card.qml, and what is run is Backend.qml.
Item {
  id: root

  property var shell: null
  property var manifest: null
  // The shell reads this to decide whether a key should open the panel or close it.
  property bool opened: false
  // The shell declares `menu` as a plain QtObject, which hides its colours from qmllint: read through a var.
  readonly property var menu: Commons.Color.menu

  function open(payloadJson) {
    root.opened = true
    card.present()
  }

  function close() {
    root.opened = false
    contacts.close()
  }

  // Closing from inside: the shell is told, so that the next key opens the panel instead of "closing" it again.
  function dismiss() {
    root.close()
    if (root.shell && typeof root.shell.hide === "function")
      root.shell.hide((root.manifest && root.manifest.id) || "ferdousbhai.cloud-contacts")
  }

  Backend { id: contacts }

  OverlayWindow {
    shown: root.opened
    WlrLayershell.namespace: "cloud-contacts-panel"

    Rectangle {
      anchors.fill: parent
      color: root.menu.scrim
    }
    MouseArea {
      anchors.fill: parent
      onClicked: root.dismiss()
    }
    Card {
      id: card
      anchors.centerIn: parent
      backend: contacts
      onCloseRequested: root.dismiss()
    }
  }
}
