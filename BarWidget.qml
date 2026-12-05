import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

BarWidget {
    id: root
    Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }
    component PlainText: Text {
        textFormat: Text.PlainText
        color: Commons.Color.foreground
        font.family: root.shellFont
        font.pixelSize: Style.font.bodySmall
    }
    readonly property string shellFont: bar ? bar.fontFamily : Style.font.family
    moduleName: "io.github.amiradelevich.fan"
    property var stats: ({
            rpm: [],
            temp: []
        })
    property var curves: []
    property bool backup: false
    property string error: ""
    readonly property bool busy: control.running
    readonly property string helper: "/usr/local/libexec/omarchy-fan"
    // Driver, helper and ec_sys are this plugin's business: the panel offers
    // its own setup.sh instead of pointing at a README.
    readonly property string setupScript: Qt.resolvedUrl("setup.sh").toString().replace(/^file:\/\//, "")
    // The EC state is read straight from the kernel, so the button works even
    // with an older helper still installed in /usr/local/libexec.
    property bool ecReady: false
    readonly property bool needsSetup: !ecReady || !stats.mode
    property string setupNote: ""
    function runSetup() {
        if (setup.running)
            return;
        error = "";
        setupNote = "";
        setup.running = true;
    }
    Process {
        id: setup
        command: ["/usr/bin/pkexec", "bash", root.setupScript]
        onExited: function(code) {
            root.setupNote = code === 0 ? strings.t("setupDone") : strings.t("setupFailed");
            if (!poll.running)
                poll.running = true;
        }
    }
    readonly property bool opened: popup.opened
    readonly property bool popoutSwitchClosing: popup.popoutSwitchClosing
    function open() {
        popup.controller.show();
    }
    function close() {
        popup.controller.hide();
    }
    function closeForPopoutSwitch() {
        popup.closeForPopoutSwitch();
    }
    function act(args) {
        if (busy)
            return;
        error = "";
        control.command = ["/usr/bin/pkexec", helper].concat(args);
        control.running = true;
    }
    function result(text) {
        try {
            var data = JSON.parse(text);
            if (data.error)
                error = data.error;
            if (data.rpm)
                stats = data;
            // A mode change can also rewrite the EC tables (Auto/Silent drop a
            // custom curve), so the editors must follow the helper's answer.
            if (data.curves) {
                if (!poll.running)
                    poll.running = true;
                curves = data.curves;
                backup = data.backup !== undefined ? data.backup : backup;
            }
        } catch (_) {
            error = "failed";
        }
    }
    function value(v, unit) {
        return v !== undefined && v !== null ? v + unit : "—";
    }
    Process {
        id: poll
        command: [root.helper, "metrics"]
        stdout: StdioCollector {
            onStreamFinished: if (text.length)
                root.result(text)
        }
    }
    Process {
        id: control
        stdout: StdioCollector {
            onStreamFinished: root.result(text)
        }
    }
    Timer {
        interval: 2000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: {
            if (!poll.running)
                poll.running = true;
            if (!ecCheck.running)
                ecCheck.running = true;
        }
    }
    Process {
        id: ecCheck
        command: ["/bin/cat", "/sys/module/ec_sys/parameters/write_support"]
        stdout: StdioCollector {
            onStreamFinished: root.ecReady = text.trim() === "Y"
        }
        stderr: StdioCollector {
            onStreamFinished: root.ecReady = false
        }
    }
    ShellIpc {
        target: "io.github.amiradelevich.fan"
        function open(): void {
            root.open();
        }
    }
    implicitWidth: button.implicitWidth
    implicitHeight: button.implicitHeight
    WidgetButton {
        id: button
        anchors.fill: parent
        bar: root.bar
        text: "󰈐 " + root.value(root.stats.rpm[0], "") + " / " + root.value(root.stats.rpm[1], "")
        tooltipText: strings.t("tooltip")
        onPressed: root.opened ? root.close() : root.open()
    }
    Panel {
        id: popup
        moduleName: root.moduleName
        manageIpc: false
        bar: root.bar
        KeyboardPanel {
            id: panel
            anchorItem: button
            owner: root
            bar: root.bar
            open: popup.opened
            contentWidth: panel.fittedContentWidth(Style.space(440))
            contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)
            content: Column {
                spacing: Style.space(8)
                PlainText {
                    text: "MSI Katana Fan"
                    font.pixelSize: Style.font.body
                }
                PlainText {
                    text: "CPU " + root.value(root.stats.temp[0], " °C") + "   ·   GPU " + root.value(root.stats.temp[1], " °C")
                }
                PlainText {
                    text: strings.t("fan1") + root.value(root.stats.rpm[0], strings.t("rpm")) + strings.t("fan2") + root.value(root.stats.rpm[1], strings.t("rpm"))
                }
                Flow {
                    width: parent.width
                    spacing: Style.space(4)
                    Repeater {
                        model: root.stats.modes || []
                        Button {
                            fontFamily: root.shellFont
                            required property string modelData
                            text: ({
                                    auto: "Auto",
                                    silent: "Silent",
                                    advanced: "Advanced"
                                })[modelData]
                            active: root.stats.mode === modelData
                            enabled: !root.busy && root.stats.modes.indexOf(modelData) >= 0
                            onClicked: root.act(["mode", modelData])
                        }
                    }
                    Button {
                        fontFamily: root.shellFont
                        text: "Cooler Boost"
                        visible: root.stats.boost === "on" || root.stats.boost === "off"
                        active: root.stats.boost === "on"
                        enabled: !root.busy && !!root.stats.mode
                        onClicked: root.act(["boost", active ? "off" : "on"])
                    }
                }
                Button {
                    fontFamily: root.shellFont
                    text: strings.t("read")
                    visible: !!root.stats.curveSupport
                    enabled: !root.busy && !!root.stats.mode
                    onClicked: root.act(["read"])
                }
                Button {
                    fontFamily: root.shellFont
                    text: setup.running ? strings.t("setupRunning") : strings.t("setup")
                    visible: root.needsSetup
                    enabled: !setup.running
                    onClicked: root.runSetup()
                }
                Repeater {
                    id: editors
                    model: root.curves
                    Column {
                        required property var modelData
                        required property int index
                        property alias points: points
                        width: parent.width
                        spacing: Style.space(4)
                        PlainText {
                            text: parent.index === 0 ? strings.t("cpu") : strings.t("gpu")
                        }
                        Row {
                            width: parent.width
                            spacing: Style.space(4)
                            Repeater {
                                id: points
                                model: parent.parent.modelData[0]
                                Column {
                                    id: point
                                    required property int modelData
                                    required property int index
                                    property alias input: field.text
                                    width: (parent.width - parent.spacing * 5) / 6
                                    PlainText {
                                        text: point.index === 0 ? strings.t("start") : point.modelData + " °C"
                                    }
                                    Rectangle {
                                        width: parent.width
                                        height: Style.space(28)
                                        radius: Style.cornerRadius
                                        color: Commons.Color.background
                                        border.color: Commons.Color.foreground
                                        TextInput {
                                            id: field
                                            font.family: root.shellFont
                                            font.pixelSize: Style.font.bodySmall
                                            anchors.fill: parent
                                            color: Commons.Color.foreground
                                            horizontalAlignment: TextInput.AlignHCenter
                                            verticalAlignment: TextInput.AlignVCenter
                                            selectByMouse: true
                                            maximumLength: 3
                                            validator: IntValidator {
                                                bottom: 0
                                                top: 100
                                            }
                                            text: point.parent.parent.modelData[1][point.index]
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                Flow {
                    width: parent.width
                    spacing: Style.space(4)
                    visible: root.curves.length === 2
                    Button {
                        fontFamily: root.shellFont
                        text: strings.t("apply")
                        enabled: !root.busy
                        onClicked: {
                            var args = ["apply"];
                            for (var i = 0; i < 2; ++i) {
                                var points = editors.itemAt(i).points;
                                for (var j = 0; j < 6; ++j)
                                    args.push(points.itemAt(j).input);
                            }
                            root.act(args);
                        }
                    }
                    Button {
                        fontFamily: root.shellFont
                        text: strings.t("restore")
                        enabled: root.backup && !root.busy
                        onClicked: root.act(["restore"])
                    }
                }
                PlainText {
                    width: parent.width
                    wrapMode: Text.WordWrap
                    visible: text.length > 0
                    text: root.setupNote !== "" ? root.setupNote : (root.error === "failed" ? strings.t("failed") : root.error) || (root.stats.mode ? "" : strings.t("unavailable"))
                }
            }
        }
    }
}
