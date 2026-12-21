import SwiftUI

struct GraphDepthMap: View {
    let graph: GraphExploration
    let labels: [String: String]
    let selected: GraphConnection?
    let visit: (String) -> Void
    let inspect: (GraphConnection) -> Void
    @State private var zoom: CGFloat = 1

    private struct Lane: Identifiable {
        let links: [GraphConnection]
        var id: [String] { [links[0].subjectID, links[0].objectID] }
        var first: GraphConnection { links[0] }
    }

    var body: some View {
        let drawing = graph.drawing()
        let layers = Dictionary(grouping: drawing.nodes) { graph.distances[$0] ?? 0 }
        let last = layers.keys.max() ?? 0
        let rows = layers.values.map(\.count).max() ?? 1
        let size = CGSize(width: CGFloat(last + 1) * 242 - 48, height: CGFloat(rows) * 88 + 62)
        let positions = positions(layers)
        let lanes = Dictionary(grouping: drawing.connections) { [$0.subjectID, $0.objectID] }
            .values.map { Lane(links: $0) }.sorted { $0.id.lexicographicallyPrecedes($1.id) }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("선을 누르면 관계와 근거를 확인할 수 있습니다.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button { zoom = max(0.5, zoom - 0.25) } label: { Image(systemName: "minus.magnifyingglass") }
                    .accessibilityLabel("지도 축소")
                Button("기본 크기") { zoom = 1 }
                Button { zoom = min(2.5, zoom + 0.25) } label: { Image(systemName: "plus.magnifyingglass") }
                    .accessibilityLabel("지도 확대")
            }
            GeometryReader { proxy in
                let scale = min(1, max(0.75, (proxy.size.width - 20) / size.width)) * zoom
                ScrollView([.horizontal, .vertical]) {
                    ZStack(alignment: .topLeading) {
                        ForEach(0...last, id: \.self) { level in
                            Text(level == 0 ? "중심 주제" : "\(level)단계")
                                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                .position(x: CGFloat(level) * 242 + 97, y: 18)
                        }
                        ForEach(lanes) { lane in
                            if let start = positions[lane.first.subjectID], let end = positions[lane.first.objectID] {
                                let active = selected.map { lane.links.contains($0) } ?? false
                                let opposite = lanes.contains { $0.first.subjectID == lane.first.objectID && $0.first.objectID == lane.first.subjectID && $0.id != lane.id }
                                let bend: CGFloat = opposite ? (start.x < end.x || start.x == end.x && start.y < end.y ? -18 : 18) : 0
                                line(from: start, to: end, loop: lane.first.subjectID == lane.first.objectID, bend: bend)
                                    .stroke(active ? leaf : Color.secondary.opacity(0.45), lineWidth: active ? 2.5 : 1.2)
                                    .allowsHitTesting(false).accessibilityHidden(true)
                                Button { inspect(lane.first) } label: {
                                    Text(lane.links.count == 1 ? lane.first.relation : "\(lane.first.relation) +\(lane.links.count - 1)")
                                        .font(.caption).lineLimit(1).padding(.horizontal, 5).padding(.vertical, 3)
                                        .background(MemoStyle.surface, in: RoundedRectangle(cornerRadius: 4))
                                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(active ? leaf.opacity(0.5) : .clear))
                                }
                                .buttonStyle(.plain).foregroundStyle(active ? leaf : .secondary)
                                .frame(maxWidth: 96)
                                .position(labelPosition(from: start, to: end, bend: bend))
                                .help("\(labels[lane.first.subjectID] ?? lane.first.subjectID) → \(lane.first.relation) → \(labels[lane.first.objectID] ?? lane.first.objectID)")
                                .accessibilityLabel("\(labels[lane.first.subjectID] ?? lane.first.subjectID), \(lane.first.relation), \(labels[lane.first.objectID] ?? lane.first.objectID) 관계 확인")
                            }
                        }
                        ForEach(drawing.nodes, id: \.self) { id in
                            if let point = positions[id] {
                                Button { visit(id) } label: {
                                    Text(labels[id] ?? id).font(.callout.weight(.medium))
                                        .multilineTextAlignment(.center).lineLimit(2)
                                        .frame(width: 134, height: 40).padding(10)
                                        .background(id == graph.focus ? leaf.opacity(0.16) : MemoStyle.surface, in: RoundedRectangle(cornerRadius: 9))
                                        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(id == graph.focus ? leaf : .secondary.opacity(0.35)))
                                }
                                .buttonStyle(.plain).position(point)
                                .help("\(labels[id] ?? id)를 중심으로 보기")
                                .accessibilityIdentifier("graph.topic.\(id)")
                            }
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .scaleEffect(scale, anchor: .topLeading)
                    .frame(width: size.width * scale, height: size.height * scale, alignment: .topLeading)
                    .padding(8)
                }
                .defaultScrollAnchor(.topLeading)
            }
            .frame(height: min(420, max(210, size.height + 16)))
            .background(MemoStyle.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.secondary.opacity(0.2)))
            if drawing.nodes.count < graph.nodes.count || drawing.connections.count < graph.connections.count {
                Text("지도에는 주제 \(drawing.nodes.count)/\(graph.nodes.count)개, 관계 \(drawing.connections.count)/\(graph.connections.count)개를 표시합니다. 선택한 깊이의 모든 관계는 ‘연결 목록’에서 볼 수 있습니다.")
                    .font(.callout).foregroundStyle(.secondary).accessibilityIdentifier("graph.drawing.limit")
            }
            Text("단계는 중심에서 거친 최소 연결 수입니다. 들어오는 관계도 포함하며 화살표는 원래 관계 방향을 나타냅니다.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func positions(_ layers: [Int: [String]]) -> [String: CGPoint] {
        var result: [String: CGPoint] = [:]
        for (level, ids) in layers {
            for (row, id) in ids.enumerated() {
                result[id] = CGPoint(x: CGFloat(level) * 242 + 97, y: CGFloat(row) * 88 + 70)
            }
        }
        return result
    }

