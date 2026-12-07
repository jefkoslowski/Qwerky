import AppKit
import Carbon
import QuartzCore

/// The three-step first run (Permissions, Shortcut, Try it), drawn after the canvas Version B onboarding prototype:
/// a numbered stepper across the top, left-aligned headings and option cards, Skip always available,
/// 14 pt / 200 ms slide transitions between steps, and an in-wizard practice checklist on the final step.
@MainActor
final class FirstRunController: NSObject, NSWindowDelegate {
    enum Step: Int, CaseIterable {
        case permissions, shortcut, tryIt

        var label: String {
            switch self {
            case .permissions: return "Permissions"
            case .shortcut: return "Shortcut"
            case .tryIt: return "Try it"
            }
        }
    }

    enum ShortcutChoice: Equatable {
        case shiftCommandSpace
        case replaceSpotlight
        case custom(Hotkey)
    }

    private static let windowWidth: CGFloat = 640
    private static let windowHeight: CGFloat = 520
    private static let horizontalInset: CGFloat = 40
    private static let contentWidth: CGFloat = windowWidth - horizontalInset * 2
    static let slideDistance: CGFloat = 14
    static let slideDuration: CFTimeInterval = 0.20

    unowned let host: SettingsHost
    /// Called once when the window ends; `tryIt` is true when completed via Done after practicing, false on Skip or close.
    var onFinish: (_ tryIt: Bool) -> Void = { _ in }
    /// Turns off Spotlight's ⌘Space shortcut when the person commits Replace Spotlight. Overridden in proofs to write a scratch plist.
    var disableSpotlight: () -> Bool = { SpotlightShortcut.disable() }

    private(set) var window: NSWindow?
    private(set) var step = Step.permissions
    private(set) var shortcutChoice: ShortcutChoice = .shiftCommandSpace
    /// Status message under the Shortcut options (e.g. a recorded or taken shortcut).
    private(set) var note = ""
    private(set) var noteIsWarning = false

    // Practice state for Step 3 (Try it).
    private(set) var practiceQuery = ""
    private(set) var practiceTypedSfi = false
    private(set) var practicePressedTab = false
    private(set) var practiceRan = false
    private(set) var practiceFocus = 0

    private let stepperBar = NSView()
    private let bodyContainer = NSView()
    private let footer = NSStackView()
    private var handlers: [Handler] = []
    private var finished = false
    private var recording: Any?
    private var practiceMonitor: Any?

    // Live references inside Step 3 so keystrokes update the mini tray and checklist without rebuilding the whole page.
    private var subjectTile: PracticeTileView?
    private var actionTile: PracticeTileView?
    private var checklistRows: [ChecklistRowView] = []

    init(host: SettingsHost) {
        self.host = host
        if host.prefs.hotkey == Hotkey.standard {
            self.shortcutChoice = .shiftCommandSpace
        } else if host.prefs.hotkey == Hotkey.spotlight {
            self.shortcutChoice = .replaceSpotlight
        } else {
            self.shortcutChoice = .custom(host.prefs.hotkey)
        }
        super.init()
    }

    func show() {
        if window == nil { build() }
        go(.permissions, animate: false)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func go(_ next: Step, animate: Bool = true) {
        let previous = step
        stopRecording()
        stopPracticeMonitor()
        step = next
        note = ""
        noteIsWarning = false
        if next == .tryIt {
            resetPractice()
        }
        render(slideFrom: animate && previous != next ? previous : nil)
        if next == .tryIt {
            installPracticeMonitor()
        }
    }

    func skip() {
        finish(tryIt: false)
    }

    func finish(tryIt: Bool) {
        guard !finished else { return }
        finished = true
        stopRecording()
        stopPracticeMonitor()
        window?.delegate = nil
        window?.close()
        onFinish(tryIt)
    }

    func windowWillClose(_ notification: Notification) { finish(tryIt: false) }
    /// Permissions can change in System Settings while this window waits.
    func windowDidBecomeKey(_ notification: Notification) { if step == .permissions { render(slideFrom: nil) } }

    // MARK: window

    private func build() {
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.windowWidth, height: Self.windowHeight),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        w.title = "Qwerky"
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.delegate = self

        let root = NSView()
        w.contentView = root

        stepperBar.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.wantsLayer = true
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 8
        footer.translatesAutoresizingMaskIntoConstraints = false

        [stepperBar, bodyContainer, footer].forEach(root.addSubview)

        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: Self.windowWidth),
            root.heightAnchor.constraint(equalToConstant: Self.windowHeight),

