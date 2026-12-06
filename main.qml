import QtQuick 2.15
import QtQuick.Controls 2.15
import QtQuick.Layouts 1.15
import QtQuick.Window 2.15

ApplicationWindow {
    id: root
    visible: true
    width: 470
    height: 440
    minimumWidth: 410
    minimumHeight: 400

    property var ctrl: (typeof appCtrl !== "undefined" && appCtrl) ? appCtrl : null

    function tr(key) {
        if (ctrl && ctrl.strings && ctrl.strings[key] !== undefined) {
            return ctrl.strings[key];
        }
        return "";
    }

    title: tr("title")
    color: "#09090b"

    readonly property int tabHymns: 0
    readonly property int tabSermonette: 1
    readonly property int tabAnnouncements: 2
    readonly property int tabSpecialMusic: 3
    readonly property int tabSermon: 4
    property int activeTab: tabSermonette
    property bool showSettings: false
    property int spellcheckRequestCounter: 0

    Component.onCompleted: focusActiveTabInput()

    // Only the hymns tab needs a taller window
    onActiveTabChanged: {
        var tall = activeTab === tabHymns
        minimumHeight = tall ? 570 : 400
        height = tall ? 590 : 440
    }

    function focusActiveTabInput() {
        if (activeTab === tabHymns) hymnsSpeakerInput.inputItem.forceActiveFocus();
        else if (activeTab === tabSpecialMusic) specialMusicTitleInput.inputItem.forceActiveFocus();
        else if (activeTab === tabAnnouncements) annSpeakerInput.inputItem.forceActiveFocus();
        else if (activeTab === tabSermonette) srmTitleInput.inputItem.forceActiveFocus();
        else mainTitleInput.inputItem.forceActiveFocus();
    }

    readonly property var tabNames: ["hymns", "sermonette", "announcements", "special_music", "sermon"]
    readonly property int tabCount: tabNames.length

    function navigateTab(direction) {
        activeTab = (activeTab + direction + tabCount) % tabCount;
        focusActiveTabInput();
    }

    // Ctrl+L → next tab, Ctrl+H → previous tab (always active)
    Shortcut { sequence: "Ctrl+L"; onActivated: root.navigateTab(+1) }
    Shortcut { sequence: "Ctrl+H"; onActivated: root.navigateTab(-1) }

    // Arrow keys → tab navigation when text input is not focused
    Shortcut { sequence: "Right"; onActivated: root.navigateTab(+1) }
    Shortcut { sequence: "Left";  onActivated: root.navigateTab(-1) }

    // Small button used inside the spelling popup
    component SpellAction: ToolButton {
        property bool primary: false
        focusPolicy: Qt.NoFocus          // clicking must not take focus from the text field
        padding: 6
        implicitHeight: 28
        background: Rectangle {
            radius: 6
            color: parent.down ? "#3f3f46" : (parent.hovered ? "#2e2e33" : "transparent")
        }
        contentItem: Text {
            text: parent.text
            font.pixelSize: 13
            font.weight: parent.primary ? Font.DemiBold : Font.Normal
            color: parent.primary ? "#fafafa" : "#a1a1aa"
            verticalAlignment: Text.AlignVCenter
        }
    }

    // Dropdown for picking an OBS text source; the first entry means "none"
    component SourcePicker: ComboBox {
        id: pc
        property string outputKey: ""
        property var names: []
        readonly property string saved: (root.ctrl && root.ctrl.sources[outputKey]) || ""

        // "" (none), the saved name if OBS didn't list it, then OBS's text sources
        model: {
            var items = [""]
            if (saved && names.indexOf(saved) < 0) items.push(saved)
            return items.concat(names)
        }
        function sync() { currentIndex = Math.max(0, model.indexOf(saved)) }
        onModelChanged: sync()
        Component.onCompleted: sync()
        onActivated: (index) => { if (root.ctrl) root.ctrl.setSource(outputKey, model[index]) }

        implicitHeight: 32
        font.pixelSize: 12

        background: Rectangle {
            radius: 6
            color: "#18181b"
            border.color: pc.activeFocus ? "#52525b" : "#27272a"
            border.width: 1
        }
        contentItem: Text {
            leftPadding: 10
            rightPadding: 26
            text: pc.currentIndex > 0 ? pc.displayText : root.tr("text_none")
            color: pc.currentIndex > 0 ? "#fafafa" : "#71717a"
            font: pc.font
            elide: Text.ElideRight
            verticalAlignment: Text.AlignVCenter
        }
        indicator: Text {
            x: pc.width - width - 10
            anchors.verticalCenter: parent.verticalCenter
            text: "▾"
            color: "#71717a"
            font.pixelSize: 11
        }
        delegate: ItemDelegate {
            id: del
            width: pc.width - 8
            height: 30
            highlighted: pc.highlightedIndex === index
            contentItem: Text {
                text: index === 0 ? root.tr("text_none") : modelData
                color: index === 0 ? "#71717a" : "#fafafa"
                font.pixelSize: 12
                elide: Text.ElideRight
                verticalAlignment: Text.AlignVCenter
            }
            background: Rectangle {
                radius: 6
                color: del.highlighted ? "#1e293b" : "transparent"
            }
        }
        popup: Popup {
            y: pc.height + 2
            width: pc.width
            implicitHeight: Math.min(contentItem.implicitHeight, 190) + 8
            padding: 4
            contentItem: ListView {
                clip: true
                implicitHeight: contentHeight
                model: pc.popup.visible ? pc.delegateModel : null
                currentIndex: pc.highlightedIndex
                ScrollBar.vertical: ScrollBar {}
            }
            background: Rectangle {
                radius: 8
                color: "#18181b"
                border.color: "#27272a"
            }
        }
    }

    // DRY Reusable Form Input Field Component
    component FormInput: ColumnLayout {
        id: comp
        property alias labelText: lbl.text
        property alias placeholderText: ph.text
        property alias text: inp.text
        property alias inputItem: inp
        property alias echoMode: inp.echoMode
        property alias trailingData: trailing.data   // optional item shown at the right edge of the box
        property bool spellcheckEnabled: false
        property string spellcheckLanguage: root.ctrl ? root.ctrl.language : "es"
        property var spellingIssues: []
        property var ignoredSpellings: []
        property int activeSpellcheckRequestId: 0
        readonly property real spellingScrollOffset: cursorMetrics.advanceWidth - inp.cursorRectangle.x
        signal accepted()

        property string lastText: ""
        // True while the user is typing; false once they move the cursor or leave the field.
        property bool editing: false
        property string cursorText: ""
        property bool popupDismissed: false

        // Like Docs/Word: never flag the word you are still typing.
        function isHidden(issue, editing, cursor, ignored) {
            if (ignored.indexOf(issue.word.toLocaleLowerCase()) >= 0) return true
            return editing && cursor >= issue.start && cursor <= issue.start + issue.length
        }

        // The flagged word under the cursor; the popup shows only for this one.
        readonly property var spellingIssue: {
            if (!spellcheckEnabled || editing || popupDismissed || !inp.activeFocus
                    || inp.selectedText.length > 0) return null
            var c = inp.cursorPosition
            for (var i = 0; i < spellingIssues.length; i++) {
                var issue = spellingIssues[i]
                if (ignoredSpellings.indexOf(issue.word.toLocaleLowerCase()) < 0
                        && c >= issue.start && c <= issue.start + issue.length)
                    return issue
            }
            return null
        }

        onSpellcheckLanguageChanged: {
            ignoredSpellings = []
            spellingIssues = []
            if (spellcheckEnabled) refreshSpelling()
        }

        // Keep underlines for words the edit didn't touch, shifting them if needed.
        // Returns the same array when nothing changed, so underlines aren't rebuilt.
        function keepIssues(issues, before, after) {
            var p = 0, s = 0, max = Math.min(before.length, after.length)
            while (p < max && before[p] === after[p]) p++
            while (s < max - p && before[before.length - 1 - s] === after[after.length - 1 - s]) s++
            var oldEnd = before.length - s, delta = after.length - before.length
            var letter = /[A-Za-zÀ-ÿ'’]/
            var out = [], same = true
            issues.forEach(function (i) {
                var start = i.start
                if (start + i.length > p) {
                    if (start < oldEnd) { same = false; return }
                    start += delta
                }
                var end = start + i.length
                if (after.slice(start, end) !== i.word
                        || letter.test(after.charAt(start - 1))
                        || letter.test(after.charAt(end))) { same = false; return }
                if (start !== i.start) same = false
                out.push(Object.assign({}, i, { start: start }))
            })
            return same ? issues : out
        }

        function refreshSpelling() {
            if (!spellcheckEnabled || !root.ctrl) return
            root.spellcheckRequestCounter += 1
            activeSpellcheckRequestId = root.spellcheckRequestCounter
            root.ctrl.checkSermonTitle(inp.text, activeSpellcheckRequestId)
        }

        function replaceSpelling(suggestion) {
            if (!spellingIssue || !suggestion) return
            var issue = spellingIssue
            inp.text = inp.text.slice(0, issue.start) + suggestion
                    + inp.text.slice(issue.start + issue.length)
            inp.cursorPosition = issue.start + suggestion.length
            spellcheckTimer.stop()
            refreshSpelling()
            inp.forceActiveFocus()
        }

        function ignoreSpelling() {
            if (!spellingIssue) return
            ignoredSpellings = ignoredSpellings.concat([spellingIssue.word.toLocaleLowerCase()])
        }

        function rememberSpelling() {
            if (!spellingIssue || !root.ctrl) return
            var word = spellingIssue.word
            ignoredSpellings = ignoredSpellings.concat([word.toLocaleLowerCase()])
            root.ctrl.rememberTitleWord(word)
            refreshSpelling()
        }

        spacing: 7
        Layout.fillWidth: true

        Label {
            id: lbl
            font.pixelSize: 13
            font.weight: Font.Medium
            font.family: "system-ui, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
            color: "#a1a1aa"
        }

        Rectangle {
            id: fieldBox
            Layout.fillWidth: true
            height: 38
            radius: 8
            color: "#18181b"
            border.width: 1
            border.color: inp.activeFocus ? "#52525b" : "#27272a"
            clip: true

            Behavior on border.color { ColorAnimation { duration: 100 } }

            // Whole box acts like the text field: I-beam cursor, click to focus
            MouseArea {
                anchors.fill: parent
                cursorShape: Qt.IBeamCursor
                onClicked: inp.forceActiveFocus()
            }

            TextInput {
                id: inp
                anchors.fill: parent
                anchors.leftMargin: 12
                anchors.rightMargin: trailing.width > 0 ? trailing.width + 20 : 12
                verticalAlignment: TextInput.AlignVCenter
                font.pixelSize: 14
                font.family: "system-ui, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
                color: "#fafafa"
                selectByMouse: true
                activeFocusOnTab: true
                onAccepted: comp.accepted()
                onTextEdited: comp.editing = true
                onTextChanged: {
                    if (comp.spellcheckEnabled) {
                        var kept = comp.keepIssues(comp.spellingIssues, comp.lastText, text)
                        if (kept !== comp.spellingIssues) comp.spellingIssues = kept
                        spellcheckTimer.restart()
                    }
                    comp.lastText = text
                }
                // Cursor moved without the text changing → user clicked or used arrows
                onCursorPositionChanged: {
                    if (text === comp.cursorText) comp.editing = false
                    comp.cursorText = text
                    comp.popupDismissed = false
                }
                onActiveFocusChanged: if (!activeFocus) comp.editing = false
                Keys.onEscapePressed: (event) => {
                    if (comp.spellingIssue) comp.popupDismissed = true
                    else event.accepted = false
                }

                Text {
                    id: ph
                    color: "#52525b"
                    font.pixelSize: 14
                    visible: !inp.text && !inp.activeFocus
                    anchors.fill: parent
                    verticalAlignment: Text.AlignVCenter
                }
            }

            TextMetrics {
                id: cursorMetrics
                font: inp.font
                text: inp.text.slice(0, inp.cursorPosition)
            }

            TextMetrics {
                id: activePrefix
                font: inp.font
                text: comp.spellingIssue ? inp.text.slice(0, comp.spellingIssue.start) : ""
            }

            // Red wavy underline, like Docs / Word / Chrome
            Repeater {
                model: comp.spellingIssues

                delegate: Canvas {
                    id: squiggle
                    property var issue: modelData
                    x: 12 + prefixMetrics.advanceWidth - comp.spellingScrollOffset
                    y: inp.cursorRectangle.y + inp.cursorRectangle.height - 2
                    width: Math.ceil(wordMetrics.advanceWidth)
                    height: 4
                    z: 2
                    visible: comp.spellcheckEnabled
                             && !comp.isHidden(issue, comp.editing, inp.cursorPosition, comp.ignoredSpellings)
                    antialiasing: true
                    onWidthChanged: requestPaint()
                    onPaint: {
                        var ctx = getContext("2d")
                        ctx.reset()
                        ctx.strokeStyle = "#ef4444"
                        ctx.lineWidth = 1.2
                        ctx.beginPath()
                        var step = 2
                        ctx.moveTo(0, height - 1)
                        for (var px = step, up = true; px <= width; px += step, up = !up)
                            ctx.lineTo(px, up ? 1 : height - 1)
                        ctx.stroke()
                    }

                    TextMetrics {
                        id: prefixMetrics
                        font: inp.font
                        text: inp.text.slice(0, squiggle.issue.start)
                    }

                    TextMetrics {
                        id: wordMetrics
                        font: inp.font
                        text: squiggle.issue.word
                    }
                }
            }

            // Suggestion card under the word, shown when the cursor is placed inside it
            Popup {
                id: spellPopup
                y: fieldBox.height + 4
                x: Math.max(0, Math.min(fieldBox.width - width,
                        12 + activePrefix.advanceWidth - comp.spellingScrollOffset - 6))
                padding: 4
                focus: false
                closePolicy: Popup.NoAutoClose
                visible: comp.spellingIssue !== null

                background: Rectangle {
                    radius: 8
                    color: "#1f1f23"
                    border.color: "#3f3f46"
                    border.width: 1
                }

                contentItem: Row {
                    spacing: 2

                    // Hunspell's suggestions, best first
                    Repeater {
                        model: comp.spellingIssue ? comp.spellingIssue.suggestions : []
                        SpellAction {
                            primary: true
                            text: modelData
                            onClicked: comp.replaceSpelling(modelData)
                        }
                    }
                    Rectangle {
                        visible: comp.spellingIssue !== null && comp.spellingIssue.suggestions.length > 0
                        width: 1; height: 18; color: "#3f3f46"
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    SpellAction {
                        text: root.tr("spell_ignore")
                        onClicked: comp.ignoreSpelling()
                    }
                    SpellAction {
                        text: root.tr("spell_remember")
                        onClicked: comp.rememberSpelling()
                    }
                }
            }

            Item {
                id: trailing
                anchors.right: parent.right
                anchors.rightMargin: 12
                anchors.verticalCenter: parent.verticalCenter
                width: childrenRect.width
                height: parent.height
            }
        }

        Timer {
            id: spellcheckTimer
            interval: 150
            repeat: false
            onTriggered: comp.refreshSpelling()
        }

        Connections {
            target: root.ctrl
            function onSermonTitleSpellcheckFinished(requestId, title, language, issues) {
                if (requestId === comp.activeSpellcheckRequestId
                        && title === inp.text
                        && language === comp.spellcheckLanguage) {
                    if (JSON.stringify(issues) !== JSON.stringify(comp.spellingIssues))
                        comp.spellingIssues = issues
                }
            }
        }
    }

    // Compact numbered input for the five service hymns
    component HymnInput: RowLayout {
        id: hcomp
        property alias text: hin.text
        property alias inputItem: hin
        property string slotLabel: ""
        signal accepted()

        // Name shown beside a typed or saved number
        readonly property string hymnName: {
            if (!root.ctrl || !/^\d+$/.test(hin.text)) return ""
            var hit = root.ctrl.allHymns().find(h => h.number === Number(hin.text))
            return hit ? hit.title : ""
        }

        // Opens under the box, or above it when there isn't room below
        function openDropdown() {
            var needed = Math.min(results.length, 5) * 30 + 8
            var below = root.height - box.mapToItem(null, 0, box.height).y
            dropdown.y = below >= needed + 12 ? box.height + 4 : -needed - 4
            dropdown.open()
        }

        // Search dropdown state
        property var results: []
        property bool navigated: false

        function refresh() {
            results = root.ctrl ? root.ctrl.searchHymns(hin.text) : []
            navigated = false
            list.currentIndex = 0
            if (results.length > 0) openDropdown()
            else dropdown.close()
        }

        // Double-click: the whole list, scrolled to the current hymn
        function showAll() {
            results = root.ctrl ? root.ctrl.allHymns() : []
            navigated = false
            if (results.length === 0) return
            var current = results.findIndex(h => h.number === Number(hin.text))
            list.currentIndex = Math.max(0, current)
            openDropdown()
            list.forceLayout()
            list.positionViewAtIndex(list.currentIndex, ListView.Center)
            hin.selectAll()
        }

        // Fills in the highlighted hymn. A typed number is never swapped
        // for a different one unless it was picked with the arrows or mouse.
        function choose() {
            var hit = results[list.currentIndex]
            var typed = hin.text.trim()
            if (hit && (navigated || (typed !== "" && !/^\d+$/.test(typed)) || Number(typed) === hit.number))
                hin.text = String(hit.number)
            dropdown.close()
        }

        function move(step) {
            navigated = true
            list.currentIndex = Math.max(0, Math.min(list.count - 1, list.currentIndex + step))
        }

        spacing: 10
        Layout.fillWidth: true

        Rectangle {
            id: box
            Layout.fillWidth: true
            height: 38
            radius: 8
            color: "#18181b"
            border.width: 1
            border.color: hin.activeFocus ? "#5b7db1" : "#27272a"

            Behavior on border.color { ColorAnimation { duration: 100 } }

            MouseArea {
                anchors.fill: parent
                cursorShape: Qt.IBeamCursor
                onClicked: hin.forceActiveFocus()
            }

            Text {
                x: 12
                width: 60
                anchors.verticalCenter: parent.verticalCenter
                text: hcomp.slotLabel
                elide: Text.ElideRight
                font.pixelSize: 13
                font.weight: Font.Medium
                color: "#a1a1aa"
            }

            TextInput {
                id: hin
                anchors.fill: parent
                anchors.leftMargin: 80
                anchors.rightMargin: 12
                verticalAlignment: TextInput.AlignVCenter
                font.pixelSize: 14
                font.family: "system-ui, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
                color: "#fafafa"
                selectionColor: "#2f4a73"
                selectedTextColor: "#fafafa"
                selectByMouse: true
                activeFocusOnTab: true
                clip: true
                onTextEdited: hcomp.refresh()
                // Select everything on entering the box, so typing replaces it
                onActiveFocusChanged: {
                    if (activeFocus) Qt.callLater(hin.selectAll)
                    else dropdown.close()
                }

                TapHandler {
                    onTapped: (point, button) => {
                        if (tapCount === 2) {
                            hin.forceActiveFocus()
                            Qt.callLater(hcomp.showAll)
                        }
                    }
                }
                onAccepted: hcomp.accepted()

                Keys.onPressed: (event) => {
                    if (!dropdown.visible) return
                    if (event.key === Qt.Key_Down) hcomp.move(1)
                    else if (event.key === Qt.Key_Up) hcomp.move(-1)
                    else if (event.key === Qt.Key_Escape) dropdown.close()
                    else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                        hcomp.choose()
                        hcomp.accepted()
                    } else return
                    event.accepted = true
                }
            }

            Text {
                x: 122
                width: parent.width - 134
                anchors.verticalCenter: parent.verticalCenter
                text: hcomp.hymnName
                color: "#a1a1aa"
                font.pixelSize: 13
                elide: Text.ElideRight
            }

            Popup {
                id: dropdown
                width: box.width
                margins: 8          // keeps it inside the window
                padding: 4
                focus: false        // typing stays in the input
                closePolicy: Popup.CloseOnPressOutsideParent

                background: Rectangle {
                    radius: 8
                    color: "#18181b"
                    border.color: "#27272a"
                }

                contentItem: ListView {
                    id: list
                    implicitHeight: Math.min(count, 5) * 30
                    model: hcomp.results
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    ScrollBar.vertical: ScrollBar {}

                    delegate: Rectangle {
                        width: ListView.view.width
                        height: 30
                        radius: 6
                        color: ListView.isCurrentItem ? "#1e293b" : "transparent"

                        Text {
                            x: 10
                            anchors.verticalCenter: parent.verticalCenter
                            text: modelData.number
                            color: "#8fb0e0"
                            font.pixelSize: 12
                            font.weight: Font.DemiBold
                        }
                        Text {
                            x: 46
                            width: parent.width - 54
                            anchors.verticalCenter: parent.verticalCenter
                            text: modelData.title
                            color: "#fafafa"
                            font.pixelSize: 12
                            elide: Text.ElideRight
                        }
                        MouseArea {
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onPositionChanged: list.currentIndex = index
                            onClicked: {
                                list.currentIndex = index
                                hcomp.navigated = true
                                hcomp.choose()
                            }
                        }
                    }
                }
            }
        }
    }

    Item {
        anchors.fill: parent
        anchors.margins: 30

        ColumnLayout {
            anchors.fill: parent
            spacing: 16
            opacity: root.showSettings ? 0.2 : 1.0
            enabled: !root.showSettings

            Behavior on opacity { NumberAnimation { duration: 150 } }

            // Header - Settings icon pinned to right edge
            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: Math.max(headerTextCol.height, settingsBtn.height)

                Column {
                    id: headerTextCol
                    anchors.left: parent.left
                    anchors.right: settingsBtn.left
                    anchors.rightMargin: 16
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 4

                    Label {
                        text: tr("title")
                        font.pixelSize: 20
                        font.weight: Font.DemiBold
                        font.family: "system-ui, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
                        color: "#fafafa"
                    }

                    Label {
                        text: tr("subtitle")
                        font.pixelSize: 12
                        font.family: "system-ui, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
                        color: "#71717a"
                    }
                }

                Rectangle {
                    id: settingsBtn
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    width: 36
                    height: 36
                    radius: 8
                    color: settingsMouse.containsPress ? "#27272a" : (settingsMouse.containsMouse ? "#1f1f23" : "#141417")
                    border.color: "#27272a"
                    border.width: 1

                    Behavior on color { ColorAnimation { duration: 80 } }

                    Canvas {
                        anchors.centerIn: parent
                        width: 16
                        height: 16
                        antialiasing: true
                        onPaint: {
                            var ctx = getContext("2d");
                            ctx.reset();
                            ctx.strokeStyle = "#a1a1aa";
                            ctx.lineWidth = 1.5;
                            ctx.beginPath();
                            ctx.arc(8, 8, 4, 0, 2 * Math.PI);
                            ctx.stroke();

                            for (var i = 0; i < 6; i++) {
                                var angle = (i * Math.PI) / 3;
                                var x1 = 8 + Math.cos(angle) * 4.5;
                                var y1 = 8 + Math.sin(angle) * 4.5;
                                var x2 = 8 + Math.cos(angle) * 7.0;
                                var y2 = 8 + Math.sin(angle) * 7.0;
                                ctx.beginPath();
                                ctx.moveTo(x1, y1);
                                ctx.lineTo(x2, y2);
                                ctx.stroke();
                            }
                        }
                    }

                    MouseArea {
                        id: settingsMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.showSettings = true
                    }
                }
            }

            // Service sections
            Rectangle {
                Layout.fillWidth: true
                height: 36
                radius: 8
                color: "#141417"
                border.color: "#222226"
                border.width: 1

                RowLayout {
                    anchors.fill: parent
                    spacing: 0

                    Repeater {
                        model: [
                            { id: root.tabHymns, labelKey: "tab_hymns" },
                            { id: root.tabSermonette, labelKey: "tab_sermonette" },
                            { id: root.tabAnnouncements, labelKey: "tab_announcements" },
                            { id: root.tabSpecialMusic, labelKey: "tab_special_music" },
                            { id: root.tabSermon, labelKey: "tab_sermon" }
                        ]

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            radius: 7
                            color: root.activeTab === modelData.id ? "#27272a" : "transparent"

                            Behavior on color { ColorAnimation { duration: 100 } }

                            Text {
                                anchors.centerIn: parent
                                width: parent.width - 6
                                text: root.tr(modelData.labelKey)
                                color: root.activeTab === modelData.id ? "#fafafa" : "#71717a"
                                font.pixelSize: 12
                                font.weight: root.activeTab === modelData.id ? Font.DemiBold : Font.Normal
                                font.family: "system-ui, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
                                horizontalAlignment: Text.AlignHCenter
                                elide: Text.ElideRight
                            }

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    root.activeTab = modelData.id
                                    root.focusActiveTabInput()
                                }
                            }
                        }
                    }
                }
            }

            // Form Panels (DRY instances of FormInput)
            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: root.activeTab === root.tabHymns ? 320 : 160

                // 1. Hymns: director + five hymn numbers
                ColumnLayout {
                    anchors.fill: parent
                    spacing: 10
                    visible: root.activeTab === root.tabHymns

                    FormInput {
                        id: hymnsSpeakerInput
                        labelText: root.tr("hymns_speaker_label")
                        placeholderText: root.tr("hymns_speaker_placeholder")
                        onAccepted: hymn1Input.inputItem.forceActiveFocus()
                    }

                    Label {
                        text: root.tr("hymns_numbers_label")
                        font.pixelSize: 13
                        font.weight: Font.Medium
                        font.family: "system-ui, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
                        color: "#a1a1aa"
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 6

                        HymnInput {
                            id: hymn1Input
                            slotLabel: root.tr("hymn_slot_1")
                            text: root.ctrl ? String(root.ctrl.hymn1 || "") : ""
                            onAccepted: hymn2Input.inputItem.forceActiveFocus()
                        }
                        HymnInput {
                            id: hymn2Input
                            slotLabel: root.tr("hymn_slot_2")
                            text: root.ctrl ? String(root.ctrl.hymn2 || "") : ""
                            onAccepted: hymn3Input.inputItem.forceActiveFocus()
                        }
                        HymnInput {
                            id: hymn3Input
                            slotLabel: root.tr("hymn_slot_3")
                            text: root.ctrl ? String(root.ctrl.hymn3 || "") : ""
                            onAccepted: hymn4Input.inputItem.forceActiveFocus()
                        }
                        HymnInput {
                            id: hymn4Input
                            slotLabel: root.tr("hymn_slot_4")
                            text: root.ctrl ? String(root.ctrl.hymn4 || "") : ""
                            onAccepted: hymn5Input.inputItem.forceActiveFocus()
                        }
                        HymnInput {
                            id: hymn5Input
                            slotLabel: root.tr("hymn_slot_5")
                            text: root.ctrl ? String(root.ctrl.hymn5 || "") : ""
                            onAccepted: saveBtn.triggerSave()
                        }
                    }
                }

                // 2. Announcements: only speaker name needed
                ColumnLayout {
                    anchors.fill: parent
                    spacing: 14
                    visible: root.activeTab === root.tabAnnouncements

                    FormInput {
                        id: annSpeakerInput
                        labelText: root.tr("announcements_speaker_label")
                        placeholderText: root.tr("announcements_speaker_placeholder")
                        onAccepted: saveBtn.triggerSave()
                    }
                }

                // Optional service section. It stays available; leave both fields blank when unused.
                ColumnLayout {
                    anchors.fill: parent
                    spacing: 12
                    visible: root.activeTab === root.tabSpecialMusic

                    FormInput {
                        id: specialMusicTitleInput
                        labelText: root.tr("special_music_title_label")
                        placeholderText: root.tr("special_music_title_placeholder")
                        spellcheckEnabled: true
                        onAccepted: specialMusicPerformerInput.inputItem.forceActiveFocus()
                    }

                    FormInput {
                        id: specialMusicPerformerInput
                        labelText: root.tr("special_music_performer_label")
                        placeholderText: root.tr("special_music_performer_placeholder")
                        onAccepted: saveBtn.triggerSave()
                    }
                }

                // 2. Sermoncillo / Short Message: title & speaker
                ColumnLayout {
                    anchors.fill: parent
                    spacing: 12
                    visible: root.activeTab === root.tabSermonette

                    FormInput {
                        id: srmTitleInput
                        labelText: root.tr("sermonette_title_label")
                        placeholderText: root.tr("sermonette_title_placeholder")
                        spellcheckEnabled: true
                        onAccepted: srmSpeakerInput.inputItem.forceActiveFocus()
                    }

                    FormInput {
                        id: srmSpeakerInput
                        labelText: root.tr("sermonette_speaker_label")
                        placeholderText: root.tr("sermonette_speaker_placeholder")
                        onAccepted: saveBtn.triggerSave()
                    }
                }

                // 3. Main Sermon: title & speaker
                ColumnLayout {
                    anchors.fill: parent
                    spacing: 12
                    visible: root.activeTab === root.tabSermon

                    FormInput {
                        id: mainTitleInput
                        labelText: root.tr("sermon_title_label")
                        placeholderText: root.tr("sermon_title_placeholder")
                        spellcheckEnabled: true
                        onAccepted: mainSpeakerInput.inputItem.forceActiveFocus()
                    }

                    FormInput {
                        id: mainSpeakerInput
                        labelText: root.tr("sermon_speaker_label")
                        placeholderText: root.tr("sermon_speaker_placeholder")
                        onAccepted: saveBtn.triggerSave()
                    }
                }
            }

            Item { Layout.fillHeight: true }

            // Action Buttons
            RowLayout {
                Layout.fillWidth: true
                spacing: 10

                // Clear Button
                Rectangle {
                    id: clearBtn
                    Layout.preferredWidth: 84
                    Layout.preferredHeight: 38
                    radius: 7
                    color: clearMouse.containsPress ? "#27272a" : (clearMouse.containsMouse ? "#1f1f23" : "#18181b")
                    border.color: clearBtn.activeFocus ? "#71717a" : "#27272a"
                    border.width: 1
                    activeFocusOnTab: true

                    function triggerClear() {
                        if (root.activeTab === root.tabHymns) {
                            hymnsSpeakerInput.text = "";
                            hymn1Input.text = "";
                            hymn2Input.text = "";
                            hymn3Input.text = "";
                            hymn4Input.text = "";
                            hymn5Input.text = "";
                        } else if (root.activeTab === root.tabAnnouncements) {
                            annSpeakerInput.text = "";
                        } else if (root.activeTab === root.tabSpecialMusic) {
                            specialMusicTitleInput.text = "";
                            specialMusicPerformerInput.text = "";
                        } else if (root.activeTab === root.tabSermonette) {
                            srmTitleInput.text = "";
                            srmSpeakerInput.text = "";
                        } else {
                            mainTitleInput.text = "";
                            mainSpeakerInput.text = "";
                        }
                        root.focusActiveTabInput();
                    }

                    Keys.onReturnPressed: triggerClear()
                    Keys.onSpacePressed: triggerClear()

                    Text {
                        anchors.centerIn: parent
                        text: root.tr("clear_btn")
                        color: clearBtn.activeFocus ? "#ffffff" : "#a1a1aa"
                        font.pixelSize: 13
                        font.weight: Font.Medium
                        font.family: "system-ui, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
                    }

                    MouseArea {
                        id: clearMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: clearBtn.triggerClear()
                    }
                }

                // Save to OBS Button
                Rectangle {
                    id: saveBtn
                    Layout.fillWidth: true
                    Layout.preferredHeight: 38
                    radius: 7
                    color: saveMouse.containsPress ? "#d4d4d8" : (saveMouse.containsMouse ? "#e4e4e7" : "#fafafa")
                    border.color: saveBtn.activeFocus ? "#3b82f6" : "transparent"
                    border.width: saveBtn.activeFocus ? 2 : 0
                    activeFocusOnTab: true

                    function triggerSave() {
                        var saveError = root.ctrl ? root.ctrl.saveAll(
                            hymnsSpeakerInput.text,
                            annSpeakerInput.text,
                            specialMusicTitleInput.text,
                            specialMusicPerformerInput.text,
                            srmTitleInput.text,
                            srmSpeakerInput.text,
                            mainTitleInput.text,
                            mainSpeakerInput.text,
                            root.tabNames[root.activeTab]
                        ) : "";

                        if (saveError !== "") {
                            toast.showError(saveError);
                            return;
                        }

                        if (root.activeTab === root.tabHymns && root.ctrl) {
                            var error = root.ctrl.saveHymns(
                                hymn1Input.text,
                                hymn2Input.text,
                                hymn3Input.text,
                                hymn4Input.text,
                                hymn5Input.text
                            );
                            if (error !== "") {
                                toast.showError(error);
                                return;
                            }
                            toast.show(root.tr("hymns_saved_toast"));
                        } else {
                            toast.show(root.tr("saved_toast"));
                        }
                    }

                    Keys.onReturnPressed: triggerSave()
                    Keys.onSpacePressed: triggerSave()

                    Text {
                        anchors.centerIn: parent
                        text: root.tr("save_btn")
                        color: "#09090b"
                        font.pixelSize: 13
                        font.weight: Font.DemiBold
                        font.family: "system-ui, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
                    }

                    MouseArea {
                        id: saveMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: saveBtn.triggerSave()
                    }
                }
            }
        }

        // Settings Overlay Card
        Rectangle {
            id: settingsModal
            anchors.centerIn: parent
            width: parent.width + 12
            height: parent.height + 12
            radius: 12
            color: "#121215"
            border.color: "#27272a"
            border.width: 1
            visible: opacity > 0
            opacity: root.showSettings ? 1.0 : 0.0

            Behavior on opacity { NumberAnimation { duration: 140 } }

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: 24
                spacing: 18

                // Header with Close X
                Item {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 30

                    Label {
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter
                        text: root.tr("settings_title")
                        font.pixelSize: 17
                        font.weight: Font.DemiBold
                        font.family: "system-ui, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
                        color: "#fafafa"
                    }

                    Rectangle {
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        width: 28
                        height: 28
                        radius: 6
                        color: closeXMouse.containsPress ? "#27272a" : (closeXMouse.containsMouse ? "#1f1f23" : "transparent")

                        Text {
                            anchors.centerIn: parent
                            text: "✕"
                            font.pixelSize: 12
                            color: "#a1a1aa"
                        }

                        MouseArea {
                            id: closeXMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                root.showSettings = false
                                root.focusActiveTabInput()
                            }
                        }
                    }
                }

                Rectangle {
                    Layout.fillWidth: true
                    height: 1
                    color: "#222226"
                }

                Flickable {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    contentWidth: width
                    contentHeight: settingsBody.implicitHeight
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    ScrollBar.vertical: ScrollBar {}

                    ColumnLayout {
                        id: settingsBody
                        width: parent.width - 10
                        spacing: 18

                // Language Selector
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    Label {
                        text: root.tr("language_label")
                        font.pixelSize: 12
                        font.weight: Font.Medium
                        color: "#a1a1aa"
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        height: 36
                        radius: 7
                        color: "#18181b"
                        border.color: "#27272a"
                        border.width: 1

                        RowLayout {
                            anchors.fill: parent
                            spacing: 0

                            property string currentLang: (root.ctrl && root.ctrl.language) ? root.ctrl.language : "es"

                            // Spanish
                            Rectangle {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                radius: 6
                                color: parent.currentLang === "es" ? "#27272a" : "transparent"

                                Text {
                                    anchors.centerIn: parent
                                    text: "Español"
                                    color: parent.parent.currentLang === "es" ? "#fafafa" : "#71717a"
                                    font.pixelSize: 12
                                    font.weight: parent.parent.currentLang === "es" ? Font.DemiBold : Font.Normal
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: if (root.ctrl) root.ctrl.setLanguage("es")
                                }
                            }

                            // English
                            Rectangle {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                radius: 6
                                color: parent.currentLang === "en" ? "#27272a" : "transparent"

                                Text {
                                    anchors.centerIn: parent
                                    text: "English"
                                    color: parent.parent.currentLang === "en" ? "#fafafa" : "#71717a"
                                    font.pixelSize: 12
                                    font.weight: parent.parent.currentLang === "en" ? Font.DemiBold : Font.Normal
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: if (root.ctrl) root.ctrl.setLanguage("en")
                                }
                            }
                        }
                    }
                }

                // Output Folder Section
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    Label {
                        text: root.tr("output_folder_label")
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                        color: "#fafafa"
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        height: 38
                        radius: 7
                        color: "#18181b"
                        border.color: "#27272a"
                        border.width: 1

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 10
                            anchors.rightMargin: 10

                            Text {
                                text: (root.ctrl && root.ctrl.targetDirectory) ? root.ctrl.targetDirectory : "obs_output"
                                color: "#d4d4d8"
                                font.pixelSize: 11
                                elide: Text.ElideMiddle
                                Layout.fillWidth: true
                            }
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 8

                        Rectangle {
                            Layout.fillWidth: true
                            height: 32
                            radius: 6
                            color: browseMouse.containsPress ? "#27272a" : (browseMouse.containsMouse ? "#202024" : "#18181b")
                            border.color: "#27272a"
                            border.width: 1

                            Text {
                                anchors.centerIn: parent
                                text: root.tr("browse_btn")
                                color: "#d4d4d8"
                                font.pixelSize: 11
                                font.weight: Font.Medium
                            }

                            MouseArea {
                                id: browseMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: if (root.ctrl) root.ctrl.selectDirectory()
                            }
                        }

                        Rectangle {
                            visible: (root.ctrl && root.ctrl.isCustomDirectory) ? true : false
                            Layout.preferredWidth: 85
                            height: 32
                            radius: 6
                            color: resetMouse.containsPress ? "#27272a" : (resetMouse.containsMouse ? "#202024" : "#18181b")
                            border.color: "#27272a"
                            border.width: 1

                            Text {
                                anchors.centerIn: parent
                                text: root.tr("reset_btn")
                                color: "#a1a1aa"
                                font.pixelSize: 11
                            }

                            MouseArea {
                                id: resetMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: if (root.ctrl) root.ctrl.resetDirectory()
                            }
                        }
                    }
                }

                // Hymns Folder Section: where the hymn videos are, with a count to confirm the right folder
                ColumnLayout {
                    id: hymnsFolderSection
                    Layout.fillWidth: true
                    spacing: 8

                    property int found: 0
                    property bool sourcesOpen: false   // the five OBS source rows are folded away until needed
                    property var mediaNames: []

                    function refresh() {
                        found = root.ctrl ? root.ctrl.hymnCount() : 0
                    }

                    Component.onCompleted: refresh()

                    Connections {
                        target: root
                        function onShowSettingsChanged() {
                            if (root.showSettings) {
                                hymnsFolderSection.refresh()
                                if (hymnsFolderSection.sourcesOpen && root.ctrl) root.ctrl.refreshObsSources()
                            }
                        }
                    }

                    Connections {
                        target: root.ctrl
                        function onHymnsDirectoryChanged() { hymnsFolderSection.refresh() }
                        function onObsSourcesLoaded(text, media) { hymnsFolderSection.mediaNames = media }
                    }

                    Label {
                        text: root.tr("hymns_folder_label")
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                        color: "#fafafa"
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        height: 38
                        radius: 7
                        color: "#18181b"
                        border.color: "#27272a"
                        border.width: 1

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 10
                            anchors.rightMargin: 10

                            Text {
                                text: (root.ctrl && root.ctrl.hymnsDirectory) ? root.ctrl.hymnsDirectory : ""
                                color: "#d4d4d8"
                                font.pixelSize: 11
                                elide: Text.ElideMiddle
                                Layout.fillWidth: true
                            }

                            // Hymn count at the right edge of the box
                            Text {
                                text: root.tr("hymns_found").replace("{n}", hymnsFolderSection.found)
                                color: hymnsFolderSection.found > 0 ? "#4ade80" : "#ef4444"
                                font.pixelSize: 11
                                font.weight: Font.Medium
                            }
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 8

                        Rectangle {
                            Layout.fillWidth: true
                            height: 32
                            radius: 6
                            color: hymnsBrowseMouse.containsPress ? "#27272a" : (hymnsBrowseMouse.containsMouse ? "#202024" : "#18181b")
                            border.color: "#27272a"
                            border.width: 1

                            Text {
                                anchors.centerIn: parent
                                text: root.tr("browse_btn")
                                color: "#d4d4d8"
                                font.pixelSize: 11
                                font.weight: Font.Medium
                            }

                            MouseArea {
                                id: hymnsBrowseMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: if (root.ctrl) root.ctrl.selectHymnsDirectory()
                            }
                        }
                    }

                    // Which OBS media source plays each hymn slot; folded away so Settings stays short
                    Text {
                        text: (hymnsFolderSection.sourcesOpen ? "▾  " : "▸  ") + root.tr("hymn_sources_label")
                        color: "#a1a1aa"
                        font.pixelSize: 12
                        font.weight: Font.Medium

                        MouseArea {
                            anchors.fill: parent
                            anchors.margins: -4
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                hymnsFolderSection.sourcesOpen = !hymnsFolderSection.sourcesOpen
                                if (hymnsFolderSection.sourcesOpen && root.ctrl) root.ctrl.refreshObsSources()
                            }
                        }
                    }

                    Repeater {
                        model: (hymnsFolderSection.sourcesOpen && root.ctrl) ? root.ctrl.hymnOutputs : []

                        delegate: RowLayout {
                            Layout.fillWidth: true
                            spacing: 10

                            Text {
                                Layout.preferredWidth: 150
                                text: root.tr(modelData.label)
                                color: "#a1a1aa"
                                font.pixelSize: 12
                                elide: Text.ElideRight
                            }

                            SourcePicker {
                                Layout.fillWidth: true
                                outputKey: modelData.key
                                names: hymnsFolderSection.mediaNames
                            }
                        }
                    }
                }

                // OBS Connection
                ColumnLayout {
                    id: obsSection
                    Layout.fillWidth: true
                    spacing: 8

                    property string status: ""
                    property bool statusOk: false
                    property bool testing: false
                    property bool showPassword: false

                    function load() {
                        status = ""
                        showPassword = false
                        if (!root.ctrl) return
                        obsHostInput.text = root.ctrl.obsHost
                        obsPortInput.text = root.ctrl.obsPort
                        obsPasswordInput.text = root.ctrl.obsPassword
                    }

                    Component.onCompleted: load()

                    // Load when Settings opens, save when it closes
                    Connections {
                        target: root
                        function onShowSettingsChanged() {
                            if (root.showSettings) obsSection.load()
                            else if (root.ctrl) root.ctrl.setObsConfig(obsHostInput.text, obsPortInput.text, obsPasswordInput.text)
                        }
                    }

                    Connections {
                        target: root.ctrl
                        function onObsTestFinished(ok, message) {
                            obsSection.testing = false
                            obsSection.statusOk = ok
                            obsSection.status = message
                        }
                    }

                    Label {
                        text: root.tr("obs_section")
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                        color: "#fafafa"
                    }

                    // Host and port share one row
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 10

                        FormInput {
                            id: obsHostInput
                            labelText: root.tr("obs_host")
                            placeholderText: "127.0.0.1"
                        }
                        FormInput {
                            id: obsPortInput
                            Layout.fillWidth: false
                            Layout.preferredWidth: 90
                            labelText: root.tr("obs_port")
                            placeholderText: "4455"
                        }
                    }

                    // Password hidden by default, with a Show/Hide toggle inside the box
                    FormInput {
                        id: obsPasswordInput
                        labelText: root.tr("obs_password")
                        echoMode: obsSection.showPassword ? TextInput.Normal : TextInput.Password
                        trailingData: Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: root.tr(obsSection.showPassword ? "obs_hide" : "obs_show")
                            color: "#a1a1aa"
                            font.pixelSize: 12

                            MouseArea {
                                anchors.fill: parent
                                anchors.margins: -6
                                cursorShape: Qt.PointingHandCursor
                                onClicked: obsSection.showPassword = !obsSection.showPassword
                            }
                        }
                    }

                    // Test button: the result shows on the button itself
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 8

                        Rectangle {
                            Layout.fillWidth: true
                            height: 32
                            radius: 6
                            color: testMouse.containsPress ? "#27272a" : (testMouse.containsMouse ? "#202024" : "#18181b")
                            border.color: "#27272a"
                            border.width: 1

                            Text {
                                anchors.centerIn: parent
                                width: parent.width - 16
                                horizontalAlignment: Text.AlignHCenter
                                text: obsSection.testing ? root.tr("obs_testing")
                                      : (obsSection.status !== "" ? obsSection.status : root.tr("obs_test"))
                                color: (obsSection.testing || obsSection.status === "") ? "#d4d4d8"
                                       : (obsSection.statusOk ? "#4ade80" : "#ef4444")
                                font.pixelSize: 11
                                font.weight: Font.Medium
                                elide: Text.ElideRight
                            }

                            MouseArea {
                                id: testMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                enabled: !obsSection.testing
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    if (!root.ctrl) return
                                    obsSection.status = ""
                                    obsSection.testing = true
                                    root.ctrl.testObsConnection(obsHostInput.text, obsPortInput.text, obsPasswordInput.text)
                                }
                            }
                        }
                    }
                }

                // Text output: files, OBS (websocket) or both. Each output is mapped to an OBS text source once.
                ColumnLayout {
                    id: textSection
                    Layout.fillWidth: true
                    spacing: 8

                    property var obsNames: []
                    readonly property string mode: (root.ctrl && root.ctrl.textMode) ? root.ctrl.textMode : "files"
                    readonly property bool useObs: mode !== "files"

                    function refresh() {
                        if (useObs && root.ctrl) root.ctrl.refreshObsSources()
                    }

                    Connections {
                        target: root
                        function onShowSettingsChanged() { if (root.showSettings) textSection.refresh() }
                    }

                    Connections {
                        target: root.ctrl
                        function onObsSourcesLoaded(text, media) { textSection.obsNames = text }
                    }

                    Label {
                        text: root.tr("text_section")
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                        color: "#fafafa"
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 36
                        radius: 7
                        color: "#18181b"
                        border.color: "#27272a"
                        border.width: 1

                        RowLayout {
                            anchors.fill: parent
                            spacing: 0

                            Repeater {
                                model: [
                                    { id: "files", labelKey: "text_mode_files" },
                                    { id: "obs", labelKey: "text_mode_obs" },
                                    { id: "both", labelKey: "text_mode_both" }
                                ]

                                Rectangle {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    radius: 6
                                    color: textSection.mode === modelData.id ? "#27272a" : "transparent"

                                    Text {
                                        anchors.centerIn: parent
                                        text: root.tr(modelData.labelKey)
                                        color: textSection.mode === modelData.id ? "#fafafa" : "#71717a"
                                        font.pixelSize: 12
                                        font.weight: textSection.mode === modelData.id ? Font.DemiBold : Font.Normal
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            if (!root.ctrl) return
                                            root.ctrl.setTextMode(modelData.id)
                                            textSection.refresh()
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Text {
                        Layout.fillWidth: true
                        visible: textSection.useObs
                        text: root.tr("text_hint")
                        color: "#71717a"
                        font.pixelSize: 11
                        wrapMode: Text.Wrap
                    }

                    Repeater {
                        model: (textSection.useObs && root.ctrl) ? root.ctrl.textOutputs : []

                        delegate: RowLayout {
                            Layout.fillWidth: true
                            spacing: 10

                            Text {
                                Layout.preferredWidth: 150
                                text: root.tr(modelData.section) + " · " + root.tr(modelData.field)
                                color: "#a1a1aa"
                                font.pixelSize: 12
                                elide: Text.ElideRight
                            }

                            SourcePicker {
                                Layout.fillWidth: true
                                outputKey: modelData.key
                                names: textSection.obsNames
                            }
                        }
                    }
                }

                    }
                }

                // Done Button
                Rectangle {
                    Layout.fillWidth: true
                    height: 36
                    radius: 7
                    color: closeMouse.containsPress ? "#d4d4d8" : (closeMouse.containsMouse ? "#e4e4e7" : "#fafafa")

                    Text {
                        anchors.centerIn: parent
                        text: root.tr("close_btn")
                        color: "#09090b"
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                    }

                    MouseArea {
                        id: closeMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            root.showSettings = false
                            root.focusActiveTabInput()
                        }
                    }
                }
            }
        }
    }

    // Floating Toast Notification
    Rectangle {
        id: toast
        anchors.horizontalCenter: parent.horizontalCenter
        y: parent.height - height - 76
        width: toastContent.implicitWidth + 30
        height: 38
        radius: 19
        color: isError ? "#1c1012" : "#18181b"
        border.color: isError ? "#7f1d1d" : "#27272a"
        border.width: 1
        opacity: 0.0
        visible: opacity > 0

        property bool isError: false

        Behavior on opacity {
            NumberAnimation { duration: 150; easing.type: Easing.OutQuad }
        }
        Behavior on y {
            NumberAnimation { duration: 150; easing.type: Easing.OutQuad }
        }

        Row {
            id: toastContent
            anchors.centerIn: parent
            spacing: 8

            // Rounded badge in white with checkmark cutout / hole
            Canvas {
                id: toastIconCanvas
                width: 18
                height: 18
                anchors.verticalCenter: parent.verticalCenter
                antialiasing: true

                onPaint: {
                    var ctx = getContext("2d");
                    ctx.reset();

                    var cx = width / 2;
                    var cy = height / 2;
                    var radius = (width / 2) - 0.5;

                    ctx.fillStyle = toast.isError ? "#ef4444" : "#ffffff";
                    ctx.beginPath();
                    ctx.arc(cx, cy, radius, 0, 2 * Math.PI);
                    ctx.fill();

                    ctx.strokeStyle = toast.color;
                    ctx.lineWidth = 2.0;
                    ctx.lineCap = "round";
                    ctx.lineJoin = "round";

                    ctx.beginPath();
                    if (!toast.isError) {
                        ctx.moveTo(cx - 3.5, cy + 0.1);
                        ctx.lineTo(cx - 1.0, cy + 2.6);
                        ctx.lineTo(cx + 3.8, cy - 2.4);
                    } else {
                        ctx.moveTo(cx - 2.6, cy - 2.6);
                        ctx.lineTo(cx + 2.6, cy + 2.6);
                        ctx.moveTo(cx + 2.6, cy - 2.6);
                        ctx.lineTo(cx - 2.6, cy + 2.6);
                    }
                    ctx.stroke();
                }
            }

            Text {
                id: toastText
                text: ""
                color: "#f4f4f5"
                font.pixelSize: 13
                font.weight: Font.Medium
                font.family: "system-ui, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
                anchors.verticalCenter: parent.verticalCenter
            }
        }

        Timer {
            id: toastTimer
            interval: 1200
            onTriggered: {
                toast.opacity = 0.0
                toast.y = root.height - toast.height - 70
            }
        }

        function show(msg) {
            isError = false
            toastText.text = msg
            toast.y = root.height - toast.height - 76
            toast.opacity = 1.0
            toastIconCanvas.requestPaint()
            toastTimer.restart()
        }

        function showError(msg) {
            isError = true
            toastText.text = msg
            toast.y = root.height - toast.height - 76
            toast.opacity = 1.0
            toastIconCanvas.requestPaint()
            toastTimer.restart()
        }
    }
}
