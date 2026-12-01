import QtQuick
import qs.Commons as Commons
import qs.Ui

// The panel's place in the bar: an icon that opens it. It shows nothing of the contacts, runs nothing and starts no
// timer; the panel works without it, from a key bound to it.
BarWidget {
  id: root
  moduleName: "ferdousbhai.cloud-contacts"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  // The bar hands itself over as a plain QtObject; a var lets its run() be called without qmllint guessing.
  readonly property var host: root.bar

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰛋"
    tooltipText: strings.t("widget.tooltip")
    onPressed: function(mouseButton) {
      // The panel is the shell's to open, not this widget's, so one panel serves every monitor's bar and a key
      // opens it with the widget taken off the bar. The words are fixed: nothing read from anywhere is in them.
      if (root.host) root.host.run("omarchy-shell shell toggle ferdousbhai.cloud-contacts '{}'")
    }
  }
}