            stepperBar.topAnchor.constraint(equalTo: root.topAnchor, constant: 46),
            stepperBar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.horizontalInset),
            stepperBar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Self.horizontalInset),
            stepperBar.heightAnchor.constraint(equalToConstant: 24),

            bodyContainer.topAnchor.constraint(equalTo: stepperBar.bottomAnchor, constant: 26),
            bodyContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.horizontalInset),
            bodyContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Self.horizontalInset),
            bodyContainer.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -20),

            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.horizontalInset),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Self.horizontalInset),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -26),
            footer.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
        ])
        window = w
    }

    // MARK: render

    private func render(slideFrom previous: Step?) {
        handlers = []
        subjectTile = nil
        actionTile = nil
        checklistRows = []

        rebuildStepper()

        bodyContainer.subviews.forEach { $0.removeFromSuperview() }
        let page = buildStepPage()
        page.translatesAutoresizingMaskIntoConstraints = false
        page.wantsLayer = true
        bodyContainer.addSubview(page)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
            page.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor),
            page.bottomAnchor.constraint(lessThanOrEqualTo: bodyContainer.bottomAnchor),
        ])
        bodyContainer.layoutSubtreeIfNeeded()

        applySlideTransition(to: page, from: previous)
        rebuildFooter()
    }

    private func applySlideTransition(to page: NSView, from previous: Step?) {
        guard let previous, previous != step, !Motion.off else { return }
        if Motion.reduced {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = Shell.reducedDuration
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            page.layer?.add(fade, forKey: "stepFade")
            return
        }
        let dir: CGFloat = step.rawValue > previous.rawValue ? 1 : -1
        let dx = Self.slideDistance * dir
        let dur = Self.slideDuration

        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = dx
        slide.toValue = 0
        slide.duration = dur
        slide.timingFunction = CAMediaTimingFunction(name: .easeOut)

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = dur
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)

        let group = CAAnimationGroup()
        group.animations = [slide, fade]
        group.duration = dur
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        page.layer?.add(group, forKey: "stepSlide")
    }

    // MARK: stepper

    private func rebuildStepper() {
        stepperBar.subviews.forEach { $0.removeFromSuperview() }
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false

        var lines: [NSView] = []
        for (index, st) in Step.allCases.enumerated() {
            let completed = st.rawValue < step.rawValue
            let active = st == step
            let badge = stepperBadge(number: index + 1, active: active, completed: completed)
            let label = Widgets.label(
                st.label,
                size: 13,
                weight: (active || completed) ? .semibold : .regular,
                color: (active || completed) ? .labelColor : .secondaryLabelColor
            )
            label.setContentHuggingPriority(.required, for: .horizontal)
            let item = NSStackView(views: [badge, label])
            item.orientation = .horizontal
            item.alignment = .centerY
            item.spacing = 8
            row.addArrangedSubview(item)

            if index < Step.allCases.count - 1 {
                let line = FillView(fill: NSColor.dynamicTint(.labelColor, alpha: 0.18), radius: 0.5)
                line.translatesAutoresizingMaskIntoConstraints = false
                line.setContentHuggingPriority(.init(1), for: .horizontal)
                NSLayoutConstraint.activate([
                    line.heightAnchor.constraint(equalToConstant: 1),
                    line.widthAnchor.constraint(greaterThanOrEqualToConstant: 24),
                ])
                row.addArrangedSubview(line)
                lines.append(line)
            }
        }
        for i in 1..<lines.count {
            lines[i].widthAnchor.constraint(equalTo: lines[0].widthAnchor).isActive = true
        }

        stepperBar.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: stepperBar.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: stepperBar.trailingAnchor),
            row.centerYAnchor.constraint(equalTo: stepperBar.centerYAnchor),
        ])
    }

    private func stepperBadge(number: Int, active: Bool, completed: Bool) -> NSView {
        let size: CGFloat = 22
        let circle: FillView
        if completed {
            circle = FillView(fill: .systemGreen, radius: size / 2)
        } else if active {
            circle = FillView(fill: .controlAccentColor, radius: size / 2)
        } else {
            circle = FillView(fill: .clear, radius: size / 2, border: .tertiaryLabelColor, borderWidth: 1)
        }
        circle.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            circle.widthAnchor.constraint(equalToConstant: size),
            circle.heightAnchor.constraint(equalToConstant: size),
        ])
        if completed {
            let img = NSImageView(image: NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Done")?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .bold)) ?? NSImage())
            img.contentTintColor = .white
            img.translatesAutoresizingMaskIntoConstraints = false
            circle.addSubview(img)
            NSLayoutConstraint.activate([
                img.centerXAnchor.constraint(equalTo: circle.centerXAnchor),
                img.centerYAnchor.constraint(equalTo: circle.centerYAnchor),
            ])
        } else {
            let num = Widgets.label("\(number)", size: 12, weight: active ? .semibold : .medium, color: active ? .white : .secondaryLabelColor)
            num.translatesAutoresizingMaskIntoConstraints = false
            circle.addSubview(num)
            NSLayoutConstraint.activate([
                num.centerXAnchor.constraint(equalTo: circle.centerXAnchor),
                num.centerYAnchor.constraint(equalTo: circle.centerYAnchor),
            ])
        }
        return circle
    }

    // MARK: step pages

    private func buildStepPage() -> NSView {
        switch step {
        case .permissions: return permissionsPage()
        case .shortcut: return shortcutPage()
        case .tryIt: return tryItPage()
        }
    }

    private func pageHeading(_ title: String, _ subtitle: String) -> NSView {
        let t = Widgets.label(title, size: 24, weight: .bold, color: .labelColor, wrap: true, width: Self.contentWidth)
        let s = Widgets.label(subtitle, size: 13, color: .secondaryLabelColor, wrap: true, width: Self.contentWidth)
        let stack = NSStackView(views: [t, s])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        return stack
    }

    // MARK: step 1 — Permissions

    private func permissionsPage() -> NSView {
        let axAllowed = AXIsProcessTrusted()
        let fdaState = FullDiskAccess.state
        let fdaAllowed = fdaState == "Allowed"

        let axCard = permissionCard(
            symbol: "hand.raised.fill",
            iconColor: .systemBlue,
            title: "Accessibility",
            optionalTag: false,
            detail: "Lets Paste put text into the app in front. Needed for Clipboard and Text.",
            allowed: axAllowed,
            prominentAction: true,
            pane: "Privacy_Accessibility"
        )
        let fdaCard = permissionCard(
            symbol: "externaldrive",
            iconColor: .systemGray,
            title: "Full Disk Access",
            optionalTag: true,
            detail: "Only to search folders macOS protects, such as Mail.",
            allowed: fdaAllowed,
            prominentAction: false,
            pane: "Privacy_AllFiles"
        )

        let stack = NSStackView(views: [
            pageHeading("Two permissions, both explained", "Qwerky works without them. Each one turns on one thing, and nothing leaves your Mac."),
            axCard,
            fdaCard,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.setCustomSpacing(20, after: stack.arrangedSubviews[0])
        return stack
    }

    private func permissionCard(
        symbol: String,
        iconColor: NSColor,
        title: String,
        optionalTag: Bool,
        detail: String,
        allowed: Bool,
        prominentAction: Bool,
        pane: String
    ) -> NSView {
        let card = FillView(fill: NSColor.dynamicTint(.labelColor, alpha: 0.05), radius: 12, border: .separatorColor)

        let icon = chip(symbol, iconColor, size: 36)

        let titleRow = NSStackView(views: [Widgets.label(title, size: 13, weight: .semibold)])
        titleRow.orientation = .horizontal
        titleRow.alignment = .firstBaseline
        titleRow.spacing = 6
        if optionalTag {
            titleRow.addArrangedSubview(Widgets.label("optional", size: 12, color: .secondaryLabelColor))
        }

        let detailLabel = Widgets.label(detail, size: 12, color: .secondaryLabelColor, wrap: true, width: 350)
        let textCol = NSStackView(views: [titleRow, detailLabel])
        textCol.orientation = .vertical
        textCol.alignment = .leading
        textCol.spacing = 3

        let trailing: NSView
        if allowed {
            let ok = Widgets.label("Allowed", size: 12, weight: .semibold, color: .systemGreen)
            ok.setContentHuggingPriority(.required, for: .horizontal)
            trailing = ok
        } else {
            let b = button("Allow…", accessibility: "Allow \(title)") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
            }
            if prominentAction {
                b.bezelColor = .controlAccentColor
            }
            b.setContentCompressionResistancePriority(.required, for: .horizontal)
            trailing = b
        }

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)

        let row = NSStackView(views: [icon, textCol, spacer, trailing])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 14
        row.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
            card.widthAnchor.constraint(equalToConstant: Self.contentWidth),
        ])
        return card
    }

    // MARK: step 2 — Shortcut

    private func shortcutPage() -> NSView {
        let shiftCard = shortcutOptionCard(
            choice: .shiftCommandSpace,
            keycaps: ["⇧", "⌘", "Space"],
            title: "Shift-Command-Space",
            badge: "recommended",
            detail: "Works next to Spotlight. Nothing else changes."
        )
        let spotlightCard = shortcutOptionCard(
            choice: .replaceSpotlight,
            keycaps: ["⌘", "Space"],
            title: "Replace Spotlight",
            badge: nil,
            detail: "We turn off Spotlight's shortcut for you. Spotlight stays in the menu bar."
        )

        let recordTitle = recording == nil ? "Record another shortcut…" : "Press the new shortcut…"
        let recordBtn = linkButton(recordTitle, accessibility: "Record another shortcut") { [unowned self] in
            toggleRecording()
        }

        var views: [NSView] = [
            pageHeading("How do you want to open Qwerky?", "Pick a shortcut. You can change it later in Settings › Keyboard."),
            shiftCard,
            spotlightCard,
            recordBtn,
        ]

        if case .custom(let k) = shortcutChoice {
            let customRow = NSStackView(views: [
                Widgets.label("Custom shortcut:", size: 12, color: .secondaryLabelColor),
                Widgets.keycaps(k.modifierSymbols + [k.keyName]),
            ])
            customRow.orientation = .horizontal
            customRow.alignment = .centerY
            customRow.spacing = 8
            views.append(customRow)
        }

        if !note.isEmpty {
            let n = Widgets.label(note, size: 12, color: noteIsWarning ? .systemOrange : .secondaryLabelColor, wrap: true, width: Self.contentWidth)
            views.append(n)
        }

        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.setCustomSpacing(20, after: views[0])
        stack.setCustomSpacing(14, after: spotlightCard)
        return stack
    }

    private func shortcutOptionCard(
        choice: ShortcutChoice,
        keycaps: [String],
        title: String,
        badge: String?,
        detail: String
    ) -> NSView {
        let selected = shortcutChoice == choice
        let card = ClickableCardView(
            fill: selected ? NSColor.dynamicTint(.controlAccentColor, alpha: 0.10) : NSColor.dynamicTint(.labelColor, alpha: 0.05),
            radius: 12,
            border: selected ? .controlAccentColor : .separatorColor,
            borderWidth: selected ? 1.5 : 0.5
        ) { [unowned self] in
            self.selectShortcutChoice(choice)
        }
        card.setAccessibilityRole(.radioButton)
        card.setAccessibilityLabel(title)
        card.setAccessibilityValue(selected ? 1 : 0)

        let radio = radioIndicator(selected: selected)
        let caps = Widgets.keycaps(keycaps)
        caps.translatesAutoresizingMaskIntoConstraints = false
        let capsSlot = NSView()
        capsSlot.translatesAutoresizingMaskIntoConstraints = false
        capsSlot.addSubview(caps)
        NSLayoutConstraint.activate([
            caps.leadingAnchor.constraint(equalTo: capsSlot.leadingAnchor),
            caps.centerYAnchor.constraint(equalTo: capsSlot.centerYAnchor),
            caps.topAnchor.constraint(greaterThanOrEqualTo: capsSlot.topAnchor),
            caps.bottomAnchor.constraint(lessThanOrEqualTo: capsSlot.bottomAnchor),
            capsSlot.widthAnchor.constraint(equalToConstant: 108),
        ])

        let titleRow = NSStackView(views: [Widgets.label(title, size: 13, weight: .semibold)])
        titleRow.orientation = .horizontal
        titleRow.alignment = .firstBaseline
        titleRow.spacing = 6
        if let badge {
            titleRow.addArrangedSubview(Widgets.label(badge, size: 12, weight: .medium, color: .controlAccentColor))
        }
        let detailLabel = Widgets.label(detail, size: 12, color: .secondaryLabelColor, wrap: true, width: 340)
        let textCol = NSStackView(views: [titleRow, detailLabel])
        textCol.orientation = .vertical
        textCol.alignment = .leading
        textCol.spacing = 3

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)

        let row = NSStackView(views: [radio, capsSlot, textCol, spacer])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 14
        row.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
            card.widthAnchor.constraint(equalToConstant: Self.contentWidth),
        ])
        return card
    }

    private func radioIndicator(selected: Bool) -> NSView {
        let outer = FillView(
            fill: selected ? .controlAccentColor : .clear,
            radius: 9,
            border: selected ? nil : .tertiaryLabelColor,
            borderWidth: 1.5
        )
        outer.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            outer.widthAnchor.constraint(equalToConstant: 18),
            outer.heightAnchor.constraint(equalToConstant: 18),
        ])
        if selected {
            let dot = FillView(fill: .white, radius: 3.5)
            dot.translatesAutoresizingMaskIntoConstraints = false
            outer.addSubview(dot)
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 7),
                dot.heightAnchor.constraint(equalToConstant: 7),
                dot.centerXAnchor.constraint(equalTo: outer.centerXAnchor),
                dot.centerYAnchor.constraint(equalTo: outer.centerYAnchor),
            ])
        }
        return outer
    }

    func selectShortcutChoice(_ choice: ShortcutChoice) {
        stopRecording()
        shortcutChoice = choice
        note = ""
        noteIsWarning = false
        render(slideFrom: nil)
    }

    /// Commits the selected shortcut on Step 2 and advances to Step 3.
    /// Spotlight's shortcut is only modified here (never when merely highlighting or skipping).
    @discardableResult
    func commitShortcutAndContinue() -> Bool {
        stopRecording()
        switch shortcutChoice {
        case .shiftCommandSpace:
            if host.prefs.hotkey == Hotkey.standard && host.hotkeyOK {
                go(.tryIt)
                return true
            }
            if host.setHotkey(Hotkey.standard) {
                go(.tryIt)
                return true
            }
            note = "\(Hotkey.standard.text) is already used by another app. Record another shortcut or choose Replace Spotlight."
            noteIsWarning = true
            render(slideFrom: nil)
            return false

        case .replaceSpotlight:
            if host.prefs.hotkey == Hotkey.spotlight && host.hotkeyOK {
                go(.tryIt)
                return true
            }
            let disabled = disableSpotlight()
            if host.setHotkey(Hotkey.spotlight) {
                go(.tryIt)
                return true
            }
            note = disabled
                ? "Spotlight's shortcut was turned off, but ⌘ Space is still held. Log out and back in, or record another shortcut."
                : "Could not turn off Spotlight's shortcut automatically. Turn it off in System Settings › Keyboard › Keyboard Shortcuts, or record another shortcut."
            noteIsWarning = true
            render(slideFrom: nil)
            return false

        case .custom:
            go(.tryIt)
            return true
        }
    }

    // MARK: step 3 — Try it

    private func tryItPage() -> NSView {
        let backdrop = PracticeBackdropView()
        backdrop.translatesAutoresizingMaskIntoConstraints = false

        // Mini Version B tray with Subject and Action tiles.
        let tray = PracticeTrayView()
        tray.translatesAutoresizingMaskIntoConstraints = false

        let subj = PracticeTileView()
        let act = PracticeTileView()
        subj.translatesAutoresizingMaskIntoConstraints = false
        act.translatesAutoresizingMaskIntoConstraints = false
        subjectTile = subj
        actionTile = act

        let tiles = NSStackView(views: [subj, act])
        tiles.orientation = .horizontal
        tiles.spacing = 6
        tiles.translatesAutoresizingMaskIntoConstraints = false
        tray.addSubview(tiles)
        NSLayoutConstraint.activate([
            subj.widthAnchor.constraint(equalToConstant: 102),
            subj.heightAnchor.constraint(equalToConstant: 108),
            act.widthAnchor.constraint(equalToConstant: 102),
            act.heightAnchor.constraint(equalToConstant: 108),
            tiles.leadingAnchor.constraint(equalTo: tray.leadingAnchor, constant: 8),
            tiles.trailingAnchor.constraint(equalTo: tray.trailingAnchor, constant: -8),
            tiles.topAnchor.constraint(equalTo: tray.topAnchor, constant: 8),
            tiles.bottomAnchor.constraint(equalTo: tray.bottomAnchor, constant: -8),
        ])

        let items = [
            ChecklistRowView(text: "Type sfi: Qwerky finds Safari"),
            ChecklistRowView(text: "Press ⇥ to pick a verb"),
            ChecklistRowView(text: "Press ↵ to run it"),
        ]
        checklistRows = items
        let checklist = NSStackView(views: items)
        checklist.orientation = .vertical
        checklist.alignment = .leading
        checklist.spacing = 14
        checklist.translatesAutoresizingMaskIntoConstraints = false

        let contentRow = NSStackView(views: [tray, checklist])
        contentRow.orientation = .horizontal
        contentRow.alignment = .centerY
        contentRow.spacing = 24
        contentRow.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(contentRow)
        NSLayoutConstraint.activate([
            backdrop.widthAnchor.constraint(equalToConstant: Self.contentWidth),
            backdrop.heightAnchor.constraint(equalToConstant: 176),
            contentRow.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: 20),
            contentRow.trailingAnchor.constraint(lessThanOrEqualTo: backdrop.trailingAnchor, constant: -20),
            contentRow.centerYAnchor.constraint(equalTo: backdrop.centerYAnchor),
        ])

        refreshPracticeViews(pulseAction: false)

        let stack = NSStackView(views: [
            pageHeading("Try it once", "Qwerky works like a sentence: first what, then what to do with it."),
            backdrop,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 20
        return stack
    }

    private func resetPractice() {
        practiceQuery = ""
        practiceTypedSfi = false
        practicePressedTab = false
        practiceRan = false
        practiceFocus = 0
    }

    private func refreshPracticeViews(pulseAction: Bool) {
        let safariIcon: NSImage? = {
            if FileManager.default.fileExists(atPath: "/Applications/Safari.app") {
                return NSWorkspace.shared.icon(forFile: "/Applications/Safari.app")
            }
            return NSImage(systemSymbolName: "safari.fill", accessibilityDescription: "Safari")
        }()

        if practiceTypedSfi {
            subjectTile?.configure(
                image: safariIcon,
                symbol: nil,
                title: "Safari",
                subtitle: "sfi",
                focused: practiceFocus == 0 && !practiceRan,
                completed: false
            )
        } else {
            subjectTile?.configure(
                image: nil,
                symbol: "magnifyingglass",
                title: "Subject",
                subtitle: practiceQuery.isEmpty ? "type sfi" : practiceQuery,
                focused: practiceFocus == 0,
                completed: false
            )
        }

        if practiceRan {
            actionTile?.configure(
                image: nil,
                symbol: "checkmark.circle.fill",
                title: "Opened",
                subtitle: "Safari",
                focused: false,
                completed: true
            )
            if pulseAction && !Motion.off && !Motion.reduced {
                actionTile?.pulse()
            }
        } else {
            actionTile?.configure(
                image: nil,
                symbol: "arrow.up.forward",
                title: "Open",
                subtitle: practiceFocus == 1 ? "↵" : "⇥",
                focused: practiceFocus == 1,
                completed: false
            )
        }

        if checklistRows.count == 3 {
            checklistRows[0].setDone(practiceTypedSfi)
            checklistRows[1].setDone(practicePressedTab)
            checklistRows[2].setDone(practiceRan)
        }
    }

    private func installPracticeMonitor() {
        stopPracticeMonitor()
        practiceMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let chars = event.charactersIgnoringModifiers ?? ""
            let code = event.keyCode
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let handled: Bool = MainActor.assumeIsolated {
                guard let self, self.step == .tryIt, self.window?.isKeyWindow == true else { return false }
                return self.handlePracticeKey(characters: chars, keyCode: code, modifiers: mods)
            }
            return handled ? nil : event
        }
    }

    private func stopPracticeMonitor() {
        if let m = practiceMonitor {
            NSEvent.removeMonitor(m)
            practiceMonitor = nil
        }
    }

    /// Processes a keystroke inside Step 3's practice sandbox. Returns true when consumed.
    @discardableResult
    func handlePracticeKey(characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) -> Bool {
        guard step == .tryIt else { return false }
        // Never intercept Command/Control/Option shortcuts (such as ⌘W or ⌘Q).
        if !modifiers.intersection([.command, .control, .option]).isEmpty { return false }

        if keyCode == UInt16(kVK_Tab) {
            if practiceRan { return true }
            if modifiers.contains(.shift) {
                practiceFocus = 0
                refreshPracticeViews(pulseAction: false)
                return true
            }
            if practiceTypedSfi {
                practiceFocus = 1
                practicePressedTab = true
                refreshPracticeViews(pulseAction: false)
            }
            return true
        }

        if keyCode == UInt16(kVK_Return) || keyCode == UInt16(kVK_ANSI_KeypadEnter) {
            if practiceRan {
                finish(tryIt: true)
                return true
            }
            if practiceTypedSfi && practicePressedTab {
                practiceRan = true
                refreshPracticeViews(pulseAction: true)
                rebuildFooter()
            }
            return true
        }

        if keyCode == UInt16(kVK_Delete) {
            if !practiceRan && !practiceQuery.isEmpty {
                practiceQuery.removeLast()
                if !practicePressedTab {
                    practiceTypedSfi = practiceQuery.contains("sfi")
                }
                refreshPracticeViews(pulseAction: false)
            }
            return true
        }

        guard !practiceRan, let scalar = characters.unicodeScalars.first, CharacterSet.letters.contains(scalar) else {
            return false
        }
        if practiceFocus == 0 && practiceQuery.count < 12 {
            practiceQuery.append(String(scalar).lowercased())
            if practiceQuery.contains("sfi") {
                practiceTypedSfi = true
            }
            refreshPracticeViews(pulseAction: false)
            return true
        }
        return false
    }

    // MARK: footer

    private func rebuildFooter() {
        footer.arrangedSubviews.forEach { footer.removeArrangedSubview($0); $0.removeFromSuperview() }

        let counter = Widgets.label("Step \(step.rawValue + 1) of \(Step.allCases.count)", size: 12, color: .secondaryLabelColor)
        footer.addArrangedSubview(counter)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        footer.addArrangedSubview(spacer)

        if step != .permissions {
            footer.addArrangedSubview(button("Back", accessibility: "Back") { [unowned self] in
                go(Step(rawValue: step.rawValue - 1)!)
            })
        }

        switch step {
        case .permissions:
            footer.addArrangedSubview(button("Skip", accessibility: "Skip setup") { [unowned self] in skip() })
            let next = button("Continue", accessibility: "Continue") { [unowned self] in go(.shortcut) }
            next.keyEquivalent = "\r"
            footer.addArrangedSubview(next)

        case .shortcut:
            footer.addArrangedSubview(button("Skip", accessibility: "Skip setup") { [unowned self] in skip() })
            let next = button("Continue", accessibility: "Continue") { [unowned self] in
                _ = commitShortcutAndContinue()
            }
            next.keyEquivalent = "\r"
            footer.addArrangedSubview(next)

        case .tryIt:
            if practiceRan {
                let done = button("Done", accessibility: "Done") { [unowned self] in finish(tryIt: true) }
                done.keyEquivalent = "\r"
                footer.addArrangedSubview(done)
            } else {
                // No Return keyEquivalent here so pressing ↵ during practice runs the checklist instead of skipping.
                let skipBtn = button("Skip", accessibility: "Skip setup") { [unowned self] in skip() }
                skipBtn.bezelColor = .controlAccentColor
                footer.addArrangedSubview(skipBtn)
            }
        }
    }

    // MARK: helpers & shortcut recording

    private func chip(_ symbol: String, _ color: NSColor, size: CGFloat) -> NSView {
        let c = FillView(fill: color, radius: size * 0.26)
        let img = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size * 0.48, weight: .semibold)) ?? NSImage())
        img.contentTintColor = .white
        img.translatesAutoresizingMaskIntoConstraints = false
        c.addSubview(img)
        NSLayoutConstraint.activate([
            c.widthAnchor.constraint(equalToConstant: size),
            c.heightAnchor.constraint(equalToConstant: size),
            img.centerXAnchor.constraint(equalTo: c.centerXAnchor),
            img.centerYAnchor.constraint(equalTo: c.centerYAnchor),
        ])
        return c
    }

    private func toggleRecording() {
        if recording != nil { stopRecording(); render(slideFrom: nil); return }
        recording = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask), code = e.keyCode
            let used: Bool = MainActor.assumeIsolated {
                guard let self else { return false }
                if code == UInt16(kVK_Escape) { self.stopRecording(); self.render(slideFrom: nil); return true }
                let mods = Hotkey.mask(flags)
                guard mods & UInt32(cmdKey | controlKey | optionKey) != 0 else { return false }
                self.stopRecording()
                self.use(Hotkey(key: UInt32(code), mods: mods))
                return true
            }
            return used ? nil : e
        }
        render(slideFrom: nil)
    }

    private func stopRecording() {
        if let m = recording { NSEvent.removeMonitor(m); recording = nil }
    }

    /// Sets a custom recorded shortcut; when another app holds it, says so and keeps the old one.
    func use(_ k: Hotkey) {
        if k == host.prefs.hotkey && host.hotkeyOK {
            note = "\(k.text) is already your shortcut."
            noteIsWarning = false
            syncChoice(for: k)
        } else if host.setHotkey(k) {
            note = "Shortcut set to \(k.text)."
            noteIsWarning = false
            syncChoice(for: k)
        } else {
            note = "\(k.text) is already used by another app" + (host.hotkeyOK ? ", so your shortcut stays \(host.prefs.hotkey.text). Try \(k.alternative.text)." : ". Record another shortcut.")
            noteIsWarning = true
        }
        render(slideFrom: nil)
    }

    private func syncChoice(for k: Hotkey) {
        if k == Hotkey.standard { shortcutChoice = .shiftCommandSpace }
        else if k == Hotkey.spotlight { shortcutChoice = .replaceSpotlight }
        else { shortcutChoice = .custom(k) }
    }

    private func button(_ title: String, accessibility: String? = nil, _ f: @escaping () -> Void) -> NSButton {
        let b = Widgets.button(title, keep: { handlers.append($0) }, f)
        if let accessibility { b.setAccessibilityLabel(accessibility) }
        return b
    }

    private func linkButton(_ title: String, accessibility: String, _ f: @escaping () -> Void) -> NSButton {
        let h = Handler { _ in f() }
        handlers.append(h)
        let b = NSButton(title: title, target: h, action: #selector(Handler.fire(_:)))
        b.isBordered = false
        b.attributedTitle = NSAttributedString(
            string: title,
            attributes: [.foregroundColor: NSColor.controlAccentColor, .font: NSFont.systemFont(ofSize: 13, weight: .medium)]
        )
        b.setAccessibilityLabel(accessibility)
        return b
    }
}

