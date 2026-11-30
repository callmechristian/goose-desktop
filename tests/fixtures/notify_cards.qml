import QtQuick
import Quickshell
import "History.js" as History

// For tests/test_notify.py (a scratch copy of goose-notify sits beside it, its kit linked from this repo): the card
// stack's clock. `now` only ticks while a card shows, so after a quiet stretch it is stale; the first new card must
// still measure its age against the real time (it showed "In 1 h" for a card that had just arrived).
// Logs PASS and FAIL lines, then ALL PASSED or FAILED n.
Scope {
    id: scope

    property int failures: 0
    function check(name, actual, expected) {
        if (JSON.stringify(actual) === JSON.stringify(expected))
            console.log("PASS " + name);
        else {
            failures++;
            console.log("FAIL " + name + ": got " + JSON.stringify(actual) + ", wanted " + JSON.stringify(expected));
        }
    }
    function data(id) {
        const row = History.describe({id: id, appName: "Mail", appIcon: "", desktopEntry: "thunderbird", summary: "Hello",
                                      body: "World", urgency: 1, expireTimeout: -1, image: "", hints: {}, actions: []}, Date.now());
        return History.cardData(row, 0);
    }
    readonly property double hour: 3600000

    NotificationCards {
        id: cards
    }

    property int at: 0
    readonly property var steps: [
        // A quiet stretch: no card shown, the clock an hour behind.
        () => {
            check("nothing shown, so the clock timer is not running", cards.clockRunning, false);
            cards.now = Date.now() - scope.hour;
            cards.present(scope.data(1), true, false);
        },
        () => {
            check("the first card after a quiet stretch gets a fresh clock", Math.abs(cards.now - Date.now()) < 5000, true);
            check("the timer runs while a card shows", cards.clockRunning, true);
        },
        // The same again for the next card, and for a replace of a shown card.
        () => { cards.now = Date.now() - scope.hour; cards.present(scope.data(2), true, false); },
        () => check("a second card reads the clock too", Math.abs(cards.now - Date.now()) < 5000, true),
        () => { cards.now = Date.now() - scope.hour; cards.present(scope.data(2), true, false); },
        () => check("a replace of a shown card does as well", Math.abs(cards.now - Date.now()) < 5000, true),
        () => { cards.leave(1); cards.leave(2); },
        () => {},
        () => {},
        () => {},
        () => {},
        () => {},
        () => {
            check("the cards left", cards.count, 0);
            check("the timer stops again with the last card", cards.clockRunning, false);
        }
    ]
    Timer {
        interval: 250
        running: true
        repeat: true
        onTriggered: {
            if (scope.at >= scope.steps.length) {
                stop();
                console.log(scope.failures === 0 ? "ALL PASSED" : "FAILED " + scope.failures);
                Qt.exit(scope.failures === 0 ? 0 : 1);
                return;
            }
            scope.steps[scope.at++]();
        }
    }
}
