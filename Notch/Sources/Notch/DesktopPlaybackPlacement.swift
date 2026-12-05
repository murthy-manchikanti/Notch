import AppKit
import CoreGraphics

enum DesktopSnapBehavior: String, CaseIterable, Identifiable {
    case automatic, left, right

    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .left: return "Left of app window"
        case .right: return "Right of app window"
        }
    }
}

@MainActor
final class DesktopPlaybackPlacement {
    private enum Edge: CaseIterable {
        case left, right, top, bottom
        var isSide: Bool { self == .left || self == .right }

        func matches(_ behavior: DesktopSnapBehavior) -> Bool {
            behavior == .automatic || (behavior == .left && self == .left) || (behavior == .right && self == .right)
        }

        func lane(beside target: CGRect, in screen: CGRect) -> CGRect {
            let gap: CGFloat = 10
            switch self {
            case .left: return CGRect(x: screen.minX, y: screen.minY, width: target.minX - screen.minX - gap, height: screen.height)
            case .right: return CGRect(x: target.maxX + gap, y: screen.minY, width: screen.maxX - target.maxX - gap, height: screen.height)
            case .top: return CGRect(x: screen.minX, y: target.maxY + gap, width: screen.width, height: screen.maxY - target.maxY - gap)
            case .bottom: return CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: target.minY - screen.minY - gap)
            }
        }

        func distance(from player: CGRect, to target: CGRect) -> CGFloat {
            switch self {
            case .left: return abs(player.maxX - target.minX)
            case .right: return abs(player.minX - target.maxX)
            case .top: return abs(player.minY - target.maxY)
            case .bottom: return abs(player.maxY - target.minY)
            }
        }
    }

    private struct Attachment {
        let id: CGWindowID
        let edge: Edge
        let offset: CGFloat
        let fillsLane: Bool
    }

    private var attachment: Attachment?
    private var lastScan = -Double.infinity
    var isAttached: Bool { attachment != nil }
    var isSideAttached: Bool { attachment?.edge.isSide == true }

    func detach() { attachment = nil }

    func frame(for current: CGRect, preferredSize: CGSize, screen: NSScreen, behavior: DesktopSnapBehavior,
               force: Bool, allowEdgeSnap: Bool) -> CGRect? {
        let area = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        if let attachment {
            if attachment.edge.matches(behavior),
               let info = windows(.optionIncludingWindow, id: attachment.id).first,
               let target = bounds(info),
               info[kCGWindowIsOnscreen as String] as? Bool == true,
               let targetScreen = NSScreen.screens.filter({ $0.frame.intersects(target) }).max(by: {
                   intersectionArea($0.frame, target) < intersectionArea($1.frame, target)
               }) {
                let available = targetScreen.visibleFrame.insetBy(dx: 8, dy: 8)
                if !attachment.fillsLane || tiledEdge(for: target, in: available) == attachment.edge,
                   let frame = fittedFrame(for: attachment, beside: target, preferredSize: preferredSize, in: available) {
                    return frame
                }
            }
            detach()
        }

        let now = ProcessInfo.processInfo.systemUptime
        guard force || now - lastScan >= 1 else { return nil }
        lastScan = now
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let visible: [(id: CGWindowID, frame: CGRect)] = windows([.optionOnScreenOnly, .excludeDesktopElements]).compactMap { info in
            guard info[kCGWindowLayer as String] as? Int == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32, pid != ownPID,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  let rect = bounds(info), rect.width >= 100, rect.height >= 100,
                  screen.frame.intersects(rect) else { return nil }
            return (id, rect)
        }

        for window in visible where current.intersects(window.frame) {
            guard let edge = tiledEdge(for: window.frame, in: area), edge.matches(behavior) else { continue }
            let candidate = Attachment(id: window.id, edge: edge, offset: 0, fillsLane: true)
            guard let frame = fittedFrame(for: candidate, beside: window.frame, preferredSize: preferredSize, in: area),
                  !visible.contains(where: { $0.id != window.id && $0.frame.intersects(frame) }) else { continue }
            attachment = candidate
            return frame
        }

        guard allowEdgeSnap else { return nil }
        var nearest: (attachment: Attachment, frame: CGRect)?
        var distance: CGFloat = 32
        for window in visible {
            for edge in Edge.allCases where edge.matches(behavior) {
                let overlapsPerpendicular = edge.isSide
                    ? min(current.maxY, window.frame.maxY) - max(current.minY, window.frame.minY) >= 48
                    : min(current.maxX, window.frame.maxX) - max(current.minX, window.frame.minX) >= 48
                guard overlapsPerpendicular else { continue }
                let gap = edge.distance(from: current, to: window.frame)
                let offset = edge.isSide ? current.minY - window.frame.minY : current.minX - window.frame.minX
                let candidate = Attachment(id: window.id, edge: edge, offset: offset, fillsLane: false)
                if gap < distance, let frame = fittedFrame(for: candidate, beside: window.frame, preferredSize: preferredSize, in: area) {
                    distance = gap
                    nearest = (candidate, frame)
                }
            }
        }
        attachment = nearest?.attachment
        return nearest?.frame
    }

    private func tiledEdge(for target: CGRect, in area: CGRect) -> Edge? {
        let tile = target.intersection(area)
        guard !tile.isNull, tile.height >= area.height * 0.84,
              (0.25...0.75).contains(tile.width / area.width) else { return nil }
        if abs(tile.minX - area.minX) <= 24 { return .right }
        if abs(tile.maxX - area.maxX) <= 24 { return .left }
        return nil
    }

    private func fittedFrame(for attachment: Attachment, beside target: CGRect,
                             preferredSize: CGSize, in area: CGRect) -> CGRect? {
        let lane = attachment.edge.lane(beside: target, in: area)
        guard lane.size.width >= 300, lane.size.height >= 220 else { return nil }
        if attachment.fillsLane { return lane }
        let width = min(preferredSize.width, lane.width)
        let height = min(attachment.edge.isSide ? max(430, preferredSize.height) : preferredSize.height, lane.height)
        let alignedX = min(max(target.minX + attachment.offset, lane.minX), lane.maxX - width)
        let alignedY = min(max(target.minY + attachment.offset, lane.minY), lane.maxY - height)
        switch attachment.edge {
        case .left: return CGRect(x: lane.maxX - width, y: alignedY, width: width, height: height)
        case .right: return CGRect(x: lane.minX, y: alignedY, width: width, height: height)
        case .top: return CGRect(x: alignedX, y: lane.minY, width: width, height: height)
        case .bottom: return CGRect(x: alignedX, y: lane.maxY - height, width: width, height: height)
        }
    }

    private func windows(_ options: CGWindowListOption, id: CGWindowID = kCGNullWindowID) -> [[String: Any]] {
        CGWindowListCopyWindowInfo(options, id) as? [[String: Any]] ?? []
    }

    private func bounds(_ info: [String: Any]) -> CGRect? {
        guard let dictionary = info[kCGWindowBounds as String] as? [String: Any],
              let rect = CGRect(dictionaryRepresentation: dictionary as CFDictionary),
              let top = NSScreen.screens.first?.frame.maxY else { return nil }
        return CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
    }

    private func intersectionArea(_ screen: CGRect, _ target: CGRect) -> CGFloat {
        let rect = screen.intersection(target)
        return rect.isNull ? 0 : rect.width * rect.height
    }
}