// MARK: supporting views

/// A rounded option card that supports pointer click, keyboard focus/Space, and VoiceOver press.
private final class ClickableCardView: NSView {
    private let fill: NSColor
    private let border: NSColor?
    private let borderWidth: CGFloat
    private let onClick: () -> Void

    init(fill: NSColor, radius: CGFloat, border: NSColor?, borderWidth: CGFloat, onClick: @escaping () -> Void) {
        self.fill = fill
        self.border = border
        self.borderWidth = borderWidth
        self.onClick = onClick
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = border == nil ? 0 : borderWidth
        setAccessibilityElement(true)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = fill.cgColor
            layer?.borderColor = border?.cgColor
            layer?.borderWidth = border == nil ? 0 : alignedBorderWidth(borderWidth)
        }
    }

    override func mouseDown(with event: NSEvent) {
        onClick()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == UInt16(kVK_Space) {
            onClick()
        } else {
            super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onClick()
        return true
    }
}

/// Atmospheric gradient card behind the Step 3 practice mini-tray and checklist, adapting to Dark and Light appearances.
private final class PracticeBackdropView: NSView {
    private let gradient = CAGradientLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        gradient.startPoint = CGPoint(x: 0, y: 0)
        gradient.endPoint = CGPoint(x: 1, y: 1)
        layer?.insertSublayer(gradient, at: 0)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        gradient.frame = bounds
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderWidth = alignedBorderWidth(0.5)
            if dark {
                gradient.colors = [
                    NSColor(srgbRed: 0.09, green: 0.10, blue: 0.15, alpha: 1).cgColor,
                    NSColor(srgbRed: 0.12, green: 0.14, blue: 0.24, alpha: 1).cgColor,
                ]
                layer?.borderColor = NSColor.white.withAlphaComponent(0.10).cgColor
            } else {
                gradient.colors = [
                    NSColor(srgbRed: 0.91, green: 0.93, blue: 0.98, alpha: 1).cgColor,
                    NSColor(srgbRed: 0.85, green: 0.89, blue: 0.97, alpha: 1).cgColor,
                ]
                layer?.borderColor = NSColor.black.withAlphaComponent(0.10).cgColor
            }
        }
    }
}

