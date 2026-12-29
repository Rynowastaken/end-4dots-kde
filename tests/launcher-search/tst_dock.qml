import QtQuick
import QtTest
import qs
import qs.services
import Quickshell
import dockfixture
Item {
  width:1000; height:720
  DockAppMenu { id: menu; width: 1000; height: 720 }
  TestCase {
    name:"DockInput"; when: windowShown
    property var field
    function init() {
      GlobalStates.overviewOpen = false
      menu.width = 1000
      menu.height = 720
      menu.show()
      field = findChild(menu,"launcherSearchField")
      verify(!!field)
      field.forceActiveFocus()
      tryVerify(()=>field.activeFocus)
      Quickshell.lastCommand = []
    }
    function cleanup() { menu.close() }
    function visibleBounds(item, parent) {
      const o = item.mapToItem(parent, 0, 0)
      return Qt.rect(o.x, o.y, item.width, item.height)
    }
    function geometryItem(name) {
      const object = findChild(menu, name)
      verify(!!object, "Missing geometry object " + name)
      return object
    }
    function geometryCase(viewWidth, viewHeight, minInputWidth) {
      menu.width = viewWidth
      menu.height = viewHeight
      const card = geometryItem("menuCard")
      const header = geometryItem("launcherHeader")
      const toolbar = geometryItem("searchTools")
      const lens = geometryItem("lensButton")
      const song = geometryItem("songRecognitionButton")
      const grid = geometryItem("launcherAppGrid")
      const results = geometryItem("launcherResults")
      tryCompare(card, "opacity", 1)
      // Qt Layout distributes space on the next polish. Wait to see actual bounds.
      wait(100)
      const headerBounds = visibleBounds(header, card)
      const fieldBounds = visibleBounds(field, card)
      const toolbarBounds = visibleBounds(toolbar, card)
      const lensBounds = visibleBounds(lens, card)
      const songBounds = visibleBounds(song, card)
      console.info("geometry", viewWidth, viewHeight, "header", headerBounds, "input", fieldBounds,
                   "toolbar", toolbarBounds, "grid", visibleBounds(grid, card))
      verify(header.height <= 52 && header.height >= 46, "Header not ~48px: " + header.height)
      verify(headerBounds.y >= 12 && headerBounds.y <= 20, "Header not at top of card")
      verify(field.width >= minInputWidth, "Clipped input: " + field.width)
      verify(fieldBounds.x + fieldBounds.width <= toolbarBounds.x, "Input overlaps toolbar")
      verify(toolbar.width <= 100 && toolbar.height <= header.height, "Toolbar grew to absorb row")
      verify(lens.visible && song.visible && lens.enabled && song.enabled)
      for (const [button, bounds] of [[lens, lensBounds], [song, songBounds]]) {
        verify(button.height >= 36 && button.height <= 44 && button.width >= 36 && button.width <= 44,
               "Toolbar button not ~40px")
        verify(bounds.y >= headerBounds.y && bounds.y + bounds.height <= headerBounds.y + headerBounds.height,
               "Toolbar button outside header")
        verify(bounds.x >= toolbarBounds.x && bounds.x + bounds.width <= toolbarBounds.x + toolbarBounds.width,
               "Toolbar button outside toolbar")
      }
      verify(lensBounds.x + lensBounds.width <= songBounds.x, "Toolbar buttons overlap")
      verify(headerBounds.x + headerBounds.width <= card.width, "Header clipped by right edge")
      const gridBounds = visibleBounds(grid, card)
      verify(grid.visible && !results.visible)
      verify(gridBounds.y >= headerBounds.y + headerBounds.height, "Grid overlaps header")
      verify(grid.width >= 210 && grid.height >= card.height * 0.65, "Grid collapsed")
      verify(gridBounds.y + grid.height <= card.height, "Grid clipped by card")
      field.text = ">Demo"
      tryVerify(() => results.visible && !grid.visible)
      tryCompare(results, "count", LauncherSearch.results.length)
      tryVerify(() => results.height >= card.height * 0.65)
      tryVerify(() => results.width >= card.width * 0.8)
      const resultBounds = visibleBounds(results, card)
      console.info("result geometry", viewWidth, viewHeight, resultBounds)

      verify(resultBounds.y >= headerBounds.y + headerBounds.height, "Results overlap header")
      verify(resultBounds.y + results.height <= card.height, "Results clipped by card")
      verify(results.width >= card.width * 0.8, "Results unnecessarily narrowed")
      verify(field.width >= minInputWidth - 40, "Query clear button collapsed input")
    }
    function test_geometry_805_by_682() {
      geometryCase(805, 682, 300)
    }
    function test_geometry_maximum_card() {
      geometryCase(1000, 900, 330)
    }
    function test_geometry_minimum_width() {
      geometryCase(508, 620, 150)
    }
    function test_toolbar_buttons_reachable() {
      const song = geometryItem("songRecognitionButton")
      const lens = geometryItem("lensButton")
      tryCompare(geometryItem("menuCard"), "opacity", 1)
      const initialCalls = SongRec.calls
      mouseClick(song)
      compare(SongRec.calls, initialCalls + 1)
      compare(menu.open, true)
      mouseClick(song)
      compare(SongRec.calls, initialCalls + 2)
      mouseClick(lens)
      compare(menu.open, false)
      compare(Quickshell.lastCommand.slice(-3).join(" "), "call region search")
    }
    function test_unmatched_enter_is_inert() {
      field.text = "a bad typo"
      keyClick(Qt.Key_Return)
      compare(menu.open,true)
      compare(Quickshell.lastCommand.length, 0)
    }
    function test_command_prefix_enter() {
      field.text = "$echo test"
      keyClick(Qt.Key_Return)
      compare(menu.open,false)
      compare(Quickshell.lastCommand[2], "echo test")
      compare(LauncherSearch.query,"")
    }
    function test_select_command_by_keyboard() {
      field.text = "unmatched"
      keyClick(Qt.Key_Up)
      keyClick(Qt.Key_Return)
      compare(menu.open,false)
      compare(Quickshell.lastCommand[2], "unmatched")
    }
    function test_emoji_and_tab() {
      field.text=":star"
      keyClick(Qt.Key_Tab)
      compare(field.text,"star")
      field.text=":star"
      keyClick(Qt.Key_Return)
      compare(Quickshell.clipboardText, "★")
      compare(menu.open,false)
    }
    function test_pending_math_enter_does_not_close() {
      field.text="=3*4"
      keyClick(Qt.Key_Return)
      compare(menu.open,true)
    }
    function test_close_does_not_clear_overview_query() {
      field.text=">Demo"
      GlobalStates.overviewOpen=true
      LauncherSearch.query="?other view"
      menu.close()
      compare(LauncherSearch.query,"?other view")
      compare(menu.results.length,0)
    }
    function test_escape_layers() {
      field.text=">Demo"
      keyClick(Qt.Key_Escape)
      compare(menu.open,true); compare(LauncherSearch.query,"")
      keyClick(Qt.Key_Escape); compare(menu.open,false)
    }
    function test_arrows_delete_clipboard_row() {
      field.text=";"
      keyClick(Qt.Key_Down)
      compare(menu.resultIndex,1)
      keyClick(Qt.Key_Delete,Qt.ShiftModifier)
      compare(Cliphist.deleted,"12\tPNG image"); compare(menu.open,true)
    }
  }
}
