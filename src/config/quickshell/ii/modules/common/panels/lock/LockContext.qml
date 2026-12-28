import qs
import qs.services
import qs.modules.common
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Pam

Scope {
    id: root

    enum ActionEnum { Unlock, Poweroff, Reboot, Logout }

    signal shouldReFocus()
    signal unlocked(targetAction: var)
    signal failed()

    // These properties are in the context and not individual lock surfaces
    // so all surfaces can share the same state.
    property string currentText: ""
    property bool unlockInProgress: false
    property bool showFailure: false
    property string failureMessage: ""
    property bool fingerprintsConfigured: false
    property bool capsLockOn: false
    property var targetAction: LockContext.ActionEnum.Unlock
    property bool alsoInhibitIdle: false

    function resetTargetAction() {
        root.targetAction = LockContext.ActionEnum.Unlock;
    }

    function clearText() {
        root.currentText = "";
    }

    function resetClearTimer() {
        passwordClearTimer.restart();
    }

    function stopPam() {
        if (pam.active) {
            pam.abort();
        }
    }

    function stopFingerPam() {
        if (fingerPam.active) {
            fingerPam.abort();
        }
    }

    function reset() {
        passwordClearTimer.stop();
        root.resetTargetAction();
        root.clearText();
        root.unlockInProgress = false;
        root.showFailure = false;
        root.failureMessage = "";
        GlobalStates.screenUnlockFailed = false;
        GlobalStates.screenLockContainsCharacters = false;
        stopPam();
        stopFingerPam();
    }

    Timer {
        id: passwordClearTimer
        interval: 10000
        onTriggered: {
            root.clearText();
            root.resetTargetAction();
        }
    }

    onCurrentTextChanged: {
        if (currentText.length > 0) {
            showFailure = false;
            failureMessage = "";
            GlobalStates.screenUnlockFailed = false;
            passwordClearTimer.restart();
        } else {
            passwordClearTimer.stop();
        }
        GlobalStates.screenLockContainsCharacters = currentText.length > 0;
    }

    function tryUnlock(alsoInhibitIdle = false) {
        if (root.unlockInProgress || pam.active) {
            return;
        }
        root.alsoInhibitIdle = alsoInhibitIdle;
        root.showFailure = false;
        root.failureMessage = "";
        GlobalStates.screenUnlockFailed = false;
        root.unlockInProgress = true;

        const started = pam.start();
        if (!started) {
            root.unlockInProgress = false;
            root.showFailure = true;
            root.failureMessage = Translation.tr("Authentication error");
            GlobalStates.screenUnlockFailed = true;
            root.failed();
            Qt.callLater(() => root.shouldReFocus());
        }
    }

    function tryFingerUnlock() {
        if (root.fingerprintsConfigured && !fingerPam.active) {
            fingerPam.start();
        }
    }

    function pollCapsLock() {
        if (!capsLockProc.running) {
            capsLockProc.running = true;
        }
    }

    function scheduleCapsLockPoll() {
        capsLockDelayTimer.restart();
    }

    Process {
        id: capsLockProc
        command: [
            "sh", "-c",
            "for f in /sys/class/leds/*capslock*/brightness; do " +
            "  [ -r \"$f\" ] && [ \"$(cat \"$f\" 2>/dev/null)\" = '1' ] && echo 1 && exit 0; " +
            "done; echo 0"
        ]
        stdout: StdioCollector {
            onStreamFinished: root.capsLockOn = (this.text.trim() === "1")
        }
    }

    Timer {
        id: capsLockTimer
        interval: 600
        running: GlobalStates.screenLocked
        repeat: true
        triggeredOnStart: true
        onTriggered: root.pollCapsLock()
    }

    Timer {
        id: capsLockDelayTimer
        interval: 60
        repeat: false
        onTriggered: root.pollCapsLock()
    }

    Process {
        id: fingerprintCheckProc
        running: true
        command: ["bash", "-c", "fprintd-list $(whoami)"]
        stdout: StdioCollector {
            id: fingerprintOutputCollector
            onStreamFinished: {
                root.fingerprintsConfigured = fingerprintOutputCollector.text.includes("Fingerprints for user");
            }
        }
        onExited: (exitCode, exitStatus) => {
            if (exitCode !== 0) {
                root.fingerprintsConfigured = false;
            }
        }
    }

    // Uses system PAM (/etc/pam.d/login by default) for password verification.
    PamContext {
        id: pam

        // pam_unix will ask for a response for the password prompt
        onPamMessage: {
            if (this.responseRequired) {
                this.respond(root.currentText);
            }
        }

        onError: error => {
            console.warn("[LockContext] PAM error:", error);
        }

        // pam_unix won't send any important messages so all we need is the completion status.
        onCompleted: result => {
            if (result == PamResult.Success) {
                root.unlockInProgress = false;
                root.showFailure = false;
                root.failureMessage = "";
                GlobalStates.screenUnlockFailed = false;
                root.unlocked(root.targetAction);
                stopFingerPam();
            } else {
                root.clearText();
                root.unlockInProgress = false;
                GlobalStates.screenUnlockFailed = true;
                root.showFailure = true;
                root.failureMessage = (result == PamResult.MaxTries)
                    ? Translation.tr("Too many attempts")
                    : Translation.tr("Incorrect password");
                root.failed();
                Qt.callLater(() => root.shouldReFocus());
            }
        }
    }

    PamContext {
        id: fingerPam

        configDirectory: "pam"
        config: "fprintd.conf"

        onCompleted: result => {
            if (result == PamResult.Success) {
                root.unlocked(root.targetAction);
                stopFingerPam();
            } else if (result == PamResult.Error && GlobalStates.screenLocked) { // if timeout or etc..
                tryFingerUnlock();
            }
        }
    }
}