/// Mini tray frame behind the two practice tiles, adapting to Dark and Light appearances.
private final class PracticeTrayView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 18
        layer?.cornerCurve = .continuous
    }
    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (dark ? NSColor.black.withAlphaComponent(0.28) : NSColor.white.withAlphaComponent(0.72)).cgColor
            layer?.borderColor = (dark ? NSColor.white.withAlphaComponent(0.16) : NSColor.black.withAlphaComponent(0.12)).cgColor
            layer?.borderWidth = alignedBorderWidth(0.5)
        }
    }
}

/// One mini tile inside the Step 3 practice tray, matching Version B's ring-and-fill focus style.
@MainActor
private final class PracticeTileView: NSView {
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subLabel = NSTextField(labelWithString: "")
    private var isFocusedTile = false
    private var isCompletedTile = false
    private var usesSymbol = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.cornerCurve = .continuous

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.alignment = .center
        subLabel.font = .systemFont(ofSize: 11, weight: .regular)
        subLabel.alignment = .center

        let stack = NSStackView(views: [iconView, titleLabel, subLabel])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 4
        stack.setCustomSpacing(8, after: iconView)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 28),
            iconView.heightAnchor.constraint(equalToConstant: 28),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(image: NSImage?, symbol: String?, title: String, subtitle: String, focused: Bool, completed: Bool) {
        if let image {
            iconView.image = image
            iconView.contentTintColor = nil
            usesSymbol = false
        } else if let symbol {
            iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
                .withSymbolConfiguration(.init(pointSize: 22, weight: .regular))
            usesSymbol = true
        }
        titleLabel.stringValue = title
        subLabel.stringValue = subtitle
        isFocusedTile = focused
        isCompletedTile = completed
        needsDisplay = true
    }

    func pulse() {
        guard let layer else { return }
        let c = CGPoint(x: bounds.midX - layer.anchorPoint.x * bounds.width, y: bounds.midY - layer.anchorPoint.y * bounds.height)
        var m = CATransform3DMakeTranslation(c.x, c.y, 0)
        m = CATransform3DScale(m, 0.96, 0.96, 1)
        m = CATransform3DTranslate(m, -c.x, -c.y, 0)
        let anim = CABasicAnimation(keyPath: "transform")
        anim.fromValue = CATransform3DIdentity
        anim.toValue = m
        anim.duration = 0.06
        anim.autoreverses = true
        anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(anim, forKey: "practicePulse")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            titleLabel.textColor = .labelColor
            subLabel.textColor = .secondaryLabelColor
            if usesSymbol {
                iconView.contentTintColor = isCompletedTile ? .systemGreen : .labelColor
            }
            if isCompletedTile {
                layer?.backgroundColor = NSColor.systemGreen.withAlphaComponent(dark ? 0.22 : 0.16).cgColor
                layer?.borderColor = NSColor.systemGreen.cgColor
                layer?.borderWidth = alignedBorderWidth(Shell.ringWidth)
            } else if isFocusedTile {
                layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(dark ? 0.22 : 0.15).cgColor
                layer?.borderColor = NSColor.controlAccentColor.cgColor
                layer?.borderWidth = alignedBorderWidth(Shell.ringWidth)
            } else {
                layer?.backgroundColor = (dark ? NSColor.white.withAlphaComponent(0.10) : NSColor.white.withAlphaComponent(0.78)).cgColor
                layer?.borderColor = (dark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.10)).cgColor
                layer?.borderWidth = alignedBorderWidth(0.5)
            }
        }
    }
}

