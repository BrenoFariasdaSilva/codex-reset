import Foundation

/// Only manual choices survive independently of a fresh interruption snapshot.
/// Automatic selections are derived again on launch, so an upgrade or restart
/// cannot turn a temporary checkmark into permission for future turns.
struct ChatSelection {
    var manual: Set<String> = []
    var dismissed: [String: String] = [:]
    var enabled = true
    private(set) var turns: [String: String] = [:]
    private(set) var current = false

    var selected: Set<String> {
        guard enabled && current else { return manual }
        return manual.union(turns.compactMap { dismissed[$0.key] == $0.value ? nil : $0.key })
    }

    mutating func observe(_ snapshot: [PausedThread]?) {
        current = snapshot != nil
        guard let snapshot else { return }
        turns.removeAll(keepingCapacity: true)
        for chat in snapshot where chat.hasRecoveryMetadata {
            turns[chat.threadId] = chat.failedTurnId
        }
    }

    mutating func set(_ ids: Set<String>, selected: Bool) {
        for id in ids {
            if selected {
                manual.insert(id)
                dismissed[id] = nil
            } else {
                manual.remove(id)
                if let turn = turns[id] { dismissed[id] = turn }
            }
        }
    }

    func permits(_ id: String, turn: String) -> Bool {
        manual.contains(id) || (current && enabled && turns[id] == turn && dismissed[id] != turn)
    }
}
