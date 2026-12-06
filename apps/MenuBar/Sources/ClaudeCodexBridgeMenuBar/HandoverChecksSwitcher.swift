import AppKit
import BridgeCore
import SwiftUI

/// The summary determines the viewport height in both modes. Toggling changes
/// native panes, never the surrounding overview's layout or presentation state.
struct HandoverSummary: Equatable {
    enum Style { case heading, primary, secondary, warning }
    struct Line: Equatable { let text: String; let style: Style; init(_ text: String, _ style: Style) { self.text = text; self.style = style } }
    let evidence: [Line]
    let targets: [Line]
    let hasMilestones: Bool
}

struct HandoverChecksSwitcher: NSViewRepresentable {
    static func checksTitle(count: Int) -> String {
        "\(count) open \(count == 1 ? "check" : "checks") before sign-off"
    }

    let project: String
    let gates: [ProjectHandover.Gate]
    let expanded: Bool
    let remember: (Bool) -> Void
    let summary: HandoverSummary
    let wide: Bool
    let jumpToMilestones: () -> Void
    func makeNSView(context: Context) -> SwitcherView { SwitcherView() }
    func updateNSView(_ view: SwitcherView, context: Context) {
        view.configure(project: project, gates: gates, expanded: expanded,
                       summary: summary, wide: wide, jumpToMilestones: jumpToMilestones, remember: remember)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SwitcherView, context: Context) -> CGSize? {
        let width = max(1, proposal.width ?? 320)
        return NSSize(width: width, height: nsView.height(for: width))
    }

    final class SwitcherView: NSView {
        private let button = HandoverActionButton()
        private let summaryScroll = NSScrollView()
        private let detailScroll = NSScrollView()
        private let summaryDocument = SummaryDocument()
        private let details = GateDocument()
        private var project = ""
        private var gates: [ProjectHandover.Gate] = []
        private var summaryModel: HandoverSummary?
        private var twoColumns = false
        private var expanded = false
        private var remember: (Bool) -> Void = { _ in }
        override var isFlipped: Bool { true }