/// One checklist item in Step 3: hollow circle when pending, filled green checkmark when done.
@MainActor
private final class ChecklistRowView: NSView {
    private let circle = FillView(fill: .clear, radius: 9, border: .tertiaryLabelColor, borderWidth: 1.5)
    private let checkIcon = NSImageView()
    private let label: NSTextField
    private(set) var done = false

    init(text: String) {
        self.label = Widgets.label(text, size: 13, weight: .regular, color: .labelColor)
        super.init(frame: .zero)
        circle.translatesAutoresizingMaskIntoConstraints = false
        checkIcon.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Done")?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .bold))
        checkIcon.contentTintColor = .white
        checkIcon.isHidden = true
        checkIcon.translatesAutoresizingMaskIntoConstraints = false
        circle.addSubview(checkIcon)

        let row = NSStackView(views: [circle, label])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            circle.widthAnchor.constraint(equalToConstant: 18),
            circle.heightAnchor.constraint(equalToConstant: 18),
            checkIcon.centerXAnchor.constraint(equalTo: circle.centerXAnchor),
            checkIcon.centerYAnchor.constraint(equalTo: circle.centerYAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func setDone(_ isDone: Bool) {
        done = isDone
        if isDone {
            circle.fill = .systemGreen
            circle.border = nil
            circle.borderWidth = 0
            checkIcon.isHidden = false
            label.textColor = .secondaryLabelColor
        } else {
            circle.fill = .clear
            circle.border = .tertiaryLabelColor
            circle.borderWidth = 1.5
            checkIcon.isHidden = true
            label.textColor = .labelColor
        }
    }
}

/// Whether macOS gave Qwerky Full Disk Access, read by opening a file only that permission lets through.
enum FullDiskAccess {
    static var state: String {
        for f in ["/Library/Preferences/com.apple.TimeMachine.plist", NSHomeDirectory() + "/Library/Safari/Bookmarks.plist"] {
            let fd = open(f, O_RDONLY)
            if fd >= 0 { close(fd); return "Allowed" }
            if errno == EPERM || errno == EACCES { return "Not allowed" }
        }
        return "Unknown"
    }
}

// Hooks for the proof: they drive the window as a person would.
extension FirstRunController {
    private func allViews(_ root: NSView?) -> [NSView] { guard let root else { return [] }; return [root] + root.subviews.flatMap { allViews($0) } }
    @discardableResult func debugClick(_ title: String) -> Bool {
        guard let b = allViews(window?.contentView).compactMap({ $0 as? NSButton }).first(where: { $0.title == title }) else { return false }
        b.performClick(nil)
        return true
    }
    @discardableResult func debugClickCard(_ label: String) -> Bool {
        guard let card = allViews(window?.contentView).first(where: { $0.isAccessibilityElement() && $0.accessibilityLabel() == label }) else { return false }
        return card.accessibilityPerformPress()
    }
    var debugStepPageLayer: CALayer? { bodyContainer.subviews.first?.layer }
    var debugTexts: [String] { allViews(window?.contentView).compactMap { ($0 as? NSTextField)?.stringValue }.filter { !$0.isEmpty } }
    var debugButtonTitles: [String] { allViews(window?.contentView).compactMap { ($0 as? NSButton)?.title }.filter { !$0.isEmpty } }
    func captureScreen(to path: String) {
        guard let w = window else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-l", "\(w.windowNumber)", path]
        try? p.run(); p.waitUntilExit()
    }
    func debugSetAppearance(_ a: NSAppearance.Name?) { window?.appearance = a.flatMap { NSAppearance(named: $0) } }
}
