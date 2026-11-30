import QtQuick
import "style"

// The Task Manager's end, force quit, pause and restart flow with its confirmation dialog. The logic
// (what a row asks for, the requests, the Ending marks, the notices) is EndTaskLogic, which imports
// no kit file so it can be tested on its own; this is the part that needs the kit: the dialog the
// logic asks for through confirmRequested and is answered through accept() and reject().
EndTaskLogic {
    id: flow

    dialogOpen: dialog.visible
    readonly property string dialogIcon: dialog.iconName   // the glyph the open dialog wears

    onConfirmRequested: request => {
        const plan = request.plan;
        dialog.title = plan.dialog.title;
        dialog.text = plan.dialog.text;
        dialog.acceptText = plan.dialog.acceptText;
        dialog.tone = plan.dialog.tone;
        dialog.iconName = plan.dialog.iconName || (request.kind === "restart" ? "refresh-cw" : "circle-stop");
        dialog.open();
    }

    GooseDialog {
        id: dialog
        onAccepted: flow.accept()
        onRejected: flow.reject()
    }
}