        override init(frame: NSRect) {
            super.init(frame: frame)
            for scroll in [summaryScroll, detailScroll] {
                scroll.drawsBackground = false
                scroll.hasVerticalScroller = true
                scroll.autohidesScrollers = true
                scroll.borderType = .noBorder
                addSubview(scroll)
            }
            summaryScroll.documentView = summaryDocument
            detailScroll.documentView = details
            detailScroll.setAccessibilityLabel("Sign-off checks")
            detailScroll.setAccessibilityIdentifier("bridge.project-handover.checks-content")
            button.isBordered = false
            button.alignment = .left
            button.font = .systemFont(ofSize: 13, weight: .semibold)
            button.cell?.wraps = true
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(toggle)
            button.setAccessibilityRole(.disclosureTriangle)
            button.setAccessibilityIdentifier("bridge.project-handover.open-checks")
            addSubview(button)
        }
        required init?(coder: NSCoder) { nil }
        func configure(project: String, gates: [ProjectHandover.Gate], expanded: Bool,
                       summary: HandoverSummary, wide: Bool, jumpToMilestones: @escaping () -> Void,
                       remember: @escaping (Bool) -> Void) {
            self.remember = remember
            let projectChanged = self.project != project
            let gatesChanged = self.gates != gates
            let remeasure = summaryModel != summary || twoColumns != wide || gatesChanged || projectChanged
            if projectChanged { self.project = project; self.expanded = expanded }
            summaryDocument.configure(summary, wide: wide, jump: jumpToMilestones)
            if gatesChanged {
                self.gates = gates
                details.setGates(gates)
            }
            if projectChanged || gatesChanged { showPane() }
            if remeasure {
                summaryModel = summary; twoColumns = wide
                invalidateIntrinsicContentSize(); needsLayout = true
            }
        }
        @objc private func toggle() {
            expanded.toggle()
            showPane()
            remember(expanded)
            NSAccessibility.post(element: button, notification: .valueChanged)
        }
        override func cancelOperation(_ sender: Any?) {
            if expanded { toggle() } else { super.cancelOperation(sender) }
        }
        private func showPane() {
            summaryScroll.isHidden = expanded
            detailScroll.isHidden = !expanded
            button.title = expanded ? "Back to evidence & dates" : HandoverChecksSwitcher.checksTitle(count: gates.count)
            button.setAccessibilityLabel(HandoverChecksSwitcher.checksTitle(count: gates.count))
            button.image = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
            button.setAccessibilityExpanded(expanded)
            button.setAccessibilityValue(NSNumber(value: expanded))
            button.setAccessibilityLinkedUIElements(expanded ? [detailScroll] : [])
            button.setAccessibilityHelp(expanded ? "Return to evidence and decision targets" : "Show sign-off checks")
        }
        private func measureSummary(width: CGFloat) -> CGFloat {
            max(1, summaryDocument.height(for: width))
        }
        private func buttonHeight(width: CGFloat) -> CGFloat {
            let titles = [HandoverChecksSwitcher.checksTitle(count: gates.count), "Back to evidence & dates"]
            let h = titles.map { title in
                (title as NSString).boundingRect(with: NSSize(width: max(1, width - 24), height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: button.font ?? NSFont.systemFont(ofSize: 13)]).height
            }.max() ?? 0
            return max(22, ceil(h) + 4)
        }
        func height(for width: CGFloat) -> CGFloat {
            // A narrow screen stacks evidence above dates; let an ordinary
            // plan show both groups before resorting to an inner scrollbar.
            let cap: CGFloat = twoColumns ? 340 : 570
            return min(cap, max(84, measureSummary(width: max(1, width)))) + 12 + buttonHeight(width: width)
        }
        override var intrinsicContentSize: NSSize {
            NSSize(width: NSView.noIntrinsicMetric, height: height(for: max(bounds.width, 1)))
        }
        override func layout() {
            super.layout()
            let width = max(1, bounds.width)
            let header = buttonHeight(width: width)
            let paneHeight = max(1, bounds.height - header - 12)
            summaryScroll.frame = NSRect(x: 0, y: 0, width: width, height: paneHeight)
            detailScroll.frame = summaryScroll.frame
            let summaryWidth = max(1, summaryScroll.contentSize.width)
            summaryDocument.frame = NSRect(x: 0, y: 0, width: summaryWidth, height: measureSummary(width: summaryWidth))
            let detailWidth = max(1, detailScroll.contentSize.width)
            details.frame = NSRect(x: 0, y: 0, width: detailWidth,
                                   height: max(paneHeight, details.height(for: detailWidth)))
            button.frame = NSRect(x: 0, y: paneHeight + 12, width: width, height: header)
        }
    }

