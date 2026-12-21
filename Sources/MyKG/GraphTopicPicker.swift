import AppKit
import SwiftUI

/// Native editable combo box: typing filters candidates, choosing one navigates by concept ID.
struct GraphTopicPicker: NSViewRepresentable {
    let options: [GraphTopicOption]
    let selection: String
    let select: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSComboBox {
        let box = NSComboBox()
        box.usesDataSource = true
        box.dataSource = context.coordinator
        box.delegate = context.coordinator
        box.isEditable = true
        box.completes = false
        box.numberOfVisibleItems = 10
        box.placeholderString = "주제 이름 또는 별칭 검색"
        box.setAccessibilityLabel("중심 주제 검색")
        box.setAccessibilityIdentifier("graph.search")
        box.setAccessibilityHelp("주제 이름이나 별칭을 입력하고 목록에서 선택하세요. 결과가 하나이면 Return으로 선택할 수 있습니다.")
        box.setContentHuggingPriority(.defaultLow, for: .horizontal)
        context.coordinator.synchronize(self, box: box)
        return box
    }

    func updateNSView(_ box: NSComboBox, context: Context) {
        context.coordinator.synchronize(self, box: box)
    }

    final class Coordinator: NSObject, NSComboBoxDataSource, NSComboBoxDelegate {
        var parent: GraphTopicPicker
        var matches: [GraphTopicOption] = []
        private var query = ""
        private var selectedID: String?
        private var updating = false

        init(_ parent: GraphTopicPicker) { self.parent = parent }

        func synchronize(_ parent: GraphTopicPicker, box: NSComboBox) {
            let changed = self.parent.options != parent.options
            self.parent = parent
            if selectedID != parent.selection {
                selectedID = parent.selection
                query = ""
                box.stringValue = parent.options.first { $0.id == parent.selection }?.label ?? ""
                box.currentEditor()?.string = box.stringValue
                reload(box)
            } else if changed {
                reload(box)
            }
        }

        private func reload(_ box: NSComboBox) {
            updating = true
            matches = GraphTopicOption.matching(query, in: parent.options)
            box.reloadData()
            box.setAccessibilityValue(query.isEmpty ? box.stringValue : "\(query), 검색 결과 \(matches.count)개")
            updating = false
        }

        func numberOfItems(in comboBox: NSComboBox) -> Int { matches.count }
        func comboBox(_ comboBox: NSComboBox, objectValueForItemAt index: Int) -> Any? {
            matches.indices.contains(index) ? matches[index].label : nil
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let box = notification.object as? NSComboBox, !updating,
                  (box.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
            query = box.stringValue
            reload(box)
        }

        func comboBoxSelectionDidChange(_ notification: Notification) {
            guard let box = notification.object as? NSComboBox, !updating,
                  matches.indices.contains(box.indexOfSelectedItem) else { return }
            commit(matches[box.indexOfSelectedItem], box: box)
        }

        private func commit(_ option: GraphTopicOption, box: NSComboBox) {
            query = ""
            selectedID = option.id
            box.stringValue = option.label
            box.currentEditor()?.string = option.label
            // Let AppKit finish the menu event before SwiftUI updates this control.
            DispatchQueue.main.async { [weak self, weak box] in
                guard let self, let box else { return }
                self.reload(box)
                self.parent.select(option.id)
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard let box = control as? NSComboBox, !textView.hasMarkedText() else { return false }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                if matches.count == 1 { commit(matches[0], box: box) }
                else if let exact = matches.first(where: { $0.label == box.stringValue }) { commit(exact, box: box) }
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                query = ""
                box.stringValue = parent.options.first { $0.id == parent.selection }?.label ?? ""
                textView.string = box.stringValue
                reload(box)
                return true
            }
            return false
        }
    }
}
