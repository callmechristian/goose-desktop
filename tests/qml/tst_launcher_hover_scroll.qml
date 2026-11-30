import QtQuick
import QtTest
import "../../home/.local/lib/goose-launcher/Search.js" as Search

// The GoOSe launcher's list in miniature (goose-launcher/main.qml): the arrows move the cursor
// and keep it in view (positionViewAtIndex Contain), and each row's hover MouseArea picks the
// row under the pointer. `guarded` rows pick only on real pointer movement (Search.pointerMoved),
// as the launcher does; unguarded rows show the bug: past the last visible row, the list scrolls
// and the cursor jumps back to the row under the resting pointer.
Item {
    id: top
    width: 400; height: 300

    component Palette: ListView {
        id: list
        property bool guarded: false
        property point pointerAt: Qt.point(-1, -1)
        function pointerMoved(item, x, y) {
            const at = item.mapToItem(null, x, y);
            const moved = Search.pointerMoved(pointerAt, at);
            pointerAt = at;
            return moved;
        }
        function move(delta) {
            currentIndex = Math.max(0, Math.min(count - 1, currentIndex + delta));
            positionViewAtIndex(currentIndex, ListView.Contain);
        }
        width: 200; height: 300
        clip: true
        model: 30
        keyNavigationEnabled: false
        boundsBehavior: Flickable.StopAtBounds
        delegate: Rectangle {
            id: row
            required property int index
            width: ListView.view.width; height: 40
            color: ListView.isCurrentItem ? "orange" : "white"
            MouseArea {
                id: pointer
                anchors.fill: parent
                acceptedButtons: Qt.NoButton
                hoverEnabled: true
                onPositionChanged: mouse => {
                    if (!list.guarded || list.pointerMoved(pointer, mouse.x, mouse.y))
                        list.currentIndex = row.index;
                }
            }
        }
    }
    Palette { id: before; x: 0 }
    Palette { id: after; x: 200; guarded: true }

    TestCase {
        name: "HoverScroll"
        when: windowShown

        function walkDown(list, offsetX) {
            list.currentIndex = 0;
            list.positionViewAtBeginning();
            wait(50);
            mouseMove(top, offsetX + 100, 2 * 40 + 20);     // the pointer rests on row 2
            wait(50);
            list.currentIndex = 0;                            // the search resets the cursor
            let seen = [];
            for (let i = 0; i < 12; ++i) {                    // past the last visible row (7)
                list.move(1);
                wait(50);
                seen.push(list.currentIndex);
            }
            return seen;
        }
        function test_arrows_past_the_edge() {
            const old = walkDown(before, 0);
            const fixed = walkDown(after, 200);
            console.log("old cursor:   " + old.join(" "));
            console.log("fixed cursor: " + fixed.join(" "));
            compare(fixed, [1,2,3,4,5,6,7,8,9,10,11,12], "the arrows walk the cursor down one row at a time");
            verify(old.join(" ") !== fixed.join(" "), "the old rows let the pointer take the cursor back");
        }
        function test_a_moving_pointer_still_picks() {
            after.currentIndex = 0; after.positionViewAtBeginning(); wait(50);
            mouseMove(top, 300, 20); wait(30);
            mouseMove(top, 300, 3 * 40 + 20); wait(30);
            compare(after.currentIndex, 3, "moving the pointer over a row picks it");
        }
    }
}