    final class SummaryDocument: NSView {
        private var evidence: [NSTextField] = []
        private var targets: [NSTextField] = []
        private var model: HandoverSummary?
        private var wide = false
        private var jump: () -> Void = {}
        private let milestone = HandoverActionButton(title: "See milestones", target: nil, action: nil)
        override var isFlipped: Bool { true }
        override init(frame: NSRect) {
            super.init(frame: frame)
            milestone.target = self
            milestone.action = #selector(goToMilestones)
            milestone.setAccessibilityIdentifier("bridge.project-handover.milestones")
            addSubview(milestone)
        }
        required init?(coder: NSCoder) { nil }
        @objc private func goToMilestones() { jump() }
        func configure(_ value: HandoverSummary, wide: Bool, jump: @escaping () -> Void) {
            self.jump = jump
            self.wide = wide
            guard model != value else { needsLayout = true; return }
            model = value
            (evidence + targets).forEach { $0.removeFromSuperview() }
            evidence = value.evidence.map(makeField)
            targets = value.targets.map(makeField)
            milestone.isHidden = !value.hasMilestones
            needsLayout = true
        }
        private func makeField(_ line: HandoverSummary.Line) -> NSTextField {
            let field = NSTextField(wrappingLabelWithString: line.text)
            switch line.style {
            case .heading: field.font = .systemFont(ofSize: 13, weight: .semibold); field.textColor = .labelColor
            case .primary: field.font = .systemFont(ofSize: 12); field.textColor = .labelColor
            case .secondary: field.font = .systemFont(ofSize: 11); field.textColor = .secondaryLabelColor
            case .warning: field.font = .systemFont(ofSize: 11); field.textColor = NSColor(BridgeTheme.warning)
            }
            addSubview(field)
            return field
        }
        private func fieldHeight(_ field: NSTextField, width: CGFloat) -> CGFloat {
            let rect = (field.stringValue as NSString).boundingRect(with: NSSize(width: max(width, 1), height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: field.font ?? NSFont.systemFont(ofSize: 12)])
            return ceil(rect.height) + 2
        }
        private func columnHeight(_ fields: [NSTextField], width: CGFloat) -> CGFloat {
            fields.reduce(0) { $0 + fieldHeight($1, width: width) + 5 }
        }
        func height(for width: CGFloat) -> CGFloat {
            let col = wide ? max(1, (width - 24) / 2) : width
            let a = columnHeight(evidence, width: col)
            let b = columnHeight(targets, width: col) + (milestone.isHidden ? 0 : 28)
            return wide ? max(a, b) : a + (a > 0 ? 14 : 0) + b
        }
        override func layout() {
            super.layout()
            let col = wide ? max(1, (bounds.width - 24) / 2) : bounds.width
            func place(_ fields: [NSTextField], x: CGFloat, y: CGFloat) -> CGFloat {
                var current = y
                for field in fields {
                    let h = fieldHeight(field, width: col)
                    field.frame = NSRect(x: x, y: current, width: col, height: h)
                    current += h + 5
                }
                return current
            }
            let a = place(evidence, x: 0, y: 0)
            let x = wide ? col + 24 : 0
            let b = place(targets, x: x, y: wide ? 0 : a + (a > 0 ? 14 : 0))
            milestone.frame = NSRect(x: x, y: b, width: min(col, 130), height: 24)
        }
    }

    final class GateDocument: NSView {
        private var fields: [[NSTextField]] = []
        override var isFlipped: Bool { true }
        func setGates(_ gates: [ProjectHandover.Gate]) {
            fields.flatMap { $0 }.forEach { $0.removeFromSuperview() }
            fields = gates.map { gate in
                [field(gate.title, size: 13, weight: .semibold, color: .labelColor),
                 field("Owner: " + gate.owner, size: 11, weight: .regular, color: .secondaryLabelColor),
                 field(gate.nextProof, size: 12, weight: .regular, color: .labelColor)]
            }
            needsLayout = true
        }
        private func field(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSTextField {
            let view = NSTextField(wrappingLabelWithString: text)
            view.font = .systemFont(ofSize: size, weight: weight)
            view.textColor = color
            addSubview(view)
            return view
        }
        private func textHeight(_ field: NSTextField, width: CGFloat) -> CGFloat {
            let rect = (field.stringValue as NSString).boundingRect(with: NSSize(width: max(1, width), height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: field.font ?? NSFont.systemFont(ofSize: 12)])
            return ceil(rect.height) + 2
        }
        func height(for width: CGFloat) -> CGFloat {
            fields.reduce(0) { total, group in
                total + group.reduce(CGFloat(0)) { $0 + textHeight($1, width: width) } + 18
            }
        }
        override func layout() {
            super.layout()
            var y: CGFloat = 0
            for group in fields {
                for (index, field) in group.enumerated() {
                    let h = textHeight(field, width: bounds.width)
                    field.frame = NSRect(x: 0, y: y, width: bounds.width, height: h)
                    y += h + (index < group.count - 1 ? 3 : 0)
                }
                y += 12
            }
        }
    }
}