    private func labelPosition(from start: CGPoint, to end: CGPoint, bend: CGFloat) -> CGPoint {
        if start == end { return CGPoint(x: start.x + 85, y: start.y - 31) }
        if start.x == end.x { return CGPoint(x: start.x + (bend < 0 ? -90 : 90), y: (start.y + end.y) / 2) }
        return CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2 + bend)
    }

    private func line(from source: CGPoint, to target: CGPoint, loop: Bool, bend: CGFloat) -> Path {
        var path = Path()
        let start: CGPoint, end: CGPoint, approach: CGPoint
        if loop {
            start = CGPoint(x: source.x + 56, y: source.y - 30)
            end = CGPoint(x: source.x + 77, y: source.y - 8)
            approach = CGPoint(x: source.x + 120, y: source.y - 8)
            path.move(to: start)
            path.addCurve(to: end, control1: CGPoint(x: source.x + 95, y: source.y - 72), control2: approach)
        } else if source.x == target.x {
            let side: CGFloat = bend < 0 ? -1 : 1
            start = CGPoint(x: source.x + 77 * side, y: source.y)
            end = CGPoint(x: target.x + 77 * side, y: target.y)
            approach = CGPoint(x: end.x + 40 * side, y: end.y)
            path.move(to: start)
            path.addCurve(to: end, control1: CGPoint(x: start.x + 40 * side, y: start.y), control2: approach)
        } else {
            let direction: CGFloat = source.x < target.x ? 1 : -1
            start = CGPoint(x: source.x + 77 * direction, y: source.y + bend / 2)
            end = CGPoint(x: target.x - 77 * direction, y: target.y + bend / 2)
            approach = CGPoint(x: (start.x + end.x) / 2, y: end.y + bend)
            path.move(to: start)
            path.addCurve(to: end, control1: CGPoint(x: approach.x, y: start.y + bend), control2: approach)
        }
        let angle = atan2(end.y - approach.y, end.x - approach.x)
        for offset in [-CGFloat.pi / 6, CGFloat.pi / 6] {
            path.move(to: end)
            path.addLine(to: CGPoint(x: end.x - 7 * cos(angle + offset), y: end.y - 7 * sin(angle + offset)))
        }
        return path
    }
}
